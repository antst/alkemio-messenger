use std::sync::{Arc, Mutex};

use alkemio_auth::TokenProvider;
use alkemio_domain::{
    ActorId, ActorKind, AgentKind, DomainError, DomainResult, PushTransport, RoomId,
    UpdateActorProfileInput,
};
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

#[tokio::test]
async fn graphql_actor_profile_reads_user_agent_not_found_and_updates_actor() {
    let user_id = Uuid::new_v4();
    let agent_id = Uuid::new_v4();
    let missing_id = Uuid::new_v4();
    let avatar_id = Uuid::new_v4();
    let link_id = Uuid::new_v4();

    let (url, recorded) = mock_gql(move |req| {
        let body_json: Value = serde_json::from_str(&req.body).unwrap_or_default();
        let query = body_json["query"].as_str().unwrap_or("");
        let id = body_json["variables"]["id"].as_str().unwrap_or("");
        if query.contains("AlkemioActorProfile") {
            if id == user_id.to_string() {
                (
                    200,
                    json!({
                        "data": {
                            "node": {
                                "__typename": "User",
                                "id": user_id,
                                "actorType": "user",
                                "handle": "ada",
                                "about": {
                                    "displayName": "Ada Lovelace",
                                    "tagline": "Analytical Engine",
                                    "description": "Building Alkemio",
                                    "location": { "city": "London", "country": "UK" },
                                    "facets": [
                                        {
                                            "namespace": "profile",
                                            "name": "avatar",
                                            "value": { "file_id": avatar_id }
                                        }
                                    ]
                                },
                                "can": {
                                    "read": true,
                                    "update": true,
                                    "delete": false,
                                    "message": true,
                                    "invite": false
                                },
                                "firstName": "Ada",
                                "lastName": "Lovelace",
                                "email": "ada@alkem.io",
                                "phone": null,
                                "skills": ["Rust", "Swift"],
                                "keywords": ["Messaging"],
                                "links": [{
                                    "id": link_id,
                                    "role": "website",
                                    "uri": "https://alkem.io",
                                    "title": "Alkemio",
                                    "description": null,
                                    "sortOrder": 0
                                }]
                            }
                        }
                    }),
                )
            } else if id == agent_id.to_string() {
                (
                    200,
                    json!({
                        "data": {
                            "node": {
                                "__typename": "Agent",
                                "id": agent_id,
                                "actorType": "agent",
                                "handle": "helper-vc",
                                "about": {
                                    "displayName": "Helper VC",
                                    "tagline": "Virtual Contributor",
                                    "description": "Assists in spaces",
                                    "location": null,
                                    "facets": []
                                },
                                "can": {
                                    "read": true,
                                    "update": false,
                                    "delete": false,
                                    "message": true,
                                    "invite": false
                                },
                                "kind": "VC",
                                "knowledgeDescription": "Space docs",
                                "keywords": ["AI"],
                                "links": []
                            }
                        }
                    }),
                )
            } else {
                (200, json!({ "data": { "node": null } }))
            }
        } else if query.contains("AlkemioUpdateActor") {
            let vars = &body_json["variables"];
            assert_eq!(vars["id"].as_str(), Some(user_id.to_string().as_str()));
            assert_eq!(vars["about"]["displayName"].as_str(), Some("Ada L."));
            assert!(vars["about"].get("location").is_none());
            assert_eq!(vars["fields"]["firstName"].as_str(), Some("Ada"));
            assert!(vars["fields"].get("phone").is_none());
            assert!(vars["handle"].is_null());
            (
                200,
                json!({
                    "data": {
                        "updateActor": {
                            "__typename": "User",
                            "id": user_id,
                            "actorType": "user",
                            "handle": "ada",
                            "about": {
                                "displayName": "Ada L.",
                                "tagline": "Updated",
                                "description": "Building Alkemio",
                                "location": { "city": "Utrecht", "country": "NL" },
                                "facets": []
                            },
                            "can": {
                                "read": true,
                                "update": true,
                                "delete": false,
                                "message": true,
                                "invite": false
                            },
                            "firstName": "Ada",
                            "lastName": "Lovelace",
                            "email": "ada@alkem.io",
                            "phone": null,
                            "skills": [],
                            "keywords": [],
                            "links": []
                        }
                    }
                }),
            )
        } else {
            (404, json!({}))
        }
    })
    .await;

    let client = AlkemioGraphqlClient::new(
        reqwest::Client::new(),
        url,
        Arc::new(StaticToken("gql-jwt-profile".into())),
    );

    let user = client.actor_profile(ActorId(user_id)).await.unwrap();
    assert_eq!(user.kind, ActorKind::User);
    assert_eq!(user.handle.as_deref(), Some("ada"));
    assert_eq!(user.display_name.as_deref(), Some("Ada Lovelace"));
    assert_eq!(user.avatar_file_id, Some(avatar_id));
    assert_eq!(
        user.location.as_ref().and_then(|l| l.display_string()),
        Some("London, UK".to_string())
    );
    assert_eq!(user.email.as_deref(), Some("ada@alkem.io"));
    assert!(user.phone.is_none());
    assert!(user.can.update);
    assert_eq!(user.links.len(), 1);
    assert_eq!(user.skills, vec!["Rust", "Swift"]);

    let agent = client.actor_profile(ActorId(agent_id)).await.unwrap();
    assert_eq!(agent.kind, ActorKind::Agent);
    assert_eq!(agent.agent_kind, Some(AgentKind::Vc));
    assert_eq!(agent.knowledge_description.as_deref(), Some("Space docs"));
    assert!(!agent.can.update);

    let missing = client.actor_profile(ActorId(missing_id)).await.unwrap_err();
    assert!(matches!(missing, DomainError::NotFound(_)));

    let empty_err = client
        .update_actor_profile(ActorId(user_id), &UpdateActorProfileInput::default())
        .await
        .unwrap_err();
    assert!(matches!(empty_err, DomainError::InvalidConfig(_)));

    let updated = client
        .update_actor_profile(
            ActorId(user_id),
            &UpdateActorProfileInput {
                display_name: Some("Ada L.".into()),
                tagline: Some("Updated".into()),
                first_name: Some("Ada".into()),
                ..UpdateActorProfileInput::default()
            },
        )
        .await
        .unwrap();
    assert_eq!(updated.display_name.as_deref(), Some("Ada L."));
    assert_eq!(updated.tagline.as_deref(), Some("Updated"));

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 4);
    assert!(
        reqs.iter()
            .all(|r| r.auth.as_deref() == Some("Bearer gql-jwt-profile"))
    );
}

