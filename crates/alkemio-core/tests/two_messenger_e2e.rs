//! Real 2-Messenger End-to-End Integration Test
//!
//! Spins up TWO independent `MessengerEngine` instances (Alice & Bob) — each with its own
//! SQLite local store, `matrix-sdk` Sliding Sync loop, persistent outbox worker, and
//! `TokenManager` — communicating concurrently in real time through a stateful multi-user
//! `alkem-io/server-go`-compatible Matrix test homeserver.
//!
//! Exercises:
//! 1. Cold first sync latency (< 2s) + instant `timeline_limit: 1` preview + filtering out
//!    `m.space` and `io.alkemio.room_context` content rooms.
//! 2. Alice -> Bob live Markdown code-block message (`body.plain`, `body.html`, `rich_blocks`).
//! 3. Bob -> Alice live reply & thread reply (`reply_to`, `cached_thread`).
//! 4. Alice -> Bob live reaction (`🔥`), inline edit (`m.replace`), and redaction.
//! 5. Alice -> Bob live media upload & authenticated Bearer media download (`fetch_media_path`).
//! 6. Live typing indicator (`PUT /typing`) & read marker/receipt (`POST /read_markers` + `/receipt/m.read`).
//! 7. Concurrent bidirectional message burst + clean dual-engine shutdown.

use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use alkemio_auth::{InMemorySecureStore, OidcConfig};
use alkemio_core::{CoreEvent, EngineConfig, EnqueueMediaRequest, MessengerEngine};
use alkemio_domain::{
    ActorId, AuthSession, ChatFilter, DeviceId, InlineSpan, MatrixIdCodec, MediaVariant, Mentions,
    MessageBody, MessageContent, MessageId, RichBlock, RoomId, parse_message_blocks,
};
use serde_json::{Value, json};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio::sync::{Notify, watch};
use url::Url;
use uuid::Uuid;

#[derive(Clone)]
struct StoredEvent {
    wire_id: String,
    event_type: String,
    sender_wire: String,
    ts_ms: i64,
    content: Value,
    redacted: bool,
}

struct RoomState {
    wire_id: String,
    name: String,
    is_dm: bool,
    is_space: bool,
    owning_space_wire: Option<String>,
    members: Vec<String>,
    events: Vec<StoredEvent>,
    txn_to_event: HashMap<(String, String), String>,
    typing: HashSet<String>,
    read_markers: Vec<(String, String)>,
    read_receipts: Vec<(String, String)>,
}

struct ServerState {
    codec: MatrixIdCodec,
    seq: u64,
    next_ts: i64,
    token_to_user: HashMap<String, String>,
    rooms: HashMap<String, RoomState>,
    media: HashMap<String, (String, Vec<u8>)>,
    /// Tracks `(user, conn_pos)` -> set of room wire IDs already delivered with `initial: true`
    delivered_rooms: HashMap<String, HashSet<String>>,
    /// Tracks `(user, room_wire)` -> last event count delivered on Sliding Sync
    delivered_event_idx: HashMap<(String, String), usize>,
}

impl ServerState {
    fn bump(&mut self) -> u64 {
        self.seq += 1;
        self.seq
    }

    fn next_ts_ms(&mut self) -> i64 {
        self.next_ts += 100;
        self.next_ts
    }

    fn render_event(&self, room: &RoomState, ev: &StoredEvent) -> Value {
        if ev.redacted {
            return json!({
                "type": ev.event_type,
                "event_id": ev.wire_id,
                "sender": ev.sender_wire,
                "origin_server_ts": ev.ts_ms,
                "content": {},
                "unsigned": { "redacted_because": { "type": "m.room.redaction" } }
            });
        }
        // Bundle latest `m.replace`, `m.annotation` reactions, and `m.thread` summary into
        // `unsigned.m.relations` just like `alkem-io/server-go`.
        let mut latest_replace: Option<&StoredEvent> = None;
        let mut reaction_counts: HashMap<String, usize> = HashMap::new();
        let mut thread_count: usize = 0;

        for other in &room.events {
            if other.redacted {
                continue;
            }
            let rel = other.content.get("m.relates_to");
            let rel_type = rel.and_then(|r| r.get("rel_type")).and_then(Value::as_str);
            let target = rel.and_then(|r| r.get("event_id")).and_then(Value::as_str);
            if target != Some(ev.wire_id.as_str()) {
                continue;
            }
            match (other.event_type.as_str(), rel_type) {
                ("m.room.message", Some("m.replace")) => {
                    latest_replace = Some(other);
                }
                ("m.reaction", Some("m.annotation")) => {
                    if let Some(key) = rel.and_then(|r| r.get("key")).and_then(Value::as_str) {
                        *reaction_counts.entry(key.to_string()).or_insert(0) += 1;
                    }
                }
                ("m.room.message", Some("m.thread")) => {
                    thread_count += 1;
                }
                _ => {}
            }
        }

        let mut relations = serde_json::Map::new();
        if let Some(rep) = latest_replace {
            relations.insert(
                "m.replace".into(),
                json!({
                    "event_id": rep.wire_id,
                    "origin_server_ts": rep.ts_ms,
                    "sender": rep.sender_wire,
                    "content": rep.content,
                }),
            );
        }
        if !reaction_counts.is_empty() {
            let chunk: Vec<Value> = reaction_counts
                .into_iter()
                .map(|(key, count)| json!({ "type": "m.annotation", "key": key, "count": count }))
                .collect();
            relations.insert("m.annotation".into(), json!({ "chunk": chunk }));
        }
        if thread_count > 0 {
            relations.insert(
                "m.thread".into(),
                json!({ "count": thread_count, "current_user_participated": true }),
            );
        }

        let mut obj = json!({
            "type": ev.event_type,
            "event_id": ev.wire_id,
            "sender": ev.sender_wire,
            "origin_server_ts": ev.ts_ms,
            "content": ev.content,
        });
        if !relations.is_empty() {
            obj["unsigned"] = json!({ "m.relations": Value::Object(relations) });
        }
        obj
    }

