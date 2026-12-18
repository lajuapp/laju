use axum::extract::ws::{CloseFrame, Message, Utf8Bytes, WebSocket};
use axum::extract::{Query, State, WebSocketUpgrade};
use axum::http::HeaderMap;
use axum::response::IntoResponse;
use bytes::Bytes;
use futures_util::{SinkExt, StreamExt};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::sync::atomic::Ordering;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::mpsc;
use tracing::{debug, info, warn};

use crate::auth::{is_call_participant, verify_jwt, verify_ws_session};
use crate::chat::{extract_token, WsQuery};
use crate::redis_hub::HubEvent;
use crate::state::{generate_socket_id, now_epoch_ms, AppState, OutboundFrame};

const SOCKET_CHANNEL_CAPACITY: usize = 256;
const HEARTBEAT_INTERVAL: Duration = Duration::from_secs(30);

/// Internal Redis envelope used strictly on `ws:call:room:*` and `ws:call:user:*`
/// so Rust gateway instances can scale horizontally without colliding with NestJS's
/// `call:*` or `call:user:*` raw payload formats.
#[derive(Serialize, Deserialize)]
struct CallEnvelope {
    call_id: String,
    exclude_socket_id: Option<String>,
    payload: String,
}

pub async fn ws_calls_handler(
    ws: WebSocketUpgrade,
    headers: HeaderMap,
    Query(query): Query<WsQuery>,
    State(state): State<Arc<AppState>>,
) -> impl IntoResponse {
    let token = extract_token(&headers, &query);
    let max_payload = state.config.max_ws_payload_bytes;
    ws.max_message_size(max_payload)
        .max_frame_size(max_payload)
        .on_upgrade(move |socket| handle_call_socket(socket, state, token))
}

async fn send_close(socket: &mut WebSocket, code: u16, reason: &'static str) {
    let _ = socket
        .send(Message::Close(Some(CloseFrame {
            code,
            reason: Utf8Bytes::from_static(reason),
        })))
        .await;
}

async fn handle_call_socket(mut socket: WebSocket, state: Arc<AppState>, token: String) {
    let identity = match verify_jwt(&token, &state.config.jwt_secret) {
        Ok(id) => id,
        Err(reason) => {
            warn!("CallSignalingGateway auth failed: {reason}");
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
    let device_id = identity.device_id.clone();

    let (out_tx, mut out_rx) = mpsc::channel::<OutboundFrame>(SOCKET_CHANNEL_CAPACITY);
    let (hub_tx, mut hub_rx) = mpsc::channel::<HubEvent>(SOCKET_CHANNEL_CAPACITY);

    AppState::register_user_socket(
        &state.call_user_sockets,
        &user_id,
        socket_id.clone(),
        out_tx.clone(),
        state.config.max_sockets_per_user,
    );

    // Subscribe to both NestJS `call:user:{userId}` and Rust multi-pod `ws:call:user:{userId}`
    let call_user_ch = format!("call:user:{user_id}");
    let ws_call_user_ch = format!("ws:call:user:{user_id}");
    state
        .redis
        .subscribe(&call_user_ch, &socket_id, hub_tx.clone());
    state
        .redis
        .subscribe(&ws_call_user_ch, &socket_id, hub_tx.clone());

    state.metrics.call_connections.fetch_add(1, Ordering::Relaxed);
    state
        .metrics
        .total_connections_accepted
        .fetch_add(1, Ordering::Relaxed);

    info!("Call client connected: userId={user_id} socketId={socket_id}");

    let (mut ws_sink, mut ws_stream) = socket.split();

    // Send CONNECTED welcome frame (triggers WebRTC offer on mobile initiator)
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
        cleanup_call_socket(
            &state,
            &user_id,
            &socket_id,
            &call_user_ch,
            &ws_call_user_ch,
            None,
        );
        return;
    }

    let mut current_call_id: Option<String> = None;
    let mut heartbeat = tokio::time::interval(HEARTBEAT_INTERVAL);
    heartbeat.tick().await;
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
                    debug!("Evicting stale call socket: userId={user_id} socketId={socket_id}");
                    break;
                }
                is_alive = false;
                if ws_sink.send(Message::Ping(Bytes::new())).await.is_err() {
                    break;
                }
            }
            Some(event) = hub_rx.recv() => {
                if let Some(forward_text) = filter_inbound_call_event(
                    &event,
                    &user_id,
                    &socket_id,
                    current_call_id.as_deref(),
                ) {
                    state.metrics.total_messages_out.fetch_add(1, Ordering::Relaxed);
                    if ws_sink.send(Message::Text(Utf8Bytes::from(forward_text))).await.is_err() {
                        break;
                    }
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
                        handle_call_client_text(
                            &state,
                            &user_id,
                            &device_id,
                            &socket_id,
                            &mut current_call_id,
                            &hub_tx,
                            &out_tx,
                            text.as_str(),
                        ).await;
                    }
                    Ok(Message::Binary(bin)) => {
                        is_alive = true;
                        state.metrics.total_messages_in.fetch_add(1, Ordering::Relaxed);
                        if let Ok(text) = std::str::from_utf8(&bin) {
                            handle_call_client_text(
                                &state,
                                &user_id,
                                &device_id,
                                &socket_id,
                                &mut current_call_id,
                                &hub_tx,
                                &out_tx,
                                text,
                            ).await;
                        }
                    }
                    Ok(Message::Pong(_)) => {
                        is_alive = true;
                    }
                    Ok(Message::Ping(payload)) => {
                        is_alive = true;
                        if ws_sink.send(Message::Pong(payload)).await.is_err() {
                            break;
                        }
                    }
                    Ok(Message::Close(_)) => {
                        break;
                    }
                    Err(err) => {
                        warn!("Call WS socket error ({socket_id}): {err}");
                        break;
                    }
                }
            }
        }
    }

    cleanup_call_socket(
        &state,
        &user_id,
        &socket_id,
        &call_user_ch,
        &ws_call_user_ch,
        current_call_id.as_deref(),
    );
    info!("Call client disconnected: userId={user_id} socketId={socket_id}");
}

