use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};

use alkemio_auth::TokenProvider;
use alkemio_domain::{
    ActorId, AuthSession, DeviceId, DomainError, DomainResult, MatrixIdCodec, MediaAttachment,
    MediaVariant, Mentions, MessageBody, MessageId, PresenceState, RoomId, RoomKind, SyncStatus,
};
use alkemio_matrix::MatrixAdapter;
use alkemio_matrix::calls::CallOps;
use alkemio_matrix::http::{MatrixHttp, fetch_whoami};
use alkemio_matrix::media::MediaOps;
use alkemio_matrix::messaging::{MessagingOps, SendMediaRequest};
use alkemio_matrix::rooms::RoomOps;
use alkemio_matrix::search::SearchOps;
use async_trait::async_trait;
use serde_json::{Value, json};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio::sync::watch;
use url::Url;
use uuid::Uuid;

struct StaticToken(String);

#[async_trait]
impl TokenProvider for StaticToken {
    async fn access_token(&self) -> DomainResult<String> {
        Ok(self.0.clone())
    }
    async fn refresh_rejected(&self, _rejected_token: &str) -> DomainResult<String> {
        Ok(self.0.clone())
    }
}

struct RotatingToken {
    current: Mutex<String>,
    rotations: AtomicUsize,
}

impl RotatingToken {
    fn new(initial: &str) -> Self {
        Self {
            current: Mutex::new(initial.to_string()),
            rotations: AtomicUsize::new(0),
        }
    }
}

#[async_trait]
impl TokenProvider for RotatingToken {
    async fn access_token(&self) -> DomainResult<String> {
        Ok(self.current.lock().unwrap().clone())
    }
    async fn refresh_rejected(&self, rejected_token: &str) -> DomainResult<String> {
        let mut guard = self.current.lock().unwrap();
        if *guard == rejected_token {
            let n = self.rotations.fetch_add(1, Ordering::SeqCst) + 1;
            *guard = format!("rotated-token-{n}");
        }
        Ok(guard.clone())
    }
}

#[derive(Debug, Clone)]
struct RecordedRequest {
    method: String,
    path: String,
    auth: Option<String>,
    body: String,
}

async fn spawn_mock_server<F>(handler: F) -> (Url, Arc<Mutex<Vec<RecordedRequest>>>)
where
    F: Fn(&RecordedRequest) -> (u16, &'static str, Vec<u8>) + Send + Sync + 'static,
{
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let recorded = Arc::new(Mutex::new(Vec::new()));
    let recorded_clone = recorded.clone();
    let handler = Arc::new(handler);

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let recorded = recorded_clone.clone();
            let handler = handler.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 64 * 1024];
                let Ok(n) = socket.read(&mut buf).await else {
                    return;
                };
                let raw = String::from_utf8_lossy(&buf[..n]);
                let Some((head, body_part)) = raw.split_once("\r\n\r\n") else {
                    return;
                };
                let mut lines = head.lines();
                let req_line = lines.next().unwrap_or("");
                let mut parts = req_line.split_whitespace();
                let method = parts.next().unwrap_or("").to_string();
                let path = parts.next().unwrap_or("").to_string();
                let mut auth = None;
                let mut content_len: usize = 0;
                for line in lines {
                    if let Some((k, v)) = line.split_once(':') {
                        if k.eq_ignore_ascii_case("authorization") {
                            auth = Some(v.trim().to_string());
                        } else if k.eq_ignore_ascii_case("content-length") {
                            content_len = v.trim().parse().unwrap_or(0);
                        }
                    }
                }
                let mut body = body_part.to_string();
                while body.len() < content_len {
                    let Ok(more) = socket.read(&mut buf).await else {
                        break;
                    };
                    if more == 0 {
                        break;
                    }
                    body.push_str(&String::from_utf8_lossy(&buf[..more]));
                }

                let req = RecordedRequest {
                    method,
                    path,
                    auth,
                    body,
                };
                recorded.lock().unwrap().push(req.clone());
                let (status, ct, resp_body) = handler(&req);
                let reason = match status {
                    200 => "OK",
                    401 => "Unauthorized",
                    404 => "Not Found",
                    500 => "Internal Server Error",
                    _ => "Status",
                };
                let header = format!(
                    "HTTP/1.1 {status} {reason}\r\nContent-Type: {ct}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    resp_body.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&resp_body).await;
            });
        }
    });

    (Url::parse(&format!("http://{addr}")).unwrap(), recorded)
}

#[tokio::test]
async fn whoami_resolves_verified_actor_and_device() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let actor = ActorId(Uuid::new_v4());
    let user_str = codec.format_user(actor);

    let (base, recorded) = spawn_mock_server(move |req| {
        if req.method == "GET" && req.path == "/_matrix/client/v3/account/whoami" {
            let body = serde_json::to_vec(&json!({
                "user_id": user_str,
                "device_id": "dev-verified"
            }))
            .unwrap();
            (200, "application/json", body)
        } else {
            (404, "application/json", b"{}".to_vec())
        }
    })
    .await;

    let whoami = fetch_whoami(&reqwest::Client::new(), &base, &codec, "tok-who")
        .await
        .unwrap();
    assert_eq!(whoami.actor_id, actor);
    assert_eq!(whoami.device_id.as_str(), "dev-verified");
    assert_eq!(
        recorded.lock().unwrap()[0].auth.as_deref(),
        Some("Bearer tok-who")
    );
}

#[tokio::test]
async fn media_download_uses_bearer_header_never_query_token() {
    let media_uuid = Uuid::new_v4();
    let expected_path = format!(
        "/_matrix/client/v1/media/thumbnail/alkem.io/{media_uuid}?width=320&height=240&method=scale"
    );
    let expected_clone = expected_path.clone();

    let (base, recorded) = spawn_mock_server(move |req| {
        if req.method == "GET" && req.path == expected_clone {
            (200, "image/png", b"png-bytes".to_vec())
        } else {
            (404, "application/json", b"{}".to_vec())
        }
    })
    .await;

    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-123".into())),
    );
    let media_ops = MediaOps {
        http: &http,
        codec: &codec,
    };

    let mxc = format!("mxc://alkem.io/{media_uuid}");
    let (bytes, ct) = media_ops
        .download(
            &mxc,
            MediaVariant::Thumbnail {
                width: 320,
                height: 240,
            },
        )
        .await
        .unwrap();

    assert_eq!(bytes, b"png-bytes");
    assert_eq!(ct.as_deref(), Some("image/png"));

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 1);
    assert_eq!(reqs[0].method, "GET");
    assert_eq!(reqs[0].path, expected_path);
    assert_eq!(reqs[0].auth.as_deref(), Some("Bearer tok-123"));
    assert!(!reqs[0].path.contains("access_token"));
}

#[tokio::test]
async fn send_threaded_reply_and_media_conform_strictly_to_server_go_allowlist() {
    let returned_event = MessageId(Uuid::new_v4());
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let returned_str = codec.format_event(returned_event);
    let room_id = RoomId(Uuid::new_v4());
    let root_id = MessageId(Uuid::new_v4());
    let txn_text = Uuid::new_v4();
    let txn_media = Uuid::new_v4();

    let (base, recorded) = spawn_mock_server(move |req| {
        if req.method == "PUT" && req.path.contains("/send/m.room.message/") {
            let body = serde_json::to_vec(&json!({ "event_id": returned_str })).unwrap();
            (200, "application/json", body)
        } else {
            (404, "application/json", b"{}".to_vec())
        }
    })
    .await;

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-abc".into())),
    );
    let ops = MessagingOps {
        http: &http,
        codec: &codec,
        my_actor_id: ActorId(Uuid::new_v4()),
    };

    let sent = ops
        .send_text(
            room_id,
            txn_text,
            &MessageBody {
                plain: "thread reply".into(),
                html: None,
                mentions: Mentions::default(),
            },
            None,
            Some(root_id),
        )
        .await
        .unwrap();
    assert_eq!(sent, returned_event);

    let media_uuid = Uuid::new_v4();
    let attachment = MediaAttachment {
        mxc_uri: format!("mxc://alkem.io/{media_uuid}"),
        filename: Some("voice.ogg".into()),
        mime_type: Some("audio/ogg".into()),
        size_bytes: Some(1234),
        width: None,
        height: None,
        duration_ms: Some(4200),
        thumbnail_mxc_uri: None,
    };
    ops.send_media(SendMediaRequest {
        room_id,
        txn_id: txn_media,
        msgtype: "m.audio",
        media: &attachment,
        caption: Some(&MessageBody {
            plain: "voice caption".into(),
            html: Some("<b>ignored for strict backend</b>".into()),
            mentions: Mentions::default(),
        }),
        is_voice_note: true,
        reply_to: None,
        thread_root: None,
    })
    .await
    .unwrap();

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 2);

    // Request 1: strict thread reply
    assert_eq!(reqs[0].method, "PUT");
    assert_eq!(reqs[0].auth.as_deref(), Some("Bearer tok-abc"));
    assert!(
        reqs[0]
            .path
            .ends_with(&format!("/send/m.room.message/{txn_text}"))
    );
    let payload0: Value = serde_json::from_str(&reqs[0].body).unwrap();
    let keys0: HashSet<&str> = payload0
        .as_object()
        .unwrap()
        .keys()
        .map(String::as_str)
        .collect();
    assert_eq!(keys0, HashSet::from(["msgtype", "body", "m.relates_to"]));
    assert_eq!(payload0["m.relates_to"]["rel_type"], "m.thread");
    assert_eq!(
        payload0["m.relates_to"]["event_id"],
        codec.format_event(root_id)
    );
    assert_eq!(payload0["m.relates_to"]["is_falling_back"], true);

    // Request 2: strict media payload (MUST NOT include org.matrix.msc3245.voice, format, formatted_body)
    assert_eq!(reqs[1].method, "PUT");
    assert!(
        reqs[1]
            .path
            .ends_with(&format!("/send/m.room.message/{txn_media}"))
    );
    let payload1: Value = serde_json::from_str(&reqs[1].body).unwrap();
    let keys1: HashSet<&str> = payload1
        .as_object()
        .unwrap()
        .keys()
        .map(String::as_str)
        .collect();
    assert_eq!(
        keys1,
        HashSet::from(["msgtype", "body", "url", "info", "filename"])
    );
    assert!(payload1.get("org.matrix.msc3245.voice").is_none());
    assert!(payload1.get("format").is_none());
    assert!(payload1.get("formatted_body").is_none());
}

#[tokio::test]
async fn search_preserves_context_and_room_creation_matches_backend_validation() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let created_room = RoomId(Uuid::new_v4());
    let created_room_str = codec.format_room(created_room);
    let peer = ActorId(Uuid::new_v4());
    let peer_str = codec.format_user(peer);
    let hit_ev = MessageId(Uuid::new_v4());
    let before_ev = MessageId(Uuid::new_v4());
    let hit_ev_str = codec.format_event(hit_ev);
    let before_ev_str = codec.format_event(before_ev);

    let (base, recorded) = spawn_mock_server(move |req| {
        if req.method == "POST" && req.path == "/_matrix/client/v3/createRoom" {
            let body = serde_json::to_vec(&json!({ "room_id": created_room_str })).unwrap();
            (200, "application/json", body)
        } else if req.method == "POST" && req.path == "/_matrix/client/v3/search" {
            let body = serde_json::to_vec(&json!({
                "search_categories": {
                    "room_events": {
                        "count": 1,
                        "results": [{
                            "rank": 1.5,
                            "result": {
                                "type": "m.room.message",
                                "room_id": created_room_str,
                                "event_id": hit_ev_str,
                                "sender": peer_str,
                                "origin_server_ts": 2000,
                                "content": { "msgtype": "m.text", "body": "budget approved" }
                            },
                            "context": {
                                "events_before": [{
                                    "type": "m.room.message",
                                    "room_id": created_room_str,
                                    "event_id": before_ev_str,
                                    "sender": peer_str,
                                    "origin_server_ts": 1000,
                                    "content": { "msgtype": "m.text", "body": "reviewing budget" }
                                }],
                                "events_after": [],
                                "profile_info": {
                                    peer_str.clone(): {
                                        "displayname": "Maya",
                                        "avatar_url": "mxc://alkem.io/01960f0c-6c2d-7a2b-8f1e-123456789abc"
                                    }
                                }
                            }
                        }]
                    }
                }
            }))
            .unwrap();
            (200, "application/json", body)
        } else {
            (404, "application/json", b"{}".to_vec())
        }
    })
    .await;

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-xyz".into())),
    );
    let my_actor = ActorId(Uuid::new_v4());

    let room_ops = RoomOps {
        http: &http,
        codec: &codec,
        my_actor_id: my_actor,
    };
    // Non-empty short name (< 3 chars) or > 128 chars must fail locally, while blank/unnamed
    // groups (with or without topic/avatar) are permitted per server-go `validGroupAbout()`.
    assert!(
        room_ops
            .create_group(Some("   ab "), None, &[peer], None)
            .await
            .is_err()
    );
    let too_long = "x".repeat(129);
    assert!(
        room_ops
            .create_group(Some(&too_long), None, &[peer], None)
            .await
            .is_err()
    );
    let unnamed_with_topic = room_ops
        .create_group(Some("   "), Some("topic without name"), &[peer], None)
        .await
        .unwrap();
    assert_eq!(unnamed_with_topic, created_room);
    let unnamed_with_avatar = room_ops
        .create_group(None, None, &[peer], Some("mxc://alkem.io/avatar"))
        .await
        .unwrap();
    assert_eq!(unnamed_with_avatar, created_room);

    let created = room_ops
        .create_group(Some("Core Team"), Some("Daily chat"), &[peer], None)
        .await
        .unwrap();
    assert_eq!(created, created_room);

    let search_ops = SearchOps {
        http: &http,
        codec: &codec,
        my_actor_id: my_actor,
    };
    let res = search_ops
        .search_messages("budget", None, 20, None)
        .await
        .unwrap();
    assert_eq!(res.approximate_count, 1);
    assert_eq!(res.hits.len(), 1);
    assert_eq!(res.hits[0].message.sender_name.as_deref(), Some("Maya"));
    assert_eq!(res.hits[0].events_before.len(), 1);
    assert_eq!(
        res.hits[0].events_before[0].sender_name.as_deref(),
        Some("Maya")
    );

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 4);
    let unnamed_body: Value = serde_json::from_str(&reqs[0].body).unwrap();
    assert!(
        unnamed_body.get("name").is_none(),
        "blank/whitespace group name must omit `name` on wire"
    );
    assert_eq!(unnamed_body["topic"], json!("topic without name"));
    let search_body: Value = serde_json::from_str(&reqs[3].body).unwrap();
    assert_eq!(
        search_body["search_categories"]["room_events"]["keys"],
        json!(["content.body"])
    );
    assert_eq!(
        search_body["search_categories"]["room_events"]["order_by"],
        json!("recent")
    );
}

