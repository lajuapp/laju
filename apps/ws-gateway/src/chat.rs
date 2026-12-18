use axum::extract::ws::{CloseFrame, Message, Utf8Bytes, WebSocket};
use axum::extract::{Query, State, WebSocketUpgrade};
use axum::http::HeaderMap;
use axum::response::IntoResponse;
use bytes::Bytes;
use futures_util::{SinkExt, StreamExt};
use serde::Deserialize;
use serde_json::{json, Value};
use std::sync::atomic::Ordering;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::mpsc;
use tracing::{debug, info, warn};

use crate::auth::{get_cached_active_members, verify_jwt, verify_ws_session};
use crate::redis_hub::HubEvent;
use crate::state::{generate_socket_id, now_epoch_ms, AppState, OutboundFrame};

const SOCKET_CHANNEL_CAPACITY: usize = 256;
const HEARTBEAT_INTERVAL: Duration = Duration::from_secs(30);

#[derive(Deserialize, Default)]
pub struct WsQuery {
    pub token: Option<String>,
}

pub fn extract_token(headers: &HeaderMap, query: &WsQuery) -> String {
    if let Some(auth_val) = headers.get(axum::http::header::AUTHORIZATION) {
        if let Ok(s) = auth_val.to_str() {
            if let Some(stripped) = s.strip_prefix("Bearer ") {
                let trimmed = stripped.trim();
                if !trimmed.is_empty() {
                    return trimmed.to_string();
                }
            }
        }
    }
    query.token.clone().unwrap_or_default()
}

pub async fn ws_chat_handler(
    ws: WebSocketUpgrade,
    headers: HeaderMap,
    Query(query): Query<WsQuery>,
    State(state): State<Arc<AppState>>,
) -> impl IntoResponse {
    let token = extract_token(&headers, &query);
    let max_payload = state.config.max_ws_payload_bytes;
    ws.max_message_size(max_payload)
        .max_frame_size(max_payload)
        .on_upgrade(move |socket| handle_chat_socket(socket, state, token))
}

async fn send_close(socket: &mut WebSocket, code: u16, reason: &'static str) {
    let _ = socket
        .send(Message::Close(Some(CloseFrame {
            code,
            reason: Utf8Bytes::from_static(reason),
        })))
        .await;
}

async fn handle_chat_socket(mut socket: WebSocket, state: Arc<AppState>, token: String) {
    let identity = match verify_jwt(&token, &state.config.jwt_secret) {
        Ok(id) => id,
        Err(reason) => {
            warn!("ChatGateway auth failed: {reason}");
            send_close(&mut socket, 4001, reason).await;
            return;
        }
    };

    if !verify_ws_session(
        &state.db,
        &state.redis,
        &identity.user_id,
        &identity.device_id,
    )
    .await
    {
        send_close(&mut socket, 4001, "Session revoked or user inactive").await;
        return;
    }

    let socket_id = generate_socket_id();
    let user_id = identity.user_id.clone();
    let raw_token = identity.raw_token.clone();

    let (out_tx, mut out_rx) = mpsc::channel::<OutboundFrame>(SOCKET_CHANNEL_CAPACITY);
    let (hub_tx, mut hub_rx) = mpsc::channel::<HubEvent>(SOCKET_CHANNEL_CAPACITY);

    AppState::register_user_socket(
        &state.chat_user_sockets,
        &user_id,
        socket_id.clone(),
        out_tx.clone(),
        state.config.max_sockets_per_user,
    );

    let user_channel = format!("user:{user_id}");
    state.redis.subscribe(&user_channel, &socket_id, hub_tx);
    state.touch_user_online(&user_id, true);

    state.metrics.chat_connections.fetch_add(1, Ordering::Relaxed);
    state
        .metrics
        .total_connections_accepted
        .fetch_add(1, Ordering::Relaxed);

    info!("Chat client connected: userId={user_id} socketId={socket_id}");

    let (mut ws_sink, mut ws_stream) = socket.split();

    // Send CONNECTED welcome frame matching NestJS ChatGateway
    let connected_msg = json!({
        "type": "CONNECTED",
        "userId": user_id,
        "socketId": socket_id
    })
    .to_string();

    if ws_sink
        .send(Message::Text(Utf8Bytes::from(connected_msg)))
        .await
        .is_err()
    {
        cleanup_chat_socket(&state, &user_id, &socket_id, &user_channel);
        return;
    }

    let mut heartbeat = tokio::time::interval(HEARTBEAT_INTERVAL);
    heartbeat.tick().await; // consume immediate first tick
    let mut is_alive = true;
    let mut shutdown_rx = state.shutdown_rx.clone();

    loop {
        tokio::select! {
            _ = shutdown_rx.changed() => {
                if *shutdown_rx.borrow() {
                    let _ = ws_sink.send(Message::Close(Some(CloseFrame {
                        code: 1001,
                        reason: Utf8Bytes::from_static("Server shutting down"),
                    }))).await;
                    break;
                }
            }
            _ = heartbeat.tick() => {
                if !is_alive {
                    debug!("Evicting stale chat socket: userId={user_id} socketId={socket_id}");
                    break;
                }
                is_alive = false;
                if ws_sink.send(Message::Ping(Bytes::new())).await.is_err() {
                    break;
                }
            }
            Some(event) = hub_rx.recv() => {
                state.metrics.total_messages_out.fetch_add(1, Ordering::Relaxed);
                if ws_sink.send(Message::Text(Utf8Bytes::from(event.payload.as_ref()))).await.is_err() {
                    break;
                }
            }
            Some(frame) = out_rx.recv() => {
                match frame {
                    OutboundFrame::Text(payload) => {
                        state.metrics.total_messages_out.fetch_add(1, Ordering::Relaxed);
                        if ws_sink.send(Message::Text(Utf8Bytes::from(payload.as_ref()))).await.is_err() {
                            break;
                        }
                    }
                    OutboundFrame::Close { code, reason } => {
                        let _ = ws_sink.send(Message::Close(Some(CloseFrame {
                            code,
                            reason: Utf8Bytes::from_static(reason),
                        }))).await;
                        break;
                    }
                }
            }
            maybe_msg = ws_stream.next() => {
                let Some(msg_res) = maybe_msg else {
                    break;
                };
                match msg_res {
                    Ok(Message::Text(text)) => {
                        is_alive = true;
                        state.metrics.total_messages_in.fetch_add(1, Ordering::Relaxed);
                        handle_chat_client_text(
                            &state,
                            &user_id,
                            &raw_token,
                            &out_tx,
                            text.as_str(),
                        ).await;
                    }
                    Ok(Message::Binary(bin)) => {
                        is_alive = true;
                        state.metrics.total_messages_in.fetch_add(1, Ordering::Relaxed);
                        if let Ok(text) = std::str::from_utf8(&bin) {
                            handle_chat_client_text(
                                &state,
                                &user_id,
                                &raw_token,
                                &out_tx,
                                text,
                            ).await;
                        }
                    }
                    Ok(Message::Pong(_)) => {
                        is_alive = true;
                        state.touch_user_online(&user_id, false);
                    }
                    Ok(Message::Ping(payload)) => {
                        is_alive = true;
                        state.touch_user_online(&user_id, false);
                        if ws_sink.send(Message::Pong(payload)).await.is_err() {
                            break;
                        }
                    }
                    Ok(Message::Close(_)) => {
                        break;
                    }
                    Err(err) => {
                        warn!("Chat WS socket error ({socket_id}): {err}");
                        break;
                    }
                }
            }
        }
    }

    cleanup_chat_socket(&state, &user_id, &socket_id, &user_channel);
    info!("Chat client disconnected: userId={user_id} socketId={socket_id}");
}