    fn build_sliding_sync_response(&mut self, user_wire: &str, body: &Value) -> Value {
        let lists_req = body
            .get("lists")
            .and_then(Value::as_object)
            .cloned()
            .unwrap_or_default();

        let mut lists_out = serde_json::Map::new();
        let mut selected_room_wires: Vec<String> = Vec::new();

        for (list_name, list_cfg) in &lists_req {
            let filters = list_cfg.get("filters");
            let is_dm_filter = filters
                .and_then(|f| f.get("is_dm"))
                .and_then(Value::as_bool);
            let not_space = filters
                .and_then(|f| f.get("not_room_types"))
                .and_then(Value::as_array)
                .is_some_and(|arr| arr.iter().any(|v| v.as_str() == Some("m.space")));

            let mut matched: Vec<&RoomState> = self
                .rooms
                .values()
                .filter(|r| r.members.iter().any(|m| m == user_wire))
                .filter(|r| !(not_space && r.is_space))
                .filter(|r| is_dm_filter.is_none_or(|want| r.is_dm == want))
                .collect();
            matched.sort_by(|a, b| a.wire_id.cmp(&b.wire_id));
            let room_ids: Vec<String> = matched.iter().map(|r| r.wire_id.clone()).collect();
            for rid in &room_ids {
                if !selected_room_wires.contains(rid) {
                    selected_room_wires.push(rid.clone());
                }
            }
            let ops = if room_ids.is_empty() {
                vec![]
            } else {
                vec![json!({
                    "op": "SYNC",
                    "range": [0, room_ids.len() - 1],
                    "room_ids": room_ids,
                })]
            };
            lists_out.insert(
                list_name.clone(),
                json!({ "count": matched.len(), "ops": ops }),
            );
        }

        let delivered_set = self
            .delivered_rooms
            .entry(user_wire.to_string())
            .or_default()
            .clone();

        let mut rooms_out = serde_json::Map::new();
        let mut typing_rooms = serde_json::Map::new();

        for rid in selected_room_wires {
            let Some(room) = self.rooms.get(&rid) else {
                continue;
            };
            let is_initial = !delivered_set.contains(&rid);
            let prev_idx = self
                .delivered_event_idx
                .get(&(user_wire.to_string(), rid.clone()))
                .copied()
                .unwrap_or(0);
            let has_new_events = room.events.len() > prev_idx;

            if !room.typing.is_empty() {
                let typists: Vec<String> = room.typing.iter().cloned().collect();
                typing_rooms.insert(
                    rid.clone(),
                    json!({
                        "type": "m.typing",
                        "content": { "user_ids": typists }
                    }),
                );
            }

            if !is_initial && !has_new_events {
                continue;
            }

            let mut required_state = vec![
                json!({
                    "type": "m.room.create",
                    "state_key": "",
                    "sender": user_wire,
                    "event_id": self.codec.format_event(MessageId(Uuid::now_v7())),
                    "origin_server_ts": 1000,
                    "content": if room.is_space {
                        json!({ "room_version": "11", "type": "m.space" })
                    } else {
                        json!({ "room_version": "11" })
                    }
                }),
                json!({
                    "type": "m.room.name",
                    "state_key": "",
                    "sender": user_wire,
                    "event_id": self.codec.format_event(MessageId(Uuid::now_v7())),
                    "origin_server_ts": 1001,
                    "content": { "name": room.name }
                }),
                json!({
                    "type": "m.room.member",
                    "state_key": user_wire,
                    "sender": user_wire,
                    "event_id": self.codec.format_event(MessageId(Uuid::now_v7())),
                    "origin_server_ts": 1002,
                    "content": { "membership": "join" }
                }),
            ];
            if let Some(space_wire) = &room.owning_space_wire {
                required_state.push(json!({
                    "type": "io.alkemio.room_context",
                    "state_key": "",
                    "sender": user_wire,
                    "event_id": self.codec.format_event(MessageId(Uuid::now_v7())),
                    "origin_server_ts": 1003,
                    "content": { "owning_space_id": space_wire }
                }));
            }

            let timeline: Vec<Value> = if is_initial {
                room.events
                    .last()
                    .map(|e| vec![self.render_event(room, e)])
                    .unwrap_or_default()
            } else {
                room.events[prev_idx..]
                    .iter()
                    .map(|e| self.render_event(room, e))
                    .collect()
            };

            let mut room_obj = json!({
                "name": room.name,
                "required_state": if is_initial { required_state } else { vec![] },
                "timeline": timeline,
            });
            if is_initial {
                room_obj["initial"] = json!(true);
            }
            if room.is_dm {
                room_obj["is_dm"] = json!(true);
            }
            rooms_out.insert(rid.clone(), room_obj);
            self.delivered_rooms
                .entry(user_wire.to_string())
                .or_default()
                .insert(rid.clone());
            self.delivered_event_idx
                .insert((user_wire.to_string(), rid), room.events.len());
        }

        // Include `m.direct` global account data so `matrix-sdk` knows DM rooms immediately.
        let mut direct_map = serde_json::Map::new();
        for room in self.rooms.values() {
            if room.is_dm
                && room.members.iter().any(|m| m == user_wire)
                && let Some(peer) = room.members.iter().find(|m| m.as_str() != user_wire)
            {
                direct_map
                    .entry(peer.clone())
                    .or_insert_with(|| json!([]))
                    .as_array_mut()
                    .unwrap()
                    .push(json!(room.wire_id));
            }
        }

        json!({
            "pos": self.seq.to_string(),
            "lists": Value::Object(lists_out),
            "rooms": Value::Object(rooms_out),
            "extensions": {
                "account_data": {
                    "global": [{
                        "type": "m.direct",
                        "content": Value::Object(direct_map)
                    }],
                    "rooms": {}
                },
                "typing": {
                    "rooms": Value::Object(typing_rooms)
                }
            }
        })
    }
}