#[tokio::test]
async fn matrix_rtc_livekit_call_strict_routes_uuid_delay_and_rollback_on_delay_failure() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let actor = ActorId(Uuid::new_v4());
    let device = DeviceId("dev-call-1".into());
    let room_id = RoomId(Uuid::new_v4());
    let encoded_room: String =
        url::form_urlencoded::byte_serialize(codec.format_room(room_id).as_bytes()).collect();
    let encoded_user: String =
        url::form_urlencoded::byte_serialize(codec.format_user(actor).as_bytes()).collect();
    let state_key = format!("_{}_{}_m.call", codec.format_user(actor), device.as_str());
    let encoded_state_key: String =
        url::form_urlencoded::byte_serialize(state_key.as_bytes()).collect();

    let expected_openid_path =
        format!("/_matrix/client/v3/user/{encoded_user}/openid/request_token");
    let expected_state_path = format!(
        "/_matrix/client/v3/rooms/{encoded_room}/state/org.matrix.msc3401.call.member/{encoded_state_key}"
    );
    let expected_state_path_for_handler = expected_state_path.clone();
    let expected_delay_prefix = format!(
        "/_matrix/client/unstable/org.matrix.msc4140/rooms/{encoded_room}/delayed_event/org.matrix.msc3401.call.member/"
    );

    let delay_uuid = Uuid::new_v4().to_string();
    let delay_uuid_clone = delay_uuid.clone();
    let fail_delayed = Arc::new(AtomicUsize::new(0));
    let fail_delayed_clone = fail_delayed.clone();
    let fail_cancel = Arc::new(AtomicUsize::new(0));
    let fail_cancel_clone = fail_cancel.clone();
    let base_holder: Arc<Mutex<Option<String>>> = Arc::new(Mutex::new(None));
    let base_for_handler = base_holder.clone();
    let expected_state_key_for_handler = state_key.clone();

    let (base, recorded) = spawn_mock_server(move |req| {
        let base_url = base_for_handler.lock().unwrap().clone().unwrap();
        if req.method == "POST" && req.path == "/livekit/jwt/sfu/get" {
            let body = serde_json::to_vec(&json!({
                "url": "wss://livekit.alkem.io",
                "jwt": "lk-jwt-token"
            }))
            .unwrap();
            return (200, "application/json", body);
        }

        // Every Matrix route MUST carry the Bearer token.
        if req.auth.as_deref() != Some("Bearer tok-call") {
            return (
                401,
                "application/json",
                b"{\"errcode\":\"M_UNKNOWN_TOKEN\"}".to_vec(),
            );
        }

        if req.method == "GET"
            && req.path == "/_matrix/client/unstable/org.matrix.msc4143/rtc/transports"
        {
            // Match production `https://alkem.io/livekit/jwt` (subpath WITHOUT trailing slash).
            let lk_url = format!("{base_url}livekit/jwt");
            let body = serde_json::to_vec(&json!({
                "rtc_transports": [{
                    "type": "livekit",
                    "livekit_service_url": lk_url
                }]
            }))
            .unwrap();
            (200, "application/json", body)
        } else if req.method == "POST" && req.path == expected_openid_path {
            let body = serde_json::to_vec(&json!({
                "access_token": "oid-tok",
                "token_type": "Bearer",
                "matrix_server_name": "alkem.io",
                "expires_in": 3600
            }))
            .unwrap();
            (200, "application/json", body)
        } else if req.method == "PUT" && req.path == expected_state_path_for_handler {
            let body_json: Value = serde_json::from_str(&req.body).unwrap();
            if !body_json.as_object().unwrap().is_empty() {
                assert_eq!(body_json["application"], "m.call");
                assert_eq!(body_json["scope"], "m.room");
                assert!(body_json["created_ts"].as_i64().unwrap_or(0) > 0);
                assert_eq!(body_json["expires"], 14_400_000);
                assert_eq!(body_json["focus_active"]["type"], "livekit");
                assert_eq!(
                    body_json["focus_active"]["focus_selection"],
                    "oldest_membership"
                );
                assert_eq!(body_json["foci_preferred"][0]["type"], "livekit");
                assert!(
                    body_json["foci_preferred"][0]["livekit_alias"]
                        .as_str()
                        .is_some_and(|s| !s.is_empty())
                );
            }
            (
                200,
                "application/json",
                b"{\"event_id\":\"$01960f0c-6c2d-7a2b-8f1e-123456789abc\"}".to_vec(),
            )
        } else if req.method == "PUT"
            && let Some(txn) = req.path.strip_prefix(&expected_delay_prefix)
            && Uuid::parse_str(txn).is_ok()
        {
            let body_json: Value = serde_json::from_str(&req.body).unwrap();
            let keys: HashSet<&str> = body_json
                .as_object()
                .unwrap()
                .keys()
                .map(String::as_str)
                .collect();
            assert_eq!(keys, HashSet::from(["delay_ms", "state_key", "content"]));
            assert_eq!(body_json["state_key"], expected_state_key_for_handler);
            assert_eq!(body_json["content"], json!({}));
            assert!(body_json["delay_ms"].as_i64().unwrap() > 0);

            if fail_delayed_clone.load(Ordering::SeqCst) > 0 {
                return (
                    500,
                    "application/json",
                    b"{\"errcode\":\"M_UNKNOWN\",\"error\":\"delayed store down\"}".to_vec(),
                );
            }
            let body = serde_json::to_vec(&json!({
                "delay_id": delay_uuid_clone
            }))
            .unwrap();
            (200, "application/json", body)
        } else if req.method == "POST"
            && req.path
                == format!(
                    "/_matrix/client/unstable/org.matrix.msc4140/delayed_events/{delay_uuid_clone}/cancel"
                )
        {
            if fail_cancel_clone.load(Ordering::SeqCst) > 0 {
                return (
                    500,
                    "application/json",
                    b"{\"errcode\":\"M_UNKNOWN\",\"error\":\"cancel rejected\"}".to_vec(),
                );
            }
            (200, "application/json", b"{}".to_vec())
        } else if req.method == "POST"
            && (req.path
                == format!(
                    "/_matrix/client/unstable/org.matrix.msc4140/delayed_events/{delay_uuid_clone}/restart"
                )
                || req.path
                    == format!(
                        "/_matrix/client/unstable/org.matrix.msc4140/delayed_events/{delay_uuid_clone}/send"
                    ))
        {
            (200, "application/json", b"{}".to_vec())
        } else {
            (
                404,
                "application/json",
                b"{\"errcode\":\"M_UNRECOGNIZED\"}".to_vec(),
            )
        }
    })
    .await;
    *base_holder.lock().unwrap() = Some(base.to_string());

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-call".into())),
    );
    let calls = CallOps {
        http: &http,
        codec: &codec,
        my_actor_id: actor,
        device_id: &device,
    };

    let creds = calls.join_call(room_id, "call-1").await.unwrap();
    assert_eq!(creds.livekit_url, "wss://livekit.alkem.io");
    assert_eq!(creds.jwt, "lk-jwt-token");
    assert_eq!(creds.delayed_leave_id.as_deref(), Some(delay_uuid.as_str()));

    calls.heartbeat_delayed_leave(&delay_uuid).await.unwrap();
    calls.cancel_delayed_leave(&delay_uuid).await.unwrap();

    fail_cancel.store(1, Ordering::SeqCst);
    assert!(calls.cancel_delayed_leave(&delay_uuid).await.is_err());
    fail_cancel.store(0, Ordering::SeqCst);

    calls.leave_call(&creds).await.unwrap();

    fail_delayed.store(1, Ordering::SeqCst);
    let delayed_err = calls.join_call(room_id, "call-2").await.unwrap_err();
    assert!(
        delayed_err.to_string().contains("[msc4140/delayed_event]"),
        "expected step-annotated error, got: {delayed_err}"
    );
    let last_req = recorded.lock().unwrap().last().cloned().unwrap();
    assert_eq!(last_req.method, "PUT");
    assert_eq!(last_req.path, expected_state_path);
    assert_eq!(last_req.body, "{}");
}

#[tokio::test]
async fn call_discovery_well_known_fallback_and_focus_reuse_origin_guard() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let actor = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let device = DeviceId("DEV-FOCUS".into());

    let expected_openid_path = format!(
        "/_matrix/client/v3/user/{}/openid/request_token",
        url::form_urlencoded::byte_serialize(codec.format_user(actor).as_bytes())
            .collect::<String>()
    );
    let base_holder: Arc<Mutex<Option<String>>> = Arc::new(Mutex::new(None));
    let base_for_handler = base_holder.clone();

    let (base, recorded) = spawn_mock_server(move |req| {
        let base_url = base_for_handler.lock().unwrap().clone().unwrap();
        if req.method == "GET" && req.path == "/.well-known/matrix/client" {
            let body = serde_json::to_vec(&json!({
                "org.matrix.msc4143.rtc_foci": [{
                    "type": "livekit",
                    "livekit_service_url": format!("{base_url}livekit/jwt")
                }]
            }))
            .unwrap();
            return (200, "application/json", body);
        }
        if req.method == "POST" && req.path == "/livekit/jwt/sfu/get" {
            let parsed: Value = serde_json::from_str(&req.body).unwrap();
            assert_eq!(parsed["room"], "#custom-alias:alkem.io");
            assert_eq!(parsed["device_id"], "DEV-FOCUS");
            let body = serde_json::to_vec(&json!({
                "url": "wss://livekit.alkem.io",
                "jwt": "lk-jwt-alias"
            }))
            .unwrap();
            return (200, "application/json", body);
        }
        if req.method == "POST" && req.path == expected_openid_path {
            let body = serde_json::to_vec(&json!({
                "access_token": "oid-focus",
                "token_type": "Bearer",
                "matrix_server_name": "alkem.io",
                "expires_in": 300
            }))
            .unwrap();
            return (200, "application/json", body);
        }
        (
            404,
            "application/json",
            b"{\"errcode\":\"M_UNRECOGNIZED\"}".to_vec(),
        )
    })
    .await;
    *base_holder.lock().unwrap() = Some(base.to_string());

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-focus".into())),
    );
    let calls = CallOps {
        http: &http,
        codec: &codec,
        my_actor_id: actor,
        device_id: &device,
    };

    // `/rtc/transports` returns 404 -> falls back cleanly to `/.well-known/matrix/client`.
    // Cross-origin `preferred_service_url` AND bogus same-origin path are ignored in favor of the
    // homeserver's discovered LiveKit URL, while `preferred_alias` IS reused for LiveKit room parity.
    let prepared = calls
        .prepare_join_with_focus(
            room_id,
            Some("#custom-alias:alkem.io"),
            Some("https://evil.example.invalid/livekit/jwt"),
        )
        .await
        .unwrap();
    assert_eq!(prepared.livekit_room_alias, "#custom-alias:alkem.io");
    assert_eq!(prepared.jwt, "lk-jwt-alias");
    assert!(
        recorded
            .lock()
            .unwrap()
            .iter()
            .any(|r| r.method == "GET" && r.path == "/.well-known/matrix/client")
    );

    // Same-origin bogus path on peer `foci_preferred` must NOT override discovered URL.
    let bogus_same_origin = format!("{}bogus/path", http.base_url());
    let prepared_safe = calls
        .prepare_join_with_focus(
            room_id,
            Some("#custom-alias:alkem.io"),
            Some(&bogus_same_origin),
        )
        .await
        .unwrap();
    assert_eq!(prepared_safe.livekit_room_alias, "#custom-alias:alkem.io");
    assert_eq!(prepared_safe.jwt, "lk-jwt-alias");

    // Verify `select_active_call_focus` sorts oldest-first by `created_ts`, enforces expiry,
    // and strictly matches `call_id` (never mixing rooms across distinct call IDs).
    let older_refreshed = alkemio_matrix::calls::ParsedCallMember {
        actor_id: ActorId(Uuid::new_v4()),
        call_id: String::new(),
        event_id: Some("$ev-refreshed".into()),
        origin_server_ts: 50_000, // newer event_ts after refresh
        created_ts: 10_000,       // older created_ts -> MUST win!
        expires_at_ms: Some(100_000),
        livekit_alias: Some("!oldest-alias:alkem.io".into()),
        livekit_service_url: Some("https://alkem.io/livekit/jwt".into()),
    };
    let newer_member = alkemio_matrix::calls::ParsedCallMember {
        actor_id: ActorId(Uuid::new_v4()),
        call_id: String::new(),
        event_id: Some("$ev-newer".into()),
        origin_server_ts: 20_000,
        created_ts: 20_000,
        expires_at_ms: Some(100_000),
        livekit_alias: Some("!newer-alias:alkem.io".into()),
        livekit_service_url: Some("https://alkem.io/livekit/jwt".into()),
    };
    let expired_oldest = alkemio_matrix::calls::ParsedCallMember {
        actor_id: ActorId(Uuid::new_v4()),
        call_id: String::new(),
        event_id: Some("$ev-expired".into()),
        origin_server_ts: 5_000,
        created_ts: 5_000,
        expires_at_ms: Some(30_000),
        livekit_alias: Some("!expired-alias:alkem.io".into()),
        livekit_service_url: Some("https://alkem.io/livekit/jwt".into()),
    };
    let other_call_member = alkemio_matrix::calls::ParsedCallMember {
        actor_id: ActorId(Uuid::new_v4()),
        call_id: "other-call".into(),
        event_id: Some("$ev-other".into()),
        origin_server_ts: 1_000,
        created_ts: 1_000,
        expires_at_ms: Some(100_000),
        livekit_alias: Some("!other-call:alkem.io".into()),
        livekit_service_url: Some("https://alkem.io/livekit/jwt".into()),
    };
    let members = vec![
        newer_member,
        older_refreshed,
        expired_oldest,
        other_call_member.clone(),
    ];
    let (picked_alias, _) = alkemio_matrix::select_active_call_focus(&members, "", 40_000);
    assert_eq!(picked_alias.as_deref(), Some("!oldest-alias:alkem.io"));

    // When no `""` members remain live, `select_active_call_focus("", ...)` MUST NOT leak into
    // `"other-call"`'s LiveKit room.
    let (none_alias, _) =
        alkemio_matrix::select_active_call_focus(&[other_call_member], "", 40_000);
    assert_eq!(none_alias, None);
}

