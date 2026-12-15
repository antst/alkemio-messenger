use std::sync::{Arc, Mutex};

use amsg_auth::TokenProvider;
use amsg_domain::{
    ActorId, DeviceId, DomainResult, MatrixIdCodec, MediaVariant, Mentions, MessageBody, MessageId,
    RoomId,
};
use amsg_matrix::calls::CallOps;
use amsg_matrix::http::MatrixHttp;
use amsg_matrix::media::MediaOps;
use amsg_matrix::messaging::MessagingOps;
use amsg_matrix::rooms::RoomOps;
use amsg_matrix::search::SearchOps;
use async_trait::async_trait;
use serde_json::{Value, json};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use url::Url;
use uuid::Uuid;

struct StaticToken(String);

#[async_trait]
impl TokenProvider for StaticToken {
    async fn access_token(&self) -> DomainResult<String> {
        Ok(self.0.clone())
    }
    async fn force_refresh(&self) -> DomainResult<String> {
        Ok(self.0.clone())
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
                let header = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: {ct}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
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
async fn media_download_uses_bearer_header_never_query_token() {
    let (base, recorded) =
        spawn_mock_server(|_req| (200, "image/png", b"png-bytes".to_vec())).await;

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

    let media_uuid = Uuid::new_v4();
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
    assert_eq!(reqs[0].auth.as_deref(), Some("Bearer tok-123"));
    assert!(!reqs[0].path.contains("access_token"));
    assert!(
        reqs[0]
            .path
            .contains("/_matrix/client/v1/media/thumbnail/alkem.io/")
    );
    assert!(reqs[0].path.contains("width=320&height=240&method=scale"));
}

#[tokio::test]
async fn send_threaded_reply_uses_explicit_txn_id_and_strict_schema() {
    let returned_event = MessageId(Uuid::new_v4());
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let returned_str = codec.format_event(returned_event);

    let (base, recorded) = spawn_mock_server(move |_req| {
        let body = serde_json::to_vec(&json!({ "event_id": returned_str })).unwrap();
        (200, "application/json", body)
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

    let room_id = RoomId(Uuid::new_v4());
    let root_id = MessageId(Uuid::new_v4());
    let txn_id = Uuid::new_v4();

    let sent = ops
        .send_text(
            room_id,
            txn_id,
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
    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs[0].method, "PUT");
    assert!(
        reqs[0]
            .path
            .ends_with(&format!("/send/m.room.message/{txn_id}"))
    );
    let payload: Value = serde_json::from_str(&reqs[0].body).unwrap();
    assert_eq!(payload["m.relates_to"]["rel_type"], "m.thread");
    assert_eq!(
        payload["m.relates_to"]["event_id"],
        codec.format_event(root_id)
    );
    assert_eq!(payload["m.relates_to"]["is_falling_back"], true);
}

#[tokio::test]
async fn search_and_room_creation_follow_strict_server_go_rules() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let created_room = RoomId(Uuid::new_v4());
    let created_room_str = codec.format_room(created_room);

    let (base, recorded) = spawn_mock_server(move |req| {
        if req.path.contains("/createRoom") {
            let body = serde_json::to_vec(&json!({ "room_id": created_room_str })).unwrap();
            (200, "application/json", body)
        } else {
            let body = serde_json::to_vec(&json!({
                "search_categories": {
                    "room_events": {
                        "count": 0,
                        "results": []
                    }
                }
            }))
            .unwrap();
            (200, "application/json", body)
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
    // Invalid short group name must fail locally before hitting network.
    assert!(
        room_ops
            .create_group(Some("ab"), None, &[ActorId(Uuid::new_v4())], None)
            .await
            .is_err()
    );
    let created = room_ops
        .create_group(
            Some("Core Team"),
            Some("Daily chat"),
            &[ActorId(Uuid::new_v4())],
            None,
        )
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
    assert_eq!(res.approximate_count, 0);

    let reqs = recorded.lock().unwrap();
    let search_body: Value = serde_json::from_str(&reqs[1].body).unwrap();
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
async fn matrix_rtc_livekit_call_join_heartbeat_leave_flow() {
    let codec = MatrixIdCodec::new("alkem.io").unwrap();
    let base_holder: Arc<Mutex<Option<String>>> = Arc::new(Mutex::new(None));
    let base_for_handler = base_holder.clone();

    let (base, recorded) = spawn_mock_server(move |req| {
        let base_url = base_for_handler.lock().unwrap().clone().unwrap();
        if req.path.contains("/rtc/transports") {
            let body = serde_json::to_vec(&json!({
                "rtc_transports": [{
                    "type": "livekit",
                    "livekit_service_url": base_url
                }]
            }))
            .unwrap();
            (200, "application/json", body)
        } else if req.path.contains("/openid/request_token") {
            let body = serde_json::to_vec(&json!({
                "access_token": "oid-tok",
                "token_type": "Bearer",
                "matrix_server_name": "alkem.io",
                "expires_in": 3600
            }))
            .unwrap();
            (200, "application/json", body)
        } else if req.path.contains("/sfu/get") {
            let body = serde_json::to_vec(&json!({
                "url": "wss://livekit.alkem.io",
                "jwt": "lk-jwt-token"
            }))
            .unwrap();
            (200, "application/json", body)
        } else if req.path.contains("/delayed_event/") {
            let body = serde_json::to_vec(&json!({
                "delay_id": "delay-99"
            }))
            .unwrap();
            (200, "application/json", body)
        } else {
            (200, "application/json", b"{}".to_vec())
        }
    })
    .await;
    *base_holder.lock().unwrap() = Some(base.to_string());

    let http = MatrixHttp::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("tok-call".into())),
    );
    let device = DeviceId("dev-call-1".into());
    let calls = CallOps {
        http: &http,
        codec: &codec,
        my_actor_id: ActorId(Uuid::new_v4()),
        device_id: &device,
    };

    let room_id = RoomId(Uuid::new_v4());
    let creds = calls.join_call(room_id, "call-1").await.unwrap();
    assert_eq!(creds.livekit_url, "wss://livekit.alkem.io");
    assert_eq!(creds.jwt, "lk-jwt-token");
    assert_eq!(creds.delayed_leave_id.as_deref(), Some("delay-99"));

    calls.heartbeat_delayed_leave("delay-99").await.unwrap();
    calls.leave_call(&creds).await.unwrap();

    let paths: Vec<String> = recorded
        .lock()
        .unwrap()
        .iter()
        .map(|r| r.path.clone())
        .collect();
    assert!(paths.iter().any(|p| p.contains("/rtc/transports")));
    assert!(paths.iter().any(|p| p.contains("/sfu/get")));
    assert!(
        paths
            .iter()
            .any(|p| p.contains("/delayed_events/delay-99/restart"))
    );
    assert!(
        paths
            .iter()
            .any(|p| p.contains("/delayed_events/delay-99/send"))
    );
}
