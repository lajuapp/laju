use serde::Serialize;
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::time::Instant;

pub struct GatewayMetrics {
    pub started_at: Instant,
    pub chat_connections: AtomicUsize,
    pub call_connections: AtomicUsize,
    pub total_connections_accepted: AtomicU64,
    pub total_messages_out: AtomicU64,
    pub total_messages_in: AtomicU64,
    pub total_dropped_slow_client: AtomicU64,
    pub redis_pubsub_connected: AtomicBool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MetricsSnapshot {
    pub uptime_seconds: u64,
    pub chat_connections: usize,
    pub call_connections: usize,
    pub total_active_connections: usize,
    pub total_connections_accepted: u64,
    pub total_messages_in: u64,
    pub total_messages_out: u64,
    pub total_dropped_slow_client: u64,
    pub redis_pubsub_connected: bool,
}

impl GatewayMetrics {
    pub fn new() -> Self {
        Self {
            started_at: Instant::now(),
            chat_connections: AtomicUsize::new(0),
            call_connections: AtomicUsize::new(0),
            total_connections_accepted: AtomicU64::new(0),
            total_messages_out: AtomicU64::new(0),
            total_messages_in: AtomicU64::new(0),
            total_dropped_slow_client: AtomicU64::new(0),
            redis_pubsub_connected: AtomicBool::new(false),
        }
    }

    pub fn snapshot(&self) -> MetricsSnapshot {
        let chat = self.chat_connections.load(Ordering::Relaxed);
        let calls = self.call_connections.load(Ordering::Relaxed);
        MetricsSnapshot {
            uptime_seconds: self.started_at.elapsed().as_secs(),
            chat_connections: chat,
            call_connections: calls,
            total_active_connections: chat + calls,
            total_connections_accepted: self.total_connections_accepted.load(Ordering::Relaxed),
            total_messages_in: self.total_messages_in.load(Ordering::Relaxed),
            total_messages_out: self.total_messages_out.load(Ordering::Relaxed),
            total_dropped_slow_client: self.total_dropped_slow_client.load(Ordering::Relaxed),
            redis_pubsub_connected: self.redis_pubsub_connected.load(Ordering::Relaxed),
        }
    }
}