#[tokio::test]
async fn call_membership_refresh_preserves_created_ts_and_extends_expires() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let actor = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let device = DeviceId("DEV-REFRESH".into());
    let state_key = format!("_{}_{}_m.call", codec.format_user(actor), device.as_str());
    let expected_state_path = format!(
        "/_matrix/client/v3/rooms/{}/state/org.matrix.msc3401.call.member/{}",
        url::form_urlencoded::byte_serialize(codec.format_room(room_id).as_bytes())
            .collect::<String>(),
        url::form_urlencoded::byte_serialize(state_key.as_bytes()).collect::<String>()
    );
    let expected_for_handler = expected_state_path.clone();

    let (base, recorded) = spawn_mock_server(move |req| {
        if req.method == "PUT" && req.path == expected_for_handler {
            return (
                200,
                "application/json",
                b"{\"event_id\":\"$refreshed-ev\"}".to_vec(),
            );
        }
        (404, "application/json", b"{}".to_vec())
    })
    .await;

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-ref".into())),
    );
    let calls = CallOps {
        http: &http,
        codec: &codec,
        my_actor_id: actor,
        device_id: &device,
    };
    calls
        .refresh_membership(&alkemio_matrix::calls::CallMembershipRefresh {
            room_id,
            member_state_key: &state_key,
            call_id: "",
            livekit_room_alias: "#custom-alias:alkem.io",
            livekit_service_url: "https://alkem.io/livekit/jwt",
            created_ts: 1_700_000_000_000,
            expires_ms: 21_600_000,
        })
        .await
        .unwrap();

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 1);
    let body: Value = serde_json::from_str(&reqs[0].body).unwrap();
    assert_eq!(body["call_id"], "");
    assert_eq!(body["created_ts"], 1_700_000_000_000_i64);
    assert_eq!(body["expires"], 21_600_000);
    assert_eq!(
        body["foci_preferred"][0]["livekit_alias"],
        "#custom-alias:alkem.io"
    );
    assert_eq!(body["focus_active"]["type"], "livekit");
}

#[tokio::test]
async fn sliding_sync_renews_bearer_from_token_provider_after_401() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let tokens = Arc::new(RotatingToken::new("stale-token"));
    let saw_rotated = Arc::new(AtomicUsize::new(0));
    let saw_rotated_clone = saw_rotated.clone();

    let (base, _) = spawn_mock_server(move |req| {
        if req.path == "/_matrix/client/versions" {
            let body = serde_json::to_vec(&json!({
                "versions": ["v1.11"],
                "unstable_features": { "org.matrix.simplified_msc3575": true }
            }))
            .unwrap();
            (200, "application/json", body)
        } else if req
            .path
            .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
        {
            if req.auth.as_deref() == Some("Bearer stale-token") {
                (
                    401,
                    "application/json",
                    b"{\"errcode\":\"M_UNKNOWN_TOKEN\",\"error\":\"expired\"}".to_vec(),
                )
            } else if req.auth.as_deref() == Some("Bearer rotated-token-1") {
                saw_rotated_clone.fetch_add(1, Ordering::SeqCst);
                let body = serde_json::to_vec(&json!({
                    "pos": "1",
                    "lists": {
                        "direct_messages": { "count": 0 },
                        "group_conversations": { "count": 0 }
                    },
                    "rooms": {}
                }))
                .unwrap();
                (200, "application/json", body)
            } else {
                (
                    401,
                    "application/json",
                    b"{\"errcode\":\"M_UNKNOWN_TOKEN\"}".to_vec(),
                )
            }
        } else {
            (404, "application/json", b"{}".to_vec())
        }
    })
    .await;

    let tmp = tempfile::tempdir().unwrap();
    let actor = ActorId(Uuid::new_v4());
    let session = AuthSession {
        homeserver_url: base.clone(),
        graphql_url: base.join("/graphql").unwrap(),
        server_name: "alkem.io".into(),
        actor_id: actor,
        matrix_user_id: codec.format_user(actor),
        device_id: DeviceId("dev-sync-rotate".into()),
        access_token: "stale-token".into(),
        refresh_token: None,
        expires_at_unix_secs: None,
    };

    let adapter = MatrixAdapter::connect(&session, tmp.path(), reqwest::Client::new(), tokens)
        .await
        .unwrap();

    let (stop_tx, stop_rx) = watch::channel(false);
    let stop_on_sync = stop_tx.clone();
    let loop_handle = tokio::spawn(async move {
        adapter
            .run_sliding_sync_loop(
                stop_rx,
                move |status| {
                    if matches!(status, SyncStatus::Syncing) {
                        let _ = stop_on_sync.send(true);
                    }
                },
                |_batch| async {},
            )
            .await;
    });

    tokio::time::timeout(std::time::Duration::from_secs(5), loop_handle)
        .await
        .expect("sliding sync did not reconnect with rotated bearer in time")
        .unwrap();

    assert!(saw_rotated.load(Ordering::SeqCst) >= 1);
}