async fn spawn_two_party_homeserver(
    state: Arc<Mutex<ServerState>>,
    wake: Arc<Notify>,
    messages_gate: watch::Receiver<bool>,
) -> Url {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let state = state.clone();
            let wake = wake.clone();
            let mut messages_gate = messages_gate.clone();
            tokio::spawn(async move {
                let mut raw = Vec::new();
                let mut tmp = [0u8; 8192];
                let header_end = loop {
                    let Ok(n) = socket.read(&mut tmp).await else {
                        return;
                    };
                    if n == 0 {
                        return;
                    }
                    raw.extend_from_slice(&tmp[..n]);
                    if let Some(pos) = raw.windows(4).position(|w| w == b"\r\n\r\n") {
                        break pos;
                    }
                };

                let head_str = String::from_utf8_lossy(&raw[..header_end]).to_string();
                let mut lines = head_str.lines();
                let req_line = lines.next().unwrap_or("");
                let mut parts = req_line.split_whitespace();
                let method = parts.next().unwrap_or("").to_string();
                let full_path = parts.next().unwrap_or("").to_string();
                let mut auth: Option<String> = None;
                let mut content_type = "application/octet-stream".to_string();
                let mut content_len = 0usize;
                for line in lines {
                    if let Some((k, v)) = line.split_once(':') {
                        if k.eq_ignore_ascii_case("authorization") {
                            auth = Some(v.trim().to_string());
                        } else if k.eq_ignore_ascii_case("content-length") {
                            content_len = v.trim().parse().unwrap_or(0);
                        } else if k.eq_ignore_ascii_case("content-type") {
                            content_type = v.trim().to_string();
                        }
                    }
                }
                let mut body_bytes = raw[header_end + 4..].to_vec();
                while body_bytes.len() < content_len {
                    let Ok(n) = socket.read(&mut tmp).await else {
                        break;
                    };
                    if n == 0 {
                        break;
                    }
                    body_bytes.extend_from_slice(&tmp[..n]);
                }

                let (path_only, query_str) = full_path
                    .split_once('?')
                    .map(|(p, q)| (p.to_string(), q.to_string()))
                    .unwrap_or((full_path.clone(), String::new()));

                let (status, resp_ct, resp_body) = handle_request(
                    &state,
                    &wake,
                    &mut messages_gate,
                    &method,
                    &path_only,
                    &query_str,
                    auth.as_deref(),
                    &content_type,
                    &body_bytes,
                )
                .await;

                let header = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: {resp_ct}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    resp_body.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&resp_body).await;
            });
        }
    });

    Url::parse(&format!("http://{addr}")).unwrap()
}

fn percent_decode(s: &str) -> String {
    url::form_urlencoded::parse(format!("k={s}").as_bytes())
        .next()
        .map(|(_, v)| v.into_owned())
        .unwrap_or_else(|| s.to_string())
}

