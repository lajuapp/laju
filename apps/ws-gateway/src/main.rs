mod auth;
mod calls;
mod chat;
mod config;
mod metrics;
mod redis_hub;
mod state;

use axum::extract::State;
use axum::http::StatusCode;
use axum::response::IntoResponse;
use axum::routing::get;
use axum::{Json, Router};
use dashmap::DashMap;
use serde_json::json;
use sqlx::postgres::PgPoolOptions;
use std::net::SocketAddr;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::watch;
use tracing::{error, info};

use crate::calls::ws_calls_handler;
use crate::chat::ws_chat_handler;
use crate::config::Config;
use crate::metrics::GatewayMetrics;
use crate::redis_hub::RedisHub;
use crate::state::AppState;

async fn health_handler(State(state): State<Arc<AppState>>) -> impl IntoResponse {
    let db_ok = tokio::time::timeout(
        Duration::from_secs(2),
        sqlx::query_scalar::<_, i32>("SELECT 1").fetch_one(&state.db),
    )
    .await
    .map(|r| r.is_ok())
    .unwrap_or(false);

    let redis_ok = tokio::time::timeout(Duration::from_secs(2), state.redis.ping())
        .await
        .map(|r| r.map(|p| p == "PONG").unwrap_or(false))
        .unwrap_or(false);

    let snapshot = state.metrics.snapshot();
    let healthy = db_ok && redis_ok;
    let status = if healthy {
        StatusCode::OK
    } else {
        StatusCode::SERVICE_UNAVAILABLE
    };

    (
        status,
        Json(json!({
            "status": if healthy { "ok" } else { "degraded" },
            "service": "laju-ws-gateway",
            "services": {
                "database": if db_ok { "up" } else { "down" },
                "redis": if redis_ok { "up" } else { "down" },
                "redisPubSub": if snapshot.redis_pubsub_connected { "up" } else { "reconnecting" }
            },
            "metrics": snapshot,
            "activeRedisChannels": state.redis.active_channel_count()
        })),
    )
}

async fn shutdown_signal(shutdown_tx: watch::Sender<bool>) {
    let ctrl_c = async {
        let _ = tokio::signal::ctrl_c().await;
    };

    #[cfg(unix)]
    let terminate = async {
        if let Ok(mut sig) =
            tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
        {
            sig.recv().await;
        } else {
            std::future::pending::<()>().await;
        }
    };

    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();

    tokio::select! {
        _ = ctrl_c => { info!("Received SIGINT — draining WebSocket connections..."); }
        _ = terminate => { info!("Received SIGTERM — draining WebSocket connections..."); }
    }

    let _ = shutdown_tx.send(true);
}

#[tokio::main]
async fn main() {
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "laju_ws_gateway=info".into()),
        )
        .init();

    let config = match Config::from_env() {
        Ok(c) => c,
        Err(err) => {
            error!("Configuration error: {err}");
            std::process::exit(1);
        }
    };

    let (shutdown_tx, shutdown_rx) = watch::channel(false);
    let metrics = Arc::new(GatewayMetrics::new());

    let db = match PgPoolOptions::new()
        .max_connections(config.db_max_connections)
        .min_connections(1)
        .acquire_timeout(Duration::from_secs(5))
        .idle_timeout(Duration::from_secs(180))
        .connect(&config.database_url)
        .await
    {
        Ok(pool) => {
            info!(
                "Connected to PostgreSQL (max_connections={})",
                config.db_max_connections
            );
            pool
        }
        Err(err) => {
            error!("Failed to connect to PostgreSQL: {err}");
            std::process::exit(1);
        }
    };

    let redis = match RedisHub::connect(&config.redis_url, metrics.clone(), shutdown_rx.clone())
        .await
    {
        Ok(hub) => {
            info!("Connected to Redis command & Pub/Sub hub");
            hub
        }
        Err(err) => {
            error!("Failed to connect to Redis: {err}");
            std::process::exit(1);
        }
    };

    let http = reqwest::Client::builder()
        .timeout(Duration::from_secs(15))
        .pool_idle_timeout(Duration::from_secs(60))
        .build()
        .expect("Failed to initialize HTTP client");

    let bind_addr: SocketAddr = format!("{}:{}", config.host, config.port)
        .parse()
        .expect("Invalid bind address");

    let state = Arc::new(AppState {
        config,
        db,
        redis,
        http,
        metrics,
        shutdown_rx: shutdown_rx.clone(),
        chat_user_sockets: DashMap::new(),
        call_user_sockets: DashMap::new(),
        last_presence_refresh: DashMap::new(),
    });

    // Accept both `/ws/chat` & `/chat` (and `/ws/calls` & `/calls`) so routing works
    // identically whether the reverse proxy forwards `/ws/*` intact or strips the `/ws` prefix.
    let app = Router::new()
        .route("/ws/chat", get(ws_chat_handler))
        .route("/chat", get(ws_chat_handler))
        .route("/ws/calls", get(ws_calls_handler))
        .route("/calls", get(ws_calls_handler))
        .route("/health", get(health_handler))
        .with_state(state);

    let listener = match tokio::net::TcpListener::bind(bind_addr).await {
        Ok(l) => l,
        Err(err) => {
            error!("Failed to bind {bind_addr}: {err}");
            std::process::exit(1);
        }
    };

    info!("Laju Rust WebSocket Gateway listening on http://{bind_addr} (/ws/chat, /ws/calls, /health)");

    if let Err(err) = axum::serve(listener, app)
        .with_graceful_shutdown(shutdown_signal(shutdown_tx))
        .await
    {
        error!("Server error: {err}");
        std::process::exit(1);
    }

    info!("Laju Rust WebSocket Gateway shut down cleanly");
}