#[tokio::test]
async fn sliding_sync_excludes_spaces_on_wire_and_filters_content_rooms_by_room_context() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let actor = ActorId(Uuid::new_v4());
    let conv_room = RoomId(Uuid::new_v4());
    let content_room = RoomId(Uuid::new_v4());
    let owning_space = RoomId(Uuid::new_v4());
    let conv_wire = codec.format_room(conv_room);
    let content_wire = codec.format_room(content_room);
    let space_wire = codec.format_room(owning_space);
    let actor_wire = codec.format_user(actor);

    let conv_wire_h = conv_wire.clone();
    let content_wire_h = content_wire.clone();
    let space_wire_h = space_wire.clone();
    let actor_wire_h = actor_wire.clone();

    let msg_id = MessageId(Uuid::now_v7());
    let msg_wire = codec.format_event(msg_id);
    let msg_wire_h = msg_wire.clone();

    let peer_actor = ActorId(Uuid::new_v4());
    let peer_wire = codec.format_user(peer_actor);
    let fully_read_id = MessageId(Uuid::now_v7());
    let fully_read_wire = codec.format_event(fully_read_id);
    let peer_read_id = MessageId(Uuid::now_v7());
    let peer_read_wire = codec.format_event(peer_read_id);
    let peer_main_read_id = MessageId(Uuid::now_v7());
    let peer_main_read_wire = codec.format_event(peer_main_read_id);
    let thread_read_id = MessageId(Uuid::now_v7());
    let thread_read_wire = codec.format_event(thread_read_id);
    let thread_root_wire = codec.format_event(MessageId(Uuid::now_v7()));

    let peer_wire_h = peer_wire.clone();
    let fully_read_wire_h = fully_read_wire.clone();
    let peer_read_wire_h = peer_read_wire.clone();
    let peer_main_read_wire_h = peer_main_read_wire.clone();
    let thread_read_wire_h = thread_read_wire.clone();
    let thread_root_wire_h = thread_root_wire.clone();

    let (base, recorded) = spawn_mock_server(move |req| {
        if req.path == "/_matrix/client/versions" {
            let body = serde_json::to_vec(&json!({
                "versions": ["v1.11"],
                "unstable_features": { "org.matrix.simplified_msc3575": true }
            }))
            .unwrap();
            (200, "application/json", body)
        } else if req
            .path
            .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
        {
            let body = serde_json::to_vec(&json!({
                "pos": "1",
                "lists": {
                    "direct_messages": {
                        "count": 0,
                        "ops": []
                    },
                    "group_conversations": {
                        "count": 2,
                        "ops": [{
                            "op": "SYNC",
                            "range": [0, 1],
                            "room_ids": [conv_wire_h, content_wire_h]
                        }]
                    }
                },
                "rooms": {
                    conv_wire_h.clone(): {
                        "initial": true,
                        "name": "Core Team",
                        "required_state": [
                            {
                                "type": "m.room.create",
                                "state_key": "",
                                "sender": actor_wire_h,
                                "event_id": "$01960f0c-0000-7000-8000-000000000001",
                                "origin_server_ts": 1000,
                                "content": { "room_version": "11" }
                            },
                            {
                                "type": "m.room.name",
                                "state_key": "",
                                "sender": actor_wire_h,
                                "event_id": "$01960f0c-0000-7000-8000-000000000002",
                                "origin_server_ts": 1001,
                                "content": { "name": "Core Team" }
                            },
                            {
                                "type": "m.room.member",
                                "state_key": actor_wire_h,
                                "sender": actor_wire_h,
                                "event_id": "$01960f0c-0000-7000-8000-000000000003",
                                "origin_server_ts": 1002,
                                "content": { "membership": "join" }
                            }
                        ],
                        "timeline": [
                            {
                                "type": "m.room.message",
                                "sender": actor_wire_h,
                                "event_id": msg_wire_h,
                                "origin_server_ts": 2500,
                                "content": {
                                    "msgtype": "m.text",
                                    "body": "Hello from batch 1\nsecond line"
                                }
                            }
                        ]
                    },
                    content_wire_h.clone(): {
                        "initial": true,
                        "name": "Forum Topic",
                        "required_state": [
                            {
                                "type": "m.room.create",
                                "state_key": "",
                                "sender": actor_wire_h,
                                "event_id": "$01960f0c-0000-7000-8000-000000000011",
                                "origin_server_ts": 1000,
                                "content": { "room_version": "11" }
                            },
                            {
                                "type": "m.room.name",
                                "state_key": "",
                                "sender": actor_wire_h,
                                "event_id": "$01960f0c-0000-7000-8000-000000000012",
                                "origin_server_ts": 1001,
                                "content": { "name": "Forum Topic" }
                            },
                            {
                                "type": "m.room.member",
                                "state_key": actor_wire_h,
                                "sender": actor_wire_h,
                                "event_id": "$01960f0c-0000-7000-8000-000000000013",
                                "origin_server_ts": 1002,
                                "content": { "membership": "join" }
                            },
                            {
                                "type": "io.alkemio.room_context",
                                "state_key": "",
                                "sender": actor_wire_h,
                                "event_id": "$01960f0c-0000-7000-8000-000000000014",
                                "origin_server_ts": 1003,
                                "content": { "owning_space_id": space_wire_h }
                            }
                        ],
                        "timeline": []
                    }
                },
                "extensions": {
                    "account_data": {
                        "global": [],
                        "rooms": {
                            conv_wire_h.clone(): [
                                {
                                    "type": "m.fully_read",
                                    "content": { "event_id": fully_read_wire_h }
                                }
                            ]
                        }
                    },
                    "receipts": {
                        "rooms": {
                            conv_wire_h.clone(): {
                                "type": "m.receipt",
                                "content": {
                                    peer_read_wire_h.clone(): {
                                        "m.read": {
                                            peer_wire_h.clone(): { "ts": 2600 },
                                            actor_wire_h.clone(): { "ts": 2601 }
                                        }
                                    },
                                    peer_main_read_wire_h.clone(): {
                                        "m.read": {
                                            peer_wire_h.clone(): {
                                                "ts": 2650,
                                                "thread_id": "main"
                                            }
                                        }
                                    },
                                    thread_read_wire_h.clone(): {
                                        "m.read": {
                                            peer_wire_h.clone(): {
                                                "ts": 2700,
                                                "thread_id": thread_root_wire_h
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }))
            .unwrap();
            (200, "application/json", body)
        } else {
            (404, "application/json", b"{}".to_vec())
        }
    })
    .await;

    let tmp = tempfile::tempdir().unwrap();
    let session = AuthSession {
        homeserver_url: base.clone(),
        graphql_url: base.join("/graphql").unwrap(),
        server_name: "alkem.io".into(),
        actor_id: actor,
        matrix_user_id: actor_wire,
        device_id: DeviceId("dev-conv-only".into()),
        access_token: "tok-conv".into(),
        refresh_token: None,
        expires_at_unix_secs: None,
    };

    let adapter = MatrixAdapter::connect(
        &session,
        tmp.path(),
        reqwest::Client::new(),
        Arc::new(StaticToken("tok-conv".into())),
    )
    .await
    .unwrap();

    let seen_rooms: Arc<Mutex<Vec<alkemio_domain::RoomSummary>>> = Arc::new(Mutex::new(Vec::new()));
    let seen_peer_reads: Arc<Mutex<std::collections::HashMap<RoomId, Vec<MessageId>>>> =
        Arc::new(Mutex::new(std::collections::HashMap::new()));
    let seen_peer_read_details: Arc<
        Mutex<std::collections::HashMap<RoomId, Vec<alkemio_domain::ObservedPeerRead>>>,
    > = Arc::new(Mutex::new(std::collections::HashMap::new()));
    let seen_rooms_cb = seen_rooms.clone();
    let seen_peer_reads_cb = seen_peer_reads.clone();
    let seen_peer_read_details_cb = seen_peer_read_details.clone();
    let (stop_tx, stop_rx) = watch::channel(false);
    let stop_on_batch = stop_tx.clone();
    let loop_handle = tokio::spawn(async move {
        adapter
            .run_sliding_sync_loop(
                stop_rx,
                |_status| {},
                move |batch| {
                    let seen_rooms_cb = seen_rooms_cb.clone();
                    let seen_peer_reads_cb = seen_peer_reads_cb.clone();
                    let seen_peer_read_details_cb = seen_peer_read_details_cb.clone();
                    let stop_on_batch = stop_on_batch.clone();
                    async move {
                        *seen_rooms_cb.lock().unwrap() = batch.rooms;
                        *seen_peer_reads_cb.lock().unwrap() = batch.peer_read_events_by_room;
                        *seen_peer_read_details_cb.lock().unwrap() = batch.peer_reads_by_room;
                        let _ = stop_on_batch.send(true);
                    }
                },
            )
            .await;
    });

    tokio::time::timeout(std::time::Duration::from_secs(5), loop_handle)
        .await
        .expect("sliding sync did not deliver initial batch in time")
        .unwrap();

    // Verify wire request splits priority `direct_messages` (`is_dm: true`) and
    // `group_conversations` (`is_dm: false`), both excluding `m.space`.
    let reqs = recorded.lock().unwrap();
    let sync_req = reqs
        .iter()
        .find(|r| {
            r.path
                .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
        })
        .expect("expected sliding sync request");
    let sync_body: Value = serde_json::from_str(&sync_req.body).unwrap();
    assert_eq!(
        sync_body["lists"]["direct_messages"]["filters"]["is_dm"],
        json!(true)
    );
    assert_eq!(
        sync_body["lists"]["direct_messages"]["filters"]["not_room_types"],
        json!(["m.space"])
    );
    assert_eq!(
        sync_body["lists"]["group_conversations"]["filters"]["is_dm"],
        json!(false)
    );
    assert_eq!(
        sync_body["lists"]["group_conversations"]["filters"]["not_room_types"],
        json!(["m.space"])
    );

    // Verify only the Conversation room survived, its preview + `m.fully_read` marker were
    // projected from Sliding Sync, and peer main-timeline `m.read` receipts excluded self and
    // thread-scoped receipts!
    let rooms = seen_rooms.lock().unwrap();
    assert_eq!(rooms.len(), 1);
    assert_eq!(rooms[0].id, conv_room);
    assert_eq!(rooms[0].last_message_id, Some(msg_id));
    assert_eq!(
        rooms[0].last_message_preview.as_deref(),
        Some("Hello from batch 1")
    );
    assert_eq!(rooms[0].last_message_ts_ms, Some(2500));
    assert_eq!(rooms[0].fully_read_event_id, Some(fully_read_id));

    let peer_reads = seen_peer_reads.lock().unwrap();
    let mut expected_peer_reads = vec![peer_read_id, peer_main_read_id];
    expected_peer_reads.sort_by_key(|m| m.0);
    assert_eq!(peer_reads.get(&conv_room), Some(&expected_peer_reads));

    let peer_read_details = seen_peer_read_details.lock().unwrap();
    let mut expected_details = vec![
        alkemio_domain::ObservedPeerRead {
            actor_id: peer_actor,
            event_id: peer_read_id,
            read_at_ms: Some(2600),
        },
        alkemio_domain::ObservedPeerRead {
            actor_id: peer_actor,
            event_id: peer_main_read_id,
            read_at_ms: Some(2650),
        },
    ];
    expected_details.sort_by_key(|r| (r.actor_id.0, r.event_id.0));
    assert_eq!(peer_read_details.get(&conv_room), Some(&expected_details));
}

#[tokio::test]
async fn send_authed_propagates_retryable_refresh_failure_instead_of_unauthenticated() {
    struct UnavailableRefreshToken;

    #[async_trait]
    impl TokenProvider for UnavailableRefreshToken {
        async fn access_token(&self) -> DomainResult<String> {
            Ok("stale-token".into())
        }
        async fn refresh_rejected(&self, _rejected_token: &str) -> DomainResult<String> {
            Err(DomainError::Unavailable(
                "token manager shutting down".into(),
            ))
        }
    }

    let (base, _) = spawn_mock_server(|_req| {
        (
            401,
            "application/json",
            b"{\"errcode\":\"M_UNKNOWN_TOKEN\",\"error\":\"expired\"}".to_vec(),
        )
    })
    .await;

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(UnavailableRefreshToken),
    );
    let err = http
        .get_json::<Value>("/_matrix/client/v3/account/whoami")
        .await
        .unwrap_err();
    assert!(
        matches!(err, DomainError::Unavailable(ref msg) if msg.contains("shutting down")),
        "expected Unavailable refresh error to propagate, got {err:?}"
    );
}

#[tokio::test]
async fn fetch_my_reaction_events_paginates_filters_sender_and_skips_redacted() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let me = ActorId(Uuid::new_v4());
    let other = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let target_id = MessageId(Uuid::new_v4());
    let my_rxn_1 = MessageId(Uuid::new_v4());
    let my_rxn_redacted = MessageId(Uuid::new_v4());
    let other_rxn = MessageId(Uuid::new_v4());
    let my_rxn_2 = MessageId(Uuid::new_v4());

    let encoded_room: String =
        url::form_urlencoded::byte_serialize(codec.format_room(room_id).as_bytes()).collect();
    let encoded_target: String =
        url::form_urlencoded::byte_serialize(codec.format_event(target_id).as_bytes()).collect();
    let page1_path = format!(
        "/_matrix/client/v1/rooms/{encoded_room}/relations/{encoded_target}/m.annotation/m.reaction?dir=f&limit=100"
    );
    let page2_path = format!("{page1_path}&from=tok-page-2");
    let page1_path_c = page1_path.clone();
    let page2_path_c = page2_path.clone();
    let codec_c = codec.clone();

    let (base, recorded) = spawn_mock_server(move |req| {
        if req.auth.as_deref() != Some("Bearer tok-rxn") {
            return (401, "application/json", b"{}".to_vec());
        }
        if req.method == "GET" && req.path == page1_path_c {
            let body = serde_json::to_vec(&json!({
                "chunk": [
                    {
                        "type": "m.reaction",
                        "event_id": codec_c.format_event(my_rxn_1),
                        "sender": codec_c.format_user(me),
                        "content": {
                            "m.relates_to": {
                                "rel_type": "m.annotation",
                                "event_id": codec_c.format_event(target_id),
                                "key": "👍"
                            }
                        }
                    },
                    {
                        "type": "m.reaction",
                        "event_id": codec_c.format_event(my_rxn_redacted),
                        "sender": codec_c.format_user(me),
                        "content": {},
                        "unsigned": { "redacted_because": { "type": "m.room.redaction" } }
                    },
                    {
                        "type": "m.reaction",
                        "event_id": codec_c.format_event(other_rxn),
                        "sender": codec_c.format_user(other),
                        "content": {
                            "m.relates_to": {
                                "rel_type": "m.annotation",
                                "event_id": codec_c.format_event(target_id),
                                "key": "👍"
                            }
                        }
                    }
                ],
                "next_batch": "tok-page-2"
            }))
            .unwrap();
            (200, "application/json", body)
        } else if req.method == "GET" && req.path == page2_path_c {
            let body = serde_json::to_vec(&json!({
                "chunk": [
                    {
                        "type": "m.reaction",
                        "event_id": codec_c.format_event(my_rxn_2),
                        "sender": codec_c.format_user(me),
                        "content": {
                            "m.relates_to": {
                                "rel_type": "m.annotation",
                                "event_id": codec_c.format_event(target_id),
                                "key": "🔥"
                            }
                        }
                    }
                ]
            }))
            .unwrap();
            (200, "application/json", body)
        } else {
            (404, "application/json", b"{}".to_vec())
        }
    })
    .await;

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-rxn".into())),
    );
    let ops = MessagingOps {
        http: &http,
        codec: &codec,
        my_actor_id: me,
    };
    let mine = ops
        .fetch_my_reaction_events(room_id, target_id)
        .await
        .unwrap();
    assert_eq!(
        mine,
        vec![("👍".to_string(), my_rxn_1), ("🔥".to_string(), my_rxn_2)]
    );

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 2);
    assert_eq!(reqs[0].path, page1_path);
    assert_eq!(reqs[1].path, page2_path);
}

#[tokio::test]
async fn fetch_reaction_events_returns_all_senders_with_timestamps_and_skips_redacted() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let me = ActorId(Uuid::new_v4());
    let peer = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let target_id = MessageId(Uuid::new_v4());
    let r1 = MessageId(Uuid::new_v4());
    let r2 = MessageId(Uuid::new_v4());
    let r_redacted = MessageId(Uuid::new_v4());

    let codec_c = codec.clone();
    let (base, _) = spawn_mock_server(move |req| {
        if req.method == "GET" && req.path.contains("/m.annotation/m.reaction") {
            let body = serde_json::to_vec(&json!({
                "chunk": [
                    {
                        "type": "m.reaction",
                        "event_id": codec_c.format_event(r1),
                        "sender": codec_c.format_user(me),
                        "origin_server_ts": 1001,
                        "content": { "m.relates_to": { "rel_type": "m.annotation", "event_id": codec_c.format_event(target_id), "key": "👍" } }
                    },
                    {
                        "type": "m.reaction",
                        "event_id": codec_c.format_event(r_redacted),
                        "sender": codec_c.format_user(peer),
                        "origin_server_ts": 1002,
                        "content": {},
                        "unsigned": { "redacted_because": { "type": "m.room.redaction" } }
                    },
                    {
                        "type": "m.reaction",
                        "event_id": codec_c.format_event(r2),
                        "sender": codec_c.format_user(peer),
                        "origin_server_ts": 1003,
                        "content": { "m.relates_to": { "rel_type": "m.annotation", "event_id": codec_c.format_event(target_id), "key": "❤️" } }
                    }
                ]
            }))
            .unwrap();
            (200, "application/json", body)
        } else {
            (404, "application/json", b"{}".to_vec())
        }
    })
    .await;

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-rxn-all".into())),
    );
    let ops = MessagingOps {
        http: &http,
        codec: &codec,
        my_actor_id: me,
    };
    let all = ops.fetch_reaction_events(room_id, target_id).await.unwrap();
    assert_eq!(all.len(), 2);
    assert_eq!(all[0].emoji_key, "👍");
    assert_eq!(all[0].sender_id, me);
    assert_eq!(all[0].event_id, r1);
    assert_eq!(all[0].timestamp_ms, 1001);
    assert_eq!(all[1].emoji_key, "❤️");
    assert_eq!(all[1].sender_id, peer);
    assert_eq!(all[1].event_id, r2);
    assert_eq!(all[1].timestamp_ms, 1003);
}

#[tokio::test]
async fn mentions_wire_contract_deduplicates_omits_empty_and_supports_text_edit_media() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let me = ActorId(Uuid::new_v4());
    let alice = ActorId(Uuid::new_v4());
    let bob = ActorId(Uuid::new_v4());
    let room_id = RoomId(Uuid::new_v4());
    let target_id = MessageId(Uuid::new_v4());

    let codec_c = codec.clone();
    let (base, recorded) = spawn_mock_server(move |_req| {
        let ev = codec_c.format_event(MessageId(Uuid::new_v4()));
        (
            200,
            "application/json",
            serde_json::to_vec(&json!({ "event_id": ev })).unwrap(),
        )
    })
    .await;

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-mentions".into())),
    );
    let ops = MessagingOps {
        http: &http,
        codec: &codec,
        my_actor_id: me,
    };

    // 1. Plain send with empty mentions MUST omit `m.mentions` completely (older server compat).
    ops.send_text(
        room_id,
        Uuid::new_v4(),
        &MessageBody {
            plain: "no mentions".into(),
            html: None,
            mentions: Mentions::default(),
        },
        None,
        None,
    )
    .await
    .unwrap();

    // 2. Send with duplicate user_ids + room=true MUST deduplicate preserving order.
    ops.send_text(
        room_id,
        Uuid::new_v4(),
        &MessageBody {
            plain: "Hi @Alice @Bob".into(),
            html: None,
            mentions: Mentions {
                user_ids: vec![alice, bob, alice],
                room: true,
            },
        },
        None,
        None,
    )
    .await
    .unwrap();

    // 3. Edit with user mention & room=false MUST omit `room` inside `m.new_content["m.mentions"]`.
    ops.edit_text(
        room_id,
        Uuid::new_v4(),
        target_id,
        &MessageBody {
            plain: "Edited @Alice".into(),
            html: None,
            mentions: Mentions {
                user_ids: vec![alice],
                room: false,
            },
        },
    )
    .await
    .unwrap();

    // 4. Media with caption mention emits `m.mentions`.
    ops.send_media(SendMediaRequest {
        room_id,
        txn_id: Uuid::new_v4(),
        msgtype: "m.image",
        media: &MediaAttachment {
            mxc_uri: "mxc://alkem.io/pic1".into(),
            filename: Some("pic.png".into()),
            mime_type: Some("image/png".into()),
            size_bytes: Some(123),
            width: None,
            height: None,
            duration_ms: None,
            thumbnail_mxc_uri: None,
        },
        caption: Some(&MessageBody {
            plain: "Look @Bob".into(),
            html: None,
            mentions: Mentions {
                user_ids: vec![bob],
                room: false,
            },
        }),
        is_voice_note: false,
        reply_to: None,
        thread_root: None,
    })
    .await
    .unwrap();

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 4);

    let b0: Value = serde_json::from_str(&reqs[0].body).unwrap();
    assert!(
        b0.get("m.mentions").is_none(),
        "empty mentions must be omitted: {b0}"
    );

    let b1: Value = serde_json::from_str(&reqs[1].body).unwrap();
    assert_eq!(
        b1["m.mentions"],
        json!({
            "user_ids": [codec.format_user(alice), codec.format_user(bob)],
            "room": true,
        })
    );

    let b2: Value = serde_json::from_str(&reqs[2].body).unwrap();
    assert!(b2.get("m.mentions").is_none());
    assert_eq!(
        b2["m.new_content"]["m.mentions"],
        json!({
            "user_ids": [codec.format_user(alice)],
        })
    );

    let b3: Value = serde_json::from_str(&reqs[3].body).unwrap();
    assert_eq!(
        b3["m.mentions"],
        json!({
            "user_ids": [codec.format_user(bob)],
        })
    );
}

#[tokio::test]
async fn http_503_maintenance_html_is_summarized_and_retry_after_header_is_parsed() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let raw = String::from_utf8_lossy(&buf[..n]);
                let first_line = raw.lines().next().unwrap_or("");
                let resp = if first_line.contains("/maint") {
                    let body = "<!doctype html><html lang=\"en\" data-alkemio-maintenance><body>Maintenance</body></html>";
                    format!(
                        "HTTP/1.1 503 Service Unavailable\r\nContent-Type: text/html; charset=utf-8\r\nRetry-After: 4\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    )
                } else {
                    let body = "{\"errcode\":\"M_LIMIT_EXCEEDED\",\"error\":\"slow down\"}";
                    format!(
                        "HTTP/1.1 429 Too Many Requests\r\nContent-Type: application/json\r\nRetry-After: 3\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                        body.len(),
                        body
                    )
                };
                let _ = socket.write_all(resp.as_bytes()).await;
                let _ = socket.shutdown().await;
            });
        }
    });

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-err".into())),
    );

    let err_503 = http.get_json::<Value>("/maint").await.unwrap_err();
    match err_503 {
        DomainError::Unavailable(msg) => {
            assert!(msg.contains("HTTP 503 — maintenance"), "got {msg}");
            assert!(msg.contains("retry after 4s"), "got {msg}");
            assert!(!msg.contains("<!doctype"), "raw HTML leaked: {msg}");
            assert!(!msg.contains("<html"), "raw HTML leaked: {msg}");
        }
        other => panic!("expected Unavailable, got {other:?}"),
    }

    let err_429 = http.get_json::<Value>("/limited").await.unwrap_err();
    assert!(
        matches!(
            err_429,
            DomainError::RateLimited {
                retry_after_ms: 3000
            }
        ),
        "expected RateLimited 3000ms from Retry-After header, got {err_429:?}"
    );
}