#[allow(clippy::too_many_arguments)]
async fn handle_request(
    state: &Arc<Mutex<ServerState>>,
    wake: &Arc<Notify>,
    messages_gate: &mut watch::Receiver<bool>,
    method: &str,
    path: &str,
    query: &str,
    auth: Option<&str>,
    content_type: &str,
    body_bytes: &[u8],
) -> (u16, &'static str, Vec<u8>) {
    if path == "/_matrix/client/versions" {
        let body = serde_json::to_vec(&json!({
            "versions": ["v1.11"],
            "unstable_features": { "org.matrix.simplified_msc3575": true }
        }))
        .unwrap();
        return (200, "application/json", body);
    }

    // Enforce Bearer auth on all authenticated Matrix routes (never `?access_token=`).
    assert!(
        !query.contains("access_token="),
        "strict server-go invariant violated: access_token in query string on {path}"
    );
    let user_wire = {
        let token = auth.and_then(|a| a.strip_prefix("Bearer ")).unwrap_or("");
        let st = state.lock().unwrap();
        st.token_to_user.get(token).cloned()
    };
    let Some(user_wire) = user_wire else {
        return (
            401,
            "application/json",
            b"{\"errcode\":\"M_UNKNOWN_TOKEN\"}".to_vec(),
        );
    };

    // MSC4186 Simplified Sliding Sync with real `pos` long-poll wakeup
    if method == "POST" && path == "/_matrix/client/unstable/org.matrix.simplified_msc3575/sync" {
        let body_json: Value = serde_json::from_slice(body_bytes).unwrap_or_else(|_| json!({}));
        let req_pos: Option<u64> = url::form_urlencoded::parse(query.as_bytes())
            .find(|(k, _)| k == "pos")
            .and_then(|(_, v)| v.parse().ok());
        let timeout_ms: u64 = url::form_urlencoded::parse(query.as_bytes())
            .find(|(k, _)| k == "timeout")
            .and_then(|(_, v)| v.parse().ok())
            .unwrap_or(0)
            .min(1_000);

        if let Some(pos) = req_pos {
            let need_wait = {
                let st = state.lock().unwrap();
                st.seq <= pos
            };
            if need_wait && timeout_ms > 0 {
                let _ =
                    tokio::time::timeout(Duration::from_millis(timeout_ms), wake.notified()).await;
            }
        }

        let resp = {
            let mut st = state.lock().unwrap();
            st.build_sliding_sync_response(&user_wire, &body_json)
        };
        return (200, "application/json", serde_json::to_vec(&resp).unwrap());
    }

    // Media upload: POST /_matrix/media/v3/upload
    if method == "POST" && path == "/_matrix/media/v3/upload" {
        let media_id = Uuid::now_v7().to_string();
        let mxc = format!("mxc://alkem.io/{media_id}");
        {
            let mut st = state.lock().unwrap();
            st.media
                .insert(media_id, (content_type.to_string(), body_bytes.to_vec()));
        }
        return (
            200,
            "application/json",
            serde_json::to_vec(&json!({ "content_uri": mxc })).unwrap(),
        );
    }

    // Authenticated Bearer media download: GET /_matrix/client/v1/media/download/{server}/{mediaId}
    if method == "GET" && path.starts_with("/_matrix/client/v1/media/download/alkem.io/") {
        let media_id = path
            .strip_prefix("/_matrix/client/v1/media/download/alkem.io/")
            .unwrap_or("");
        let found = {
            let st = state.lock().unwrap();
            st.media.get(media_id).cloned()
        };
        if let Some((_ct, data)) = found {
            return (200, "application/octet-stream", data);
        }
        return (
            404,
            "application/json",
            b"{\"errcode\":\"M_NOT_FOUND\"}".to_vec(),
        );
    }

    // Room routes: /_matrix/client/v3/rooms/{roomId}/...
    if let Some(rest) = path.strip_prefix("/_matrix/client/v3/rooms/") {
        let segments: Vec<&str> = rest.split('/').collect();
        if segments.len() >= 2 {
            let room_wire = percent_decode(segments[0]);
            let action = segments[1];

            // PUT /rooms/{room}/send/{eventType}/{txnId}
            if method == "PUT" && action == "send" && segments.len() == 4 {
                let event_type = percent_decode(segments[2]);
                let txn_id = percent_decode(segments[3]);
                let content: Value =
                    serde_json::from_slice(body_bytes).unwrap_or_else(|_| json!({}));
                let event_wire = {
                    let mut st = state.lock().unwrap();
                    let ts_ms = st.next_ts_ms();
                    let codec = st.codec.clone();
                    let room = st.rooms.get_mut(&room_wire).expect("room exists");
                    if let Some(existing) = room
                        .txn_to_event
                        .get(&(user_wire.clone(), txn_id.clone()))
                        .cloned()
                    {
                        existing
                    } else {
                        let ev_id = MessageId(Uuid::now_v7());
                        let wire_id = codec.format_event(ev_id);
                        room.events.push(StoredEvent {
                            wire_id: wire_id.clone(),
                            event_type,
                            sender_wire: user_wire.clone(),
                            ts_ms,
                            content,
                            redacted: false,
                        });
                        room.txn_to_event
                            .insert((user_wire.clone(), txn_id), wire_id.clone());
                        st.bump();
                        wire_id
                    }
                };
                wake.notify_waiters();
                return (
                    200,
                    "application/json",
                    serde_json::to_vec(&json!({ "event_id": event_wire })).unwrap(),
                );
            }

            // PUT /rooms/{room}/redact/{eventId}/{txnId}
            if method == "PUT" && action == "redact" && segments.len() == 4 {
                let target_wire = percent_decode(segments[2]);
                let redaction_wire = {
                    let mut st = state.lock().unwrap();
                    let ts_ms = st.next_ts_ms();
                    let codec = st.codec.clone();
                    let room = st.rooms.get_mut(&room_wire).expect("room exists");
                    if let Some(ev) = room.events.iter_mut().find(|e| e.wire_id == target_wire) {
                        ev.redacted = true;
                    }
                    let ev_id = MessageId(Uuid::now_v7());
                    let wire_id = codec.format_event(ev_id);
                    room.events.push(StoredEvent {
                        wire_id: wire_id.clone(),
                        event_type: "m.room.redaction".into(),
                        sender_wire: user_wire.clone(),
                        ts_ms,
                        content: json!({ "redacts": target_wire }),
                        redacted: false,
                    });
                    st.bump();
                    wire_id
                };
                wake.notify_waiters();
                return (
                    200,
                    "application/json",
                    serde_json::to_vec(&json!({ "event_id": redaction_wire })).unwrap(),
                );
            }

            // GET /rooms/{room}/messages
            if method == "GET" && action == "messages" {
                let _ = messages_gate.wait_for(|&open| open).await;
                let st = state.lock().unwrap();
                let Some(room) = st.rooms.get(&room_wire) else {
                    return (
                        404,
                        "application/json",
                        b"{\"errcode\":\"M_NOT_FOUND\"}".to_vec(),
                    );
                };
                // Return newest-first (`dir=b`), matching Matrix `/messages`.
                let chunk: Vec<Value> = room
                    .events
                    .iter()
                    .rev()
                    .map(|e| st.render_event(room, e))
                    .collect();
                return (
                    200,
                    "application/json",
                    serde_json::to_vec(&json!({ "chunk": chunk })).unwrap(),
                );
            }

            // GET /rooms/{room}/event/{eventId}
            if method == "GET" && action == "event" && segments.len() == 3 {
                let target_wire = percent_decode(segments[2]);
                let st = state.lock().unwrap();
                if let Some(room) = st.rooms.get(&room_wire)
                    && let Some(ev) = room.events.iter().find(|e| e.wire_id == target_wire)
                {
                    let rendered = st.render_event(room, ev);
                    return (
                        200,
                        "application/json",
                        serde_json::to_vec(&rendered).unwrap(),
                    );
                }
                return (
                    404,
                    "application/json",
                    b"{\"errcode\":\"M_NOT_FOUND\"}".to_vec(),
                );
            }

            // GET /rooms/{room}/relations/{eventId}/m.thread
            if method == "GET" && action == "relations" && segments.len() >= 4 {
                let root_wire = percent_decode(segments[2]);
                let st = state.lock().unwrap();
                let Some(room) = st.rooms.get(&room_wire) else {
                    return (
                        404,
                        "application/json",
                        b"{\"errcode\":\"M_NOT_FOUND\"}".to_vec(),
                    );
                };
                let chunk: Vec<Value> = room
                    .events
                    .iter()
                    .filter(|e| {
                        e.content
                            .get("m.relates_to")
                            .and_then(|r| r.get("rel_type"))
                            .and_then(Value::as_str)
                            == Some("m.thread")
                            && e.content
                                .get("m.relates_to")
                                .and_then(|r| r.get("event_id"))
                                .and_then(Value::as_str)
                                == Some(root_wire.as_str())
                    })
                    .map(|e| st.render_event(room, e))
                    .collect();
                return (
                    200,
                    "application/json",
                    serde_json::to_vec(&json!({ "chunk": chunk })).unwrap(),
                );
            }

            // PUT /rooms/{room}/typing/{userId}
            if method == "PUT" && action == "typing" && segments.len() == 3 {
                let body_json: Value =
                    serde_json::from_slice(body_bytes).unwrap_or_else(|_| json!({}));
                let typing = body_json
                    .get("typing")
                    .and_then(Value::as_bool)
                    .unwrap_or(false);
                {
                    let mut st = state.lock().unwrap();
                    if let Some(room) = st.rooms.get_mut(&room_wire) {
                        if typing {
                            room.typing.insert(user_wire.clone());
                        } else {
                            room.typing.remove(&user_wire);
                        }
                        st.bump();
                    }
                }
                wake.notify_waiters();
                return (200, "application/json", b"{}".to_vec());
            }

            // POST /rooms/{room}/read_markers
            if method == "POST" && action == "read_markers" {
                let body_json: Value =
                    serde_json::from_slice(body_bytes).unwrap_or_else(|_| json!({}));
                if let Some(ev) = body_json.get("m.fully_read").and_then(Value::as_str) {
                    let mut st = state.lock().unwrap();
                    if let Some(room) = st.rooms.get_mut(&room_wire) {
                        room.read_markers.push((user_wire.clone(), ev.to_string()));
                    }
                }
                return (200, "application/json", b"{}".to_vec());
            }

            // POST /rooms/{room}/receipt/{type}/{eventId}
            if method == "POST" && action == "receipt" && segments.len() == 4 {
                let receipt_type = percent_decode(segments[2]);
                assert_ne!(
                    receipt_type, "m.fully_read",
                    "server-go rejects m.fully_read on /receipt"
                );
                let ev_wire = percent_decode(segments[3]);
                let mut st = state.lock().unwrap();
                if let Some(room) = st.rooms.get_mut(&room_wire) {
                    room.read_receipts.push((user_wire.clone(), ev_wire));
                }
                return (200, "application/json", b"{}".to_vec());
            }
        }
    }

    (
        404,
        "application/json",
        b"{\"errcode\":\"M_UNRECOGNIZED\"}".to_vec(),
    )
}