fn cleanup_call_socket(
    state: &Arc<AppState>,
    user_id: &str,
    socket_id: &str,
    call_user_ch: &str,
    ws_call_user_ch: &str,
    current_call_id: Option<&str>,
) {
    state.redis.unsubscribe(call_user_ch, socket_id);
    state.redis.unsubscribe(ws_call_user_ch, socket_id);
    if let Some(cid) = current_call_id {
        state.redis.unsubscribe(&format!("call:{cid}"), socket_id);
        state
            .redis
            .unsubscribe(&format!("ws:call:room:{cid}"), socket_id);
    }
    AppState::unregister_user_socket(&state.call_user_sockets, user_id, socket_id);
    state.metrics.call_connections.fetch_sub(1, Ordering::Relaxed);
}

/// Filters and unwraps incoming Redis Pub/Sub messages for `/ws/calls` sockets:
/// - `call:user:*`: raw NestJS CallsService payload -> pass straight through
/// - `call:*`: raw NestJS CallsService room event (`CALL_ACCEPTED`, `PEER_LEFT`, `CALL_SIGNAL`, etc.) -> skip self-echoed `CALL_SIGNAL`
/// - `ws:call:room:*`: Rust envelope -> skip `exclude_socket_id`, forward raw payload
/// - `ws:call:user:*`: Rust direct-user envelope -> skip `exclude_socket_id` and skip if socket is already subscribed to `call_id` (prevents duplicates!)
pub(crate) fn filter_inbound_call_event(
    event: &HubEvent,
    user_id: &str,
    socket_id: &str,
    current_call_id: Option<&str>,
) -> Option<String> {
    let ch = event.channel.as_ref();

    if ch.starts_with("ws:call:room:") {
        let env: CallEnvelope = serde_json::from_str(&event.payload).ok()?;
        if env.exclude_socket_id.as_deref() == Some(socket_id) {
            return None;
        }
        return Some(env.payload);
    }

    if ch.starts_with("ws:call:user:") {
        let env: CallEnvelope = serde_json::from_str(&event.payload).ok()?;
        if env.exclude_socket_id.as_deref() == Some(socket_id) {
            return None;
        }
        // Already delivered via `ws:call:room:{callId}` if this socket joined that call
        if current_call_id == Some(env.call_id.as_str()) {
            return None;
        }
        return Some(env.payload);
    }

    if ch.starts_with("call:user:") {
        return Some(event.payload.to_string());
    }

    if ch.starts_with("call:") {
        // NestJS REST `CallsService.sendSignal` publishes `CALL_SIGNAL` with `fromUserId` to `call:{callId}`
        if let Ok(parsed) = serde_json::from_str::<Value>(&event.payload) {
            let msg_type = parsed.get("type").and_then(|v| v.as_str()).unwrap_or("");
            if msg_type == "CALL_SIGNAL" {
                if parsed.get("fromUserId").and_then(|v| v.as_str()) == Some(user_id) {
                    return None;
                }
            }
        }
        return Some(event.payload.to_string());
    }

    Some(event.payload.to_string())
}

async fn verify_signal_auth(
    state: &Arc<AppState>,
    current_call_id: Option<&str>,
    call_id: &str,
    user_id: &str,
) -> bool {
    if current_call_id == Some(call_id) {
        return true;
    }
    is_call_participant(&state.db, call_id, user_id).await
}