#[tokio::test]
async fn call_notify_decline_and_member_state_parsing_match_server_go() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let actor = ActorId(Uuid::new_v4());
    let peer = ActorId(Uuid::new_v4());
    let room = RoomId(Uuid::new_v4());
    let notify_ev = MessageId(Uuid::new_v4());
    let decline_ev = MessageId(Uuid::new_v4());
    let notify_ev_str = codec.format_event(notify_ev);
    let decline_ev_str = codec.format_event(decline_ev);

    let (base, recorded) = spawn_mock_server(move |req| {
        if req
            .path
            .contains("/send/org.matrix.msc4075.rtc.notification/")
        {
            (
                200,
                "application/json",
                format!("{{\"event_id\":\"{notify_ev_str}\"}}").into_bytes(),
            )
        } else if req.path.contains("/send/org.matrix.msc4310.rtc.decline/") {
            (
                200,
                "application/json",
                format!("{{\"event_id\":\"{decline_ev_str}\"}}").into_bytes(),
            )
        } else {
            (404, "application/json", b"{}".to_vec())
        }
    })
    .await;

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-call-sig".into())),
    );
    let device = alkemio_domain::DeviceId("dev-call-1".into());
    let ops = alkemio_matrix::calls::CallOps {
        http: &http,
        codec: &codec,
        my_actor_id: actor,
        device_id: &device,
    };

    let sent_notify = ops
        .send_call_notify(room, "call-42", true, Some("$member-state-evt-1"))
        .await
        .unwrap();
    assert_eq!(sent_notify, notify_ev);
    let sent_room_notify = ops
        .send_call_notify(room, "", false, Some("$member-state-evt-2"))
        .await
        .unwrap();
    assert_eq!(sent_room_notify, notify_ev);
    let sent_decline = ops
        .decline_call(room, notify_ev, Some("call-42"))
        .await
        .unwrap();
    assert_eq!(sent_decline, decline_ev);

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 3);
    assert_eq!(reqs[0].method, "PUT");
    assert!(
        reqs[0]
            .path
            .contains("/send/org.matrix.msc4075.rtc.notification/")
    );
    let notify_body: Value = serde_json::from_str(&reqs[0].body).unwrap();
    assert_eq!(notify_body["notification_type"], "ring");
    assert!(notify_body["sender_ts"].as_i64().unwrap_or(0) > 0);
    assert_eq!(notify_body["lifetime"], 60_000);
    assert_eq!(notify_body["m.call.intent"], "video");
    assert_eq!(notify_body["m.mentions"]["room"], true);
    assert_eq!(notify_body["call_id"], "call-42");
    assert_eq!(notify_body["m.relates_to"]["rel_type"], "m.reference");
    assert_eq!(
        notify_body["m.relates_to"]["event_id"],
        "$member-state-evt-1"
    );

    // Room-scoped MatrixRTC calls (`call_id == ""`) omit `"call_id"` on `rtc.notification`.
    let room_notify_body: Value = serde_json::from_str(&reqs[1].body).unwrap();
    assert_eq!(room_notify_body["notification_type"], "ring");
    assert_eq!(room_notify_body["m.call.intent"], "audio");
    assert!(room_notify_body.get("call_id").is_none());
    assert_eq!(
        room_notify_body["m.relates_to"]["event_id"],
        "$member-state-evt-2"
    );

    assert_eq!(reqs[2].method, "PUT");
    assert!(
        reqs[2]
            .path
            .contains("/send/org.matrix.msc4310.rtc.decline/")
    );
    let decline_body: Value = serde_json::from_str(&reqs[2].body).unwrap();
    assert_eq!(decline_body["m.relates_to"]["rel_type"], "m.reference");
    assert_eq!(
        decline_body["m.relates_to"]["event_id"],
        codec.format_event(notify_ev)
    );
    assert_eq!(decline_body["call_id"], "call-42");

    // Verify `parse_incoming_call_ring` enforces notification_type == "ring" and lifetime expiry.
    assert!(
        alkemio_matrix::parse_incoming_call_ring(
            room,
            peer,
            notify_ev,
            alkemio_matrix::calls::RTC_NOTIFICATION_EVENT,
            10_000,
            &json!({ "notification_type": "notification", "sender_ts": 10_000, "lifetime": 60_000 }),
            15_000,
        )
        .is_none(),
        "non-ring notification_type must not trigger ringing call"
    );
    assert!(
        alkemio_matrix::parse_incoming_call_ring(
            room,
            peer,
            notify_ev,
            alkemio_matrix::calls::RTC_NOTIFICATION_EVENT,
            10_000,
            &json!({ "notification_type": "ring", "sender_ts": 10_000, "lifetime": 5_000 }),
            15_000,
        )
        .is_none(),
        "expired ring (now >= sender_ts + lifetime) must be dropped"
    );
    assert!(
        alkemio_matrix::parse_incoming_call_ring(
            room,
            peer,
            notify_ev,
            alkemio_matrix::calls::RTC_NOTIFICATION_EVENT,
            10_000,
            &json!({ "notification_type": "ring", "sender_ts": 10_000, "lifetime": 0 }),
            10_000,
        )
        .is_none(),
        "non-positive lifetime must be rejected"
    );
    let valid_ring = alkemio_matrix::parse_incoming_call_ring(
        room,
        peer,
        notify_ev,
        alkemio_matrix::calls::RTC_NOTIFICATION_EVENT,
        10_000,
        &json!({
            "notification_type": "ring",
            "sender_ts": 10_000,
            "lifetime": 30_000,
            "m.call.intent": "video",
            "call_id": "call-42",
            "m.relates_to": {
                "rel_type": "m.reference",
                "event_id": "$member-ev-1"
            }
        }),
        20_000,
    )
    .expect("fresh valid ring should parse");
    assert!(valid_ring.is_video);
    assert_eq!(valid_ring.expires_at_ms, 40_000);
    assert_eq!(valid_ring.call_id, "call-42");
    assert_eq!(valid_ring.member_event_id.as_deref(), Some("$member-ev-1"));

    // Verify `parse_call_member_state` across flat MSC4143, legacy memberships, empty leave, and expiry.
    let flat = json!({
        "type": "org.matrix.msc3401.call.member",
        "event_id": "$member-ev-1",
        "sender": codec.format_user(peer),
        "state_key": format!("_{}_dev2_m.call", codec.format_user(peer)),
        "content": { "application": "m.call", "call_id": "call-42", "expires_ts": 20_000 }
    });
    assert_eq!(
        alkemio_matrix::calls::parse_call_member_state(&codec, &flat, 10_000),
        Some((peer, "call-42".into(), Some("$member-ev-1".into())))
    );
    assert_eq!(
        alkemio_matrix::calls::parse_call_member_state(&codec, &flat, 25_000),
        None
    );

    let legacy = json!({
        "type": "org.matrix.msc3401.call.member",
        "event_id": "$legacy-ev-1",
        "state_key": format!("_{}_dev2_m.call", codec.format_user(peer)),
        "content": { "memberships": [{ "application": "m.call", "call_id": "legacy-1" }] }
    });
    assert_eq!(
        alkemio_matrix::calls::parse_call_member_state(&codec, &legacy, 10_000),
        Some((peer, "legacy-1".into(), Some("$legacy-ev-1".into())))
    );

    // Verify `parse_call_member_event` parses `created_ts`, relative `expires`, and `foci_preferred`.
    let rel_expiry = json!({
        "type": "org.matrix.msc3401.call.member",
        "event_id": "$rel-ev-1",
        "origin_server_ts": 14_000,
        "sender": codec.format_user(peer),
        "state_key": format!("_{}_dev2_m.call", codec.format_user(peer)),
        "content": {
            "application": "m.call",
            "call_id": "",
            "created_ts": 10_000,
            "expires": 5_000,
            "foci_preferred": [{
                "type": "livekit",
                "livekit_alias": "!room:alkem.io",
                "livekit_service_url": "https://alkem.io/livekit/jwt"
            }]
        }
    });
    let parsed_rel = alkemio_matrix::calls::parse_call_member_event(&codec, &rel_expiry, 12_000)
        .expect("relative expiry member should be active before created_ts + expires");
    assert_eq!(parsed_rel.actor_id, peer);
    assert_eq!(parsed_rel.call_id, "");
    assert_eq!(parsed_rel.origin_server_ts, 14_000);
    assert_eq!(parsed_rel.created_ts, 10_000);
    assert_eq!(parsed_rel.livekit_alias.as_deref(), Some("!room:alkem.io"));
    assert_eq!(
        parsed_rel.livekit_service_url.as_deref(),
        Some("https://alkem.io/livekit/jwt")
    );
    assert!(
        alkemio_matrix::calls::parse_call_member_event(&codec, &rel_expiry, 15_000).is_none(),
        "relative expiry member must expire at created_ts + expires (NOT origin_server_ts + expires)"
    );

    let empty_leave = json!({
        "type": "org.matrix.msc3401.call.member",
        "event_id": "$leave-ev-1",
        "sender": codec.format_user(peer),
        "content": {}
    });
    assert_eq!(
        alkemio_matrix::calls::parse_call_member_state(&codec, &empty_leave, 10_000),
        None
    );

    // Verify `decode_timeline_event` recognizes `org.matrix.msc4075.rtc.notification`.
    let decoded = alkemio_matrix::events::decode_timeline_event(
        &codec,
        room,
        actor,
        &json!({
            "type": "org.matrix.msc4075.rtc.notification",
            "event_id": codec.format_event(notify_ev),
            "sender": codec.format_user(peer),
            "origin_server_ts": 5000,
            "content": { "notification_type": "ring", "call_id": "call-42", "m.call.intent": "video" }
        }),
    )
    .expect("rtc notification should decode into Call timeline item");
    assert!(matches!(
        decoded.content,
        alkemio_domain::MessageContent::Call(ref c) if c.call_id == "call-42"
    ));
}

#[tokio::test]
async fn room_moderation_name_avatar_and_banned_members_contracts() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let actor = ActorId(Uuid::new_v4());
    let banned = ActorId(Uuid::new_v4());
    let room = RoomId(Uuid::new_v4());
    let banned_user = codec.format_user(banned);

    let (base, recorded) = spawn_mock_server(move |req| {
        if req.method == "PUT" && req.path.ends_with("/state/m.room.name") {
            (200, "application/json", b"{\"event_id\":\"$n\"}".to_vec())
        } else if req.method == "PUT" && req.path.ends_with("/state/m.room.avatar") {
            (200, "application/json", b"{\"event_id\":\"$a\"}".to_vec())
        } else if req.method == "GET" && req.path.contains("/members?membership=ban") {
            let body = serde_json::to_vec(&json!({
                "chunk": [{
                    "type": "m.room.member",
                    "state_key": banned_user,
                    "content": {
                        "membership": "ban",
                        "displayname": "Banned User",
                        "avatar_url": "mxc://alkem.io/ban-av"
                    }
                }]
            }))
            .unwrap();
            (200, "application/json", body)
        } else {
            (404, "application/json", b"{}".to_vec())
        }
    })
    .await;

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-mod".into())),
    );
    let ops = alkemio_matrix::rooms::RoomOps {
        http: &http,
        codec: &codec,
        my_actor_id: actor,
    };

    // Too-short name rejected locally before hitting server.
    assert!(matches!(
        ops.set_room_name(room, "ab").await,
        Err(DomainError::InvalidConfig(_))
    ));
    ops.set_room_name(room, "  Engineering Core  ")
        .await
        .unwrap();

    // Non-mxc avatar rejected locally.
    assert!(matches!(
        ops.set_room_avatar(room, Some("https://evil.example/a.png"))
            .await,
        Err(DomainError::InvalidConfig(_))
    ));
    ops.set_room_avatar(room, Some("mxc://alkem.io/room-av"))
        .await
        .unwrap();
    ops.set_room_avatar(room, None).await.unwrap();

    let banned_list = ops.list_banned_members(room).await.unwrap();
    assert_eq!(banned_list.len(), 1);
    assert_eq!(banned_list[0].actor_id, banned);
    assert_eq!(banned_list[0].display_name.as_deref(), Some("Banned User"));
    assert_eq!(
        banned_list[0].avatar_mxc.as_deref(),
        Some("mxc://alkem.io/ban-av")
    );
    assert_eq!(banned_list[0].avatar_monogram, "BU");

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 4);
    let name_body: Value = serde_json::from_str(&reqs[0].body).unwrap();
    assert_eq!(name_body, json!({ "name": "Engineering Core" }));
    let av_set_body: Value = serde_json::from_str(&reqs[1].body).unwrap();
    assert_eq!(av_set_body, json!({ "url": "mxc://alkem.io/room-av" }));
    let av_clear_body: Value = serde_json::from_str(&reqs[2].body).unwrap();
    assert_eq!(av_clear_body, json!({ "url": "" }));
}

#[tokio::test]
async fn media_streaming_upload_and_download_progress_contract() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let payload: Vec<u8> = (0..(160 * 1024)).map(|i| b'a' + (i % 26) as u8).collect();
    let payload_for_srv = payload.clone();
    let media_id = Uuid::new_v4();
    let expected_mxc = format!("mxc://alkem.io/{media_id}");
    let expected_dl_path = format!("/_matrix/client/v1/media/download/alkem.io/{media_id}");
    let mxc_for_srv = expected_mxc.clone();
    let dl_path_for_srv = expected_dl_path.clone();

    let (base, recorded) = spawn_mock_server(move |req| {
        if req.method == "POST" && req.path.starts_with("/_matrix/media/v3/upload") {
            assert_eq!(req.auth.as_deref(), Some("Bearer tok-stream"));
            assert_eq!(req.body.len(), payload_for_srv.len());
            (
                200,
                "application/json",
                format!(r#"{{"content_uri":"{mxc_for_srv}"}}"#).into_bytes(),
            )
        } else if req.method == "GET" && req.path == dl_path_for_srv {
            assert_eq!(req.auth.as_deref(), Some("Bearer tok-stream"));
            assert!(!req.path.contains("access_token"));
            (200, "application/octet-stream", payload_for_srv.clone())
        } else {
            (404, "application/json", b"{}".to_vec())
        }
    })
    .await;

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-stream".into())),
    );
    let media = alkemio_matrix::media::MediaOps {
        http: &http,
        codec: &codec,
    };

    let upload_ticks = Arc::new(Mutex::new(Vec::<(u64, u64)>::new()));
    let ticks_clone = upload_ticks.clone();
    let uri = media
        .upload_with_progress(
            "clip.bin",
            "application/octet-stream",
            payload.clone(),
            Arc::new(move |sent, total| {
                ticks_clone.lock().unwrap().push((sent, total));
            }),
        )
        .await
        .unwrap();
    assert_eq!(uri, expected_mxc);

    {
        let u_ticks = upload_ticks.lock().unwrap();
        assert!(
            u_ticks.len() >= 3,
            "expected multiple 64 KiB upload chunks: {:?}",
            *u_ticks
        );
        assert_eq!(u_ticks.first().copied(), Some((0, payload.len() as u64)));
        assert_eq!(
            u_ticks.last().copied(),
            Some((payload.len() as u64, payload.len() as u64))
        );
        for w in u_ticks.windows(2) {
            assert!(w[1].0 >= w[0].0 && w[1].1 == payload.len() as u64);
        }
    }

    let mut dl_ticks = Vec::<(u64, Option<u64>)>::new();
    let (downloaded, ct) = media
        .download_with_progress(&uri, MediaVariant::Original, |done, total| {
            dl_ticks.push((done, total));
        })
        .await
        .unwrap();
    assert_eq!(downloaded, payload);
    assert_eq!(ct.as_deref(), Some("application/octet-stream"));
    assert!(
        dl_ticks.len() >= 2,
        "expected download progress ticks: {:?}",
        dl_ticks
    );
    assert_eq!(
        dl_ticks.first().copied(),
        Some((0, Some(payload.len() as u64)))
    );
    assert_eq!(
        dl_ticks.last().copied(),
        Some((payload.len() as u64, Some(payload.len() as u64)))
    );

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 2);
}

