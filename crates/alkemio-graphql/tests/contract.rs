use std::sync::{Arc, Mutex};

use alkemio_auth::TokenProvider;
use alkemio_domain::{DomainError, DomainResult, PushTransport, RoomId};
use alkemio_graphql::AlkemioGraphqlClient;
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
    async fn refresh_rejected(&self, _rejected_token: &str) -> DomainResult<String> {
        Ok(self.0.clone())
    }
}

#[derive(Debug, Clone)]
struct Recorded {
    auth: Option<String>,
    body: String,
}

async fn mock_gql<F>(handler: F) -> (Url, Arc<Mutex<Vec<Recorded>>>)
where
    F: Fn(&Recorded) -> (u16, Value) + Send + Sync + 'static,
{
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let recorded = Arc::new(Mutex::new(Vec::new()));
    let rec_clone = recorded.clone();
    let handler = Arc::new(handler);

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let rec = rec_clone.clone();
            let handler = handler.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 32 * 1024];
                let Ok(n) = socket.read(&mut buf).await else {
                    return;
                };
                let raw = String::from_utf8_lossy(&buf[..n]);
                let Some((head, body_part)) = raw.split_once("\r\n\r\n") else {
                    return;
                };
                let mut auth = None;
                let mut content_len = 0usize;
                for line in head.lines().skip(1) {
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
                    let Ok(m) = socket.read(&mut buf).await else {
                        break;
                    };
                    if m == 0 {
                        break;
                    }
                    body.push_str(&String::from_utf8_lossy(&buf[..m]));
                }
                let entry = Recorded { auth, body };
                rec.lock().unwrap().push(entry.clone());
                let (status, val) = handler(&entry);
                let resp_bytes = serde_json::to_vec(&val).unwrap();
                let header = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    resp_bytes.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&resp_bytes).await;
            });
        }
    });

    (
        Url::parse(&format!("http://{addr}/graphql")).unwrap(),
        recorded,
    )
}

#[tokio::test]
async fn graphql_client_sends_bearer_and_maps_viewer_push_and_room_can() {
    let actor_uuid = Uuid::new_v4();
    let sub_uuid = Uuid::new_v4();
    let room_uuid = Uuid::new_v4();

    let (url, recorded) = mock_gql(move |req| {
        let parsed: Value = serde_json::from_str(&req.body).unwrap();
        let query = parsed["query"].as_str().unwrap();
        if query.contains("AlkemioViewer") {
            (
                200,
                json!({
                    "data": {
                        "viewer": {
                            "actor": { "id": actor_uuid },
                            "matrix": { "userId": format!("@{actor_uuid}:alkem.io") },
                            "unread": { "notifications": 7 },
                            "secondFactorRequirement": { "covered": true, "satisfied": true }
                        }
                    }
                }),
            )
        } else if query.contains("AlkemioSubscribePush") {
            assert_eq!(parsed["variables"]["transport"], "apns");
            assert_eq!(parsed["variables"]["endpoint"], "apns-hex-token");
            (
                200,
                json!({
                    "data": {
                        "subscribePush": {
                            "id": sub_uuid,
                            "transport": "apns",
                            "status": "active",
                            "userAgent": "alkemio-macos/0.1"
                        }
                    }
                }),
            )
        } else if query.contains("AlkemioPushSubscriptions") {
            (
                200,
                json!({
                    "data": {
                        "viewer": {
                            "pushSubscriptions": [{
                                "id": sub_uuid,
                                "transport": "apns",
                                "status": "active",
                                "userAgent": "alkemio-macos/0.1"
                            }]
                        }
                    }
                }),
            )
        } else if query.contains("AlkemioRoomCan") {
            (
                200,
                json!({
                    "data": {
                        "node": {
                            "can": {
                                "createMessage": true,
                                "react": true,
                                "deleteAny": false
                            }
                        }
                    }
                }),
            )
        } else {
            (200, json!({ "data": { "resetPushBadgeCount": true } }))
        }
    })
    .await;

    let client = AlkemioGraphqlClient::new(
        reqwest::Client::new(),
        url,
        Arc::new(StaticToken("gql-jwt-1".into())),
    );

    let viewer = client.viewer().await.unwrap();
    assert_eq!(viewer.actor_id.0, actor_uuid);
    assert_eq!(viewer.unread_notifications, 7);
    assert!(!viewer.second_factor_required);

    let sub = client
        .subscribe_push(
            PushTransport::Apns,
            "apns-hex-token",
            Some("alkemio-macos/0.1"),
        )
        .await
        .unwrap();
    assert_eq!(sub.id, sub_uuid.to_string());
    assert_eq!(sub.transport, "apns");

    let listed = client.list_push_subscriptions().await.unwrap();
    assert_eq!(listed.len(), 1);
    assert_eq!(listed[0].id, sub_uuid.to_string());
    assert_eq!(listed[0].user_agent.as_deref(), Some("alkemio-macos/0.1"));

    let can = client.room_capabilities(RoomId(room_uuid)).await.unwrap();
    assert!(can.can_send_message);
    assert!(can.can_react);
    assert!(!can.can_delete_any);

    assert!(client.reset_push_badge_count().await.unwrap());

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 5);
    assert!(
        reqs.iter()
            .all(|r| r.auth.as_deref() == Some("Bearer gql-jwt-1"))
    );
}

#[tokio::test]
async fn graphql_403_maps_to_second_factor_required() {
    let (url, _) = mock_gql(|_| (403, json!({ "error": "SECOND_FACTOR_REQUIRED" }))).await;
    let client = AlkemioGraphqlClient::new(
        reqwest::Client::new(),
        url,
        Arc::new(StaticToken("gql-jwt-2".into())),
    );

    let err = client.viewer().await.unwrap_err();
    assert!(matches!(err, DomainError::SecondFactorRequired));
}

struct RotatingToken;

#[async_trait]
impl TokenProvider for RotatingToken {
    async fn access_token(&self) -> alkemio_domain::DomainResult<String> {
        Ok("stale-gql-jwt".into())
    }

    async fn refresh_rejected(&self, rejected: &str) -> alkemio_domain::DomainResult<String> {
        assert_eq!(rejected, "stale-gql-jwt");
        Ok("fresh-gql-jwt".into())
    }
}

#[tokio::test]
async fn graphql_401_retries_once_via_token_provider_refresh_rejected() {
    let sub_uuid = Uuid::new_v4();
    let (url, recorded) = mock_gql(|req| {
        if req.auth.as_deref() == Some("Bearer stale-gql-jwt") {
            (401, json!({ "error": "unauthorized" }))
        } else {
            (200, json!({ "data": { "unsubscribePush": true } }))
        }
    })
    .await;

    let client = AlkemioGraphqlClient::new(reqwest::Client::new(), url, Arc::new(RotatingToken));
    assert!(client.unsubscribe_push(sub_uuid).await.unwrap());

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 2);
    assert_eq!(reqs[0].auth.as_deref(), Some("Bearer stale-gql-jwt"));
    assert_eq!(reqs[1].auth.as_deref(), Some("Bearer fresh-gql-jwt"));
}