async fn wait_until<F>(timeout: Duration, mut pred: F)
where
    F: FnMut() -> bool,
{
    let deadline = Instant::now() + timeout;
    loop {
        if pred() {
            return;
        }
        assert!(
            Instant::now() < deadline,
            "timed out after {timeout:?} waiting for condition"
        );
        tokio::time::sleep(Duration::from_millis(15)).await;
    }
}

#[tokio::test]
async fn two_messengers_real_time_end_to_end_chat_lifecycle() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let alice = ActorId(Uuid::new_v4());
    let bob = ActorId(Uuid::new_v4());
    let alice_wire = codec.format_user(alice);
    let bob_wire = codec.format_user(bob);

    let dm_room = RoomId(Uuid::new_v4());
    let dm_wire = codec.format_room(dm_room);
    let space_room = RoomId(Uuid::new_v4());
    let space_wire = codec.format_room(space_room);
    let content_room = RoomId(Uuid::new_v4());
    let content_wire = codec.format_room(content_room);

    let seed_msg = MessageId(Uuid::now_v7());
    let seed_wire = codec.format_event(seed_msg);

    let mut rooms = HashMap::new();
    rooms.insert(
        dm_wire.clone(),
        RoomState {
            wire_id: dm_wire.clone(),
            name: "Alice & Bob".into(),
            is_dm: true,
            is_space: false,
            owning_space_wire: None,
            members: vec![alice_wire.clone(), bob_wire.clone()],
            events: vec![StoredEvent {
                wire_id: seed_wire,
                event_type: "m.room.message".into(),
                sender_wire: alice_wire.clone(),
                ts_ms: 10_000,
                content: json!({ "msgtype": "m.text", "body": "Initial DM greeting" }),
                redacted: false,
            }],
            txn_to_event: HashMap::new(),
            typing: HashSet::new(),
            read_markers: Vec::new(),
            read_receipts: Vec::new(),
        },
    );
    rooms.insert(
        space_wire.clone(),
        RoomState {
            wire_id: space_wire.clone(),
            name: "Climate Lab Space".into(),
            is_dm: false,
            is_space: true,
            owning_space_wire: None,
            members: vec![alice_wire.clone(), bob_wire.clone()],
            events: Vec::new(),
            txn_to_event: HashMap::new(),
            typing: HashSet::new(),
            read_markers: Vec::new(),
            read_receipts: Vec::new(),
        },
    );
    rooms.insert(
        content_wire.clone(),
        RoomState {
            wire_id: content_wire.clone(),
            name: "Forum Discussion".into(),
            is_dm: false,
            is_space: false,
            owning_space_wire: Some(space_wire.clone()),
            members: vec![alice_wire.clone(), bob_wire.clone()],
            events: Vec::new(),
            txn_to_event: HashMap::new(),
            typing: HashSet::new(),
            read_markers: Vec::new(),
            read_receipts: Vec::new(),
        },
    );

    let mut token_to_user = HashMap::new();
    token_to_user.insert("tok-alice".into(), alice_wire.clone());
    token_to_user.insert("tok-bob".into(), bob_wire.clone());

    let state = Arc::new(Mutex::new(ServerState {
        codec: codec.clone(),
        seq: 1,
        next_ts: 20_000,
        token_to_user,
        rooms,
        media: HashMap::new(),
        delivered_rooms: HashMap::new(),
        delivered_event_idx: HashMap::new(),
    }));
    let wake = Arc::new(Notify::new());
    let (messages_gate_tx, messages_gate_rx) = watch::channel(false);
    let base = spawn_two_party_homeserver(state.clone(), wake.clone(), messages_gate_rx).await;

    let alice_dir = tempfile::tempdir().unwrap();
    let bob_dir = tempfile::tempdir().unwrap();

    let alice_engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            alice_dir.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();
    let bob_engine = MessengerEngine::new(
        EngineConfig::new(
            base.clone(),
            base.join("/graphql").unwrap(),
            "alkem.io",
            bob_dir.path().to_path_buf(),
            OidcConfig::default(),
        ),
        Arc::new(InMemorySecureStore::default()),
    )
    .unwrap();

    alice_engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: alice,
            matrix_user_id: alice_wire.clone(),
            device_id: DeviceId("dev-alice".into()),
            access_token: "tok-alice".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();
    bob_engine
        .login_with_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: bob,
            matrix_user_id: bob_wire.clone(),
            device_id: DeviceId("dev-bob".into()),
            access_token: "tok-bob".into(),
            refresh_token: None,
            expires_at_unix_secs: None,
        })
        .await
        .unwrap();

    let mut bob_events = bob_engine.subscribe();

    // 1. Cold first sync on BOTH engines must finish quickly (< 2s), show ONLY the DM
    //    (excluding `m.space` and `io.alkemio.room_context` content room), and populate
    //    `last_message_preview` directly from batch-1 Sliding Sync WHILE `/messages` is still gated!
    let sync_started = Instant::now();
    alice_engine.start_sync().await.unwrap();
    bob_engine.start_sync().await.unwrap();

    wait_until(Duration::from_secs(2), || {
        let a_ok = alice_engine
            .cached_conversations(&ChatFilter::All, false)
            .is_ok_and(|r| {
                r.len() == 1
                    && r[0].id == dm_room
                    && r[0].last_message_preview.as_deref() == Some("Initial DM greeting")
            });
        let b_ok = bob_engine
            .cached_conversations(&ChatFilter::All, false)
            .is_ok_and(|r| {
                r.len() == 1
                    && r[0].id == dm_room
                    && r[0].last_message_preview.as_deref() == Some("Initial DM greeting")
            });
        a_ok && b_ok
    })
    .await;
    let first_sync_ms = sync_started.elapsed().as_millis();
    assert!(
        first_sync_ms < 2_000,
        "cold dual-messenger first sync took too long: {first_sync_ms}ms"
    );

    // Release `/messages` now that both engines proved batch-1 Sliding Sync preview works
    // without waiting for background reconciliation.
    let _ = messages_gate_tx.send(true);

    let bob_rooms = bob_engine
        .cached_conversations(&ChatFilter::All, false)
        .unwrap();
    assert_eq!(bob_rooms.len(), 1);
    assert_eq!(bob_rooms[0].id, dm_room);
    assert_eq!(
        bob_rooms[0].last_message_preview.as_deref(),
        Some("Initial DM greeting")
    );

    // 2. Alice sends a Markdown message with inline code + fenced Rust code block ->
    //    Bob receives it live via Sliding Sync + decoupled reconciler!
    let markdown_msg = "Check `make ci`:\n```rust\nfn main() { println!(\"hi\"); }\n```";
    alice_engine
        .enqueue_text_message(
            dm_room,
            MessageBody {
                plain: markdown_msg.into(),
                html: None,
                mentions: Mentions::default(),
            },
            None,
            None,
        )
        .await
        .unwrap();

    wait_until(Duration::from_secs(5), || {
        bob_engine
            .cached_timeline(dm_room, None, 50)
            .unwrap_or_default()
            .iter()
            .any(|m| matches!(&m.content, MessageContent::Text(b) if b.plain == markdown_msg))
    })
    .await;

    let bob_code_item = bob_engine
        .cached_timeline(dm_room, None, 50)
        .unwrap()
        .into_iter()
        .find(|m| matches!(&m.content, MessageContent::Text(b) if b.plain == markdown_msg))
        .expect("Bob received Alice's Markdown code-block message");
    if let MessageContent::Text(ref body) = bob_code_item.content {
        assert!(body.html.as_deref().unwrap_or("").contains("language-rust"));
        let blocks = parse_message_blocks(body);
        assert_eq!(
            blocks,
            vec![
                RichBlock::Paragraph {
                    spans: vec![
                        InlineSpan::Text("Check ".into()),
                        InlineSpan::Code("make ci".into()),
                        InlineSpan::Text(":".into()),
                    ],
                },
                RichBlock::CodeBlock {
                    language: Some("rust".into()),
                    code: "fn main() { println!(\"hi\"); }".into(),
                },
            ]
        );
    }

    // 3. Bob sends a reply AND a thread reply to Alice's message -> Alice receives both live!
    bob_engine
        .enqueue_text_message(
            dm_room,
            MessageBody {
                plain: "Reply to code block".into(),
                html: None,
                mentions: Mentions::default(),
            },
            Some(bob_code_item.id),
            None,
        )
        .await
        .unwrap();
    bob_engine
        .enqueue_text_message(
            dm_room,
            MessageBody {
                plain: "Thread follow-up".into(),
                html: None,
                mentions: Mentions::default(),
            },
            None,
            Some(bob_code_item.id),
        )
        .await
        .unwrap();

    wait_until(Duration::from_secs(5), || {
        let tl = alice_engine
            .cached_timeline(dm_room, None, 50)
            .unwrap_or_default();
        let has_reply = tl.iter().any(|m| {
            matches!(&m.content, MessageContent::Text(b) if b.plain == "Reply to code block")
                && m.reply_to
                    .as_ref()
                    .is_some_and(|r| r.target_message_id == bob_code_item.id)
        });
        let has_thread = alice_engine
            .cached_thread(dm_room, bob_code_item.id, 50)
            .unwrap_or_default()
            .iter()
            .any(
                |m| matches!(&m.content, MessageContent::Text(b) if b.plain == "Thread follow-up"),
            );
        has_reply && has_thread
    })
    .await;

    let alice_seen_reply = alice_engine
        .cached_timeline(dm_room, None, 50)
        .unwrap()
        .into_iter()
        .find(|m| matches!(&m.content, MessageContent::Text(b) if b.plain == "Reply to code block"))
        .unwrap();

    // 4. Alice reacts 🔥 to Bob's reply, edits her own code-block message, and Bob redacts a
    //    temporary message -> both sides converge live!
    alice_engine
        .send_reaction(dm_room, alice_seen_reply.id, "🔥")
        .await
        .unwrap();
    alice_engine
        .edit_message(
            dm_room,
            bob_code_item.id,
            MessageBody {
                plain: "Edited code message".into(),
                html: None,
                mentions: Mentions::default(),
            },
        )
        .await
        .unwrap();

    wait_until(Duration::from_secs(5), || {
        let tl = bob_engine
            .cached_timeline(dm_room, None, 50)
            .unwrap_or_default();
        let reacted = tl.iter().any(|m| {
            m.id == alice_seen_reply.id && m.reactions.iter().any(|r| r.key == "🔥" && r.count == 1)
        });
        let edited = tl.iter().any(|m| {
            m.id == bob_code_item.id
                && m.is_edited
                && matches!(&m.content, MessageContent::Text(b) if b.plain == "Edited code message")
        });
        reacted && edited
    })
    .await;

    bob_engine
        .redact_message(dm_room, alice_seen_reply.id, Some("cleanup"))
        .await
        .unwrap();
    wait_until(Duration::from_secs(5), || {
        alice_engine
            .cached_timeline(dm_room, None, 50)
            .unwrap_or_default()
            .iter()
            .any(|m| m.id == alice_seen_reply.id && matches!(m.content, MessageContent::Redacted))
    })
    .await;

    // 5. Alice uploads an attachment -> Bob receives it and downloads identical bytes via
    //    authenticated Bearer media fetch!
    let attachment_bytes = b"alkemio-two-party-e2e-image-payload-12345".to_vec();
    let attachment_path = alice_dir.path().join("diagram.png");
    std::fs::write(&attachment_path, &attachment_bytes).unwrap();
    alice_engine
        .enqueue_media_message(EnqueueMediaRequest {
            room_id: dm_room,
            local_path: attachment_path.to_string_lossy().into_owned(),
            filename: "diagram.png".into(),
            mime_type: "image/png".into(),
            caption: None,
            is_voice_note: false,
            reply_to: None,
            thread_root: None,
            clear_draft_rev: None,
            expected_membership_gen: None,
        })
        .await
        .unwrap();

    wait_until(Duration::from_secs(5), || {
        bob_engine
            .cached_timeline(dm_room, None, 50)
            .unwrap_or_default()
            .iter()
            .any(|m| {
                matches!(
                    &m.content,
                    MessageContent::Image { media, .. }
                        if media.filename.as_deref() == Some("diagram.png")
                )
            })
    })
    .await;

    let media_mxc = bob_engine
        .cached_timeline(dm_room, None, 50)
        .unwrap()
        .into_iter()
        .find_map(|m| match m.content {
            MessageContent::Image { media, .. }
                if media.filename.as_deref() == Some("diagram.png") =>
            {
                Some(media.mxc_uri)
            }
            _ => None,
        })
        .expect("Bob received Alice's media message");
    let downloaded_path = bob_engine
        .fetch_media_path(&media_mxc, MediaVariant::Original)
        .await
        .expect("Bob downloaded Alice's media with Bearer auth");
    assert_eq!(std::fs::read(&downloaded_path).unwrap(), attachment_bytes);

    // 6. Live typing indicator & read markers/receipts
    alice_engine.set_typing(dm_room, true).await.unwrap();
    wait_until(Duration::from_secs(5), || {
        bob_engine
            .cached_conversations(&ChatFilter::All, false)
            .unwrap_or_default()
            .iter()
            .any(|r| r.id == dm_room && r.typing_actors.contains(&alice))
    })
    .await;
    alice_engine.set_typing(dm_room, false).await.unwrap();

    bob_engine
        .mark_read(dm_room, bob_code_item.id, false, None)
        .await
        .unwrap();
    {
        let st = state.lock().unwrap();
        let dm = st.rooms.get(&dm_wire).unwrap();
        assert!(
            dm.read_markers.iter().any(|(u, _)| u == &bob_wire),
            "Bob's m.fully_read marker should hit /read_markers"
        );
        assert!(
            dm.read_receipts.iter().any(|(u, _)| u == &bob_wire),
            "Bob's m.read receipt should hit /receipt/m.read"
        );
    }

    // 7. Concurrent bidirectional burst: Alice & Bob send 3 messages each simultaneously
    for i in 0..3 {
        let msg_a = format!("alice-burst-{i}");
        let msg_b = format!("bob-burst-{i}");
        let (res_a, res_b) = tokio::join!(
            alice_engine.enqueue_text_message(
                dm_room,
                MessageBody {
                    plain: msg_a,
                    html: None,
                    mentions: Mentions::default(),
                },
                None,
                None,
            ),
            bob_engine.enqueue_text_message(
                dm_room,
                MessageBody {
                    plain: msg_b,
                    html: None,
                    mentions: Mentions::default(),
                },
                None,
                None,
            )
        );
        res_a.unwrap();
        res_b.unwrap();
    }

    wait_until(Duration::from_secs(5), || {
        let a_tl = alice_engine
            .cached_timeline(dm_room, None, 100)
            .unwrap_or_default();
        let b_tl = bob_engine
            .cached_timeline(dm_room, None, 100)
            .unwrap_or_default();
        let has_all = |tl: &[alkemio_domain::TimelineItem]| {
            (0..3).all(|i| {
                let ma = format!("alice-burst-{i}");
                let mb = format!("bob-burst-{i}");
                tl.iter()
                    .any(|m| matches!(&m.content, MessageContent::Text(b) if b.plain == ma))
                    && tl
                        .iter()
                        .any(|m| matches!(&m.content, MessageContent::Text(b) if b.plain == mb))
            })
        };
        has_all(&a_tl) && has_all(&b_tl)
    })
    .await;

    // Drain any buffered events cleanly and verify both engines shut down without hanging.
    while let Ok(ev) = bob_events.try_recv() {
        let _ = matches!(
            ev,
            CoreEvent::RoomsUpdated(_) | CoreEvent::TimelineUpdated { .. }
        );
    }
    alice_engine
        .shutdown_with_timeout(Some(Duration::from_secs(5)))
        .await
        .unwrap();
    bob_engine
        .shutdown_with_timeout(Some(Duration::from_secs(5)))
        .await
        .unwrap();
}