fn cleanup_chat_socket(state: &Arc<AppState>, user_id: &str, socket_id: &str, user_channel: &str) {
    state.redis.unsubscribe(user_channel, socket_id);
    let was_last =
        AppState::unregister_user_socket(&state.chat_user_sockets, user_id, socket_id);
    if was_last {
        state.last_presence_refresh.remove(user_id);
        let redis = state.redis.clone();
        let online_key = format!("user:{user_id}:online");
        tokio::spawn(async move {
            let _ = redis.del(&online_key).await;
        });
    }
    state.metrics.chat_connections.fetch_sub(1, Ordering::Relaxed);
}

async fn handle_chat_client_text(
    state: &Arc<AppState>,
    user_id: &str,
    raw_token: &str,
    out_tx: &mpsc::Sender<OutboundFrame>,
    raw: &str,
) {
    let Ok(data) = serde_json::from_str::<Value>(raw) else {
        return;
    };

    let event = data
        .get("event")
        .and_then(|v| v.as_str())
        .or_else(|| data.get("type").and_then(|v| v.as_str()));

    let Some(event) = event else {
        return;
    };

    match event {
        "ping" => {
            state.touch_user_online(user_id, false);
            let pong = json!({
                "type": "PONG",
                "timestamp": now_epoch_ms() as u64
            })
            .to_string();
            let _ = out_tx.try_send(OutboundFrame::Text(Arc::from(pong)));
        }

        "typing" => {
            let Some(conversation_id) = data
                .get("conversationId")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
                .map(|s| s.to_string())
            else {
                return;
            };
            let is_typing = data
                .get("isTyping")
                .and_then(|v| v.as_bool())
                .unwrap_or(false);

            let state = state.clone();
            let user_id = user_id.to_string();
            tokio::spawn(async move {
                let members =
                    get_cached_active_members(&state.db, &state.redis, &conversation_id).await;
                let Some(sender) = members.iter().find(|m| m.user_id == user_id) else {
                    return;
                };

                let payload = json!({
                    "type": "TYPING",
                    "conversationId": conversation_id,
                    "userId": user_id,
                    "username": sender.username,
                    "isTyping": is_typing,
                })
                .to_string();

                for m in &members {
                    if m.user_id != user_id {
                        let ch = format!("user:{}", m.user_id);
                        let _ = state.redis.publish(&ch, &payload).await;
                    }
                }
            });
        }

        "send_message" => {
            let Some(conversation_id) = data
                .get("conversationId")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
                .map(|s| s.to_string())
            else {
                return;
            };
            let Some(dto) = data.get("dto").filter(|v| v.is_object()).cloned() else {
                return;
            };
            let Some(ciphertext) = dto.get("ciphertext").and_then(|v| v.as_str()) else {
                return;
            };
            if ciphertext.len() > state.config.max_ws_payload_bytes {
                return;
            }
            let client_msg_id = data.get("clientMsgId").cloned().unwrap_or(Value::Null);

            let state = state.clone();
            let token = raw_token.to_string();
            let out_tx = out_tx.clone();
            tokio::spawn(async move {
                let url = format!(
                    "{}/conversations/{}/messages",
                    state.config.api_internal_url, conversation_id
                );
                match state
                    .http
                    .post(&url)
                    .bearer_auth(&token)
                    .json(&dto)
                    .send()
                    .await
                {
                    Ok(resp) if resp.status().is_success() => {
                        let msg_val = resp.json::<Value>().await.unwrap_or(Value::Null);
                        let ack = json!({
                            "type": "MESSAGE_ACK",
                            "clientMsgId": client_msg_id,
                            "message": msg_val,
                        })
                        .to_string();
                        let _ = out_tx.try_send(OutboundFrame::Text(Arc::from(ack)));
                    }
                    Ok(resp) => {
                        let status = resp.status();
                        let err_msg = extract_nestjs_error(resp, status).await;
                        let err_frame = json!({
                            "type": "MESSAGE_ERROR",
                            "clientMsgId": client_msg_id,
                            "error": err_msg,
                        })
                        .to_string();
                        let _ = out_tx.try_send(OutboundFrame::Text(Arc::from(err_frame)));
                    }
                    Err(err) => {
                        let err_frame = json!({
                            "type": "MESSAGE_ERROR",
                            "clientMsgId": client_msg_id,
                            "error": err.to_string(),
                        })
                        .to_string();
                        let _ = out_tx.try_send(OutboundFrame::Text(Arc::from(err_frame)));
                    }
                }
            });
        }

        "recall_message" => {
            let Some(message_id) = data
                .get("messageId")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
                .map(|s| s.to_string())
            else {
                return;
            };

            let state = state.clone();
            let token = raw_token.to_string();
            let out_tx = out_tx.clone();
            tokio::spawn(async move {
                let url = format!("{}/messages/{}", state.config.api_internal_url, message_id);
                match state.http.delete(&url).bearer_auth(&token).send().await {
                    Ok(resp) if resp.status().is_success() => {
                        let ack = json!({
                            "type": "RECALL_ACK",
                            "messageId": message_id,
                            "success": true,
                        })
                        .to_string();
                        let _ = out_tx.try_send(OutboundFrame::Text(Arc::from(ack)));
                    }
                    Ok(resp) => {
                        let status = resp.status();
                        let err_msg = extract_nestjs_error(resp, status).await;
                        let err_frame = json!({
                            "type": "RECALL_ERROR",
                            "messageId": message_id,
                            "error": err_msg,
                        })
                        .to_string();
                        let _ = out_tx.try_send(OutboundFrame::Text(Arc::from(err_frame)));
                    }
                    Err(err) => {
                        let err_frame = json!({
                            "type": "RECALL_ERROR",
                            "messageId": message_id,
                            "error": err.to_string(),
                        })
                        .to_string();
                        let _ = out_tx.try_send(OutboundFrame::Text(Arc::from(err_frame)));
                    }
                }
            });
        }

        _ => {}
    }
}