#[tokio::test]
async fn notifications_list_resolve_refs_and_mark_read_contracts() {
    let notif_id = Uuid::new_v4();
    let actor_id = Uuid::new_v4();
    let space_id = Uuid::new_v4();

    let (base, recorded) = mock_gql(move |req| {
        let v: serde_json::Value = serde_json::from_str(&req.body).unwrap();
        let q = v["query"].as_str().unwrap_or("");
        if q.contains("AlkemioNotifications") {
            (
                200,
                json!({
                    "data": {
                        "notifications": {
                            "totalCount": 1,
                            "pageInfo": { "hasNextPage": false, "endCursor": "cur-1" },
                            "edges": [{
                                "cursor": "cur-1",
                                "node": {
                                    "id": notif_id.to_string(),
                                    "type": "space_post_created",
                                    "category": "SPACES",
                                    "payload": {
                                        "refs": {
                                            "actors": [actor_id.to_string()],
                                            "spaces": [space_id.to_string()]
                                        }
                                    },
                                    "state": "UNREAD",
                                    "createdAt": "2026-12-19T12:00:00Z",
                                    "readAt": null,
                                    "messageText": "Published Q1 roadmap",
                                    "messageMediaKind": null
                                }
                            }]
                        }
                    }
                }),
            )
        } else if q.contains("AlkemioResolveRefs") {
            (
                200,
                json!({
                    "data": {
                        "readMeta": [
                            { "id": actor_id.to_string(), "meta": { "displayName": "Maya Lin" } },
                            { "id": space_id.to_string(), "meta": { "displayName": "Climate Lab" } }
                        ],
                        "n0": { "__typename": "User", "url": "/user/maya-lin" },
                        "n1": { "__typename": "Space", "url": "/hub/climate-lab", "about": { "displayName": "Climate Lab" } }
                    }
                }),
            )
        } else if q.contains("AlkemioMarkNotificationsRead") {
            (
                200,
                json!({
                    "data": {
                        "markNotifications": {
                            "unread": { "notifications": 0 }
                        }
                    }
                }),
            )
        } else {
            (400, json!({"errors":[{"message":"unexpected query"}]}))
        }
    })
    .await;

    let client = AlkemioGraphqlClient::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("gql-jwt-notifs".into())),
    );

    let page = client.list_notifications(20, None).await.unwrap();
    assert_eq!(page.total_count, 1);
    assert!(!page.has_next_page);
    assert_eq!(page.items.len(), 1);
    assert_eq!(page.items[0].id, notif_id);
    assert_eq!(page.items[0].kind, "space_post_created");
    assert_eq!(
        page.items[0].message_text.as_deref(),
        Some("Published Q1 roadmap")
    );

    let refs = client
        .resolve_notification_refs(&[actor_id, space_id])
        .await
        .unwrap();
    assert_eq!(
        refs.get(&actor_id).and_then(|r| r.display_name.as_deref()),
        Some("Maya Lin")
    );
    assert_eq!(
        refs.get(&space_id).and_then(|r| r.url.as_deref()),
        Some("/hub/climate-lab")
    );

    let remaining = client.mark_notifications_read(&[notif_id]).await.unwrap();
    assert_eq!(remaining, 0);

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 3);
    assert!(
        reqs.iter()
            .all(|r| r.auth.as_deref() == Some("Bearer gql-jwt-notifs"))
    );
}