async fn dispatch_call_signal(
    state: &Arc<AppState>,
    call_id: &str,
    exclude_socket_id: &str,
    target_user_id: Option<&str>,
    payload: String,
) {
    let envelope = CallEnvelope {
        call_id: call_id.to_string(),
        exclude_socket_id: Some(exclude_socket_id.to_string()),
        payload,
    };
    let Ok(serialized) = serde_json::to_string(&envelope) else {
        return;
    };

    let room_ch = format!("ws:call:room:{call_id}");
    let _ = state.redis.publish(&room_ch, &serialized).await;

    if let Some(target) = target_user_id.filter(|s| !s.is_empty()) {
        let user_ch = format!("ws:call:user:{target}");
        let _ = state.redis.publish(&user_ch, &serialized).await;
    }
}

#[allow(clippy::too_many_arguments)]
async fn handle_call_client_text(
    state: &Arc<AppState>,
    user_id: &str,
    device_id: &str,
    socket_id: &str,
    current_call_id: &mut Option<String>,
    hub_tx: &mpsc::Sender<HubEvent>,
    out_tx: &mpsc::Sender<OutboundFrame>,
    raw: &str,
) {
    let Ok(parsed) = serde_json::from_str::<Value>(raw) else {
        return;
    };

    let event = parsed
        .get("event")
        .and_then(|v| v.as_str())
        .or_else(|| parsed.get("type").and_then(|v| v.as_str()))
        .unwrap_or("")
        .to_lowercase();

    let data = parsed.get("data").unwrap_or(&parsed);

    match event.as_str() {
        "ping" => {
            let pong = json!({
                "type": "PONG",
                "timestamp": now_epoch_ms() as u64
            })
            .to_string();
            let _ = out_tx.try_send(OutboundFrame::Text(Arc::from(pong)));
        }

        "join_call" => {
            let Some(call_id) = data
                .get("callId")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
            else {
                return;
            };

            if !is_call_participant(&state.db, call_id, user_id).await {
                warn!("Unauthorized join_call attempt by {user_id} for call {call_id}");
                let err_msg = json!({
                    "type": "CALL_ERROR",
                    "callId": call_id,
                    "error": "Not a participant of this call"
                })
                .to_string();
                let _ = out_tx.try_send(OutboundFrame::Text(Arc::from(err_msg)));
                return;
            }

            if let Some(prev) = current_call_id.as_deref() {
                if prev != call_id {
                    state.redis.unsubscribe(&format!("call:{prev}"), socket_id);
                    state
                        .redis
                        .unsubscribe(&format!("ws:call:room:{prev}"), socket_id);
                }
            }

            *current_call_id = Some(call_id.to_string());
            state
                .redis
                .subscribe(&format!("call:{call_id}"), socket_id, hub_tx.clone());
            state.redis.subscribe(
                &format!("ws:call:room:{call_id}"),
                socket_id,
                hub_tx.clone(),
            );

            info!("User {user_id} joined call room {call_id}");

            let peer_joined = json!({
                "type": "PEER_JOINED",
                "callId": call_id,
                "userId": user_id
            })
            .to_string();
            dispatch_call_signal(state, call_id, socket_id, None, peer_joined).await;
        }

        "webrtc_offer" => {
            let Some(call_id) = data
                .get("callId")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
            else {
                return;
            };
            let Some(sdp) = data.get("sdp").filter(|v| !v.is_null()) else {
                return;
            };
            if !verify_signal_auth(state, current_call_id.as_deref(), call_id, user_id).await {
                return;
            }

            let target_user_id = data.get("targetUserId").and_then(|v| v.as_str());
            let payload = json!({
                "type": "WEBRTC_OFFER",
                "callId": call_id,
                "sdp": sdp,
                "fromUserId": user_id,
                "fromDeviceId": device_id
            })
            .to_string();
            dispatch_call_signal(state, call_id, socket_id, target_user_id, payload).await;
        }

        "webrtc_answer" => {
            let Some(call_id) = data
                .get("callId")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
            else {
                return;
            };
            let Some(sdp) = data.get("sdp").filter(|v| !v.is_null()) else {
                return;
            };
            if !verify_signal_auth(state, current_call_id.as_deref(), call_id, user_id).await {
                return;
            }

            let target_user_id = data.get("targetUserId").and_then(|v| v.as_str());
            let payload = json!({
                "type": "WEBRTC_ANSWER",
                "callId": call_id,
                "sdp": sdp,
                "fromUserId": user_id,
                "fromDeviceId": device_id
            })
            .to_string();
            dispatch_call_signal(state, call_id, socket_id, target_user_id, payload).await;
        }

        "ice_candidate" => {
            let Some(call_id) = data
                .get("callId")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
            else {
                return;
            };
            if !verify_signal_auth(state, current_call_id.as_deref(), call_id, user_id).await {
                return;
            }

            let candidate = data.get("candidate").cloned().unwrap_or(Value::Null);
            let target_user_id = data.get("targetUserId").and_then(|v| v.as_str());
            let payload = json!({
                "type": "ICE_CANDIDATE",
                "callId": call_id,
                "candidate": candidate,
                "fromUserId": user_id,
                "fromDeviceId": device_id
            })
            .to_string();
            dispatch_call_signal(state, call_id, socket_id, target_user_id, payload).await;
        }

        "restart_ice" => {
            let Some(call_id) = data
                .get("callId")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
            else {
                return;
            };
            if !verify_signal_auth(state, current_call_id.as_deref(), call_id, user_id).await {
                return;
            }

            let target_user_id = data.get("targetUserId").and_then(|v| v.as_str());
            let payload = json!({
                "type": "RESTART_ICE",
                "callId": call_id,
                "fromUserId": user_id,
                "fromDeviceId": device_id
            })
            .to_string();
            dispatch_call_signal(state, call_id, socket_id, target_user_id, payload).await;
        }

        "call_event" => {
            let Some(call_id) = data
                .get("callId")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
            else {
                return;
            };
            let Some(ev_name) = data
                .get("event")
                .and_then(|v| v.as_str())
                .filter(|s| !s.is_empty())
            else {
                return;
            };
            if !verify_signal_auth(state, current_call_id.as_deref(), call_id, user_id).await {
                return;
            }

            let target_user_id = data.get("targetUserId").and_then(|v| v.as_str());
            let ev_payload = data.get("payload").cloned().unwrap_or(Value::Null);
            let payload = json!({
                "type": ev_name,
                "callId": call_id,
                "fromUserId": user_id,
                "payload": ev_payload
            })
            .to_string();
            dispatch_call_signal(state, call_id, socket_id, target_user_id, payload).await;
        }

        _ => {}
    }
}