async fn extract_nestjs_error(resp: reqwest::Response, status: reqwest::StatusCode) -> String {
    if let Ok(body) = resp.json::<Value>().await {
        if let Some(msg) = body.get("message") {
            if let Some(s) = msg.as_str() {
                return s.to_string();
            }
            if let Some(arr) = msg.as_array() {
                let joined: Vec<&str> = arr.iter().filter_map(|v| v.as_str()).collect();
                if !joined.is_empty() {
                    return joined.join(", ");
                }
            }
        }
    }
    format!("Upstream API error ({})", status.as_u16())
}

#[cfg(test)]
mod tests {
    use super::{extract_token, WsQuery};
    use axum::http::{header::AUTHORIZATION, HeaderMap, HeaderValue};

    #[test]
    fn prefers_bearer_header_over_query_token() {
        let mut headers = HeaderMap::new();
        headers.insert(AUTHORIZATION, HeaderValue::from_static("Bearer hdr-tok"));
        let query = WsQuery {
            token: Some("qry-tok".into()),
        };
        assert_eq!(extract_token(&headers, &query), "hdr-tok");
    }

    #[test]
    fn falls_back_to_query_token_when_no_bearer_header() {
        let headers = HeaderMap::new();
        let query = WsQuery {
            token: Some("qry-tok".into()),
        };
        assert_eq!(extract_token(&headers, &query), "qry-tok");
    }
}