#[tokio::test]
async fn get_direct_rooms_reads_m_direct_account_data_and_treats_404_as_empty() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let me = ActorId(Uuid::new_v4());
    let peer_a = ActorId(Uuid::new_v4());
    let peer_b = ActorId(Uuid::new_v4());
    let room_a = RoomId(Uuid::new_v4());
    let room_b = RoomId(Uuid::new_v4());
    let peer_a_mxid = codec.format_user(peer_a);
    let peer_b_mxid = codec.format_user(peer_b);
    let room_a_mxid = codec.format_room(room_a);
    let room_b_mxid = codec.format_room(room_b);
    let return_404 = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let return_404_h = return_404.clone();

    let (base, recorded) = spawn_mock_server(move |req| {
        if req.method == "GET" && req.path.ends_with("/account_data/m.direct") {
            if return_404_h.load(std::sync::atomic::Ordering::SeqCst) {
                return (
                    404,
                    "application/json",
                    b"{\"errcode\":\"M_NOT_FOUND\",\"error\":\"not found\"}".to_vec(),
                );
            }
            let body = serde_json::to_vec(&json!({
                peer_a_mxid.clone(): [room_a_mxid, "not-a-valid-room"],
                peer_b_mxid.clone(): [room_b_mxid],
                "invalid-user": [room_a_mxid]
            }))
            .unwrap();
            (200, "application/json", body)
        } else {
            (404, "application/json", b"{}".to_vec())
        }
    })
    .await;

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-direct".into())),
    );
    let ops = alkemio_matrix::rooms::RoomOps {
        http: &http,
        codec: &codec,
        my_actor_id: me,
    };

    let map = ops.get_direct_rooms().await.unwrap();
    assert_eq!(map.get(&peer_a), Some(&vec![room_a]));
    assert_eq!(map.get(&peer_b), Some(&vec![room_b]));
    assert_eq!(map.len(), 2);

    return_404.store(true, std::sync::atomic::Ordering::SeqCst);
    let empty = ops.get_direct_rooms().await.unwrap();
    assert!(empty.is_empty());

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 2);
    for req in reqs.iter() {
        assert_eq!(req.method, "GET");
        assert!(req.path.starts_with("/_matrix/client/v3/user/"));
        assert!(req.path.ends_with("/account_data/m.direct"));
        assert_eq!(req.auth.as_deref(), Some("Bearer tok-direct"));
    }
}

#[tokio::test]
async fn custom_folder_tags_and_chat_folders_account_data_contracts() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let me = ActorId(Uuid::new_v4());
    let room = RoomId(Uuid::new_v4());

    let (base, recorded) = spawn_mock_server(move |req| {
        if ((req.method == "PUT" || req.method == "DELETE")
            && req.path.contains("/tags/u.alkemio.folder.clients"))
            || (req.method == "PUT" && req.path.ends_with("/account_data/io.alkemio.chat_folders"))
        {
            (200, "application/json", b"{}".to_vec())
        } else if req.method == "GET" && req.path.ends_with("/account_data/io.alkemio.chat_folders") {
            (
                200,
                "application/json",
                br#"{"version":1,"folders":[{"id":"clients","kind":"custom","title":"Clients","position":4}]}"#.to_vec(),
            )
        } else {
            (404, "application/json", br#"{"errcode":"M_NOT_FOUND","error":"not found"}"#.to_vec())
        }
    })
    .await;

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-folders".into())),
    );
    let ops = alkemio_matrix::rooms::RoomOps {
        http: &http,
        codec: &codec,
        my_actor_id: me,
    };

    ops.set_room_tag(room, "u.alkemio.folder.clients", Some(0.5))
        .await
        .unwrap();
    ops.delete_room_tag(room, "u.alkemio.folder.clients")
        .await
        .unwrap();
    ops.put_user_account_data(
        "io.alkemio.chat_folders",
        &json!({"version": 1, "folders": [{"id": "clients", "kind": "custom", "title": "Clients", "position": 4}]}),
    )
    .await
    .unwrap();
    let fetched = ops
        .get_user_account_data("io.alkemio.chat_folders")
        .await
        .unwrap()
        .expect("chat folders doc");
    assert_eq!(fetched["version"], 1);
    assert!(
        ops.get_user_account_data("io.alkemio.nonexistent")
            .await
            .unwrap()
            .is_none()
    );

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 5);
    assert_eq!(reqs[0].method, "PUT");
    assert!(reqs[0].path.ends_with("/tags/u.alkemio.folder.clients"));
    assert_eq!(reqs[0].auth.as_deref(), Some("Bearer tok-folders"));
    let tag_body: serde_json::Value = serde_json::from_str(&reqs[0].body).unwrap();
    assert_eq!(tag_body, json!({"order": 0.5}));

    assert_eq!(reqs[1].method, "DELETE");
    assert!(reqs[1].path.ends_with("/tags/u.alkemio.folder.clients"));
    assert_eq!(reqs[1].auth.as_deref(), Some("Bearer tok-folders"));

    assert_eq!(reqs[2].method, "PUT");
    assert!(
        reqs[2]
            .path
            .ends_with("/account_data/io.alkemio.chat_folders")
    );
    assert_eq!(reqs[2].auth.as_deref(), Some("Bearer tok-folders"));

    assert_eq!(reqs[3].method, "GET");
    assert!(
        reqs[3]
            .path
            .ends_with("/account_data/io.alkemio.chat_folders")
    );
    assert_eq!(reqs[3].auth.as_deref(), Some("Bearer tok-folders"));
}

#[tokio::test]
async fn read_markers_private_uses_m_read_private_without_public_m_read() {
    let (base, recorded) =
        spawn_mock_server(|_req| (200, "application/json", b"{}".to_vec())).await;
    let me = ActorId(Uuid::new_v4());
    let room = RoomId(Uuid::new_v4());
    let ev = MessageId(Uuid::new_v4());
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-read-priv".into())),
    );
    let ops = alkemio_matrix::messaging::MessagingOps {
        http: &http,
        codec: &codec,
        my_actor_id: me,
    };

    ops.set_read_markers_with_privacy(room, ev, Some(ev), true)
        .await
        .unwrap();
    ops.set_read_markers_with_privacy(room, ev, Some(ev), false)
        .await
        .unwrap();

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 2);
    let priv_body: serde_json::Value = serde_json::from_str(&reqs[0].body).unwrap();
    assert_eq!(priv_body["m.fully_read"], codec.format_event(ev));
    assert_eq!(priv_body["m.read.private"], codec.format_event(ev));
    assert!(
        priv_body.get("m.read").is_none(),
        "private read_markers must never include public m.read: {priv_body}"
    );

    let pub_body: serde_json::Value = serde_json::from_str(&reqs[1].body).unwrap();
    assert_eq!(pub_body["m.fully_read"], codec.format_event(ev));
    assert_eq!(pub_body["m.read"], codec.format_event(ev));
    assert!(pub_body.get("m.read.private").is_none());
}

struct UnauthenticatedTokenProvider;

#[async_trait]
impl TokenProvider for UnauthenticatedTokenProvider {
    async fn access_token(&self) -> DomainResult<String> {
        Err(DomainError::Unauthenticated("device revoked".into()))
    }

    async fn refresh_rejected(&self, _rejected_token: &str) -> DomainResult<String> {
        Err(DomainError::Unauthenticated("invalid_grant".into()))
    }
}

#[tokio::test]
async fn sliding_sync_exits_session_expired_on_unauthenticated_token() {
    let dir = tempfile::tempdir().unwrap();
    let me = ActorId(Uuid::new_v4());
    let base = Url::parse("http://127.0.0.1:9").unwrap();
    let session = alkemio_domain::AuthSession {
        homeserver_url: base.clone(),
        graphql_url: base.join("/graphql").unwrap(),
        server_name: "alkem.io".into(),
        actor_id: me,
        matrix_user_id: format!("@{}:alkem.io", me.0),
        device_id: alkemio_domain::DeviceId("dev-expired".into()),
        access_token: "expired".into(),
        refresh_token: None,
        expires_at_unix_secs: Some(1),
    };
    let adapter = alkemio_matrix::MatrixAdapter::connect(
        &session,
        dir.path(),
        reqwest::Client::new(),
        Arc::new(UnauthenticatedTokenProvider),
    )
    .await
    .unwrap();

    let (_stop_tx, stop_rx) = tokio::sync::watch::channel(false);
    let statuses = Arc::new(std::sync::Mutex::new(Vec::new()));
    let statuses_cb = statuses.clone();
    let exit = adapter
        .run_sliding_sync_loop(
            stop_rx,
            move |st| statuses_cb.lock().unwrap().push(st),
            |_batch| async {},
        )
        .await;

    assert_eq!(
        exit,
        alkemio_matrix::SlidingSyncExit::SessionExpired("device revoked".into())
    );
    let observed = statuses.lock().unwrap().clone();
    assert!(
        !observed
            .iter()
            .any(|s| matches!(s, alkemio_domain::SyncStatus::Backoff { .. })),
        "unauthenticated sliding sync must not enter infinite Backoff: {observed:?}"
    );
    assert_eq!(
        observed.last(),
        Some(&alkemio_domain::SyncStatus::Disconnected)
    );
}

#[tokio::test]
async fn room_mute_push_rule_put_delete_and_fetch_contract() {
    let me = ActorId(Uuid::new_v4());
    let room_a = RoomId(Uuid::new_v4());
    let room_b = RoomId(Uuid::new_v4());
    let room_c = RoomId(Uuid::new_v4());
    let room_d = RoomId(Uuid::new_v4());
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let room_a_wire = codec.format_room(room_a);
    let room_b_wire = codec.format_room(room_b);
    let room_c_wire = codec.format_room(room_c);
    let room_d_wire = codec.format_room(room_d);
    let delete_calls = Arc::new(AtomicUsize::new(0));
    let delete_calls_srv = delete_calls.clone();

    let push_rules_payload = json!({
        "global": {
            "override": [
                {
                    "rule_id": ".m.rule.master",
                    "default": true,
                    "enabled": false,
                    "actions": [],
                    "conditions": []
                },
                {
                    "rule_id": room_a_wire,
                    "default": false,
                    "enabled": true,
                    "actions": [],
                    "conditions": [{
                        "kind": "event_match",
                        "key": "room_id",
                        "pattern": room_a_wire
                    }]
                },
                {
                    "rule_id": room_b_wire,
                    "default": false,
                    "enabled": true,
                    "actions": ["dont_notify"],
                    "conditions": [{
                        "kind": "event_match",
                        "key": "room_id",
                        "pattern": room_b_wire
                    }]
                },
                {
                    "rule_id": room_c_wire,
                    "default": false,
                    "enabled": false,
                    "actions": [],
                    "conditions": [{
                        "kind": "event_match",
                        "key": "room_id",
                        "pattern": room_c_wire
                    }]
                },
                {
                    "rule_id": room_d_wire,
                    "default": false,
                    "enabled": true,
                    "actions": ["notify"],
                    "conditions": [{
                        "kind": "event_match",
                        "key": "room_id",
                        "pattern": room_d_wire
                    }]
                }
            ],
            "room": [
                {
                    "rule_id": room_d_wire,
                    "default": false,
                    "enabled": true,
                    "actions": []
                }
            ]
        }
    });
    let push_rules_bytes = serde_json::to_vec(&push_rules_payload).unwrap();

    let (base, recorded) =
        spawn_mock_server(move |req| match (req.method.as_str(), req.path.as_str()) {
            ("GET", "/_matrix/client/v3/pushrules/") => {
                (200, "application/json", push_rules_bytes.clone())
            }
            ("DELETE", p) if p.starts_with("/_matrix/client/v3/pushrules/global/override/") => {
                let n = delete_calls_srv.fetch_add(1, Ordering::SeqCst);
                if n == 1 {
                    (
                        404,
                        "application/json",
                        br#"{"errcode":"M_NOT_FOUND","error":"Push rule not found"}"#.to_vec(),
                    )
                } else {
                    (200, "application/json", b"{}".to_vec())
                }
            }
            _ => (200, "application/json", b"{}".to_vec()),
        })
        .await;

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-mute".into())),
    );
    let ops = RoomOps {
        http: &http,
        codec: &codec,
        my_actor_id: me,
    };

    // 1. Mute -> PUT /_matrix/client/v3/pushrules/global/override/{encodedRoomId} with strict JSON
    ops.set_room_muted(room_a, true).await.unwrap();
    // 2. Unmute -> DELETE (200) and idempotent second DELETE (404 -> Ok)
    ops.set_room_muted(room_a, false).await.unwrap();
    ops.set_room_muted(room_a, false).await.unwrap();
    // 3. GET /_matrix/client/v3/pushrules/ parses both `actions: []` and `actions: ["dont_notify"]`,
    //    ignoring disabled rules, notify rules, and default rules.
    let muted = ops.fetch_muted_rooms().await.unwrap();
    assert_eq!(muted, HashSet::from([room_a, room_b]));

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 4);
    assert_eq!(reqs[0].method, "PUT");
    let expected_suffix = format!(
        "/_matrix/client/v3/pushrules/global/override/{}",
        url::form_urlencoded::byte_serialize(room_a_wire.as_bytes()).collect::<String>()
    );
    assert_eq!(reqs[0].path, expected_suffix);
    assert_eq!(reqs[0].auth.as_deref(), Some("Bearer tok-mute"));
    let put_body: Value = serde_json::from_str(&reqs[0].body).unwrap();
    let put_obj = put_body.as_object().unwrap();
    assert_eq!(
        put_obj.len(),
        2,
        "DecodeStrictJSON allows ONLY actions & conditions: {put_body}"
    );
    assert_eq!(put_body["actions"], json!([]));
    assert_eq!(
        put_body["conditions"],
        json!([{
            "kind": "event_match",
            "key": "room_id",
            "pattern": room_a_wire,
        }])
    );

    assert_eq!(reqs[1].method, "DELETE");
    assert_eq!(reqs[1].path, expected_suffix);
    assert_eq!(reqs[1].auth.as_deref(), Some("Bearer tok-mute"));
    assert_eq!(reqs[2].method, "DELETE");
    assert_eq!(reqs[2].path, expected_suffix);
    assert_eq!(reqs[3].method, "GET");
    assert_eq!(reqs[3].path, "/_matrix/client/v3/pushrules/");
    assert_eq!(reqs[3].auth.as_deref(), Some("Bearer tok-mute"));
}

