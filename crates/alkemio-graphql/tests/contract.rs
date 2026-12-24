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
    request_line: String,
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
                let request_line = head.lines().next().unwrap().into();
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
                let entry = Recorded {
                    request_line,
                    auth,
                    body,
                };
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
        } else if q.contains("AlkemioMarkNotificationsUnread") && q.contains("state: UNREAD") {
            (
                200,
                json!({
                    "data": {
                        "markNotifications": {
                            "unread": { "notifications": 1 }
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

    let after_unread = client.mark_notifications_unread(&[notif_id]).await.unwrap();
    assert_eq!(after_unread, 1);

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 4);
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
async fn graphql_resolve_notification_refs_resolves_yjs_documents_and_filters_non_yjs() {
    let memo_post_id = Uuid::new_v4();
    let memo_doc_id = Uuid::new_v4();
    let board_post_id = Uuid::new_v4();
    let board_doc_id = Uuid::new_v4();
    let standalone_doc_id = Uuid::new_v4();
    let wopi_post_id = Uuid::new_v4();
    let wopi_doc_id = Uuid::new_v4();
    let unreadable_post_id = Uuid::new_v4();

    let (base, recorded) = mock_gql(move |req| {
        assert_eq!(req.auth.as_deref(), Some("Bearer gql-jwt-docs"));
        let body: Value = serde_json::from_str(&req.body).unwrap_or_default();
        let query = body["query"].as_str().unwrap_or("");
        assert!(
            query.contains(
                "... on Document { id docType engine url docAbout: about { displayName } }"
            )
        );
        assert!(query.contains("... on DocumentContent { document { id docType engine url about { displayName } } }"));

        (
            200,
            json!({
                "data": {
                    "readMeta": [
                        { "id": memo_post_id.to_string(), "meta": { "displayName": "Q4 Strategy Memo" } },
                        { "id": board_post_id.to_string(), "meta": { "displayName": "System Map" } },
                        { "id": wopi_post_id.to_string(), "meta": { "displayName": "Budget Sheet" } },
                        { "id": unreadable_post_id.to_string(), "meta": { "displayName": "Private Callout" } }
                    ],
                    // Post-wrapped Memo: server-go returns Document.about = null and Document.url = null.
                    "n0": {
                        "__typename": "Post",
                        "url": "/hub/climate/collaboration/q4-strategy",
                        "about": { "displayName": "Q4 Strategy Memo" },
                        "content": {
                            "__typename": "DocumentContent",
                            "document": {
                                "id": memo_doc_id.to_string(),
                                "docType": "RICHTEXT",
                                "engine": "yjs",
                                "url": null,
                                "about": null
                            }
                        }
                    },
                    // Post-wrapped Whiteboard
                    "n1": {
                        "__typename": "Post",
                        "url": "/hub/climate/collaboration/system-map",
                        "about": { "displayName": "System Map" },
                        "content": {
                            "__typename": "DocumentContent",
                            "document": {
                                "id": board_doc_id.to_string(),
                                "docType": "EXCALIDRAW",
                                "engine": "yjs",
                                "url": null,
                                "about": null
                            }
                        }
                    },
                    // Standalone Document with own aliased docAbout & url (avoids GraphQL
                    // OverlappingFieldsCanBeMerged conflict between Document.about: About and
                    // Space.about / Post.about: About!)
                    "n2": {
                        "__typename": "Document",
                        "id": standalone_doc_id.to_string(),
                        "docType": "RICHTEXT",
                        "engine": "yjs",
                        "url": "/hub/climate/memos/standalone-notes",
                        "docAbout": { "displayName": "Standalone Notes" }
                    },
                    // WOPI / Office document MUST NOT resolve as a native Yjs target
                    "n3": {
                        "__typename": "Post",
                        "url": "/hub/climate/collaboration/budget-sheet",
                        "about": { "displayName": "Budget Sheet" },
                        "content": {
                            "__typename": "DocumentContent",
                            "document": {
                                "id": wopi_doc_id.to_string(),
                                "docType": "OFFICE_SHEET",
                                "engine": "wopi",
                                "url": null,
                                "about": null
                            }
                        }
                    },
                    // Unreadable content document returns content: null on server-go
                    "n4": {
                        "__typename": "Post",
                        "url": "/hub/climate/collaboration/private-callout",
                        "about": { "displayName": "Private Callout" },
                        "content": null
                    }
                }
            }),
        )
    })
    .await;

    let client = AlkemioGraphqlClient::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("gql-jwt-docs".into())),
    );
    let resolved = client
        .resolve_notification_refs(&[
            memo_post_id,
            board_post_id,
            standalone_doc_id,
            wopi_post_id,
            unreadable_post_id,
        ])
        .await
        .unwrap();

    assert_eq!(recorded.lock().unwrap().len(), 1);

    let memo = resolved[&memo_post_id].document.as_ref().expect("memo doc");
    assert_eq!(memo.id, alkemio_domain::DocumentId(memo_doc_id));
    assert_eq!(memo.kind, alkemio_domain::DocumentKind::Memo);
    assert_eq!(memo.title.as_deref(), Some("Q4 Strategy Memo"));
    assert_eq!(
        memo.url.as_deref(),
        Some("/hub/climate/collaboration/q4-strategy")
    );

    let board = resolved[&board_post_id]
        .document
        .as_ref()
        .expect("board doc");
    assert_eq!(board.id, alkemio_domain::DocumentId(board_doc_id));
    assert_eq!(board.kind, alkemio_domain::DocumentKind::Whiteboard);
    assert_eq!(board.title.as_deref(), Some("System Map"));
    assert_eq!(
        board.url.as_deref(),
        Some("/hub/climate/collaboration/system-map")
    );

    let standalone = resolved[&standalone_doc_id]
        .document
        .as_ref()
        .expect("standalone doc");
    assert_eq!(standalone.id, alkemio_domain::DocumentId(standalone_doc_id));
    assert_eq!(standalone.kind, alkemio_domain::DocumentKind::Memo);
    assert_eq!(standalone.title.as_deref(), Some("Standalone Notes"));
    assert_eq!(
        standalone.url.as_deref(),
        Some("/hub/climate/memos/standalone-notes")
    );

    let wopi = resolved[&wopi_post_id]
        .document
        .as_ref()
        .expect("wopi office doc now resolves natively");
    assert_eq!(wopi.id, alkemio_domain::DocumentId(wopi_doc_id));
    assert_eq!(wopi.kind, alkemio_domain::DocumentKind::OfficeSheet);
    assert_eq!(wopi.title.as_deref(), Some("Budget Sheet"));
    assert_eq!(
        resolved[&wopi_post_id].url.as_deref(),
        Some("/hub/climate/collaboration/budget-sheet")
    );
    assert!(resolved[&unreadable_post_id].document.is_none());
}

#[tokio::test]
async fn resolve_alkemio_link_and_document_target_handle_office_pdf_post_and_space() {
    let space_id = Uuid::new_v4();
    let post_id = Uuid::new_v4();
    let pdf_id = Uuid::new_v4();
    let room_id = Uuid::new_v4();

    let (base, recorded) = mock_gql(move |req| {
        let body: serde_json::Value = serde_json::from_str(&req.body).unwrap_or_default();
        let q = body.get("query").and_then(|v| v.as_str()).unwrap_or("");
        let vars = body.get("variables").cloned().unwrap_or_default();
        if q.contains("NativeResolveAlkemioLink") {
            let url = vars.get("url").and_then(|v| v.as_str()).unwrap_or("");
            if url == "/coastal/docs/report" {
                return (
                    200,
                    json!({
                        "data": {
                            "resolve": {
                                "remainder": [],
                                "state": "OK",
                                "space": { "id": space_id.to_string(), "about": { "displayName": "Coastal" } },
                                "node": {
                                    "__typename": "Post",
                                    "id": post_id.to_string(),
                                    "url": "/coastal/docs/report",
                                    "postAbout": { "displayName": "Coastal Report" },
                                    "room": { "id": room_id.to_string() },
                                    "content": {
                                        "__typename": "DocumentContent",
                                        "document": {
                                            "id": pdf_id.to_string(),
                                            "url": "/coastal/docs/report",
                                            "docType": "PDF",
                                            "engine": "file",
                                            "updatedAt": "2026-12-24T12:00:00Z",
                                            "draftExpiresAt": null,
                                            "about": { "displayName": null },
                                            "preview": null,
                                            "contentFile": {
                                                "id": Uuid::new_v4().to_string(),
                                                "url": "/api/files/pdf-123",
                                                "mime": "application/pdf",
                                                "size": 4096
                                            },
                                            "can": { "read": true, "edit": false, "rename": false, "delete": false, "share": true, "sign": false }
                                        }
                                    }
                                }
                            }
                        }
                    }),
                );
            }
            if url == "/coastal" {
                return (
                    200,
                    json!({
                        "data": {
                            "resolve": {
                                "remainder": [],
                                "state": "OK",
                                "space": null,
                                "node": {
                                    "__typename": "Space",
                                    "id": space_id.to_string(),
                                    "url": "/coastal",
                                    "spaceAbout": { "displayName": "Coastal" }
                                }
                            }
                        }
                    }),
                );
            }
            if url == "/coastal/unnamed" {
                return (
                    200,
                    json!({
                        "data": {
                            "resolve": {
                                "remainder": [],
                                "state": "OK",
                                "space": { "id": space_id.to_string(), "about": { "displayName": null } },
                                "node": {
                                    "__typename": "Post",
                                    "id": post_id.to_string(),
                                    "url": "/coastal/unnamed",
                                    "postAbout": { "displayName": null },
                                    "room": null,
                                    "content": null
                                }
                            }
                        }
                    }),
                );
            }
        }
        if q.contains("NativeResolveDocumentTarget") {
            return (
                200,
                json!({
                    "data": {
                        "node": {
                            "__typename": "Document",
                            "id": pdf_id.to_string(),
                            "url": "/coastal/docs/report",
                            "docType": "PDF",
                            "engine": "file",
                            "updatedAt": "2026-12-24T12:00:00Z",
                            "draftExpiresAt": null,
                            "about": { "displayName": "Coastal Report.pdf" },
                            "preview": null,
                            "contentFile": {
                                "id": Uuid::new_v4().to_string(),
                                "url": "/api/files/pdf-123",
                                "mime": "application/pdf",
                                "size": 4096
                            },
                            "can": { "read": true, "edit": false, "rename": false, "delete": false, "share": true, "sign": false }
                        }
                    }
                }),
            );
        }
        (200, json!({ "data": {} }))
    })
    .await;

    let client = AlkemioGraphqlClient::new(
        reqwest::Client::new(),
        base.clone(),
        Arc::new(StaticToken("gql-jwt-link".into())),
    );
    let pdf_link = client
        .resolve_alkemio_link("/coastal/docs/report")
        .await
        .unwrap()
        .expect("resolved PDF document link");
    match pdf_link {
        alkemio_domain::AlkemioLinkTarget::Document { target } => {
            assert_eq!(target.id, alkemio_domain::DocumentId(pdf_id));
            assert_eq!(target.kind, alkemio_domain::DocumentKind::Pdf);
            // Document.about.displayName is null, so it falls back to Post's postAbout.displayName.
            assert_eq!(target.title, "Coastal Report");
            assert_eq!(
                target.discussion_room_id,
                Some(alkemio_domain::RoomId(room_id))
            );
            assert!(
                target
                    .content_file_url
                    .as_deref()
                    .unwrap()
                    .ends_with("/api/files/pdf-123")
            );
        }
        other => panic!("expected Document target, got {other:?}"),
    }

    let space_link = client
        .resolve_alkemio_link("/coastal")
        .await
        .unwrap()
        .expect("resolved Space link");
    match space_link {
        alkemio_domain::AlkemioLinkTarget::Space {
            space_id: sid,
            title,
            ..
        } => {
            assert_eq!(sid, space_id);
            assert_eq!(title.as_deref(), Some("Coastal"));
        }
        other => panic!("expected Space target, got {other:?}"),
    }

    let unnamed_post = client
        .resolve_alkemio_link("/coastal/unnamed")
        .await
        .unwrap()
        .expect("resolved Post with null displayName");
    match unnamed_post {
        alkemio_domain::AlkemioLinkTarget::Post {
            space_id: sid,
            post_id: pid,
            title,
            ..
        } => {
            assert_eq!(sid, Some(space_id));
            assert_eq!(pid, post_id);
            assert!(title.is_none());
        }
        other => panic!("expected Post target, got {other:?}"),
    }

    let direct = client
        .resolve_document_target(alkemio_domain::DocumentId(pdf_id))
        .await
        .unwrap()
        .expect("resolved direct PDF target");
    assert_eq!(direct.kind, alkemio_domain::DocumentKind::Pdf);
    assert_eq!(direct.content_file_size, Some(4096));

    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 4);
    assert!(
        reqs.iter()
            .all(|r| r.auth.as_deref() == Some("Bearer gql-jwt-link"))
    );
    let r0: serde_json::Value = serde_json::from_str(&reqs[0].body).unwrap();
    assert!(r0["query"].as_str().unwrap().contains("postAbout: about"));
    assert!(r0["query"].as_str().unwrap().contains("spaceAbout: about"));
    assert_eq!(r0["variables"]["url"], "/coastal/docs/report");
    let r3: serde_json::Value = serde_json::from_str(&reqs[3].body).unwrap();
    assert!(
        r3["query"]
            .as_str()
            .unwrap()
            .contains("NativeResolveDocumentTarget")
    );
    assert_eq!(r3["variables"]["id"], pdf_id.to_string());
}

#[tokio::test]
async fn list_notifications_extracts_viewer_page_status_pending_invitations_and_tolerates_partial_error()
 {
    let notif_id = Uuid::new_v4();
    let req_id = Uuid::new_v4();
    let space_id = Uuid::new_v4();
    let call_num = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let call_num_srv = call_num.clone();
    let (base, recorded) = mock_gql(move |_req| {
        let idx = call_num_srv.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        if idx == 0 {
            (
                200,
                json!({
                    "data": {
                        "viewer": {
                            "pageStatus": {
                                "pendingInvitations": [{
                                    "id": req_id.to_string(),
                                    "space": { "id": space_id.to_string() },
                                    "availableEvents": ["accept", "cancel", "reject"]
                                }]
                            }
                        },
                        "notifications": {
                            "totalCount": 1,
                            "pageInfo": { "hasNextPage": false, "endCursor": null },
                            "edges": [{
                                "cursor": "c1",
                                "node": {
                                    "id": notif_id.to_string(),
                                    "type": "invitation_received",
                                    "category": "SPACE_MEMBER",
                                    "payload": { "refs": { "requests": [req_id.to_string()], "spaces": [space_id.to_string()] } },
                                    "state": "UNREAD",
                                    "createdAt": "2026-12-24T12:00:00Z",
                                    "readAt": null,
                                    "messageText": null,
                                    "messageMediaKind": null
                                }
                            }]
                        }
                    }
                }),
            )
        } else {
            // Fault-isolated `viewer.pageStatus.pendingInvitations` error MUST NOT fail Activity.
            (
                200,
                json!({
                    "data": {
                        "viewer": {
                            "pageStatus": {
                                "pendingInvitations": null
                            }
                        },
                        "notifications": {
                            "totalCount": 1,
                            "pageInfo": { "hasNextPage": false, "endCursor": null },
                            "edges": [{
                                "cursor": "c1",
                                "node": {
                                    "id": notif_id.to_string(),
                                    "type": "space_post_created",
                                    "category": "SPACES",
                                    "payload": { "refs": { "spaces": [space_id.to_string()] } },
                                    "state": "UNREAD",
                                    "createdAt": "2026-12-24T12:00:00Z",
                                    "readAt": null,
                                    "messageText": "Update",
                                    "messageMediaKind": null
                                }
                            }]
                        }
                    },
                    "errors": [{
                        "message": "temporary invitations backend unavailable",
                        "path": ["viewer", "pageStatus", "pendingInvitations"]
                    }]
                }),
            )
        }
    })
    .await;

    let client = AlkemioGraphqlClient::new(
        reqwest::Client::new(),
        base,
        Arc::new(StaticToken("gql-jwt-inv".into())),
    );
    let page = client.list_notifications(20, None).await.unwrap();
    assert_eq!(page.pending_invitations.len(), 1);
    assert_eq!(page.pending_invitations[0].id, req_id);
    assert_eq!(page.pending_invitations[0].space_id, Some(space_id));
    assert_eq!(
        alkemio_domain::resolve_invitation_verbs_from_events(
            &page.pending_invitations[0].available_events
        ),
        Some(("ACCEPT".into(), "REJECT".into()))
    );

    // Partial error on `viewer.pageStatus.pendingInvitations` degrades gracefully.
    let degraded = client.list_notifications(20, None).await.unwrap();
    assert_eq!(degraded.items.len(), 1);
    assert!(degraded.pending_invitations.is_empty());

    {
        let reqs = recorded.lock().unwrap();
        assert_eq!(reqs.len(), 2);
        for req in reqs.iter() {
            assert_eq!(req.auth.as_deref(), Some("Bearer gql-jwt-inv"));
            let body: serde_json::Value = serde_json::from_str(&req.body).unwrap();
            let q = body["query"].as_str().unwrap();
            assert!(q.contains("pageStatus"));
            assert!(q.contains("pendingInvitations"));
            assert_eq!(body["variables"]["first"], 20);
        }
    }

    // Cross-origin PDF URL must be rejected before any network call.
    let err = client
        .download_document_pdf_file("https://evil.example/api/files/123")
        .await
        .unwrap_err();
    assert!(matches!(err, alkemio_domain::DomainError::Protocol(_)));
}

#[tokio::test]
async fn download_document_pdf_file_uses_bearer_only_validates_pdf_and_maps_422_to_protocol() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = Url::parse(&format!(
        "http://{}/graphql",
        listener.local_addr().unwrap()
    ))
    .unwrap();
    let server = tokio::spawn(async move {
        for (status, mime, body) in [
            ("200 OK", "application/pdf", "%PDF-1.7\ncontent"),
            ("200 OK", "text/plain", "%PDF-1.7"),
            ("200 OK", "application/pdf", "not-a-pdf"),
            ("422 Unprocessable Entity", "application/json", "{}"),
        ] {
            let (mut socket, _) = listener.accept().await.unwrap();
            let mut request = Vec::new();
            let mut buf = [0; 1024];
            while !request.ends_with(b"\r\n\r\n") {
                let count = socket.read(&mut buf).await.unwrap();
                assert!(count > 0);
                request.extend_from_slice(&buf[..count]);
            }
            let request = String::from_utf8(request).unwrap();
            let req_line = request.lines().next().unwrap();
            assert_eq!(req_line, "GET /api/files/pdf-file-99 HTTP/1.1");
            assert!(!req_line.contains("access_token"));
            assert!(
                request
                    .lines()
                    .any(|line| line.split_once(": ").is_some_and(|(key, value)| {
                        key.eq_ignore_ascii_case("authorization")
                            && value == "Bearer pdf-file-token"
                    }))
            );
            let response = format!(
                "HTTP/1.1 {status}\r\nContent-Type: {mime}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len(),
            );
            socket.write_all(response.as_bytes()).await.unwrap();
        }
    });
    let client = AlkemioGraphqlClient::new(
        reqwest::Client::new(),
        url,
        Arc::new(StaticToken("pdf-file-token".into())),
    );
    assert_eq!(
        client
            .download_document_pdf_file("/api/files/pdf-file-99")
            .await
            .unwrap(),
        b"%PDF-1.7\ncontent"
    );
    assert!(matches!(
        client
            .download_document_pdf_file("/api/files/pdf-file-99")
            .await,
        Err(DomainError::Protocol(_))
    ));
    assert!(matches!(
        client
            .download_document_pdf_file("/api/files/pdf-file-99")
            .await,
        Err(DomainError::Protocol(_))
    ));
    // Uploaded PDF 422 must map to Protocol, NOT MemoPdfTooLarge.
    assert!(matches!(
        client
            .download_document_pdf_file("/api/files/pdf-file-99")
            .await,
        Err(DomainError::Protocol(_))
    ));
    server.await.unwrap();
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

#[tokio::test]
async fn graphql_avatar_upload_detach_and_account_privacy_settings_contracts() {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let me = ActorId(Uuid::new_v4());
    let uploaded_file_id = Uuid::new_v4();

    let board_id = Uuid::from_u128(55);
    type PutRecord = (
        String,
        Option<String>,
        Option<String>,
        Option<String>,
        Vec<u8>,
    );
    let put_reqs: Arc<Mutex<Vec<PutRecord>>> = Arc::new(Mutex::new(Vec::new()));
    let put_reqs_srv = put_reqs.clone();

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let srv = tokio::spawn(async move {
        loop {
            let Ok((mut sock, _)) = listener.accept().await else {
                break;
            };
            let put_c = put_reqs_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 32768];
                let n = sock.read(&mut buf).await.unwrap_or(0);
                let raw = &buf[..n];
                let sep = raw.windows(4).position(|w| w == b"\r\n\r\n").unwrap_or(n);
                let head_str = String::from_utf8_lossy(&raw[..sep]);
                let body_bytes = if sep + 4 <= n { &raw[sep + 4..] } else { &[] };

                let first_line = head_str.lines().next().unwrap_or("");
                let mut parts = first_line.split_whitespace();
                let method = parts.next().unwrap_or("");
                let path = parts.next().unwrap_or("");

                let find_hdr = |name: &str| -> Option<String> {
                    head_str.lines().skip(1).find_map(|line| {
                        let (k, v) = line.split_once(':')?;
                        if k.trim().eq_ignore_ascii_case(name) {
                            Some(v.trim().to_string())
                        } else {
                            None
                        }
                    })
                };

                let (status, resp_json) = if method == "PUT" && path.starts_with("/api/storage/") {
                    put_c.lock().unwrap().push((
                        path.to_owned(),
                        find_hdr("authorization"),
                        find_hdr("content-type"),
                        find_hdr("content-disposition"),
                        body_bytes.to_vec(),
                    ));
                    (
                        "201 Created",
                        json!({
                            "id": uploaded_file_id.to_string(),
                            "mime": "image/png",
                            "size": body_bytes.len(),
                            "reused": false
                        }),
                    )
                } else {
                    let json_body: Value = serde_json::from_slice(body_bytes).unwrap_or_default();
                    let q = json_body["query"].as_str().unwrap_or("");
                    let body = if q.contains("AlkemioRequestAvatarUpload") {
                        json!({
                            "data": {
                                "requestUpload": {
                                    "token": "signed-upload-jws-123",
                                    "url": format!("/api/storage/{}/files", me.0),
                                    "expiresAt": "2026-12-20T14:00:00Z",
                                    "maxSize": 1048576,
                                    "allowedMime": ["image/png", "image/jpeg"]
                                }
                            }
                        })
                    } else if q.contains("AlkemioRequestWhiteboardImage") {
                        assert_eq!(path, "/graphql");
                        assert_eq!(
                            find_hdr("authorization").as_deref(),
                            Some("Bearer gql-jwt-slice5")
                        );
                        assert!(q.contains(r#"action: "CREATE_AND_ATTACH""#));
                        assert!(q.contains(r#"destination: "inline""#));
                        assert_eq!(
                            json_body["variables"],
                            json!({"owner":board_id,"mime":"image/avif","size":4,"displayName":"board.avif"})
                        );
                        json!({"data":{"requestUpload":{"token":"signed-board-grant","url":format!("/api/storage/{board_id}/files"),
                            "expiresAt":"2026-12-20T14:00:00Z","maxSize":4,"allowedMime":[]}}})
                    } else if q.contains("AlkemioDetachAvatar") {
                        json!({
                            "data": { "detachFile": { "id": me.0.to_string() } }
                        })
                    } else if q.contains("AlkemioAccountPrivacySettings") {
                        json!({
                            "data": {
                                "viewer": {
                                    "actor": {
                                        "id": me.0.to_string(),
                                        "settings": {
                                            "user_contact": "nobody",
                                            "email_contact": true,
                                            "profile_visibility": "members",
                                            "contribution_roles_publicly_visible": false,
                                            "language": "nl"
                                        }
                                    }
                                }
                            }
                        })
                    } else if q.contains("AlkemioSetActorSetting") {
                        json!({
                            "data": {
                                "setSettings": {
                                    "id": me.0.to_string(),
                                    "settings": {
                                        "user_contact": "any_registered",
                                        "email_contact": false,
                                        "profile_visibility": "public",
                                        "contribution_roles_publicly_visible": true,
                                        "language": "nl"
                                    }
                                }
                            }
                        })
                    } else {
                        json!({ "errors": [{ "message": "unexpected query" }] })
                    };
                    ("200 OK", body)
                };

                let resp_body = resp_json.to_string();
                let resp = format!(
                    "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{resp_body}",
                    resp_body.len()
                );
                let _ = sock.write_all(resp.as_bytes()).await;
            });
        }
    });

    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let client = AlkemioGraphqlClient::new(
        reqwest::Client::new(),
        base.join("/graphql").unwrap(),
        Arc::new(StaticToken("gql-jwt-slice5".into())),
    );

    // 1. Avatar upload grant + PUT with upload token bearer + Content-Disposition.
    let grant = client
        .request_avatar_upload(me, "image/png", 4, "my avatar.png", Some(1.0))
        .await
        .unwrap();
    assert_eq!(grant.token, "signed-upload-jws-123");
    let file_id = client
        .upload_file_with_grant(
            &grant,
            &base,
            "image/png",
            "my avatar.png",
            vec![1, 2, 3, 4],
        )
        .await
        .unwrap();
    assert_eq!(file_id, uploaded_file_id);

    // Cross-origin grant URL MUST be rejected before sending upload token or bytes.
    let mut bad_grant = grant.clone();
    bad_grant.url = "https://evil.example/upload".into();
    assert!(
        client
            .upload_file_with_grant(&bad_grant, &base, "image/png", "a.png", vec![1, 2])
            .await
            .is_err()
    );

    // 2. Detach avatar.
    client.detach_avatar_file(me, file_id).await.unwrap();

    // 3. Read & update account privacy settings preserving sibling `language`.
    let (privacy, raw_map) = client.get_account_privacy_settings().await.unwrap();
    assert_eq!(
        privacy.chat_contact,
        alkemio_domain::UserContactPolicy::Nobody
    );
    assert!(privacy.allow_email_contact);
    assert_eq!(
        privacy.profile_visibility,
        alkemio_domain::ProfileVisibility::Members
    );
    assert!(!privacy.show_contribution_roles_publicly);

    let updated_settings = alkemio_domain::AccountPrivacySettings {
        chat_contact: alkemio_domain::UserContactPolicy::AnyRegistered,
        allow_email_contact: false,
        profile_visibility: alkemio_domain::ProfileVisibility::Public,
        show_contribution_roles_publicly: true,
    };
    let user_settings_val = alkemio_graphql::build_user_settings_object(&raw_map, updated_settings);
    assert_eq!(user_settings_val["language"], "nl");
    assert_eq!(user_settings_val["profile_visibility"], "public");
    assert_eq!(
        user_settings_val["contribution_roles_publicly_visible"],
        true
    );
    assert!(user_settings_val.get("user_contact").is_none());
    assert!(user_settings_val.get("email_contact").is_none());

    client
        .set_actor_setting(me, "core", "user_contact", json!("any_registered"))
        .await
        .unwrap();

    let board_asset = client
        .upload_board_image(
            alkemio_domain::DocumentId(board_id),
            "image/avif",
            "board.avif",
            vec![4, 3, 2, 1],
        )
        .await
        .unwrap();
    assert_eq!(board_asset, uploaded_file_id);
    let puts = put_reqs.lock().unwrap();
    assert_eq!(puts.len(), 2);
    assert_eq!(
        puts[0],
        (
            format!("/api/storage/{}/files", me.0),
            Some("Bearer signed-upload-jws-123".into()),
            Some("image/png".into()),
            Some("attachment; filename=\"my avatar.png\"".into()),
            vec![1, 2, 3, 4]
        )
    );
    assert_eq!(
        puts[1],
        (
            format!("/api/storage/{board_id}/files"),
            Some("Bearer signed-board-grant".into()),
            Some("image/avif".into()),
            Some("attachment; filename=\"board.avif\"".into()),
            vec![4, 3, 2, 1]
        )
    );
    srv.abort();
}

#[tokio::test]
async fn collab_document_queries_and_mutations_send_exact_variables_and_auth() {
    use alkemio_domain::{DocumentId, DocumentKind, DocumentRef};

    let id = Uuid::from_u128(3);
    let doc = json!({
        "__typename":"Document","id":id,"docType":"RICHTEXT","engine":"yjs",
        "url":"/space/memos/example","about":{"displayName":"Example memo"},
        "preview":{"url":"/api/files/00000000-0000-0000-0000-000000000004"},
        "updatedAt":"2026-01-01T00:00:00Z","draftExpiresAt":"2026-01-02T00:00:00Z",
        "can":{"read":true,"edit":true,"rename":true,"delete":false,"share":false,"sign":false},
    });
    let (url, records) = mock_gql(move |req| {
        assert_eq!(req.request_line, "POST /graphql HTTP/1.1");
        assert_eq!(req.auth.as_deref(), Some("Bearer fixture-token"));
        let body: Value = serde_json::from_str(&req.body).unwrap();
        assert_eq!(body.as_object().unwrap().len(), 2);
        let query = body["query"].as_str().unwrap();
        let data = if query.contains("query NativeDocumentById($id: UUID!)") {
            assert_eq!(body["variables"], json!({"id": id}));
            assert!(query.contains("node(id: $id)"));
            json!({"node":doc})
        } else if query.contains("query NativeDocumentByUrl($url: String!)") {
            assert_eq!(body["variables"], json!({"url":"/space/collaboration/example/posts/response"}));
            assert!(query.contains("resolve(url: $url)"));
            assert!(query.contains("... on DocumentContent"));
            json!({"resolve":{"remainder":[],"space":{"about":{"displayName":"Example space"}},
                "node":{"__typename":"Post","content":{"__typename":"DocumentContent","document":doc}}}})
        } else if query.contains("mutation NativeRenameDocument") {
            assert!(query.contains("updateDocument(id: $id, about: $about)"));
            assert_eq!(body["variables"], json!({"id": id, "about":{"displayName":"New title"}}));
            json!({"updateDocument":{"id":id}})
        } else if query.contains("mutation NativeDeleteDocument") {
            assert_eq!(body["variables"], json!({"id": id}));
            assert!(query.contains("deleteDocument(id: $id)"));
            json!({"deleteDocument":{"deletedId":id}})
        } else if query.contains("mutation NativeRenewCollabDraft") {
            assert_eq!(body["variables"], json!({"id": id}));
            assert!(query.contains("openDocument(id: $id)"));
            json!({"openDocument":{"kind":"COLLAB"}})
        } else {
            panic!("unexpected GraphQL operation");
        };
        (200, json!({"data":data}))
    }).await;
    let client = AlkemioGraphqlClient::new(
        reqwest::Client::new(),
        url.clone(),
        Arc::new(StaticToken("fixture-token".into())),
    );
    let info = client
        .collab_document(DocumentRef::Id(DocumentId(id)))
        .await
        .unwrap()
        .unwrap();
    assert_eq!(info.card.kind, DocumentKind::Memo);
    assert_eq!(info.card.title, "Example memo");
    assert_eq!(
        info.card.url.unwrap(),
        url.join("/space/memos/example").unwrap().to_string()
    );
    assert!(info.can.edit);
    assert!(info.draft_expires_at.is_some());
    let resolved = client
        .collab_document(DocumentRef::Path(
            "/space/collaboration/example/posts/response".into(),
        ))
        .await
        .unwrap()
        .unwrap();
    assert_eq!(resolved.card.context.as_deref(), Some("Example space"));
    client.renew_collab_draft(DocumentId(id)).await.unwrap();
    client
        .rename_collab_document(DocumentId(id), "New title")
        .await
        .unwrap();
    client.delete_collab_document(DocumentId(id)).await.unwrap();
    assert_eq!(records.lock().unwrap().len(), 5);
}

#[tokio::test]
async fn document_pdf_uses_bearer_only_and_returns_server_bytes() {
    use alkemio_domain::DocumentId;

    let id = Uuid::from_u128(4);
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = Url::parse(&format!(
        "http://{}/graphql",
        listener.local_addr().unwrap()
    ))
    .unwrap();
    let server = tokio::spawn(async move {
        for (status, mime, body) in [
            ("200 OK", "application/pdf", "%PDF-1.7"),
            ("200 OK", "text/html", "%PDF-1.7"),
            ("200 OK", "application/pdf", "not a PDF"),
            ("422 Unprocessable Entity", "application/json", "{}"),
            ("501 Not Implemented", "application/json", "{}"),
            ("404 Not Found", "application/json", "{}"),
        ] {
            let (mut socket, _) = listener.accept().await.unwrap();
            let mut request = Vec::new();
            let mut buf = [0; 1024];
            while !request.ends_with(b"\r\n\r\n") {
                let count = socket.read(&mut buf).await.unwrap();
                assert!(count > 0);
                request.extend_from_slice(&buf[..count]);
            }
            let request = String::from_utf8(request).unwrap();
            assert_eq!(
                request.lines().next().unwrap(),
                format!("GET /api/private/rest/document/{id}/pdf HTTP/1.1")
            );
            assert!(
                request
                    .lines()
                    .any(|line| line.split_once(": ").is_some_and(|(key, value)| {
                        key.eq_ignore_ascii_case("authorization") && value == "Bearer fixture-token"
                    }))
            );
            let response = format!(
                "HTTP/1.1 {status}\r\nContent-Type: {mime}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len(),
            );
            socket.write_all(response.as_bytes()).await.unwrap();
        }
    });
    let client = AlkemioGraphqlClient::new(
        reqwest::Client::new(),
        url,
        Arc::new(StaticToken("fixture-token".into())),
    );
    assert_eq!(
        client.document_pdf(DocumentId(id)).await.unwrap(),
        b"%PDF-1.7"
    );
    for _ in 0..2 {
        assert!(matches!(
            client.memo_pdf(DocumentId(id)).await,
            Err(DomainError::Protocol(_))
        ));
    }
    assert!(matches!(
        client.memo_pdf(DocumentId(id)).await,
        Err(DomainError::MemoPdfTooLarge)
    ));
    assert!(matches!(
        client.document_pdf(DocumentId(id)).await,
        Err(DomainError::Unavailable(_))
    ));
    assert!(matches!(
        client.document_pdf(DocumentId(id)).await,
        Err(DomainError::NotFound(_))
    ));
    server.await.unwrap();
}

#[tokio::test]
async fn board_image_uses_authenticated_file_route_and_exact_size_tiers() {
    use alkemio_domain::BoardImageSize;
    let id = Uuid::from_u128(22);
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = Url::parse(&format!(
        "http://{}/graphql",
        listener.local_addr().unwrap()
    ))
    .unwrap();
    let server = tokio::spawn(async move {
        for (query, mime) in [
            ("?size=card", "image/png"),
            ("?size=screen", "image/png"),
            ("", "image/png"),
            ("", "text/html"),
        ] {
            let (mut socket, _) = listener.accept().await.unwrap();
            let mut request = Vec::new();
            let mut buf = [0; 1024];
            while !request.ends_with(b"\r\n\r\n") {
                let n = socket.read(&mut buf).await.unwrap();
                assert!(n > 0);
                request.extend_from_slice(&buf[..n]);
            }
            let request = String::from_utf8(request).unwrap();
            assert_eq!(
                request.lines().next().unwrap(),
                format!("GET /api/files/{id}{query} HTTP/1.1")
            );
            assert!(request.lines().any(|line| {
                line.split_once(": ").is_some_and(|(key, value)| {
                    key.eq_ignore_ascii_case("authorization") && value == "Bearer fixture-token"
                })
            }));
            let header = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: {mime}\r\nContent-Length: 8\r\nConnection: close\r\n\r\n"
            );
            socket.write_all(header.as_bytes()).await.unwrap();
            socket.write_all(b"\x89PNG\r\n\x1a\n").await.unwrap();
        }
    });
    let client = AlkemioGraphqlClient::new(
        reqwest::Client::new(),
        url,
        Arc::new(StaticToken("fixture-token".into())),
    );
    for size in [
        BoardImageSize::Card,
        BoardImageSize::Screen,
        BoardImageSize::Original,
    ] {
        assert_eq!(
            client.board_image(id, size).await.unwrap(),
            b"\x89PNG\r\n\x1a\n"
        );
    }
    assert!(matches!(
        client.board_image(id, BoardImageSize::Original).await,
        Err(DomainError::Protocol(_))
    ));
    server.await.unwrap();
}

#[tokio::test]
async fn resolve_actor_kinds_batches_users_agents_and_partial_nulls() {
    let user_id = ActorId(Uuid::new_v4());
    let vc_id = ActorId(Uuid::new_v4());
    let assistant_id = ActorId(Uuid::new_v4());
    let org_id = ActorId(Uuid::new_v4());
    let missing_id = ActorId(Uuid::new_v4());

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = Url::parse(&format!(
        "http://{}/graphql",
        listener.local_addr().unwrap()
    ))
    .unwrap();
    let server = tokio::spawn(async move {
        let (mut socket, _) = listener.accept().await.unwrap();
        let mut buf = vec![0u8; 16 * 1024];
        let n = socket.read(&mut buf).await.unwrap();
        let req = String::from_utf8_lossy(&buf[..n]);
        let (_, body) = req.split_once("\r\n\r\n").unwrap();
        let parsed: serde_json::Value = serde_json::from_str(body).unwrap();
        let query = parsed["query"].as_str().unwrap();
        assert!(query.contains("AlkemioResolveActorKinds"));
        assert!(query.contains("... on Actor { actorType }"));
        assert!(query.contains("... on Agent { kind }"));

        let resp = serde_json::json!({
            "data": {
                "n0": { "__typename": "User", "actorType": "user" },
                "n1": { "__typename": "Agent", "actorType": "agent", "kind": "VC" },
                "n2": { "__typename": "Agent", "actorType": "agent", "kind": "ASSISTANT" },
                "n3": { "__typename": "Organization", "actorType": "organization" },
                "n4": null
            },
            "errors": [{ "message": "not found", "path": ["n4"] }]
        });
        let body_bytes = serde_json::to_vec(&resp).unwrap();
        let header = format!(
            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            body_bytes.len()
        );
        socket.write_all(header.as_bytes()).await.unwrap();
        socket.write_all(&body_bytes).await.unwrap();
    });

    let client = AlkemioGraphqlClient::new(
        reqwest::Client::new(),
        url,
        Arc::new(StaticToken("fixture-token".into())),
    );
    let resolved = client
        .resolve_actor_kinds(&[user_id, vc_id, assistant_id, org_id, missing_id, user_id])
        .await
        .unwrap();
    assert_eq!(resolved.get(&user_id).map(String::as_str), Some("user"));
    assert_eq!(
        resolved.get(&vc_id).map(String::as_str),
        Some("virtual_contributor")
    );
    assert_eq!(
        resolved.get(&assistant_id).map(String::as_str),
        Some("agent")
    );
    assert_eq!(
        resolved.get(&org_id).map(String::as_str),
        Some("organization")
    );
    assert!(!resolved.contains_key(&missing_id));
    server.await.unwrap();
}
