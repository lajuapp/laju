use std::env;

#[derive(Clone, Debug)]
pub struct Config {
    pub host: String,
    pub port: u16,
    pub database_url: String,
    pub redis_url: String,
    pub jwt_secret: String,
    pub api_internal_url: String,
    pub max_ws_payload_bytes: usize,
    pub max_sockets_per_user: usize,
    pub db_max_connections: u32,
}

impl Config {
    pub fn from_env() -> Result<Self, String> {
        let host = env::var("WS_HOST").unwrap_or_else(|_| "0.0.0.0".to_string());
        let port = env::var("WS_PORT")
            .or_else(|_| env::var("PORT"))
            .unwrap_or_else(|_| "3005".to_string())
            .parse::<u16>()
            .map_err(|e| format!("Invalid WS_PORT/PORT: {e}"))?;

        let raw_db_url = env::var("DATABASE_URL")
            .map_err(|_| "DATABASE_URL environment variable is required".to_string())?;
        let database_url = sanitize_postgres_url(&raw_db_url);

        let redis_url = env::var("REDIS_URL").unwrap_or_else(|_| "redis://redis:6379".to_string());

        let jwt_secret = env::var("JWT_SECRET")
            .map_err(|_| "JWT_SECRET environment variable is required".to_string())?;

        let api_internal_url = env::var("API_INTERNAL_URL")
            .unwrap_or_else(|_| "http://api:3000".to_string())
            .trim_end_matches('/')
            .to_string();

        let max_ws_payload_bytes = env::var("MAX_WS_PAYLOAD_BYTES")
            .ok()
            .and_then(|v| v.parse::<usize>().ok())
            .unwrap_or(256 * 1024);

        let max_sockets_per_user = env::var("MAX_SOCKETS_PER_USER")
            .ok()
            .and_then(|v| v.parse::<usize>().ok())
            .unwrap_or(8);

        let db_max_connections = env::var("WS_DB_MAX_CONNECTIONS")
            .ok()
            .and_then(|v| v.parse::<u32>().ok())
            .unwrap_or(10);

        Ok(Self {
            host,
            port,
            database_url,
            redis_url,
            jwt_secret,
            api_internal_url,
            max_ws_payload_bytes,
            max_sockets_per_user,
            db_max_connections,
        })
    }
}

/// Prisma's `DATABASE_URL` commonly appends `?schema=public`, which `sqlx`/`libpq`
/// rejects as an unknown URI parameter. Strip `schema` while preserving other params.
pub fn sanitize_postgres_url(raw: &str) -> String {
    let Some((base, query)) = raw.split_once('?') else {
        return raw.to_string();
    };

    let filtered: Vec<&str> = query
        .split('&')
        .filter(|pair| {
            let key = pair.split('=').next().unwrap_or("");
            !key.eq_ignore_ascii_case("schema") && !pair.is_empty()
        })
        .collect();

    if filtered.is_empty() {
        base.to_string()
    } else {
        format!("{base}?{}", filtered.join("&"))
    }
}

#[cfg(test)]
mod tests {
    use super::sanitize_postgres_url;

    #[test]
    fn strips_prisma_schema_param_only() {
        assert_eq!(
            sanitize_postgres_url("postgresql://u:p@postgres:5432/db?schema=public"),
            "postgresql://u:p@postgres:5432/db"
        );
        assert_eq!(
            sanitize_postgres_url("postgresql://u:p@postgres:5432/db?schema=public&sslmode=disable"),
            "postgresql://u:p@postgres:5432/db?sslmode=disable"
        );
        assert_eq!(
            sanitize_postgres_url("postgresql://u:p@postgres:5432/db?sslmode=require&schema=public"),
            "postgresql://u:p@postgres:5432/db?sslmode=require"
        );
        assert_eq!(
            sanitize_postgres_url("postgresql://u:p@postgres:5432/db"),
            "postgresql://u:p@postgres:5432/db"
        );
    }
}