#[tokio::test]
async fn sliding_sync_m_push_rules_updates_muted_rooms_and_fences_in_flight_toggles() {
    let dir = tempfile::tempdir().unwrap();
    let me = ActorId(Uuid::new_v4());
    let room_a = RoomId(Uuid::new_v4());
    let room_b = RoomId(Uuid::new_v4());
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let room_a_wire = codec.format_room(room_a);
    let room_b_wire = codec.format_room(room_b);
    let tick = Arc::new(AtomicUsize::new(0));
    let tick_srv = tick.clone();

    let (base, _recorded) = spawn_mock_server(move |req| {
        if req.path == "/_matrix/client/versions" {
            return (
                200,
                "application/json",
                br#"{"versions":["v1.11"],"unstable_features":{"org.matrix.simplified_msc3575":true}}"#
                    .to_vec(),
            );
        }
        if req.path.starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync") {
            let n = tick_srv.fetch_add(1, Ordering::SeqCst);
            let resp = if n == 0 {
                json!({
                    "pos": "p1",
                    "lists": {
                        "direct_messages": { "count": 2, "ops": [] },
                        "group_conversations": { "count": 0, "ops": [] }
                    },
                    "rooms": {
                        room_a_wire.clone(): {
                            "name": "Alpha",
                            "initial": true,
                            "timeline": [],
                            "required_state": [
                                { "type": "m.room.create", "state_key": "", "sender": "@a:alkem.io", "origin_server_ts": 1, "event_id": "$c1", "content": { "room_version": "11" } }
                            ]
                        },
                        room_b_wire.clone(): {
                            "name": "Beta",
                            "initial": true,
                            "timeline": [],
                            "required_state": [
                                { "type": "m.room.create", "state_key": "", "sender": "@a:alkem.io", "origin_server_ts": 1, "event_id": "$c2", "content": { "room_version": "11" } }
                            ]
                        }
                    },
                    "extensions": {
                        "account_data": {
                            "global": [{
                                "type": "m.push_rules",
                                "content": {
                                    "global": {
                                        "override": [{
                                            "rule_id": room_a_wire.clone(),
                                            "default": false,
                                            "enabled": true,
                                            "actions": [],
                                            "conditions": [{
                                                "kind": "event_match",
                                                "key": "room_id",
                                                "pattern": room_a_wire.clone()
                                            }]
                                        }]
                                    }
                                }
                            }]
                        }
                    }
                })
            } else {
                // Tick 2: remote client (e.g. client-web) unmuted room_a and muted room_b.
                json!({
                    "pos": "p2",
                    "lists": {},
                    "rooms": {},
                    "extensions": {
                        "account_data": {
                            "global": [{
                                "type": "m.push_rules",
                                "content": {
                                    "global": {
                                        "override": [{
                                            "rule_id": room_b_wire.clone(),
                                            "default": false,
                                            "enabled": true,
                                            "actions": [],
                                            "conditions": [{
                                                "kind": "event_match",
                                                "key": "room_id",
                                                "pattern": room_b_wire.clone()
                                            }]
                                        }]
                                    }
                                }
                            }]
                        }
                    }
                })
            };
            return (200, "application/json", serde_json::to_vec(&resp).unwrap());
        }
        (200, "application/json", b"{}".to_vec())
    })
    .await;

    let session = AuthSession {
        homeserver_url: base.clone(),
        graphql_url: base.join("/graphql").unwrap(),
        server_name: "alkem.io".into(),
        actor_id: me,
        matrix_user_id: codec.format_user(me),
        device_id: DeviceId("dev-mute-sync".into()),
        access_token: "tok-sync".into(),
        refresh_token: None,
        expires_at_unix_secs: None,
    };
    let adapter = MatrixAdapter::connect(
        &session,
        dir.path(),
        reqwest::Client::new(),
        Arc::new(StaticToken("tok-sync".into())),
    )
    .await
    .unwrap();

    let (stop_tx, stop_rx) = watch::channel(false);
    let batches = Arc::new(Mutex::new(Vec::new()));
    let batches_cb = batches.clone();
    let stop_tx_cb = stop_tx.clone();
    let exit = adapter
        .run_sliding_sync_loop(
            stop_rx,
            |_| {},
            move |batch| {
                let batches_cb = batches_cb.clone();
                let stop_tx_cb = stop_tx_cb.clone();
                async move {
                    let mut guard = batches_cb.lock().unwrap();
                    guard.push(batch);
                    if guard.len() >= 2 {
                        let _ = stop_tx_cb.send(true);
                    }
                }
            },
        )
        .await;
    assert_eq!(exit, alkemio_matrix::SlidingSyncExit::Shutdown);

    {
        let captured = batches.lock().unwrap();
        assert_eq!(captured.len(), 2);
        assert_eq!(captured[0].muted_rooms, Some(HashSet::from([room_a])));
        assert!(!captured[0].reconcile_muted_rooms);
        assert!(
            captured[0]
                .rooms
                .iter()
                .find(|r| r.id == room_a)
                .unwrap()
                .is_muted
        );
        assert!(
            !captured[0]
                .rooms
                .iter()
                .find(|r| r.id == room_b)
                .unwrap()
                .is_muted
        );

        assert_eq!(captured[1].muted_rooms, Some(HashSet::from([room_b])));
        assert!(!captured[1].reconcile_muted_rooms);
        assert!(
            !captured[1]
                .rooms
                .iter()
                .find(|r| r.id == room_a)
                .unwrap()
                .is_muted
        );
        assert!(
            captured[1]
                .rooms
                .iter()
                .find(|r| r.id == room_b)
                .unwrap()
                .is_muted
        );
    }

    // Verify `apply_reconciled_muted_rooms` honors monotonic `mute_mutation_seq` fencing.
    adapter.record_confirmed_room_mute(room_a, true).await;
    let seq_after_a = adapter.mute_mutation_seq();
    adapter.record_confirmed_room_mute(room_a, false).await;
    let seq_after_b = adapter.mute_mutation_seq();
    assert!(seq_after_b > seq_after_a);
    assert!(
        !adapter
            .apply_reconciled_muted_rooms(seq_after_a, &HashSet::from([room_a]))
            .await,
        "stale reconciliation seq_before must be rejected when a newer local toggle raced"
    );
    assert!(
        adapter
            .apply_reconciled_muted_rooms(seq_after_b, &HashSet::from([room_b]))
            .await,
        "current reconciliation seq_before must commit server-authoritative muted set"
    );
}

#[tokio::test]
async fn room_marked_unread_put_get_404_fallback_and_sliding_sync_contract() {
    let dir = tempfile::tempdir().unwrap();
    let me = ActorId(Uuid::new_v4());
    let room_a = RoomId(Uuid::new_v4());
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let user_wire = codec.format_user(me);
    let room_a_wire = codec.format_room(room_a);
    let room_a_wire_srv = room_a_wire.clone();
    let put_calls = Arc::new(AtomicUsize::new(0));
    let put_calls_srv = put_calls.clone();
    let tick = Arc::new(AtomicUsize::new(0));
    let tick_srv = tick.clone();

    let (base, recorded) = spawn_mock_server(move |req| {
        if req.path == "/_matrix/client/versions" {
            return (
                200,
                "application/json",
                br#"{"versions":["v1.12"],"unstable_features":{"org.matrix.simplified_msc3575":true}}"#
                    .to_vec(),
            );
        }
        if req.method == "PUT" && req.path.ends_with("/account_data/m.marked_unread") {
            let n = put_calls_srv.fetch_add(1, Ordering::SeqCst);
            if n == 1 {
                return (
                    404,
                    "application/json",
                    br#"{"errcode":"M_NOT_FOUND","error":"unknown account data type"}"#.to_vec(),
                );
            }
            return (200, "application/json", b"{}".to_vec());
        }
        if req.method == "GET" && req.path.ends_with("/account_data/m.marked_unread") {
            return (200, "application/json", br#"{"unread":true}"#.to_vec());
        }
        if req.path.starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync") {
            let n = tick_srv.fetch_add(1, Ordering::SeqCst);
            let unread_flag = n == 0;
            let resp = json!({
                "pos": format!("p{}", n + 1),
                "lists": {
                    "direct_messages": { "count": 1, "ops": [] },
                    "group_conversations": { "count": 0, "ops": [] }
                },
                "rooms": if n == 0 {
                    json!({
                        room_a_wire_srv.clone(): {
                            "name": "Alpha",
                            "initial": true,
                            "timeline": [],
                            "required_state": [
                                { "type": "m.room.create", "state_key": "", "sender": "@a:alkem.io", "origin_server_ts": 1, "event_id": "$c1", "content": { "room_version": "11" } }
                            ]
                        }
                    })
                } else {
                    json!({})
                },
                "extensions": {
                    "account_data": {
                        "rooms": {
                            room_a_wire_srv.clone(): [{
                                "type": "m.marked_unread",
                                "content": { "unread": unread_flag }
                            }]
                        }
                    }
                }
            });
            return (200, "application/json", serde_json::to_vec(&resp).unwrap());
        }
        (200, "application/json", b"{}".to_vec())
    })
    .await;

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base.clone(),
        Arc::new(StaticToken("tok-mu".into())),
    );
    let ops = RoomOps {
        http: &http,
        codec: &codec,
        my_actor_id: me,
    };

    assert!(ops.set_room_marked_unread(room_a, true).await.unwrap());
    // Pre-R3 server returning 404 degrades gracefully to Ok(false).
    assert!(!ops.set_room_marked_unread(room_a, false).await.unwrap());
    assert_eq!(
        ops.get_room_marked_unread(room_a).await.unwrap(),
        Some(true)
    );

    {
        let reqs = recorded.lock().unwrap();
        let expected_path = format!(
            "/_matrix/client/v3/user/{}/rooms/{}/account_data/m.marked_unread",
            url::form_urlencoded::byte_serialize(user_wire.as_bytes()).collect::<String>(),
            url::form_urlencoded::byte_serialize(room_a_wire.as_bytes()).collect::<String>()
        );
        assert_eq!(reqs[0].method, "PUT");
        assert_eq!(reqs[0].path, expected_path);
        assert_eq!(reqs[0].auth.as_deref(), Some("Bearer tok-mu"));
        assert_eq!(
            serde_json::from_str::<Value>(&reqs[0].body).unwrap(),
            json!({ "unread": true })
        );
        assert_eq!(reqs[1].method, "PUT");
        assert_eq!(
            serde_json::from_str::<Value>(&reqs[1].body).unwrap(),
            json!({ "unread": false })
        );
        assert_eq!(reqs[2].method, "GET");
        assert_eq!(reqs[2].path, expected_path);
    }

    // Verify Sliding Sync room account_data `m.marked_unread` true -> false delivery.
    let session = AuthSession {
        homeserver_url: base.clone(),
        graphql_url: base.join("/graphql").unwrap(),
        server_name: "alkem.io".into(),
        actor_id: me,
        matrix_user_id: user_wire,
        device_id: DeviceId("dev-mu-sync".into()),
        access_token: "tok-mu".into(),
        refresh_token: None,
        expires_at_unix_secs: None,
    };
    let adapter = MatrixAdapter::connect(
        &session,
        dir.path(),
        reqwest::Client::new(),
        Arc::new(StaticToken("tok-mu".into())),
    )
    .await
    .unwrap();
    let (stop_tx, stop_rx) = watch::channel(false);
    let batches = Arc::new(Mutex::new(Vec::new()));
    let batches_cb = batches.clone();
    let stop_tx_cb = stop_tx.clone();
    let exit = adapter
        .run_sliding_sync_loop(
            stop_rx,
            |_| {},
            move |batch| {
                let batches_cb = batches_cb.clone();
                let stop_tx_cb = stop_tx_cb.clone();
                async move {
                    let mut guard = batches_cb.lock().unwrap();
                    guard.push(batch);
                    if guard.len() >= 2 {
                        let _ = stop_tx_cb.send(true);
                    }
                }
            },
        )
        .await;
    assert_eq!(exit, alkemio_matrix::SlidingSyncExit::Shutdown);
    let captured = batches.lock().unwrap();
    assert_eq!(captured[0].marked_unread_updates.get(&room_a), Some(&true));
    assert!(captured[0].rooms[0].is_marked_unread);
    assert_eq!(captured[1].marked_unread_updates.get(&room_a), Some(&false));
    assert!(!captured[1].rooms[0].is_marked_unread);
}

