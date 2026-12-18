use dashmap::DashMap;
use rand::RngCore;
use sqlx::PgPool;
use std::sync::Arc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use tokio::sync::{mpsc, watch};

use crate::config::Config;
use crate::metrics::GatewayMetrics;
use crate::redis_hub::RedisHub;

#[derive(Clone, Debug)]
pub enum OutboundFrame {
    Text(Arc<str>),
    Close { code: u16, reason: &'static str },
}

pub struct UserSocketHandle {
    pub socket_id: String,
    pub tx: mpsc::Sender<OutboundFrame>,
}

pub struct AppState {
    pub config: Config,
    pub db: PgPool,
    pub redis: Arc<RedisHub>,
    pub http: reqwest::Client,
    pub metrics: Arc<GatewayMetrics>,
    pub shutdown_rx: watch::Receiver<bool>,
    /// Chat userId -> ordered active sockets (oldest first) for MAX_SOCKETS_PER_USER eviction
    pub chat_user_sockets: DashMap<String, Vec<UserSocketHandle>>,
    /// Call userId -> ordered active sockets (oldest first) for MAX_SOCKETS_PER_USER eviction
    pub call_user_sockets: DashMap<String, Vec<UserSocketHandle>>,
    /// Chat userId -> last presence refresh instant (throttled to 30s)
    pub last_presence_refresh: DashMap<String, Instant>,
}

impl AppState {
    pub fn register_user_socket(
        registry: &DashMap<String, Vec<UserSocketHandle>>,
        user_id: &str,
        socket_id: String,
        tx: mpsc::Sender<OutboundFrame>,
        max_sockets: usize,
    ) {
        let mut evicted: Vec<mpsc::Sender<OutboundFrame>> = Vec::new();
        {
            let mut list = registry.entry(user_id.to_string()).or_default();
            while list.len() >= max_sockets {
                let oldest = list.remove(0);
                evicted.push(oldest.tx);
            }
            list.push(UserSocketHandle { socket_id, tx });
        }

        for old_tx in evicted {
            let _ = old_tx.try_send(OutboundFrame::Close {
                code: 4008,
                reason: "Too many connections",
            });
        }
    }

    /// Removes `socket_id` from user's registry. Returns `true` if this was the user's last socket.
    pub fn unregister_user_socket(
        registry: &DashMap<String, Vec<UserSocketHandle>>,
        user_id: &str,
        socket_id: &str,
    ) -> bool {
        let mut is_last = false;
        if let Some(mut list) = registry.get_mut(user_id) {
            list.retain(|s| s.socket_id != socket_id);
            if list.is_empty() {
                is_last = true;
            }
        }
        if is_last {
            registry.remove_if(user_id, |_, v| v.is_empty());
        }
        is_last
    }

    /// Refreshes `user:{userId}:online` (EX 120) at most once every 30s unless `force == true`.
    pub fn touch_user_online(&self, user_id: &str, force: bool) {
        let now = Instant::now();
        let should_refresh = if force {
            self.last_presence_refresh.insert(user_id.to_string(), now);
            true
        } else {
            let mut entry = self
                .last_presence_refresh
                .entry(user_id.to_string())
                .or_insert_with(|| now - Duration::from_secs(60));
            if now.duration_since(*entry) >= Duration::from_secs(30) {
                *entry = now;
                true
            } else {
                false
            }
        };

        if should_refresh {
            let redis = self.redis.clone();
            let key = format!("user:{user_id}:online");
            tokio::spawn(async move {
                let _ = redis.set_ex(&key, "1", 120).await;
            });
        }
    }
}

pub fn generate_socket_id() -> String {
    let mut bytes = [0u8; 12];
    rand::thread_rng().fill_bytes(&mut bytes);
    let mut out = String::with_capacity(24);
    for b in bytes {
        use std::fmt::Write;
        let _ = write!(&mut out, "{b:02x}");
    }
    out
}

pub fn now_epoch_ms() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or(0)
}

#[cfg(test)]
mod tests {
    use super::{AppState, OutboundFrame};
    use dashmap::DashMap;
    use tokio::sync::mpsc;

    #[test]
    fn evicts_oldest_socket_with_4008_when_cap_reached() {
        let reg = DashMap::new();
        let (tx1, mut rx1) = mpsc::channel(4);
        let (tx2, mut rx2) = mpsc::channel(4);
        let (tx3, _rx3) = mpsc::channel(4);

        AppState::register_user_socket(&reg, "u1", "s1".into(), tx1, 2);
        AppState::register_user_socket(&reg, "u1", "s2".into(), tx2, 2);
        AppState::register_user_socket(&reg, "u1", "s3".into(), tx3, 2);

        // s1 should have received close 4008, s2 should still be open
        match rx1.try_recv() {
            Ok(OutboundFrame::Close { code: 4008, .. }) => {}
            other => panic!("expected Close 4008 on oldest socket, got {other:?}"),
        }
        assert!(rx2.try_recv().is_err());

        assert!(!AppState::unregister_user_socket(&reg, "u1", "s2"));
        assert!(AppState::unregister_user_socket(&reg, "u1", "s3"));
        assert!(reg.get("u1").is_none());
    }
}
