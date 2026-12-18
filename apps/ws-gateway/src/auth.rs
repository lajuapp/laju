use jsonwebtoken::{decode, Algorithm, DecodingKey, Validation};
use serde::{Deserialize, Serialize};
use sqlx::{PgPool, Row};
use std::sync::Arc;
use tracing::warn;

use crate::redis_hub::RedisHub;

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct JwtClaims {
    pub sub: Option<String>,
    pub device_id: Option<String>,
    #[serde(default, rename = "is2FaPending")]
    pub is_2fa_pending: bool,
}

#[derive(Debug, Clone)]
pub struct AuthIdentity {
    pub user_id: String,
    pub device_id: String,
    pub raw_token: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ActiveMember {
    pub user_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub username: Option<String>,
}

/// Verifies HS256 JWT matching exact NestJS `ChatGateway` & `CallSignalingGateway` behavior:
/// - Validates HS256 signature with `JWT_SECRET`.
/// - If expired, still permits decoding (with signature verification intact!) when
///   `!is2FaPending && sub && deviceId` are present, relying on `verify_ws_session`
///   against Redis/Postgres session expiry (365d).
pub fn verify_jwt(token: &str, secret: &str) -> Result<AuthIdentity, &'static str> {
    if token.is_empty() {
        return Err("Missing token");
    }

    let decoding_key = DecodingKey::from_secret(secret.as_bytes());
    let mut strict_validation = Validation::new(Algorithm::HS256);
    strict_validation.validate_exp = true;

    let claims = match decode::<JwtClaims>(token, &decoding_key, &strict_validation) {
        Ok(data) => data.claims,
        Err(err) if *err.kind() == jsonwebtoken::errors::ErrorKind::ExpiredSignature => {
            let mut lenient_validation = Validation::new(Algorithm::HS256);
            lenient_validation.validate_exp = false;
            let decoded = decode::<JwtClaims>(token, &decoding_key, &lenient_validation)
                .map_err(|_| "Invalid token")?
                .claims;
            let has_sub = decoded.sub.as_deref().is_some_and(|s| !s.is_empty());
            let has_device = decoded.device_id.as_deref().is_some_and(|s| !s.is_empty());
            if !decoded.is_2fa_pending && has_sub && has_device {
                decoded
            } else {
                return Err("Invalid token");
            }
        }
        Err(_) => return Err("Invalid token"),
    };

    if claims.is_2fa_pending {
        return Err("Invalid or incomplete token");
    }

    let user_id = claims
        .sub
        .filter(|s| !s.is_empty())
        .ok_or("Invalid or incomplete token")?;
    let device_id = claims.device_id.unwrap_or_default();

    Ok(AuthIdentity {
        user_id,
        device_id,
        raw_token: token.to_string(),
    })
}

/// Validates active user, device status, and unexpired session.
/// Uses the exact same Redis cache key `auth:ok:{userId}:{deviceId|nodev}` (EX 15) as NestJS.
pub async fn verify_ws_session(
    db: &PgPool,
    redis: &Arc<RedisHub>,
    user_id: &str,
    device_id: &str,
) -> bool {
    let dev_key = if device_id.is_empty() {
        "nodev"
    } else {
        device_id
    };
    let auth_cache_key = format!("auth:ok:{user_id}:{dev_key}");

    if let Ok(Some(val)) = redis.get(&auth_cache_key).await {
        if val == "1" {
            return true;
        }
    }

    let user_status: Option<String> =
        match sqlx::query_scalar("SELECT status::text FROM users WHERE id = $1 LIMIT 1")
            .bind(user_id)
            .fetch_optional(db)
            .await
        {
            Ok(v) => v,
            Err(err) => {
                warn!("DB user lookup failed for {user_id}: {err}");
                return false;
            }
        };

    if user_status.as_deref() != Some("ACTIVE") {
        return false;
    }

    if !device_id.is_empty() {
        let device_row = sqlx::query(
            "SELECT user_id, status::text AS status FROM devices WHERE id = $1 LIMIT 1",
        )
        .bind(device_id)
        .fetch_optional(db)
        .await;

        match device_row {
            Ok(Some(row)) => {
                let owner_id: String = row.get("user_id");
                let status: String = row.get("status");
                if owner_id != user_id
                    || matches!(
                        status.as_str(),
                        "REVOKED" | "CONTAINED" | "DECOMMISSIONED" | "INACTIVE"
                    )
                {
                    return false;
                }
            }
            Ok(None) => {}
            Err(err) => {
                warn!("DB device lookup failed for {device_id}: {err}");
                return false;
            }
        }

        let session_exists: Option<String> = match sqlx::query_scalar(
            "SELECT id FROM sessions WHERE user_id = $1 AND device_id = $2 AND expires_at > NOW() LIMIT 1",
        )
        .bind(user_id)
        .bind(device_id)
        .fetch_optional(db)
        .await
        {
            Ok(v) => v,
            Err(err) => {
                warn!("DB session lookup failed for {user_id}/{device_id}: {err}");
                return false;
            }
        };

        if session_exists.is_none() {
            return false;
        }
    }

    let _ = redis.set_ex(&auth_cache_key, "1", 15).await;
    true
}