#[tokio::test]
async fn get_presence_parses_spec_msc4532_and_handles_403_404_contract() {
    let me = ActorId(Uuid::new_v4());
    let online_peer = ActorId(Uuid::new_v4());
    let idle_peer = ActorId(Uuid::new_v4());
    let offline_peer = ActorId(Uuid::new_v4());
    let forbidden_peer = ActorId(Uuid::new_v4());
    let missing_peer = ActorId(Uuid::new_v4());
    let codec = MatrixIdCodec::new("alkem.io").unwrap();

    let p_online = format!(
        "/_matrix/client/v3/presence/{}/status",
        url::form_urlencoded::byte_serialize(codec.format_user(online_peer).as_bytes())
            .collect::<String>()
    );
    let p_idle = format!(
        "/_matrix/client/v3/presence/{}/status",
        url::form_urlencoded::byte_serialize(codec.format_user(idle_peer).as_bytes())
            .collect::<String>()
    );
    let p_offline = format!(
        "/_matrix/client/v3/presence/{}/status",
        url::form_urlencoded::byte_serialize(codec.format_user(offline_peer).as_bytes())
            .collect::<String>()
    );
    let p_forbidden = format!(
        "/_matrix/client/v3/presence/{}/status",
        url::form_urlencoded::byte_serialize(codec.format_user(forbidden_peer).as_bytes())
            .collect::<String>()
    );
    let p_missing = format!(
        "/_matrix/client/v3/presence/{}/status",
        url::form_urlencoded::byte_serialize(codec.format_user(missing_peer).as_bytes())
            .collect::<String>()
    );

    let (base, recorded) = spawn_mock_server(move |req| {
        if req.path == p_online {
            (
                200,
                "application/json",
                br#"{"presence":"online","currently_active":true,"last_active_ago":120}"#.to_vec(),
            )
        } else if req.path == p_idle {
            (
                200,
                "application/json",
                br#"{"presence":"org.continuwuity.presence_v2.msc4532.idle"}"#.to_vec(),
            )
        } else if req.path == p_offline {
            (
                200,
                "application/json",
                br#"{"presence":"offline"}"#.to_vec(),
            )
        } else if req.path == p_forbidden {
            (
                403,
                "application/json",
                br#"{"errcode":"M_FORBIDDEN","error":"You are not allowed to see their presence."}"#
                    .to_vec(),
            )
        } else if req.path == p_missing {
            (
                404,
                "application/json",
                br#"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#.to_vec(),
            )
        } else {
            (404, "application/json", b"{}".to_vec())
        }
    })
    .await;

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-pres".into())),
    );
    let ops = MessagingOps {
        http: &http,
        codec: &codec,
        my_actor_id: me,
    };

    assert_eq!(
        ops.get_presence(online_peer).await.unwrap(),
        Some(PresenceState::Online)
    );
    assert_eq!(
        ops.get_presence(idle_peer).await.unwrap(),
        Some(PresenceState::Unavailable)
    );
    assert_eq!(
        ops.get_presence(offline_peer).await.unwrap(),
        Some(PresenceState::Offline)
    );
    assert_eq!(ops.get_presence(forbidden_peer).await.unwrap(), None);
    assert_eq!(ops.get_presence(missing_peer).await.unwrap(), None);

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 5);
    for req in reqs.iter() {
        assert_eq!(req.method, "GET");
        assert_eq!(req.auth.as_deref(), Some("Bearer tok-pres"));
    }
}

#[tokio::test]
async fn sliding_sync_msc4559_presence_extension_contract() {
    let dir = tempfile::tempdir().unwrap();
    let me = ActorId(Uuid::new_v4());
    let peer_a = ActorId(Uuid::new_v4());
    let peer_b = ActorId(Uuid::new_v4());
    let room_a = RoomId(Uuid::new_v4());
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let me_wire = codec.format_user(me);
    let peer_a_wire = codec.format_user(peer_a);
    let peer_b_wire = codec.format_user(peer_b);
    let room_a_wire = codec.format_room(room_a);
    let tick = Arc::new(AtomicUsize::new(0));
    let tick_srv = tick.clone();
    let sync_bodies = Arc::new(Mutex::new(Vec::<Value>::new()));
    let sync_bodies_srv = sync_bodies.clone();

    let (base, _recorded) = spawn_mock_server(move |req| {
        if req.path == "/_matrix/client/versions" {
            return (
                200,
                "application/json",
                br#"{"versions":["v1.11"],"unstable_features":{"org.matrix.simplified_msc3575":true,"org.continuwuity.presence_v2.msc4559":true}}"#
                    .to_vec(),
            );
        }
        if req.path.starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync") {
            if let Ok(v) = serde_json::from_str::<Value>(&req.body) {
                sync_bodies_srv.lock().unwrap().push(v);
            }
            let n = tick_srv.fetch_add(1, Ordering::SeqCst);
            let resp = if n == 0 {
                json!({
                    "pos": "p1",
                    "lists": {
                        "direct_messages": { "count": 1, "ops": [] },
                        "group_conversations": { "count": 0, "ops": [] }
                    },
                    "rooms": {
                        room_a_wire.clone(): {
                            "name": "Peer A",
                            "initial": true,
                            "timeline": [],
                            "required_state": [
                                { "type": "m.room.create", "state_key": "", "sender": me_wire.clone(), "origin_server_ts": 1, "event_id": "$c1", "content": { "room_version": "11" } }
                            ]
                        }
                    },
                    "extensions": {
                        "org.continuwuity.presence_v2.msc4559.presence": {
                            "user_ids": {
                                peer_a_wire.clone(): { "presence": "online", "status": { "msg": "Active" } },
                                peer_b_wire.clone(): { "presence": "unavailable" }
                            }
                        }
                    }
                })
            } else {
                // Omitting `presence` inside a user_ids entry means Offline per MSC4559.
                json!({
                    "pos": "p2",
                    "lists": {
                        "direct_messages": { "count": 1, "ops": [] },
                        "group_conversations": { "count": 0, "ops": [] }
                    },
                    "rooms": {},
                    "extensions": {
                        "org.continuwuity.presence_v2.msc4559.presence": {
                            "user_ids": {
                                peer_a_wire.clone(): {}
                            }
                        }
                    }
                })
            };
            return (200, "application/json", serde_json::to_vec(&resp).unwrap());
        }
        (200, "application/json", b"{}".to_vec())
    })
    .await;

    let session = AuthSession {
        homeserver_url: base.clone(),
        graphql_url: base.join("/graphql").unwrap(),
        server_name: "alkem.io".into(),
        actor_id: me,
        matrix_user_id: codec.format_user(me),
        device_id: DeviceId("dev-msc4559".into()),
        access_token: "tok-4559".into(),
        refresh_token: None,
        expires_at_unix_secs: None,
    };
    let adapter = MatrixAdapter::connect(
        &session,
        dir.path(),
        reqwest::Client::new(),
        Arc::new(StaticToken("tok-4559".into())),
    )
    .await
    .unwrap();
    let (stop_tx, stop_rx) = watch::channel(false);
    let batches = Arc::new(Mutex::new(Vec::new()));
    let batches_cb = batches.clone();
    let stop_tx_cb = stop_tx.clone();
    let exit = adapter
        .run_sliding_sync_loop(
            stop_rx,
            |_| {},
            move |batch| {
                let batches_cb = batches_cb.clone();
                let stop_tx_cb = stop_tx_cb.clone();
                async move {
                    let mut guard = batches_cb.lock().unwrap();
                    guard.push(batch);
                    if guard.len() >= 2 {
                        let _ = stop_tx_cb.send(true);
                    }
                }
            },
        )
        .await;
    assert_eq!(exit, alkemio_matrix::SlidingSyncExit::Shutdown);

    let bodies = sync_bodies.lock().unwrap();
    assert!(bodies.len() >= 2);
    assert_eq!(
        bodies[0].pointer("/extensions/org.continuwuity.presence_v2.msc4559.presence/enabled"),
        Some(&json!(true))
    );

    let captured = batches.lock().unwrap();
    assert_eq!(captured.len(), 2);
    assert!(captured[0].initial_presence_snapshot);
    let tick0: HashMap<ActorId, PresenceState> =
        captured[0].presence_updates.iter().copied().collect();
    assert_eq!(tick0.get(&peer_a), Some(&PresenceState::Online));
    assert_eq!(tick0.get(&peer_b), Some(&PresenceState::Unavailable));

    assert!(!captured[1].initial_presence_snapshot);
    let tick1: HashMap<ActorId, PresenceState> =
        captured[1].presence_updates.iter().copied().collect();
    assert_eq!(tick1.get(&peer_a), Some(&PresenceState::Offline));
}

#[tokio::test]
async fn fetch_room_context_contract_fetches_chronological_slice() {
    let room_id = RoomId(Uuid::new_v4());
    let sender_id = ActorId(Uuid::new_v4());
    let before_old = MessageId(Uuid::new_v4());
    let before_new = MessageId(Uuid::new_v4());
    let target = MessageId(Uuid::new_v4());
    let after = MessageId(Uuid::new_v4());
    let codec = MatrixIdCodec::new("alkem.io").unwrap();

    let room_wire = codec.format_room(room_id);
    let sender_wire = codec.format_user(sender_id);
    let before_old_wire = codec.format_event(before_old);
    let before_new_wire = codec.format_event(before_new);
    let target_wire = codec.format_event(target);
    let after_wire = codec.format_event(after);

    let response_json = json!({
        "events_before": [
            {
                "event_id": before_new_wire,
                "type": "m.room.message",
                "sender": sender_wire,
                "origin_server_ts": 2000,
                "content": { "msgtype": "m.text", "body": "second" }
            },
            {
                "event_id": before_old_wire,
                "type": "m.room.message",
                "sender": sender_wire,
                "origin_server_ts": 1000,
                "content": { "msgtype": "m.text", "body": "first" }
            }
        ],
        "event": {
            "event_id": target_wire,
            "type": "m.room.message",
            "sender": sender_wire,
            "origin_server_ts": 3000,
            "content": { "msgtype": "m.text", "body": "target" }
        },
        "events_after": [
            {
                "event_id": after_wire,
                "type": "m.room.message",
                "sender": sender_wire,
                "origin_server_ts": 4000,
                "content": { "msgtype": "m.text", "body": "fourth" }
            }
        ],
        "start": "tok-start",
        "end": "tok-end"
    });

    let (base, recorded) = spawn_mock_server(move |_req| {
        (
            200,
            "application/json",
            serde_json::to_vec(&response_json).unwrap(),
        )
    })
    .await;

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-ctx".into())),
    );
    let ops = MessagingOps {
        http: &http,
        codec: &codec,
        my_actor_id: sender_id,
    };
    let page = ops.fetch_room_context(room_id, target, 20).await.unwrap();

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 1);
    assert_eq!(reqs[0].method, "GET");
    assert_eq!(reqs[0].auth.as_deref(), Some("Bearer tok-ctx"));
    assert!(
        reqs[0].path.contains("/_matrix/client/v3/rooms/")
            && reqs[0].path.contains("/context/")
            && reqs[0].path.ends_with("?limit=20"),
        "unexpected path: {}",
        reqs[0].path
    );
    let encoded_room =
        url::form_urlencoded::byte_serialize(room_wire.as_bytes()).collect::<String>();
    let encoded_event =
        url::form_urlencoded::byte_serialize(target_wire.as_bytes()).collect::<String>();
    assert_eq!(
        reqs[0].path,
        format!("/_matrix/client/v3/rooms/{encoded_room}/context/{encoded_event}?limit=20")
    );

    assert!(page.target_event_found);
    assert_eq!(page.start_token.as_deref(), Some("tok-start"));
    assert_eq!(page.end_token.as_deref(), Some("tok-end"));
    let ids: Vec<MessageId> = page.items.iter().map(|i| i.id).collect();
    assert_eq!(ids, vec![before_old, before_new, target, after]);
}

#[tokio::test]
async fn room_interest_subscription_adds_room_subscriptions_and_tags_room_kind() {
    let dir = tempfile::tempdir().unwrap();
    let me = ActorId(Uuid::new_v4());
    let comments_room = RoomId(Uuid::new_v4());
    let comment_event = MessageId(Uuid::new_v4());
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let comments_room_wire = codec.format_room(comments_room);
    let me_wire = codec.format_user(me);
    let event_wire = codec.format_event(comment_event);

    let sync_bodies = Arc::new(Mutex::new(Vec::<Value>::new()));
    let sync_bodies_srv = sync_bodies.clone();
    let room_wire_srv = comments_room_wire.clone();

    let (base, _recorded) = spawn_mock_server(move |req| {
        if req
            .path
            .starts_with("/_matrix/client/unstable/org.matrix.simplified_msc3575/sync")
        {
            let body: Value = serde_json::from_str(&req.body).unwrap_or(Value::Null);
            sync_bodies_srv.lock().unwrap().push(body.clone());
            let has_sub = body
                .pointer(&format!("/room_subscriptions/{room_wire_srv}"))
                .is_some();
            let rooms = if has_sub {
                json!({
                    room_wire_srv.clone(): {
                        "name": "Post Comments",
                        "timeline": [
                            {
                                "event_id": event_wire.clone(),
                                "type": "m.room.message",
                                "sender": me_wire.clone(),
                                "origin_server_ts": 5000,
                                "content": { "msgtype": "m.text", "body": "Nice proposal!" }
                            }
                        ]
                    }
                })
            } else {
                json!({})
            };
            let resp = json!({
                "pos": if has_sub { "pos-2" } else { "pos-1" },
                "lists": {
                    "direct_messages": { "count": 0, "ops": [] },
                    "group_conversations": { "count": 0, "ops": [] }
                },
                "rooms": rooms
            });
            return (200, "application/json", serde_json::to_vec(&resp).unwrap());
        }
        (200, "application/json", b"{}".to_vec())
    })
    .await;

    let session = AuthSession {
        homeserver_url: base.clone(),
        graphql_url: base.join("/graphql").unwrap(),
        server_name: "alkem.io".into(),
        actor_id: me,
        matrix_user_id: codec.format_user(me),
        device_id: DeviceId("dev-interest".into()),
        access_token: "tok-interest".into(),
        refresh_token: None,
        expires_at_unix_secs: None,
    };
    let adapter = MatrixAdapter::connect(
        &session,
        dir.path(),
        reqwest::Client::new(),
        Arc::new(StaticToken("tok-interest".into())),
    )
    .await
    .unwrap();

    adapter.acquire_room_interest(comments_room, RoomKind::Comments);

    let (stop_tx, stop_rx) = watch::channel(false);
    let projected = Arc::new(Mutex::new(Vec::new()));
    let projected_cb = projected.clone();
    let stop_tx_cb = stop_tx.clone();
    let exit = adapter
        .run_sliding_sync_loop(
            stop_rx,
            |_| {},
            move |batch| {
                let projected_cb = projected_cb.clone();
                let stop_tx_cb = stop_tx_cb.clone();
                async move {
                    projected_cb.lock().unwrap().extend(batch.rooms);
                    let _ = stop_tx_cb.send(true);
                }
            },
        )
        .await;
    assert_eq!(exit, alkemio_matrix::SlidingSyncExit::Shutdown);

    {
        let bodies = sync_bodies.lock().unwrap();
        assert!(!bodies.is_empty());
        assert_eq!(
            bodies[0]["room_subscriptions"][&comments_room_wire]["timeline_limit"],
            json!(20)
        );
    }

    {
        let rooms = projected.lock().unwrap();
        let comment_summary = rooms
            .iter()
            .find(|r| r.id == comments_room)
            .expect("subscribed comments room projected");
        assert_eq!(comment_summary.kind, RoomKind::Comments);
        assert!(!comment_summary.kind.is_conversation());
    }

    adapter.release_room_interest(comments_room);
    assert!(adapter.subscribed_room_interests().is_empty());
}
