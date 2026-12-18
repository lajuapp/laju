use dashmap::DashMap;
use futures_util::StreamExt;
use redis::aio::ConnectionManager;
use redis::AsyncCommands;
use std::collections::HashSet;
use std::sync::atomic::Ordering;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::{mpsc, watch};
use tracing::{debug, info, warn};

use crate::metrics::GatewayMetrics;

#[derive(Clone, Debug)]
pub struct HubEvent {
    pub channel: Arc<str>,
    pub payload: Arc<str>,
}

enum PubSubCmd {
    SyncChannel(String),
}

struct SubEntry {
    sub_id: String,
    tx: mpsc::Sender<HubEvent>,
}

pub struct RedisHub {
    cmd_conn: ConnectionManager,
    channels: Arc<DashMap<String, Vec<SubEntry>>>,
    pubsub_cmd_tx: mpsc::UnboundedSender<PubSubCmd>,
}

impl RedisHub {
    pub async fn connect(
        redis_url: &str,
        metrics: Arc<GatewayMetrics>,
        shutdown_rx: watch::Receiver<bool>,
    ) -> Result<Arc<Self>, redis::RedisError> {
        let client = redis::Client::open(redis_url)?;
        let conn_config = redis::aio::ConnectionManagerConfig::new()
            .set_connection_timeout(Duration::from_secs(5))
            .set_response_timeout(Duration::from_secs(5))
            .set_number_of_retries(3);
        let cmd_conn = ConnectionManager::new_with_config(client.clone(), conn_config).await?;

        let channels: Arc<DashMap<String, Vec<SubEntry>>> = Arc::new(DashMap::new());
        let (pubsub_cmd_tx, pubsub_cmd_rx) = mpsc::unbounded_channel();

        let hub = Arc::new(Self {
            cmd_conn,
            channels: channels.clone(),
            pubsub_cmd_tx,
        });

        tokio::spawn(run_pubsub_loop(
            client,
            channels,
            pubsub_cmd_rx,
            metrics,
            shutdown_rx,
        ));

        Ok(hub)
    }

    /// Subscribe a local socket receiver to a Redis channel.
    /// Multiplexes multiple local sockets over a single Redis SUBSCRIBE command.
    pub fn subscribe(&self, channel: &str, sub_id: &str, tx: mpsc::Sender<HubEvent>) {
        let mut need_sync = false;
        {
            let mut entry = self.channels.entry(channel.to_string()).or_default();
            if entry.is_empty() {
                need_sync = true;
            }
            // Replace if same sub_id already exists, otherwise push
            if let Some(existing) = entry.iter_mut().find(|e| e.sub_id == sub_id) {
                existing.tx = tx;
            } else {
                entry.push(SubEntry {
                    sub_id: sub_id.to_string(),
                    tx,
                });
            }
        }
        if need_sync {
            let _ = self
                .pubsub_cmd_tx
                .send(PubSubCmd::SyncChannel(channel.to_string()));
        }
    }

    /// Unsubscribe a local socket receiver from a Redis channel.
    /// Only issues Redis UNSUBSCRIBE when the last local listener leaves.
    pub fn unsubscribe(&self, channel: &str, sub_id: &str) {
        let mut need_sync = false;
        if let Some(mut entry) = self.channels.get_mut(channel) {
            entry.retain(|e| e.sub_id != sub_id);
            if entry.is_empty() {
                need_sync = true;
            }
        }
        if need_sync {
            // Re-check atomically while removing empty map entry
            self.channels.remove_if(channel, |_, v| v.is_empty());
            let _ = self
                .pubsub_cmd_tx
                .send(PubSubCmd::SyncChannel(channel.to_string()));
        }
    }

    pub async fn get(&self, key: &str) -> Result<Option<String>, redis::RedisError> {
        let mut conn = self.cmd_conn.clone();
        conn.get(key).await
    }

    pub async fn set_ex(
        &self,
        key: &str,
        value: &str,
        seconds: u64,
    ) -> Result<(), redis::RedisError> {
        let mut conn = self.cmd_conn.clone();
        conn.set_ex::<_, _, ()>(key, value, seconds).await
    }

    pub async fn del(&self, key: &str) -> Result<(), redis::RedisError> {
        let mut conn = self.cmd_conn.clone();
        conn.del::<_, ()>(key).await
    }

    pub async fn publish(&self, channel: &str, payload: &str) -> Result<(), redis::RedisError> {
        let mut conn = self.cmd_conn.clone();
        conn.publish::<_, _, ()>(channel, payload).await
    }

    pub async fn ping(&self) -> Result<String, redis::RedisError> {
        let mut conn = self.cmd_conn.clone();
        redis::cmd("PING").query_async(&mut conn).await
    }

    pub fn active_channel_count(&self) -> usize {
        self.channels.len()
    }
}