/// Checks whether a user is a participant of the given call (matches `CallSignalingGateway.isCallParticipant`).
pub async fn is_call_participant(db: &PgPool, call_id: &str, user_id: &str) -> bool {
    if call_id.is_empty() || user_id.is_empty() {
        return false;
    }
    match sqlx::query_scalar::<_, String>(
        "SELECT id FROM call_participants WHERE call_id = $1 AND user_id = $2 LIMIT 1",
    )
    .bind(call_id)
    .bind(user_id)
    .fetch_optional(db)
    .await
    {
        Ok(Some(_)) => true,
        Ok(None) => false,
        Err(err) => {
            warn!("DB call_participants lookup failed for {call_id}/{user_id}: {err}");
            false
        }
    }
}

/// Fetches active conversation members using the exact same Redis cache key
/// `conv:members:{conversationId}` (EX 60) as NestJS `ConversationsService`.
pub async fn get_cached_active_members(
    db: &PgPool,
    redis: &Arc<RedisHub>,
    conversation_id: &str,
) -> Vec<ActiveMember> {
    let cache_key = format!("conv:members:{conversation_id}");
    if let Ok(Some(cached)) = redis.get(&cache_key).await {
        if let Ok(parsed) = serde_json::from_str::<Vec<ActiveMember>>(&cached) {
            return parsed;
        }
    }

    let rows = match sqlx::query(
        "SELECT cm.user_id, u.username \
         FROM conversation_members cm \
         JOIN users u ON u.id = cm.user_id \
         WHERE cm.conversation_id = $1 AND cm.left_at IS NULL",
    )
    .bind(conversation_id)
    .fetch_all(db)
    .await
    {
        Ok(r) => r,
        Err(err) => {
            warn!("DB conversation_members lookup failed for {conversation_id}: {err}");
            return Vec::new();
        }
    };

    let members: Vec<ActiveMember> = rows
        .into_iter()
        .map(|row| ActiveMember {
            user_id: row.get("user_id"),
            username: row.try_get("username").ok(),
        })
        .collect();

    if let Ok(serialized) = serde_json::to_string(&members) {
        let _ = redis.set_ex(&cache_key, &serialized, 60).await;
    }

    members
}

#[cfg(test)]
mod tests {
    use super::verify_jwt;
    use jsonwebtoken::{encode, EncodingKey, Header};
    use serde::Serialize;

    #[derive(Serialize)]
    #[serde(rename_all = "camelCase")]
    struct TestClaims {
        sub: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        device_id: Option<String>,
        #[serde(skip_serializing_if = "Option::is_none", rename = "is2FaPending")]
        is_2fa_pending: Option<bool>,
        exp: usize,
    }

    const SECRET: &str = "test-jwt-secret-1234567890";

    #[test]
    fn accepts_valid_jwt() {
        let token = encode(
            &Header::default(),
            &TestClaims {
                sub: "user-1".into(),
                device_id: Some("dev-1".into()),
                is_2fa_pending: None,
                exp: 4_000_000_000,
            },
            &EncodingKey::from_secret(SECRET.as_bytes()),
        )
        .unwrap();

        let id = verify_jwt(&token, SECRET).expect("valid token should pass");
        assert_eq!(id.user_id, "user-1");
        assert_eq!(id.device_id, "dev-1");
    }

    #[test]
    fn rejects_2fa_pending_token() {
        let token = encode(
            &Header::default(),
            &TestClaims {
                sub: "user-1".into(),
                device_id: Some("dev-1".into()),
                is_2fa_pending: Some(true),
                exp: 4_000_000_000,
            },
            &EncodingKey::from_secret(SECRET.as_bytes()),
        )
        .unwrap();

        assert!(verify_jwt(&token, SECRET).is_err());
    }

    #[test]
    fn allows_expired_token_with_device_id_matching_nestjs_behavior() {
        let token = encode(
            &Header::default(),
            &TestClaims {
                sub: "user-1".into(),
                device_id: Some("dev-1".into()),
                is_2fa_pending: None,
                exp: 1_000, // expired
            },
            &EncodingKey::from_secret(SECRET.as_bytes()),
        )
        .unwrap();

        let id = verify_jwt(&token, SECRET).expect("expired token with deviceId should pass JWT step");
        assert_eq!(id.user_id, "user-1");
        assert_eq!(id.device_id, "dev-1");
    }

    #[test]
    fn rejects_expired_token_without_device_id() {
        let token = encode(
            &Header::default(),
            &TestClaims {
                sub: "user-1".into(),
                device_id: None,
                is_2fa_pending: None,
                exp: 1_000,
            },
            &EncodingKey::from_secret(SECRET.as_bytes()),
        )
        .unwrap();

        assert!(verify_jwt(&token, SECRET).is_err());
    }

    #[test]
    fn rejects_wrong_signature() {
        let token = encode(
            &Header::default(),
            &TestClaims {
                sub: "user-1".into(),
                device_id: Some("dev-1".into()),
                is_2fa_pending: None,
                exp: 4_000_000_000,
            },
            &EncodingKey::from_secret(b"other-secret"),
        )
        .unwrap();

        assert!(verify_jwt(&token, SECRET).is_err());
    }
}