#[tokio::test]
async fn graphql_resolve_notification_refs_tolerates_partial_errors_and_chunks_over_40_ids() {
    let ids: Vec<Uuid> = (0..45).map(|_| Uuid::new_v4()).collect();
    let forbidden_id = ids[1];
    let last_id = ids[44];

    let (base, recorded) = mock_gql(move |req| {
        let body: Value = serde_json::from_str(&req.body).unwrap_or_default();
        let batch_ids: Vec<String> = body["variables"]["ids"]
            .as_array()
            .cloned()
            .unwrap_or_default()
            .into_iter()
            .filter_map(|v| v.as_str().map(str::to_string))
            .collect();

        let mut data = serde_json::Map::new();
        let mut meta = Vec::new();
        let mut errors = Vec::new();
        for (idx, id_str) in batch_ids.iter().enumerate() {
            if id_str == &forbidden_id.to_string() {
                errors.push(json!({
                    "message": "forbidden",
                    "extensions": { "code": "FORBIDDEN" }
                }));
                data.insert(format!("n{idx}"), Value::Null);
            } else {
                meta.push(json!({
                    "id": id_str,
                    "meta": { "displayName": format!("Name-{id_str}") }
                }));
                data.insert(
                    format!("n{idx}"),
                    json!({ "__typename": "Space", "url": format!("/hub/{id_str}") }),
                );
            }
        }
        data.insert("readMeta".to_string(), Value::Array(meta));
        let mut payload = serde_json::Map::new();
        payload.insert("data".to_string(), Value::Object(data));
        if !errors.is_empty() {
            payload.insert("errors".to_string(), Value::Array(errors));
        }
        (200, Value::Object(payload))
    })
    .await;

    let client = AlkemioGraphqlClient::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("gql-jwt-partial".into())),
    );
    let resolved = client.resolve_notification_refs(&ids).await.unwrap();
    // 45 unique IDs -> 2 chunked batches (40 + 5), zero silent truncation!
    assert_eq!(recorded.lock().unwrap().len(), 2);
    // Forbidden node did not wipe out surviving names/URLs on the page.
    assert_eq!(
        resolved
            .get(&ids[0])
            .and_then(|r| r.display_name.as_deref()),
        Some(format!("Name-{}", ids[0]).as_str())
    );
    assert_eq!(
        resolved.get(&last_id).and_then(|r| r.url.as_deref()),
        Some(format!("/hub/{last_id}").as_str())
    );
    assert!(!resolved.contains_key(&forbidden_id));
}

#[tokio::test]
async fn graphql_notifications_accepts_null_total_count_matching_prod_alkemio() {
    let notif_id = Uuid::new_v4();
    let (base, _recorded) = mock_gql(move |_req| {
        (
            200,
            json!({
                "data": {
                    "notifications": {
                        "totalCount": null,
                        "pageInfo": { "hasNextPage": false, "endCursor": null },
                        "edges": [
                            {
                                "cursor": "c1",
                                "node": {
                                    "id": notif_id.to_string(),
                                    "type": "challenge_invite",
                                    "category": "INVITATION",
                                    "payload": null,
                                    "state": "UNREAD",
                                    "createdAt": "2026-12-20T09:00:00Z",
                                    "readAt": null,
                                    "messageText": null,
                                    "messageMediaKind": null
                                }
                            }
                        ]
                    }
                }
            }),
        )
    })
    .await;

    let client = AlkemioGraphqlClient::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("gql-jwt-null-count".into())),
    );
    let page = client.list_notifications(20, None).await.unwrap();
    assert_eq!(page.total_count, 0);
    assert!(!page.has_next_page);
    assert_eq!(page.items.len(), 1);
    assert_eq!(page.items[0].id, notif_id);
    assert!(page.items[0].payload.is_null());
}