async fn run_pubsub_loop(
    client: redis::Client,
    channels: Arc<DashMap<String, Vec<SubEntry>>>,
    mut cmd_rx: mpsc::UnboundedReceiver<PubSubCmd>,
    metrics: Arc<GatewayMetrics>,
    mut shutdown_rx: watch::Receiver<bool>,
) {
    let mut backoff_ms: u64 = 250;

    loop {
        if *shutdown_rx.borrow() {
            info!("Redis Pub/Sub loop shutting down");
            break;
        }

        let pubsub = match client.get_async_pubsub().await {
            Ok(ps) => {
                backoff_ms = 250;
                ps
            }
            Err(err) => {
                metrics
                    .redis_pubsub_connected
                    .store(false, Ordering::Relaxed);
                warn!("Redis Pub/Sub connect error: {err}; retrying in {backoff_ms}ms");
                tokio::select! {
                    _ = tokio::time::sleep(Duration::from_millis(backoff_ms)) => {}
                    _ = shutdown_rx.changed() => { break; }
                }
                backoff_ms = (backoff_ms * 2).min(5_000);
                continue;
            }
        };

        let (mut sink, mut stream) = pubsub.split();
        let mut subscribed_in_redis: HashSet<String> = HashSet::new();

        // Re-subscribe to all active channels upon (re)connect
        let snapshot: Vec<String> = channels
            .iter()
            .filter(|e| !e.value().is_empty())
            .map(|e| e.key().clone())
            .collect();

        let mut init_failed = false;
        for ch in snapshot {
            if let Err(err) = sink.subscribe(&ch).await {
                warn!("Redis Pub/Sub initial subscribe failed for {ch}: {err}");
                init_failed = true;
                break;
            }
            subscribed_in_redis.insert(ch);
        }

        if init_failed {
            metrics
                .redis_pubsub_connected
                .store(false, Ordering::Relaxed);
            tokio::time::sleep(Duration::from_millis(backoff_ms)).await;
            backoff_ms = (backoff_ms * 2).min(5_000);
            continue;
        }

        metrics
            .redis_pubsub_connected
            .store(true, Ordering::Relaxed);
        info!(
            "Redis Pub/Sub connected (active channels synced: {})",
            subscribed_in_redis.len()
        );

        loop {
            tokio::select! {
                _ = shutdown_rx.changed() => {
                    if *shutdown_rx.borrow() {
                        metrics.redis_pubsub_connected.store(false, Ordering::Relaxed);
                        return;
                    }
                }
                maybe_cmd = cmd_rx.recv() => {
                    let Some(cmd) = maybe_cmd else {
                        return;
                    };
                    match cmd {
                        PubSubCmd::SyncChannel(ch) => {
                            let should_sub = channels
                                .get(&ch)
                                .map(|v| !v.is_empty())
                                .unwrap_or(false);
                            let is_sub = subscribed_in_redis.contains(&ch);

                            if should_sub && !is_sub {
                                if let Err(err) = sink.subscribe(&ch).await {
                                    warn!("Redis SUBSCRIBE {ch} failed: {err}; reconnecting pubsub");
                                    break;
                                }
                                subscribed_in_redis.insert(ch);
                            } else if !should_sub && is_sub {
                                if let Err(err) = sink.unsubscribe(&ch).await {
                                    warn!("Redis UNSUBSCRIBE {ch} failed: {err}; reconnecting pubsub");
                                    break;
                                }
                                subscribed_in_redis.remove(&ch);
                            }
                        }
                    }
                }
                maybe_msg = stream.next() => {
                    let Some(msg) = maybe_msg else {
                        warn!("Redis Pub/Sub stream closed; reconnecting...");
                        break;
                    };
                    let channel_name = msg.get_channel_name();
                    let payload_str = match msg.get_payload::<String>() {
                        Ok(s) => s,
                        Err(err) => {
                            debug!("Ignoring non-UTF8 Redis message on {channel_name}: {err}");
                            continue;
                        }
                    };

                    if let Some(entries) = channels.get(channel_name) {
                        if entries.is_empty() {
                            continue;
                        }
                        let event = HubEvent {
                            channel: Arc::from(channel_name),
                            payload: Arc::from(payload_str),
                        };
                        for entry in entries.iter() {
                            if let Err(err) = entry.tx.try_send(event.clone()) {
                                match err {
                                    mpsc::error::TrySendError::Full(_) => {
                                        metrics.total_dropped_slow_client.fetch_add(1, Ordering::Relaxed);
                                    }
                                    mpsc::error::TrySendError::Closed(_) => {}
                                }
                            }
                        }
                    }
                }
            }
        }

        metrics
            .redis_pubsub_connected
            .store(false, Ordering::Relaxed);
        tokio::select! {
            _ = tokio::time::sleep(Duration::from_millis(backoff_ms)) => {}
            _ = shutdown_rx.changed() => { break; }
        }
        backoff_ms = (backoff_ms * 2).min(5_000);
    }
}