#[cfg(test)]
mod tests {
    use super::{filter_inbound_call_event, CallEnvelope};
    use crate::redis_hub::HubEvent;
    use std::sync::Arc;

    #[test]
    fn skips_self_socket_on_ws_call_room() {
        let env = CallEnvelope {
            call_id: "c1".into(),
            exclude_socket_id: Some("sock-a".into()),
            payload: r#"{"type":"WEBRTC_OFFER"}"#.into(),
        };
        let event = HubEvent {
            channel: Arc::from("ws:call:room:c1"),
            payload: Arc::from(serde_json::to_string(&env).unwrap()),
        };

        assert!(filter_inbound_call_event(&event, "u1", "sock-a", Some("c1")).is_none());
        assert_eq!(
            filter_inbound_call_event(&event, "u2", "sock-b", Some("c1")).as_deref(),
            Some(r#"{"type":"WEBRTC_OFFER"}"#)
        );
    }

    #[test]
    fn deduplicates_direct_user_signal_when_already_in_room() {
        let env = CallEnvelope {
            call_id: "c1".into(),
            exclude_socket_id: Some("sock-a".into()),
            payload: r#"{"type":"WEBRTC_OFFER"}"#.into(),
        };
        let event = HubEvent {
            channel: Arc::from("ws:call:user:u2"),
            payload: Arc::from(serde_json::to_string(&env).unwrap()),
        };

        // Already joined c1 -> skip duplicate (delivered via ws:call:room:c1)
        assert!(filter_inbound_call_event(&event, "u2", "sock-b", Some("c1")).is_none());
        // Not yet joined c1 -> deliver directly!
        assert_eq!(
            filter_inbound_call_event(&event, "u2", "sock-b", None).as_deref(),
            Some(r#"{"type":"WEBRTC_OFFER"}"#)
        );
    }

    #[test]
    fn filters_self_echoed_rest_call_signal_only() {
        let event = HubEvent {
            channel: Arc::from("call:c1"),
            payload: Arc::from(r#"{"type":"CALL_SIGNAL","fromUserId":"u1","signal":{}}"#),
        };
        assert!(filter_inbound_call_event(&event, "u1", "sock-a", Some("c1")).is_none());
        assert!(filter_inbound_call_event(&event, "u2", "sock-b", Some("c1")).is_some());

        let accepted = HubEvent {
            channel: Arc::from("call:c1"),
            payload: Arc::from(r#"{"type":"CALL_ACCEPTED","callId":"c1","participantId":"u2"}"#),
        };
        assert!(filter_inbound_call_event(&accepted, "u1", "sock-a", Some("c1")).is_some());
    }
}
