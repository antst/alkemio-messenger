use std::collections::HashMap;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{SystemTime, UNIX_EPOCH};

use alkemio_auth::{InMemorySecureStore, OidcClient, OidcConfig, TokenManager, TokenProvider};
use alkemio_domain::{ActorId, AuthSession, DeviceId, DomainError};
use serde_json::json;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use url::Url;
use uuid::Uuid;

#[derive(Debug, Clone)]
struct RecordedTokenReq {
    method: String,
    path: String,
    content_type: Option<String>,
    form: HashMap<String, String>,
}

async fn spawn_oidc_mock() -> (
    Url,
    Arc<AtomicUsize>,
    Arc<AtomicUsize>,
    Arc<Mutex<Vec<RecordedTokenReq>>>,
) {
    let discover_calls = Arc::new(AtomicUsize::new(0));
    let refresh_calls = Arc::new(AtomicUsize::new(0));
    let recorded = Arc::new(Mutex::new(Vec::new()));
    let d_clone = discover_calls.clone();
    let r_clone = refresh_calls.clone();
    let rec_clone = recorded.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base_str = format!("http://{addr}");

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let d = d_clone.clone();
            let r = r_clone.clone();
            let rec = rec_clone.clone();
            let base = base_str.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16 * 1024];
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
                let mut content_type = None;
                let mut content_len = 0usize;
                for line in lines {
                    if let Some((k, v)) = line.split_once(':') {
                        if k.eq_ignore_ascii_case("content-type") {
                            content_type = Some(v.trim().to_string());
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

                let resp_bytes = if method == "GET" && path == "/_matrix/client/v1/auth_metadata" {
                    d.fetch_add(1, Ordering::SeqCst);
                    serde_json::to_vec(&json!({
                        "issuer": format!("{base}/"),
                        "authorization_endpoint": format!("{base}/oauth2/auth"),
                        "token_endpoint": format!("{base}/oauth2/token")
                    }))
                    .unwrap()
                } else if method == "POST" && path == "/oauth2/token" {
                    let form: HashMap<String, String> =
                        url::form_urlencoded::parse(body.as_bytes())
                            .into_owned()
                            .collect();
                    rec.lock().unwrap().push(RecordedTokenReq {
                        method,
                        path,
                        content_type,
                        form,
                    });
                    let count = r.fetch_add(1, Ordering::SeqCst) + 1;
                    tokio::time::sleep(std::time::Duration::from_millis(25)).await;
                    serde_json::to_vec(&json!({
                        "access_token": format!("rotated-access-{count}"),
                        "token_type": "Bearer",
                        "expires_in": 600,
                        "refresh_token": format!("rotated-refresh-{count}")
                    }))
                    .unwrap()
                } else {
                    let resp =
                        "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
                    let _ = socket.write_all(resp.as_bytes()).await;
                    return;
                };

                let header = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    resp_bytes.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&resp_bytes).await;
            });
        }
    });

    (
        Url::parse(&format!("http://{addr}")).unwrap(),
        discover_calls,
        refresh_calls,
        recorded,
    )
}

#[tokio::test]
async fn restore_then_refresh_discovers_metadata_without_deadlocking() {
    let (base, discover_calls, refresh_calls, recorded) = spawn_oidc_mock().await;
    let store = Arc::new(InMemorySecureStore::default());
    let actor = ActorId(Uuid::new_v4());

    let mgr1 = TokenManager::new(
        OidcClient::new(reqwest::Client::new()),
        OidcConfig::default(),
        store.clone(),
    )
    .unwrap();
    mgr1.set_session(AuthSession {
        homeserver_url: base.clone(),
        graphql_url: base.join("/graphql").unwrap(),
        server_name: "alkem.io".into(),
        actor_id: actor,
        matrix_user_id: format!("@{}:alkem.io", actor.0),
        device_id: DeviceId("dev-relaunch".into()),
        access_token: "expired-access".into(),
        refresh_token: Some("initial-refresh".into()),
        expires_at_unix_secs: Some(1),
    })
    .await
    .unwrap();

    // Fresh instance simulates app relaunch with NO preloaded metadata.
    drop(mgr1);
    let mgr2 = Arc::new(
        TokenManager::new(
            OidcClient::new(reqwest::Client::new()),
            OidcConfig::default(),
            store,
        )
        .unwrap(),
    );
    let (_, session_gen) = mgr2.restore_session().await.unwrap().unwrap();
    let provider = mgr2.scoped_provider(session_gen);

    let (t1, t2, t3) = tokio::join!(
        provider.access_token(),
        provider.access_token(),
        provider.access_token()
    );
    assert_eq!(t1.unwrap(), "rotated-access-1");
    assert_eq!(t2.unwrap(), "rotated-access-1");
    assert_eq!(t3.unwrap(), "rotated-access-1");
    assert_eq!(discover_calls.load(Ordering::SeqCst), 1);
    assert_eq!(refresh_calls.load(Ordering::SeqCst), 1);

    // Assert exact HTTP method, content-type, and OAuth2 refresh form fields.
    let reqs = recorded.lock().unwrap();
    assert_eq!(reqs.len(), 1);
    assert_eq!(reqs[0].method, "POST");
    assert_eq!(reqs[0].path, "/oauth2/token");
    assert_eq!(
        reqs[0].content_type.as_deref(),
        Some("application/x-www-form-urlencoded")
    );
    assert_eq!(
        reqs[0].form.get("grant_type").map(String::as_str),
        Some("refresh_token")
    );
    assert_eq!(
        reqs[0].form.get("client_id").map(String::as_str),
        Some("alkemio-messenger")
    );
    assert_eq!(
        reqs[0].form.get("refresh_token").map(String::as_str),
        Some("initial-refresh")
    );
}

#[tokio::test]
async fn scoped_provider_coalesces_401s_and_never_crosses_account_sessions() {
    let (base, _, refresh_calls, _) = spawn_oidc_mock().await;
    let store = Arc::new(InMemorySecureStore::default());
    let mgr = Arc::new(
        TokenManager::new(
            OidcClient::new(reqwest::Client::new()),
            OidcConfig::default(),
            store,
        )
        .unwrap(),
    );

    let future_exp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs() as i64
        + 3600;
    let actor_a = ActorId(Uuid::new_v4());
    let gen_a = mgr
        .set_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: format!("@{}:alkem.io", actor_a.0),
            device_id: DeviceId("dev-a".into()),
            access_token: "revoked-early-token".into(),
            refresh_token: Some("refresh-a".into()),
            expires_at_unix_secs: Some(future_exp),
        })
        .await
        .unwrap();
    let provider_a = mgr.scoped_provider(gen_a);

    let (r1, r2) = tokio::join!(
        provider_a.refresh_rejected("revoked-early-token"),
        provider_a.refresh_rejected("revoked-early-token")
    );
    assert_eq!(r1.unwrap(), "rotated-access-1");
    assert_eq!(r2.unwrap(), "rotated-access-1");
    assert_eq!(refresh_calls.load(Ordering::SeqCst), 1);

    // Account B signs in -> Account A's scoped provider MUST fail, NEVER returning B's bearer!
    let actor_b = ActorId(Uuid::new_v4());
    let gen_b = mgr
        .set_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: format!("@{}:alkem.io", actor_b.0),
            device_id: DeviceId("dev-b".into()),
            access_token: "account-b-secret-token".into(),
            refresh_token: Some("refresh-b".into()),
            expires_at_unix_secs: Some(future_exp),
        })
        .await
        .unwrap();
    let provider_b = mgr.scoped_provider(gen_b);

    assert!(matches!(
        provider_a.access_token().await,
        Err(DomainError::Unauthenticated(_))
    ));
    assert!(matches!(
        provider_a.refresh_rejected("rotated-access-1").await,
        Err(DomainError::Unauthenticated(_))
    ));
    assert_eq!(
        provider_b.access_token().await.unwrap(),
        "account-b-secret-token"
    );

    mgr.clear_session().await.unwrap();
    assert!(matches!(
        provider_b.access_token().await,
        Err(DomainError::Unauthenticated(_))
    ));
    assert!(mgr.restore_session().await.unwrap().is_none());
}

#[tokio::test]
async fn stalled_refresh_does_not_block_switch_and_cancelled_caller_persists_rotation() {
    let seen_tokens = Arc::new(Mutex::new(std::collections::HashSet::<String>::new()));
    let seen_clone = seen_tokens.clone();
    let accepted_notify = Arc::new(tokio::sync::Notify::new());
    let accepted_clone = accepted_notify.clone();
    let release_notify = Arc::new(tokio::sync::Notify::new());
    let release_clone = release_notify.clone();
    let call_num = Arc::new(AtomicUsize::new(0));
    let call_clone = call_num.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_str = format!("http://{addr}");

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let seen = seen_clone.clone();
            let accepted = accepted_clone.clone();
            let release = release_clone.clone();
            let calls = call_clone.clone();
            let base_url = base_str.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16 * 1024];
                let Ok(n) = socket.read(&mut buf).await else {
                    return;
                };
                let raw = String::from_utf8_lossy(&buf[..n]);
                let Some((head, body_part)) = raw.split_once("\r\n\r\n") else {
                    return;
                };
                let req_line = head.lines().next().unwrap_or("");
                let mut parts = req_line.split_whitespace();
                let method = parts.next().unwrap_or("");
                let path = parts.next().unwrap_or("");

                let (status, resp_bytes) =
                    if method == "GET" && path == "/_matrix/client/v1/auth_metadata" {
                        (
                            200,
                            serde_json::to_vec(&json!({
                                "issuer": format!("{base_url}/"),
                                "authorization_endpoint": format!("{base_url}/oauth2/auth"),
                                "token_endpoint": format!("{base_url}/oauth2/token")
                            }))
                            .unwrap(),
                        )
                    } else if method == "POST" && path == "/oauth2/token" {
                        let form: HashMap<String, String> =
                            url::form_urlencoded::parse(body_part.as_bytes())
                                .into_owned()
                                .collect();
                        let rt = form.get("refresh_token").cloned().unwrap_or_default();
                        // Enforce Hydra rotating-token rule: reusing a spent refresh token fails 400!
                        let first_use = seen.lock().unwrap().insert(rt);
                        if !first_use {
                            (
                            400,
                            b"{\"error\":\"invalid_grant\",\"error_description\":\"token reused\"}"
                                .to_vec(),
                        )
                        } else {
                            let idx = calls.fetch_add(1, Ordering::SeqCst) + 1;
                            accepted.notify_waiters();
                            release.notified().await;
                            (
                                200,
                                serde_json::to_vec(&json!({
                                    "access_token": format!("rot-access-{idx}"),
                                    "token_type": "Bearer",
                                    "expires_in": 600,
                                    "refresh_token": format!("rot-refresh-{idx}")
                                }))
                                .unwrap(),
                            )
                        }
                    } else {
                        (404, b"{}".to_vec())
                    };

                let header = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    resp_bytes.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&resp_bytes).await;
            });
        }
    });

    let store = Arc::new(InMemorySecureStore::default());
    let mgr = Arc::new(
        TokenManager::new(
            OidcClient::new(reqwest::Client::new()),
            OidcConfig::default(),
            store,
        )
        .unwrap(),
    );

    let actor_a = ActorId(Uuid::new_v4());
    let gen_a = mgr
        .set_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: format!("@{}:alkem.io", actor_a.0),
            device_id: DeviceId("dev-a".into()),
            access_token: "expired-a".into(),
            refresh_token: Some("refresh-1".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    let provider_a = mgr.scoped_provider(gen_a);

    // Part A: Provider accepts `refresh-1`, caller is cancelled BEFORE response arrives ->
    // detached task MUST still persist `rot-access-1` + `rot-refresh-1`!
    let p_cancel = provider_a.clone();
    let caller = tokio::spawn(async move { p_cancel.access_token().await });
    accepted_notify.notified().await;
    caller.abort();
    let _ = caller.await;
    release_notify.notify_waiters();

    // Wait for the detached rotation to persist; `access_token()` must NEVER reuse `refresh-1`.
    let tok = provider_a.access_token().await.unwrap();
    assert_eq!(tok, "rot-access-1");
    assert_eq!(
        mgr.read_stored_session()
            .unwrap()
            .unwrap()
            .refresh_token
            .as_deref(),
        Some("rot-refresh-1")
    );
    assert_eq!(call_num.load(Ordering::SeqCst), 1);

    // Part B: Account A triggers a second refresh (`rot-refresh-1`) that STALLS on the wire ->
    // switching to Account B MUST succeed immediately without waiting on Account A's refresh,
    // and Account A's late response MUST NOT overwrite Account B in SecureStore!
    let p_stall = provider_a.clone();
    let _stalled = tokio::spawn(async move { p_stall.refresh_rejected("rot-access-1").await });
    accepted_notify.notified().await;

    let actor_b = ActorId(Uuid::new_v4());
    let gen_b = tokio::time::timeout(
        std::time::Duration::from_secs(2),
        mgr.set_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: format!("@{}:alkem.io", actor_b.0),
            device_id: DeviceId("dev-b".into()),
            access_token: "tok-b".into(),
            refresh_token: Some("refresh-b".into()),
            expires_at_unix_secs: None,
        }),
    )
    .await
    .expect("set_session blocked on stalled old-session refresh")
    .unwrap();
    let provider_b = mgr.scoped_provider(gen_b);
    assert_eq!(provider_b.access_token().await.unwrap(), "tok-b");

    // Release Account A's stalled refresh and confirm Account B's stored session is untouched.
    release_notify.notify_waiters();
    tokio::time::sleep(std::time::Duration::from_millis(30)).await;
    let stored = mgr.read_stored_session().unwrap().unwrap();
    assert_eq!(stored.actor_id, actor_b);
    assert_eq!(stored.access_token, "tok-b");
    assert_eq!(stored.refresh_token.as_deref(), Some("refresh-b"));
}

#[tokio::test]
async fn superseded_discovery_never_routes_new_session_refresh_to_old_provider() {
    let a_discover_started = Arc::new(tokio::sync::Notify::new());
    let a_discover_started_clone = a_discover_started.clone();
    let release_a_discover = Arc::new(tokio::sync::Notify::new());
    let release_a_discover_clone = release_a_discover.clone();
    let a_token_bodies = Arc::new(Mutex::new(Vec::<String>::new()));
    let a_token_bodies_clone = a_token_bodies.clone();

    // Provider A: stalls on OIDC discovery and records any token-endpoint requests.
    let listener_a = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr_a = listener_a.local_addr().unwrap();
    let base_a = Url::parse(&format!("http://{addr_a}")).unwrap();
    let base_a_str = format!("http://{addr_a}");
    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener_a.accept().await else {
                break;
            };
            let started = a_discover_started_clone.clone();
            let release = release_a_discover_clone.clone();
            let bodies = a_token_bodies_clone.clone();
            let base_url = base_a_str.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16 * 1024];
                let Ok(n) = socket.read(&mut buf).await else {
                    return;
                };
                let raw = String::from_utf8_lossy(&buf[..n]);
                let Some((head, body_part)) = raw.split_once("\r\n\r\n") else {
                    return;
                };
                let req_line = head.lines().next().unwrap_or("");
                let path = req_line.split_whitespace().nth(1).unwrap_or("");
                let (status, resp_bytes) = if path == "/_matrix/client/v1/auth_metadata" {
                    started.notify_waiters();
                    release.notified().await;
                    (
                        200,
                        serde_json::to_vec(&json!({
                            "issuer": format!("{base_url}/"),
                            "authorization_endpoint": format!("{base_url}/oauth2/auth"),
                            "token_endpoint": format!("{base_url}/oauth2/token")
                        }))
                        .unwrap(),
                    )
                } else if path == "/oauth2/token" {
                    bodies.lock().unwrap().push(body_part.to_string());
                    (
                        200,
                        serde_json::to_vec(&json!({
                            "access_token": "provider-a-tok",
                            "token_type": "Bearer",
                            "expires_in": 600,
                            "refresh_token": "provider-a-ref"
                        }))
                        .unwrap(),
                    )
                } else {
                    (404, b"{}".to_vec())
                };
                let header = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    resp_bytes.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&resp_bytes).await;
            });
        }
    });

    // Provider B: independent homeserver that must receive Session B's refresh token.
    let (base_b, _, _, recorded_b) = spawn_oidc_mock().await;

    let store = Arc::new(InMemorySecureStore::default());
    let mgr = Arc::new(
        TokenManager::new(
            OidcClient::new(reqwest::Client::new()),
            OidcConfig::default(),
            store,
        )
        .unwrap(),
    );

    let actor_a = ActorId(Uuid::new_v4());
    let gen_a = mgr
        .set_session(AuthSession {
            homeserver_url: base_a.clone(),
            graphql_url: base_a.join("/graphql").unwrap(),
            server_name: "a.alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: format!("@{}:a.alkem.io", actor_a.0),
            device_id: DeviceId("dev-a".into()),
            access_token: "expired-a".into(),
            refresh_token: Some("secret-refresh-a".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    let provider_a = mgr.scoped_provider(gen_a);

    // Start refresh on Provider A so discovery is pending.
    let pending_a = tokio::spawn(async move { provider_a.access_token().await });
    a_discover_started.notified().await;

    // Switch to Provider B while Provider A's discovery is still in flight.
    let actor_b = ActorId(Uuid::new_v4());
    let gen_b = mgr
        .set_session(AuthSession {
            homeserver_url: base_b.clone(),
            graphql_url: base_b.join("/graphql").unwrap(),
            server_name: "b.alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: format!("@{}:b.alkem.io", actor_b.0),
            device_id: DeviceId("dev-b".into()),
            access_token: "expired-b".into(),
            refresh_token: Some("secret-refresh-b".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    let provider_b = mgr.scoped_provider(gen_b);

    // Deterministically await Provider A's superseded refresh completion BEFORE starting B's refresh.
    release_a_discover.notify_waiters();
    assert!(matches!(
        pending_a.await.unwrap(),
        Err(DomainError::Unauthenticated(_))
    ));

    // Refreshing Session B MUST go strictly to Provider B, NEVER leaking `secret-refresh-b` to A.
    let tok_b = provider_b.access_token().await.unwrap();
    assert_eq!(tok_b, "rotated-access-1");
    assert!(
        recorded_b
            .lock()
            .unwrap()
            .iter()
            .any(|r| r.form.get("refresh_token").map(String::as_str) == Some("secret-refresh-b"))
    );
    assert!(
        !a_token_bodies
            .lock()
            .unwrap()
            .iter()
            .any(|b| b.contains("secret-refresh-b")),
        "Session B's refresh token leaked to superseded Provider A!"
    );

    // Also verify `restore_matching_session` rejects a concurrent cross-account SecureStore swap
    // while accepting a fresher rotated token for the same account.
    let same_acct_old = AuthSession {
        homeserver_url: base_b.clone(),
        graphql_url: base_b.join("/graphql").unwrap(),
        server_name: "b.alkem.io".into(),
        actor_id: actor_b,
        matrix_user_id: format!("@{}:b.alkem.io", actor_b.0),
        device_id: DeviceId("dev-b".into()),
        access_token: "expired-b".into(),
        refresh_token: Some("secret-refresh-b".into()),
        expires_at_unix_secs: Some(1),
    };
    let (restored, _) = mgr.restore_matching_session(&same_acct_old).await.unwrap();
    assert_eq!(restored.access_token, "rotated-access-1");

    let wrong_acct = AuthSession {
        actor_id: actor_a,
        matrix_user_id: format!("@{}:b.alkem.io", actor_a.0),
        ..same_acct_old
    };
    assert!(matches!(
        mgr.restore_matching_session(&wrong_acct).await,
        Err(DomainError::Unauthenticated(_))
    ));
}

#[tokio::test]
async fn failed_inflight_refresh_handoff_never_replays_spent_token_on_logout() {
    let token_hits = Arc::new(AtomicUsize::new(0));
    let token_hits_clone = token_hits.clone();
    let accepted = Arc::new(tokio::sync::Notify::new());
    let accepted_clone = accepted.clone();
    let release = Arc::new(tokio::sync::Notify::new());
    let release_clone = release.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_str = format!("http://{addr}");

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let hits = token_hits_clone.clone();
            let acc = accepted_clone.clone();
            let rel = release_clone.clone();
            let base_url = base_str.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 16 * 1024];
                let Ok(n) = socket.read(&mut buf).await else {
                    return;
                };
                let raw = String::from_utf8_lossy(&buf[..n]);
                let req_line = raw.lines().next().unwrap_or("");
                let path = req_line.split_whitespace().nth(1).unwrap_or("");
                if path == "/_matrix/client/v1/auth_metadata" {
                    let body = serde_json::to_vec(&json!({
                        "issuer": format!("{base_url}/"),
                        "authorization_endpoint": format!("{base_url}/oauth2/auth"),
                        "token_endpoint": format!("{base_url}/oauth2/token")
                    }))
                    .unwrap();
                    let header = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                        body.len()
                    );
                    let _ = socket.write_all(header.as_bytes()).await;
                    let _ = socket.write_all(&body).await;
                } else if path == "/oauth2/token" {
                    hits.fetch_add(1, Ordering::SeqCst);
                    acc.notify_waiters();
                    rel.notified().await;
                    // Simulate lost response after Hydra already consumed the single-use token!
                    drop(socket);
                }
            });
        }
    });

    let mgr = Arc::new(
        TokenManager::new(
            OidcClient::new(reqwest::Client::new()),
            OidcConfig::default(),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    let actor = ActorId(Uuid::new_v4());
    let g = mgr
        .set_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: format!("@{}:alkem.io", actor.0),
            device_id: DeviceId("dev-lost".into()),
            access_token: "stale-tok".into(),
            refresh_token: Some("single-use-rt".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    let provider = mgr.scoped_provider(g);

    // Start refresh so Hydra receives `single-use-rt`.
    let pending = tokio::spawn(async move { provider.access_token().await });
    accepted.notified().await;

    // Logout hands off the in-flight receiver and strips `single-use-rt` from the fallback.
    let (_, logout_provider) = mgr.take_session_for_logout().await.unwrap().unwrap();
    assert!(matches!(
        pending.await.unwrap(),
        Err(DomainError::Unauthenticated(_))
    ));

    // Drop TCP connection so the handoff fails with a network error.
    release.notify_waiters();
    assert!(logout_provider.access_token().await.is_err());

    // Subsequent cleanup requests (e.g. call-leave fallback + `/logout`) MUST NOT replay `single-use-rt`!
    assert!(matches!(
        logout_provider.refresh_rejected("stale-tok").await,
        Err(DomainError::Unauthenticated(_))
    ));
    assert!(matches!(
        logout_provider.access_token().await,
        Err(DomainError::Unauthenticated(_))
    ));
    assert_eq!(
        token_hits.load(Ordering::SeqCst),
        1,
        "spent refresh token was replayed after a failed handoff!"
    );
}

#[tokio::test]
async fn logout_provider_cancel_during_adopt_inflight_preserves_rotated_token() {
    use std::future::Future;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::task::{Context, Poll, Waker};

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_str = format!("http://{addr}");

    let token_hits = Arc::new(AtomicUsize::new(0));
    let token_hits_c = token_hits.clone();
    let accepted = Arc::new(tokio::sync::Notify::new());
    let accepted_c = accepted.clone();
    let release = Arc::new(tokio::sync::Notify::new());
    let release_c = release.clone();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let base_url = base_str.clone();
            let hits = token_hits_c.clone();
            let acc = accepted_c.clone();
            let rel = release_c.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let Ok(n) = socket.read(&mut buf).await else {
                    return;
                };
                let raw = String::from_utf8_lossy(&buf[..n]);
                let path = raw
                    .lines()
                    .next()
                    .and_then(|l| l.split_whitespace().nth(1))
                    .unwrap_or("");
                let (status, body) = if path == "/_matrix/client/v1/auth_metadata" {
                    (
                        200,
                        format!(
                            r#"{{"issuer":"{base_url}/","authorization_endpoint":"{base_url}/oauth2/auth","token_endpoint":"{base_url}/oauth2/token"}}"#
                        ),
                    )
                } else {
                    hits.fetch_add(1, Ordering::SeqCst);
                    acc.notify_waiters();
                    rel.notified().await;
                    (
                        200,
                        r#"{"access_token":"rotated-after-cancel","token_type":"Bearer","expires_in":600,"refresh_token":"next-rt"}"#.to_string(),
                    )
                };
                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let mgr = Arc::new(
        TokenManager::new(
            OidcClient::new(reqwest::Client::new()),
            OidcConfig::default(),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    let actor = ActorId(Uuid::new_v4());
    let g = mgr
        .set_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: format!("@{}:alkem.io", actor.0),
            device_id: DeviceId("dev-cancel-handoff".into()),
            access_token: "expired-tok".into(),
            refresh_token: Some("single-use-rt-cancel".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    let provider = mgr.scoped_provider(g);

    let pending = tokio::spawn(async move { provider.access_token().await });
    accepted.notified().await;

    let (_, logout_provider) = mgr.take_session_for_logout().await.unwrap().unwrap();
    assert!(matches!(
        pending.await.unwrap(),
        Err(DomainError::Unauthenticated(_))
    ));

    // Deterministically poll `logout_provider.access_token()` so it enters
    // `adopt_inflight_if_present()` and suspends on `wait_raw_refresh(rx)` -> Poll::Pending,
    // then DROP the future to cancel it mid-handoff!
    {
        let mut fut = std::pin::pin!(logout_provider.access_token());
        let waker = Waker::noop();
        let mut cx = Context::from_waker(waker);
        assert!(
            matches!(fut.as_mut().poll(&mut cx), Poll::Pending),
            "expected LogoutTokenProvider::access_token to suspend inside adopt_inflight_if_present"
        );
    }

    // Release the detached Hydra rotation -> follow-up call MUST still receive the rotated token
    // without replaying `single-use-rt-cancel`!
    release.notify_waiters();
    let tok = logout_provider.access_token().await.unwrap();
    assert_eq!(tok, "rotated-after-cancel");
    assert_eq!(token_hits.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn drain_inflight_refresh_waits_for_detached_rotation_to_persist() {
    let started = Arc::new(tokio::sync::Notify::new());
    let release = Arc::new(tokio::sync::Notify::new());
    let started_srv = started.clone();
    let release_srv = release.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_srv = base.clone();

    tokio::spawn(async move {
        for _ in 0..4 {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let base_srv = base_srv.clone();
            let started_srv = started_srv.clone();
            let release_srv = release_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let req = String::from_utf8_lossy(&buf[..n]);
                let first_line = req.lines().next().unwrap_or("");
                let (status, body) = if first_line
                    .starts_with("GET /_matrix/client/v1/auth_metadata")
                {
                    (
                        "200 OK",
                        format!(
                            r#"{{"issuer":"{base_srv}","authorization_endpoint":"{base_srv}oauth2/auth","token_endpoint":"{base_srv}oauth2/token"}}"#
                        ),
                    )
                } else if first_line.starts_with("POST /oauth2/token") {
                    started_srv.notify_waiters();
                    release_srv.notified().await;
                    (
                        "200 OK",
                        r#"{"access_token":"drained-at","token_type":"Bearer","expires_in":600,"refresh_token":"drained-rt"}"#.to_string(),
                    )
                } else {
                    ("404 Not Found", "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
                let _ = socket.shutdown().await;
            });
        }
    });

    let store = Arc::new(InMemorySecureStore::default());
    let mgr = Arc::new(
        TokenManager::new(
            OidcClient::new(reqwest::Client::new()),
            OidcConfig::default(),
            store.clone(),
        )
        .unwrap(),
    );
    let actor = ActorId(Uuid::new_v4());
    let g = mgr
        .set_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: format!("@{}:alkem.io", actor.0),
            device_id: DeviceId("dev-drain".into()),
            access_token: "old-at".into(),
            refresh_token: Some("spent-rt".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    let provider = mgr.scoped_provider(g);

    // Start refresh via a foreground caller, then abort that caller once Hydra has received the
    // request so only the detached refresh task remains in flight.
    let caller = tokio::spawn(async move { provider.access_token().await });
    started.notified().await;
    caller.abort();
    let _ = caller.await;

    // Release Hydra after a short delay while `drain_inflight_refresh` awaits completion.
    let rel = release.clone();
    tokio::spawn(async move {
        tokio::time::sleep(std::time::Duration::from_millis(30)).await;
        rel.notify_waiters();
    });
    mgr.drain_inflight_refresh().await.unwrap();

    // Fresh TokenManager reading the same SecureStore MUST see the persisted rotated refresh token.
    drop(mgr);
    let mgr2 = TokenManager::new(
        OidcClient::new(reqwest::Client::new()),
        OidcConfig::default(),
        store,
    )
    .unwrap();
    let (restored, _) = mgr2.restore_session().await.unwrap().unwrap();
    assert_eq!(restored.access_token, "drained-at");
    assert_eq!(restored.refresh_token.as_deref(), Some("drained-rt"));
}

#[tokio::test]
async fn drain_inflight_refresh_surfaces_persisted_storage_error_even_after_task_finishes() {
    use alkemio_auth::SecureStore;
    use alkemio_domain::DomainResult;
    use std::sync::atomic::AtomicU8;

    // 0 = allow all writes, 1 = fail all writes (WAL failure), 2 = fail only rotated-session write
    struct FlakySecureStore {
        inner: InMemorySecureStore,
        fail_mode: AtomicU8,
    }

    impl SecureStore for FlakySecureStore {
        fn get(&self, key: &str) -> DomainResult<Option<String>> {
            self.inner.get(key)
        }
        fn set(&self, key: &str, value: &str) -> DomainResult<()> {
            let mode = self.fail_mode.load(Ordering::SeqCst);
            if mode == 1 || (mode == 2 && value.contains("rotated-unpersisted")) {
                return Err(DomainError::Storage("disk full".into()));
            }
            self.inner.set(key, value)
        }
        fn delete(&self, key: &str) -> DomainResult<()> {
            self.inner.delete(key)
        }
    }

    let token_hits = Arc::new(AtomicUsize::new(0));
    let token_hits_srv = token_hits.clone();
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_srv = base.clone();

    tokio::spawn(async move {
        for _ in 0..8 {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let base_srv = base_srv.clone();
            let hits = token_hits_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let req = String::from_utf8_lossy(&buf[..n]);
                let first_line = req.lines().next().unwrap_or("");
                let (status, body) = if first_line
                    .starts_with("GET /_matrix/client/v1/auth_metadata")
                {
                    (
                        "200 OK",
                        format!(
                            r#"{{"issuer":"{base_srv}","authorization_endpoint":"{base_srv}oauth2/auth","token_endpoint":"{base_srv}oauth2/token"}}"#
                        ),
                    )
                } else {
                    hits.fetch_add(1, Ordering::SeqCst);
                    (
                        "200 OK",
                        r#"{"access_token":"rotated-unpersisted","token_type":"Bearer","expires_in":600,"refresh_token":"next-rt"}"#.to_string(),
                    )
                };
                let resp = format!(
                    "HTTP/1.1 {status}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
                let _ = socket.shutdown().await;
            });
        }
    });

    let store = Arc::new(FlakySecureStore {
        inner: InMemorySecureStore::default(),
        fail_mode: AtomicU8::new(0),
    });
    let mgr = Arc::new(
        TokenManager::new(
            OidcClient::hardened().unwrap(),
            OidcConfig::default(),
            store.clone(),
        )
        .unwrap(),
    );
    let actor = ActorId(Uuid::new_v4());
    let g = mgr
        .set_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: format!("@{}:alkem.io", actor.0),
            device_id: DeviceId("dev-persist-err".into()),
            access_token: "old-at".into(),
            refresh_token: Some("spent-rt".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    let provider = mgr.scoped_provider(g);

    // Phase 1: WAL write failure (mode 1) MUST send ZERO HTTP token requests, retain `spent-rt`
    // in RAM, and surface the storage error on drain.
    store.fail_mode.store(1, Ordering::SeqCst);
    let wal_err = provider.access_token().await.unwrap_err();
    assert!(matches!(wal_err, DomainError::Storage(msg) if msg.contains("disk full")));
    assert_eq!(
        token_hits.load(Ordering::SeqCst),
        0,
        "WAL write failure must never dispatch POST /oauth2/token"
    );
    let retained_before_dispatch = mgr.current_session().await.unwrap();
    assert_eq!(retained_before_dispatch.access_token, "old-at");
    assert_eq!(
        retained_before_dispatch.refresh_token.as_deref(),
        Some("spent-rt")
    );

    // Phase 2: Allow the WAL write (`refresh_token: None`), then fail ONLY the rotated-session
    // persistence (mode 2).
    store.fail_mode.store(2, Ordering::SeqCst);
    let err = provider.access_token().await.unwrap_err();
    assert!(matches!(err, DomainError::Storage(_)));
    assert_eq!(token_hits.load(Ordering::SeqCst), 1);

    // On disk, WAL has durably erased `spent-rt` (`None`) so a crash can NEVER replay it.
    let on_disk = mgr.read_stored_session().unwrap().unwrap();
    assert!(
        on_disk.refresh_token.is_none(),
        "disk session must have WAL-erased refresh_token=None after dispatch"
    );

    // Even AFTER the detached refresh task has already finished and cleared `inflight_refresh`,
    // `drain_inflight_refresh()` MUST still surface the persistence failure AND the rotated
    // credentials MUST be retained in memory (so logout gets the rotated bearer and a retry
    // after storage recovers persists the rotated token without replaying `spent-rt`)!
    let drain_err = mgr.drain_inflight_refresh().await.unwrap_err();
    assert!(matches!(drain_err, DomainError::Storage(msg) if msg.contains("disk full")));
    let retained = mgr.current_session().await.unwrap();
    assert_eq!(retained.access_token, "rotated-unpersisted");
    assert_eq!(retained.refresh_token.as_deref(), Some("next-rt"));

    // Once storage recovers, `drain_inflight_refresh()` persists the retained rotated credentials!
    store.fail_mode.store(0, Ordering::SeqCst);
    mgr.drain_inflight_refresh().await.unwrap();
    let stored = mgr.read_stored_session().unwrap().unwrap();
    assert_eq!(stored.access_token, "rotated-unpersisted");
    assert_eq!(stored.refresh_token.as_deref(), Some("next-rt"));
    assert_eq!(token_hits.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn failed_after_dispatch_refresh_never_replays_spent_token_after_settling() {
    let token_hits = Arc::new(AtomicUsize::new(0));
    let token_hits_srv = token_hits.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let hits = token_hits_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let req = String::from_utf8_lossy(&buf[..n]);
                let first = req.lines().next().unwrap_or("");
                let (status, body) = if first.starts_with("POST /token-v1") {
                    hits.fetch_add(1, Ordering::SeqCst);
                    (502, r#"{"error":"upstream_timeout"}"#)
                } else {
                    (404, "{}")
                };
                let resp = format!(
                    "HTTP/1.1 {status} ERR\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let meta_v1 = alkemio_auth::AuthMetadata {
        issuer: base.to_string(),
        authorization_endpoint: base.join("/auth-v1").unwrap().to_string(),
        token_endpoint: base.join("/token-v1").unwrap().to_string(),
        revocation_endpoint: None,
        registration_endpoint: None,
        account_management_uri: None,
    };
    let secure_store = Arc::new(InMemorySecureStore::default());
    let mgr = Arc::new(
        TokenManager::new(
            OidcClient::new(reqwest::Client::new()),
            OidcConfig::default(),
            secure_store.clone(),
        )
        .unwrap(),
    );
    let actor = ActorId(Uuid::new_v4());
    let g = mgr
        .set_session_with_metadata(
            AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor,
                matrix_user_id: format!("@{}:alkem.io", actor.0),
                device_id: DeviceId("dev-after-dispatch".into()),
                access_token: "expired-at".into(),
                refresh_token: Some("single-use-spent-rt".into()),
                expires_at_unix_secs: Some(1),
            },
            Some(meta_v1),
        )
        .await
        .unwrap();
    let provider = mgr.scoped_provider(g);

    // First refresh dispatches `single-use-spent-rt` and receives ambiguous 502.
    assert!(provider.access_token().await.is_err());
    assert_eq!(token_hits.load(Ordering::SeqCst), 1);

    // After the task settles, neither a subsequent foreground refresh, logout, NOR a cold
    // restart through a fresh `TokenManager` reading the same `SecureStore` may replay the spent token!
    assert!(matches!(
        provider.access_token().await,
        Err(DomainError::Unauthenticated(_))
    ));
    let crash_rec = alkemio_auth::read_stored_session_record(&*secure_store)
        .unwrap()
        .unwrap();
    assert!(crash_rec.session.refresh_token.is_none());
    let (_, logout_provider) = mgr.take_session_for_logout().await.unwrap().unwrap();
    assert!(matches!(
        logout_provider.access_token().await,
        Err(DomainError::Unauthenticated(_))
    ));
    drop(provider);
    drop(mgr);
    let fresh_mgr = Arc::new(
        TokenManager::new(
            OidcClient::new(reqwest::Client::new()),
            OidcConfig::default(),
            secure_store,
        )
        .unwrap(),
    );
    assert!(fresh_mgr.restore_session().await.unwrap().is_none());
    assert_eq!(token_hits.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn restore_matching_session_rejects_changed_graphql_url() {
    let store = Arc::new(InMemorySecureStore::default());
    let mgr = TokenManager::new(
        OidcClient::new(reqwest::Client::new()),
        OidcConfig::default(),
        store.clone(),
    )
    .unwrap();
    let actor = ActorId(Uuid::new_v4());
    let expected = AuthSession {
        homeserver_url: Url::parse("https://alkem.io").unwrap(),
        graphql_url: Url::parse("https://alkem.io/graphql").unwrap(),
        server_name: "alkem.io".into(),
        actor_id: actor,
        matrix_user_id: format!("@{}:alkem.io", actor.0),
        device_id: DeviceId("dev-gql".into()),
        access_token: "at-1".into(),
        refresh_token: Some("rt-1".into()),
        expires_at_unix_secs: Some(9_999_999_999),
    };
    let mut swapped = expected.clone();
    swapped.graphql_url = Url::parse("https://other.alkem.io/graphql").unwrap();
    swapped.access_token = "at-other".into();
    drop(mgr);
    let mgr_other = TokenManager::new(
        OidcClient::new(reqwest::Client::new()),
        OidcConfig::default(),
        store.clone(),
    )
    .unwrap();
    mgr_other.set_session(swapped).await.unwrap();
    drop(mgr_other);

    let mgr_restore = TokenManager::new(
        OidcClient::new(reqwest::Client::new()),
        OidcConfig::default(),
        store,
    )
    .unwrap();
    let err = mgr_restore
        .restore_matching_session(&expected)
        .await
        .unwrap_err();
    assert!(matches!(err, DomainError::Unauthenticated(_)));
}

#[tokio::test]
async fn queued_refresh_uses_generation_bound_metadata_not_replacement_endpoint() {
    let ep1_hits = Arc::new(AtomicUsize::new(0));
    let ep2_hits = Arc::new(AtomicUsize::new(0));
    let disc_started = Arc::new(tokio::sync::Notify::new());
    let disc_release = Arc::new(tokio::sync::Notify::new());
    let ep1_hits_srv = ep1_hits.clone();
    let ep2_hits_srv = ep2_hits.clone();
    let disc_started_srv = disc_started.clone();
    let disc_release_srv = disc_release.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_str = format!("http://{addr}");

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let base_url = base_str.clone();
            let ep1 = ep1_hits_srv.clone();
            let ep2 = ep2_hits_srv.clone();
            let started = disc_started_srv.clone();
            let release = disc_release_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let req = String::from_utf8_lossy(&buf[..n]);
                let first = req.lines().next().unwrap_or("");
                let (status, body) = if first.starts_with("GET /_matrix/client/v1/auth_metadata") {
                    started.notify_waiters();
                    release.notified().await;
                    (
                        200,
                        format!(
                            r#"{{"issuer":"{base_url}/","authorization_endpoint":"{base_url}/auth-v1","token_endpoint":"{base_url}/token-v1"}}"#
                        ),
                    )
                } else if first.starts_with("POST /token-v1") {
                    ep1.fetch_add(1, Ordering::SeqCst);
                    (
                        200,
                        r#"{"access_token":"v1-at","token_type":"Bearer","expires_in":600,"refresh_token":"v1-rt-2"}"#.to_string(),
                    )
                } else if first.starts_with("POST /token-v2") {
                    ep2.fetch_add(1, Ordering::SeqCst);
                    (
                        200,
                        r#"{"access_token":"v2-at","token_type":"Bearer","expires_in":600,"refresh_token":"v2-rt-2"}"#.to_string(),
                    )
                } else {
                    (404, "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let meta_v2 = alkemio_auth::AuthMetadata {
        issuer: base.to_string(),
        authorization_endpoint: base.join("/auth-v2").unwrap().to_string(),
        token_endpoint: base.join("/token-v2").unwrap().to_string(),
        revocation_endpoint: None,
        registration_endpoint: None,
        account_management_uri: None,
    };

    let mgr = Arc::new(
        TokenManager::new(
            OidcClient::new(reqwest::Client::new()),
            OidcConfig::default(),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    let actor = ActorId(Uuid::new_v4());
    let sess1 = AuthSession {
        homeserver_url: base.clone(),
        graphql_url: base.join("/graphql").unwrap(),
        server_name: "alkem.io".into(),
        actor_id: actor,
        matrix_user_id: format!("@{}:alkem.io", actor.0),
        device_id: DeviceId("dev-v1".into()),
        access_token: "expired-v1".into(),
        refresh_token: Some("rt-v1".into()),
        expires_at_unix_secs: Some(1),
    };
    let g1 = mgr.set_session(sess1.clone()).await.unwrap();
    let p1 = mgr.scoped_provider(g1);

    // Reserve gen-1's refresh and pause BEFORE token dispatch, THEN replace with gen-2 (`meta_v2`)!
    let refresh_task = tokio::spawn(async move { p1.access_token().await });
    disc_started.notified().await;
    let mut sess2 = sess1;
    sess2.device_id = DeviceId("dev-v2".into());
    sess2.access_token = "fresh-v2".into();
    sess2.refresh_token = Some("rt-v2".into());
    sess2.expires_at_unix_secs = Some(9_999_999_999);
    let (_, displaced) = mgr
        .replace_session_with_metadata(sess2, Some(meta_v2))
        .await
        .unwrap();
    disc_release.notify_waiters();
    assert!(matches!(
        refresh_task.await.unwrap(),
        Err(DomainError::Unauthenticated(_))
    ));

    // Displaced gen-1 logout provider MUST refresh via gen-1's `/token-v1` (NEVER gen-2's `/token-v2`)!
    // (The pre-WAL and post-WAL bound-metadata replacement cases are verified deterministically via
    // oneshot barriers in `token::tests::deterministic_pre_wal_and_post_wal_bound_metadata_replacement`.)
    let (_, displaced_provider) = displaced.expect("expected displaced logout provider");
    let tok = displaced_provider.access_token().await.unwrap();
    assert_eq!(tok, "v1-at");
    assert_eq!(ep1_hits.load(Ordering::SeqCst), 1);
    assert_eq!(ep2_hits.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn logout_during_cold_discovery_restores_unspent_refresh_token_and_preserves_metadata() {
    let discover_started = Arc::new(tokio::sync::Notify::new());
    let discover_release = Arc::new(tokio::sync::Notify::new());
    let discover_hits = Arc::new(AtomicUsize::new(0));
    let v1_hits = Arc::new(AtomicUsize::new(0));
    let v2_hits = Arc::new(AtomicUsize::new(0));
    let discover_started_srv = discover_started.clone();
    let discover_release_srv = discover_release.clone();
    let discover_hits_srv = discover_hits.clone();
    let v1_hits_srv = v1_hits.clone();
    let v2_hits_srv = v2_hits.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_str = format!("http://{addr}");

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let base_url = base_str.clone();
            let started = discover_started_srv.clone();
            let release = discover_release_srv.clone();
            let d_hits = discover_hits_srv.clone();
            let h1 = v1_hits_srv.clone();
            let h2 = v2_hits_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let req = String::from_utf8_lossy(&buf[..n]);
                let first = req.lines().next().unwrap_or("");
                let (status, body) = if first.starts_with("GET /_matrix/client/v1/auth_metadata") {
                    let n = d_hits.fetch_add(1, Ordering::SeqCst) + 1;
                    if n == 1 {
                        started.notify_waiters();
                        release.notified().await;
                        (
                            200,
                            format!(
                                r#"{{"issuer":"{base_url}/","authorization_endpoint":"{base_url}/auth","token_endpoint":"{base_url}/token-v1"}}"#
                            ),
                        )
                    } else {
                        // A second rediscovery would point somewhere else — must NOT be used!
                        (
                            200,
                            format!(
                                r#"{{"issuer":"{base_url}/","authorization_endpoint":"{base_url}/auth","token_endpoint":"{base_url}/token-v2"}}"#
                            ),
                        )
                    }
                } else if first.starts_with("POST /token-v1") {
                    let c = h1.fetch_add(1, Ordering::SeqCst) + 1;
                    (
                        200,
                        format!(
                            r#"{{"access_token":"logout-at-{c}","token_type":"Bearer","expires_in":600,"refresh_token":"logout-rt-{c}"}}"#
                        ),
                    )
                } else if first.starts_with("POST /token-v2") {
                    h2.fetch_add(1, Ordering::SeqCst);
                    (500, "{}".to_string())
                } else {
                    (404, "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let mgr = Arc::new(
        TokenManager::new(
            OidcClient::new(reqwest::Client::new()),
            OidcConfig::default(),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    let actor = ActorId(Uuid::new_v4());
    let g = mgr
        .set_session(AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: format!("@{}:alkem.io", actor.0),
            device_id: DeviceId("dev-cold".into()),
            access_token: "expired-cold-at".into(),
            refresh_token: Some("unspent-cold-rt".into()),
            expires_at_unix_secs: Some(1),
        })
        .await
        .unwrap();
    let provider = mgr.scoped_provider(g);

    // Start cold-restore refresh (blocks inside discovery), then log out BEFORE discovery returns!
    let pending = tokio::spawn(async move { provider.access_token().await });
    discover_started.notified().await;
    let (_, logout_provider) = mgr.take_session_for_logout().await.unwrap().unwrap();
    discover_release.notify_waiters();
    assert!(matches!(
        pending.await.unwrap(),
        Err(DomainError::Unauthenticated(_))
    ));

    // `LogoutTokenProvider` recovers the unspent refresh token AND the discovered `/token-v1`
    // metadata, refreshes cleanly on `/token-v1`, and even a follow-up `refresh_rejected` keeps
    // using `/token-v1` without rediscovering `/token-v2`!
    let tok1 = logout_provider.access_token().await.unwrap();
    assert_eq!(tok1, "logout-at-1");
    let tok2 = logout_provider.refresh_rejected(&tok1).await.unwrap();
    assert_eq!(tok2, "logout-at-2");
    assert_eq!(discover_hits.load(Ordering::SeqCst), 1);
    assert_eq!(v1_hits.load(Ordering::SeqCst), 2);
    assert_eq!(v2_hits.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn missing_or_identical_rotated_refresh_token_never_resurrects_spent_rt() {
    let case = Arc::new(AtomicUsize::new(0));
    let case_srv = case.clone();
    let token_hits = Arc::new(AtomicUsize::new(0));
    let token_hits_srv = token_hits.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let c = case_srv.clone();
            let hits = token_hits_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let _ = socket.read(&mut buf).await;
                hits.fetch_add(1, Ordering::SeqCst);
                let body = match c.load(Ordering::SeqCst) {
                    0 => r#"{"access_token":"at-no-rt","token_type":"Bearer","expires_in":600}"#,
                    _ => {
                        r#"{"access_token":"at-same-rt","token_type":"Bearer","expires_in":600,"refresh_token":"spent-rt"}"#
                    }
                };
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let meta = alkemio_auth::AuthMetadata {
        issuer: base.to_string(),
        authorization_endpoint: base.join("/auth").unwrap().to_string(),
        token_endpoint: base.join("/token").unwrap().to_string(),
        revocation_endpoint: None,
        registration_endpoint: None,
        account_management_uri: None,
    };

    for (idx, expected_at) in [(0usize, "at-no-rt"), (1usize, "at-same-rt")] {
        case.store(idx, Ordering::SeqCst);
        let mgr = Arc::new(
            TokenManager::new(
                OidcClient::hardened().unwrap(),
                OidcConfig::default(),
                Arc::new(InMemorySecureStore::default()),
            )
            .unwrap(),
        );
        let actor = ActorId(Uuid::new_v4());
        let g = mgr
            .set_session_with_metadata(
                AuthSession {
                    homeserver_url: base.clone(),
                    graphql_url: base.join("/graphql").unwrap(),
                    server_name: "alkem.io".into(),
                    actor_id: actor,
                    matrix_user_id: format!("@{}:alkem.io", actor.0),
                    device_id: DeviceId(format!("dev-no-resurrect-{idx}")),
                    access_token: "old-at".into(),
                    refresh_token: Some("spent-rt".into()),
                    expires_at_unix_secs: Some(1),
                },
                Some(meta.clone()),
            )
            .await
            .unwrap();
        let p = mgr.scoped_provider(g);
        assert_eq!(p.access_token().await.unwrap(), expected_at);
        assert!(mgr.current_session().await.unwrap().refresh_token.is_none());
        assert!(
            mgr.read_stored_session()
                .unwrap()
                .unwrap()
                .refresh_token
                .is_none()
        );
        // Rejecting the new access token MUST fail Unauthenticated rather than replaying `spent-rt`.
        assert!(matches!(
            p.refresh_rejected(expected_at).await,
            Err(DomainError::Unauthenticated(_))
        ));
    }
    assert_eq!(token_hits.load(Ordering::SeqCst), 2);
}

#[tokio::test]
async fn dirty_retry_cold_restore_and_reversible_shutdown_invariants() {
    use alkemio_auth::SecureStore;
    use alkemio_domain::DomainResult;
    use std::sync::atomic::AtomicU8;

    struct ControllableStore {
        inner: InMemorySecureStore,
        fail_mode: AtomicU8, // 0 = ok, 1 = fail rotated writes
    }

    impl SecureStore for ControllableStore {
        fn get(&self, key: &str) -> DomainResult<Option<String>> {
            self.inner.get(key)
        }
        fn set(&self, key: &str, value: &str) -> DomainResult<()> {
            if self.fail_mode.load(Ordering::SeqCst) == 1 && value.contains("rot-at-1") {
                return Err(DomainError::Storage("keychain locked".into()));
            }
            self.inner.set(key, value)
        }
        fn delete(&self, key: &str) -> DomainResult<()> {
            self.inner.delete(key)
        }
    }

    let token_hits = Arc::new(AtomicUsize::new(0));
    let token_hits_srv = token_hits.clone();
    let pause_second = Arc::new(std::sync::atomic::AtomicBool::new(false));
    let pause_second_srv = pause_second.clone();
    let second_started = Arc::new(tokio::sync::Notify::new());
    let second_started_srv = second_started.clone();
    let release_second = Arc::new(tokio::sync::Notify::new());
    let release_second_srv = release_second.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let hits = token_hits_srv.clone();
            let p2 = pause_second_srv.clone();
            let s2 = second_started_srv.clone();
            let r2 = release_second_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let _ = socket.read(&mut buf).await;
                let n = hits.fetch_add(1, Ordering::SeqCst) + 1;
                if n >= 2 && p2.load(Ordering::SeqCst) {
                    s2.notify_waiters();
                    r2.notified().await;
                }
                let body = format!(
                    r#"{{"access_token":"rot-at-{n}","token_type":"Bearer","expires_in":600,"refresh_token":"rot-rt-{n}"}}"#
                );
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let meta = alkemio_auth::AuthMetadata {
        issuer: base.to_string(),
        authorization_endpoint: base.join("/auth").unwrap().to_string(),
        token_endpoint: base.join("/token").unwrap().to_string(),
        revocation_endpoint: None,
        registration_endpoint: None,
        account_management_uri: None,
    };
    let store = Arc::new(ControllableStore {
        inner: InMemorySecureStore::default(),
        fail_mode: AtomicU8::new(0),
    });
    let mgr = Arc::new(
        TokenManager::new(
            OidcClient::hardened().unwrap(),
            OidcConfig::default(),
            store.clone(),
        )
        .unwrap(),
    );
    let actor = ActorId(Uuid::new_v4());
    let g1 = mgr
        .set_session_with_metadata(
            AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor,
                matrix_user_id: format!("@{}:alkem.io", actor.0),
                device_id: DeviceId("dev-dirty".into()),
                access_token: "old-at".into(),
                refresh_token: Some("rt-0".into()),
                expires_at_unix_secs: Some(1),
            },
            Some(meta.clone()),
        )
        .await
        .unwrap();
    let p1 = mgr.scoped_provider(g1);

    // 1. Trigger a rotation whose persistence fails -> `rot-at-1`/`rot-rt-1` stays dirty in RAM.
    store.fail_mode.store(1, Ordering::SeqCst);
    assert!(matches!(
        p1.access_token().await,
        Err(DomainError::Storage(_))
    ));

    // 2. Cold `restore_session` while RAM is active/dirty MUST NOT overwrite live RAM state with
    //    the stale disk session (which has `refresh_token: None`).
    let (restored, restored_gen) = mgr.restore_session().await.unwrap().unwrap();
    assert_eq!(restored_gen, g1);
    assert_eq!(restored.access_token, "rot-at-1");
    assert_eq!(restored.refresh_token.as_deref(), Some("rot-rt-1"));

    // 3. Reversible `shutdown_and_drain()` fails on dirty persistence WITHOUT closing the manager!
    let shut_err = mgr.shutdown_and_drain().await.unwrap_err();
    assert!(matches!(shut_err, DomainError::Storage(_)));

    // 4. Manager is still live: once storage recovers, a second `shutdown_and_drain()` persists
    //    `rot-at-1`/`rot-rt-1` and closes cleanly! (The deterministic admission-fence barrier
    //    test lives in `token::tests::deterministic_shutdown_admission_fence_and_nonblocking_force_shutdown`.)
    store.fail_mode.store(0, Ordering::SeqCst);
    assert_eq!(p1.access_token().await.unwrap(), "rot-at-1");
    pause_second.store(true, Ordering::SeqCst);

    let p1_inflight = p1.clone();
    let inflight_call = tokio::spawn(async move { p1_inflight.refresh_rejected("rot-at-1").await });
    second_started.notified().await;

    let mgr_shut = mgr.clone();
    let shut_task = tokio::spawn(async move { mgr_shut.shutdown_and_drain().await });
    release_second.notify_waiters();
    shut_task.await.unwrap().unwrap();
    let inflight_res = inflight_call.await.unwrap();
    assert!(
        matches!(inflight_res, Ok(ref t) if t == "rot-at-2")
            || matches!(inflight_res, Err(DomainError::Unavailable(_))),
        "expected inflight caller to observe rot-at-2 or Unavailable after shutdown, got {inflight_res:?}"
    );
    assert!(matches!(
        p1.refresh_rejected("rot-at-2").await,
        Err(DomainError::Unavailable(_))
    ));
    let stored = mgr.read_stored_session().unwrap().unwrap();
    assert_eq!(stored.access_token, "rot-at-2");
    assert_eq!(stored.refresh_token.as_deref(), Some("rot-rt-2"));
    assert_eq!(token_hits.load(Ordering::SeqCst), 2);

    // 5. Also verify `force_shutdown()` closes cleanly even when dirty persistence keeps failing.
    let store2 = Arc::new(ControllableStore {
        inner: InMemorySecureStore::default(),
        fail_mode: AtomicU8::new(0),
    });
    let mgr2 = Arc::new(
        TokenManager::new(
            OidcClient::hardened().unwrap(),
            OidcConfig::default(),
            store2.clone(),
        )
        .unwrap(),
    );
    let g_force = mgr2
        .set_session_with_metadata(
            AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor,
                matrix_user_id: format!("@{}:alkem.io", actor.0),
                device_id: DeviceId("dev-force".into()),
                access_token: "old-at".into(),
                refresh_token: Some("rt-force".into()),
                expires_at_unix_secs: Some(1),
            },
            Some(meta),
        )
        .await
        .unwrap();
    store2.fail_mode.store(1, Ordering::SeqCst);
    pause_second.store(false, Ordering::SeqCst);
    let _ = mgr2.scoped_provider(g_force).access_token().await;
    mgr2.force_shutdown().await;
    assert!(matches!(
        mgr2.scoped_provider(g_force).access_token().await,
        Err(DomainError::Unavailable(_))
    ));
}

#[tokio::test]
async fn force_refresh_current_rejects_interleaved_account_switch() {
    let started = Arc::new(tokio::sync::Notify::new());
    let started_srv = started.clone();
    let release = Arc::new(tokio::sync::Notify::new());
    let release_srv = release.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let s = started_srv.clone();
            let r = release_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let _ = socket.read(&mut buf).await;
                s.notify_waiters();
                r.notified().await;
                let body = r#"{"access_token":"acct-a-rotated","token_type":"Bearer","expires_in":600,"refresh_token":"acct-a-rt2"}"#;
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let meta = alkemio_auth::AuthMetadata {
        issuer: base.to_string(),
        authorization_endpoint: base.join("/auth").unwrap().to_string(),
        token_endpoint: base.join("/token").unwrap().to_string(),
        revocation_endpoint: None,
        registration_endpoint: None,
        account_management_uri: None,
    };
    let mgr = Arc::new(
        TokenManager::new(
            OidcClient::hardened().unwrap(),
            OidcConfig::default(),
            Arc::new(InMemorySecureStore::default()),
        )
        .unwrap(),
    );
    let actor_a = ActorId(Uuid::new_v4());
    let actor_b = ActorId(Uuid::new_v4());
    mgr.set_session_with_metadata(
        AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_a,
            matrix_user_id: format!("@{}:alkem.io", actor_a.0),
            device_id: DeviceId("dev-a".into()),
            access_token: "acct-a-at".into(),
            refresh_token: Some("acct-a-rt".into()),
            expires_at_unix_secs: Some(9_999_999_999),
        },
        Some(meta.clone()),
    )
    .await
    .unwrap();

    let mgr_task = mgr.clone();
    let refresh_task = tokio::spawn(async move { mgr_task.force_refresh_current().await });
    started.notified().await;

    // Switch to Account B while Account A's `force_refresh_current()` is in flight!
    mgr.set_session_with_metadata(
        AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor_b,
            matrix_user_id: format!("@{}:alkem.io", actor_b.0),
            device_id: DeviceId("dev-b".into()),
            access_token: "acct-b-secret-at".into(),
            refresh_token: Some("acct-b-secret-rt".into()),
            expires_at_unix_secs: Some(9_999_999_999),
        },
        Some(meta),
    )
    .await
    .unwrap();
    release.notify_waiters();

    let err = refresh_task.await.unwrap().unwrap_err();
    assert!(matches!(err, DomainError::Unauthenticated(_)));
}

#[tokio::test]
async fn blocked_keychain_write_honors_shutdown_timeout_and_nonblocking_force_shutdown() {
    use alkemio_auth::SecureStore;
    use alkemio_domain::DomainResult;
    use std::sync::atomic::AtomicBool;
    use std::sync::mpsc;

    struct BlockingSecureStore {
        inner: InMemorySecureStore,
        block_next_set: AtomicBool,
        blocked_tx: Mutex<Option<mpsc::Sender<()>>>,
        release_rx: Mutex<Option<mpsc::Receiver<()>>>,
    }

    impl SecureStore for BlockingSecureStore {
        fn get(&self, key: &str) -> DomainResult<Option<String>> {
            self.inner.get(key)
        }
        fn set(&self, key: &str, value: &str) -> DomainResult<()> {
            if self.block_next_set.swap(false, Ordering::SeqCst) {
                if let Some(tx) = self.blocked_tx.lock().unwrap().take() {
                    let _ = tx.send(());
                }
                if let Some(rx) = self.release_rx.lock().unwrap().take() {
                    let _ = rx.recv();
                }
            }
            self.inner.set(key, value)
        }
        fn delete(&self, key: &str) -> DomainResult<()> {
            self.inner.delete(key)
        }
    }

    let (blocked_tx, blocked_rx) = mpsc::channel();
    let (release_tx, release_rx) = mpsc::channel();
    let store = Arc::new(BlockingSecureStore {
        inner: InMemorySecureStore::default(),
        block_next_set: AtomicBool::new(false),
        blocked_tx: Mutex::new(Some(blocked_tx)),
        release_rx: Mutex::new(Some(release_rx)),
    });
    let mgr = Arc::new(
        TokenManager::new(
            OidcClient::hardened().unwrap(),
            OidcConfig::default(),
            store.clone(),
        )
        .unwrap(),
    );
    let actor = ActorId(Uuid::new_v4());
    let base = Url::parse("http://127.0.0.1:9").unwrap();
    let sess = AuthSession {
        homeserver_url: base.clone(),
        graphql_url: base.join("/graphql").unwrap(),
        server_name: "alkem.io".into(),
        actor_id: actor,
        matrix_user_id: format!("@{}:alkem.io", actor.0),
        device_id: DeviceId("dev-kc".into()),
        access_token: "at-kc".into(),
        refresh_token: Some("rt-kc".into()),
        expires_at_unix_secs: Some(9_999_999_999),
    };

    // Wedge a synchronous Keychain `set()` inside `spawn_blocking`.
    store.block_next_set.store(true, Ordering::SeqCst);
    let mgr_set = mgr.clone();
    let wedged_write = tokio::spawn(async move { mgr_set.set_session(sess).await });
    tokio::task::spawn_blocking(move || blocked_rx.recv().unwrap())
        .await
        .unwrap();

    // 1. Bounded `shutdown_and_drain()` MUST time out cleanly (Tokio timer is NOT blocked).
    assert!(
        tokio::time::timeout(
            std::time::Duration::from_millis(80),
            mgr.shutdown_and_drain()
        )
        .await
        .is_err(),
        "expected shutdown_and_drain to time out while Keychain write is wedged"
    );

    // 2. `force_shutdown()` ("Quit Anyway") MUST return immediately without waiting on Keychain!
    tokio::time::timeout(std::time::Duration::from_millis(150), mgr.force_shutdown())
        .await
        .expect("force_shutdown must not block on a wedged synchronous SecureStore call");

    let _ = release_tx.send(());
    let _ = wedged_write.await;
}

#[tokio::test]
async fn uncertain_post_rename_store_failure_reconciles_disk_with_ram() {
    use alkemio_auth::SecureStore;
    use alkemio_domain::DomainResult;
    use std::sync::atomic::AtomicU8;

    // Simulates post-rename directory fsync failures on `amsg.auth.session.head` (or all keys):
    // mode 0 = normal
    // mode 1 = mutate-then-fail ONCE on `head` (rollback succeeds)
    // mode 2 = mutate-then-fail ALL writes on `head` (rollback fails -> RestoreHead reconciles on recovery)
    // mode 3 = fail BEFORE mutating on inactive slot write
    struct PostRenameFailStore {
        inner: InMemorySecureStore,
        mode: AtomicU8,
    }

    impl SecureStore for PostRenameFailStore {
        fn get(&self, key: &str) -> DomainResult<Option<String>> {
            self.inner.get(key)
        }
        fn set(&self, key: &str, value: &str) -> DomainResult<()> {
            let m = self.mode.load(Ordering::SeqCst);
            if m == 3 && key != "amsg.auth.session.head" {
                return Err(DomainError::Storage("slot write failed".into()));
            }
            self.inner.set(key, value)?;
            if key == "amsg.auth.session.head" {
                match m {
                    1 => {
                        self.mode.store(0, Ordering::SeqCst);
                        return Err(DomainError::Storage(
                            "dir sync failed after head rename".into(),
                        ));
                    }
                    2 => {
                        return Err(DomainError::Storage(
                            "dir sync persistently failing on head".into(),
                        ));
                    }
                    _ => {}
                }
            }
            Ok(())
        }
        fn delete(&self, key: &str) -> DomainResult<()> {
            self.inner.delete(key)
        }
    }

    let store = Arc::new(PostRenameFailStore {
        inner: InMemorySecureStore::default(),
        mode: AtomicU8::new(0),
    });
    let mgr = Arc::new(
        TokenManager::new(
            OidcClient::hardened().unwrap(),
            OidcConfig::default(),
            store.clone(),
        )
        .unwrap(),
    );
    let base = Url::parse("https://alkem.io").unwrap();
    let make_sess = |dev: &str, at: &str| {
        let actor = ActorId(Uuid::new_v4());
        AuthSession {
            homeserver_url: base.clone(),
            graphql_url: base.join("/graphql").unwrap(),
            server_name: "alkem.io".into(),
            actor_id: actor,
            matrix_user_id: format!("@{}:alkem.io", actor.0),
            device_id: DeviceId(dev.into()),
            access_token: at.into(),
            refresh_token: Some(format!("rt-{dev}")),
            expires_at_unix_secs: Some(9_999_999_999),
        }
    };

    // 1. Initial login fails post-rename on `head` (rollback succeeds) -> confirmed not persisted!
    store.mode.store(1, Ordering::SeqCst);
    let init_err = mgr
        .replace_session_with_metadata_checked(make_sess("init", "at-init"), None)
        .await
        .err()
        .expect("expected Storage error");
    assert!(matches!(init_err.error, DomainError::Storage(_)));
    assert!(!init_err.may_have_persisted());
    assert!(mgr.read_stored_session().unwrap().is_none());

    // 2. Active session A -> switch to B fails on inactive slot write -> `head` stays cleanly on A!
    let sess_a = make_sess("dev-a", "at-a");
    let sess_b = make_sess("dev-b", "at-b");
    mgr.set_session(sess_a.clone()).await.unwrap();
    store.mode.store(3, Ordering::SeqCst);
    let slot_err = mgr
        .replace_session_with_metadata_checked(sess_b.clone(), None)
        .await
        .err()
        .unwrap();
    assert!(!slot_err.may_have_persisted());
    assert_eq!(
        mgr.read_stored_session().unwrap().unwrap().access_token,
        "at-a"
    );

    // 3. Active session A -> switch to B mutates `head` then fails persistently (rollback ALSO
    //    fails!): MUST report `may_have_persisted == true` (so caller NEVER revokes a restorable
    //    credential), reject subsequent logins until reconciled (preserving original rollback
    //    target A!), and reconcile `head` cleanly back to A once storage recovers!
    store.mode.store(2, Ordering::SeqCst);
    let head_err = mgr
        .replace_session_with_metadata_checked(sess_b, None)
        .await
        .err()
        .unwrap();
    assert!(matches!(head_err.error, DomainError::Storage(_)));
    assert!(head_err.may_have_persisted());
    // Subsequent login while `RestoreHead(A)` is pending MUST fail without losing target A!
    assert!(matches!(
        mgr.set_session(make_sess("dev-c", "at-c")).await,
        Err(DomainError::Storage(_))
    ));
    assert!(matches!(
        mgr.drain_inflight_refresh().await,
        Err(DomainError::Storage(_))
    ));
    store.mode.store(0, Ordering::SeqCst);
    mgr.drain_inflight_refresh().await.unwrap();
    assert_eq!(
        mgr.read_stored_session().unwrap().unwrap().access_token,
        "at-a"
    );

    // 4. Active session A -> logout fails post-rename on `head` (rollback succeeds) -> disk has A!
    store.mode.store(1, Ordering::SeqCst);
    assert!(matches!(
        mgr.take_session_for_logout().await,
        Err(DomainError::Storage(_))
    ));
    assert_eq!(
        mgr.read_stored_session().unwrap().unwrap().access_token,
        "at-a"
    );
    assert!(mgr.take_session_for_logout().await.unwrap().is_some());
    assert!(mgr.read_stored_session().unwrap().is_none());
    drop(mgr);

    // 5. Fresh CLI manager (`st.session == None`) with a different `client_id` failing on `head`
    //    MUST preserve BOTH session A AND A's self-contained `oauth_client_id`!
    let cfg_a = OidcConfig {
        client_id: "client-a".into(),
        ..OidcConfig::default()
    };
    let cfg_b = OidcConfig {
        client_id: "client-b".into(),
        ..OidcConfig::default()
    };
    let mgr_a = TokenManager::new(OidcClient::hardened().unwrap(), cfg_a, store.clone()).unwrap();
    mgr_a
        .set_session(make_sess("cli-prev", "at-cli-prev"))
        .await
        .unwrap();
    drop(mgr_a);
    let fresh_cli_b =
        TokenManager::new(OidcClient::hardened().unwrap(), cfg_b, store.clone()).unwrap();
    store.mode.store(1, Ordering::SeqCst);
    assert!(matches!(
        fresh_cli_b
            .set_session(make_sess("cli-new", "at-cli-new"))
            .await,
        Err(DomainError::Storage(_))
    ));
    let preserved = alkemio_auth::read_stored_session_record(&*store)
        .unwrap()
        .expect("saved session A must survive failed login B");
    assert_eq!(preserved.session.access_token, "at-cli-prev");
    assert_eq!(preserved.oauth_client_id, "client-a");

    // 6. Cold manager where pre-write `get()` fails while `set()` would succeed ->
    //    MUST fail BEFORE touching storage (ZERO `set` and ZERO `delete` calls)!
    struct FailGetOnlyStore {
        inner: InMemorySecureStore,
        fail_get: std::sync::atomic::AtomicBool,
        set_calls: AtomicUsize,
        delete_calls: AtomicUsize,
    }
    impl SecureStore for FailGetOnlyStore {
        fn get(&self, key: &str) -> DomainResult<Option<String>> {
            if self.fail_get.load(Ordering::SeqCst) {
                return Err(DomainError::Storage("keychain read error".into()));
            }
            self.inner.get(key)
        }
        fn set(&self, key: &str, value: &str) -> DomainResult<()> {
            self.set_calls.fetch_add(1, Ordering::SeqCst);
            self.inner.set(key, value)
        }
        fn delete(&self, key: &str) -> DomainResult<()> {
            self.delete_calls.fetch_add(1, Ordering::SeqCst);
            self.inner.delete(key)
        }
    }
    let fgo = Arc::new(FailGetOnlyStore {
        inner: InMemorySecureStore::default(),
        fail_get: std::sync::atomic::AtomicBool::new(false),
        set_calls: AtomicUsize::new(0),
        delete_calls: AtomicUsize::new(0),
    });
    let mgr_seed = TokenManager::new(
        OidcClient::hardened().unwrap(),
        OidcConfig::default(),
        fgo.clone(),
    )
    .unwrap();
    mgr_seed
        .set_session(make_sess("keep", "at-keep"))
        .await
        .unwrap();
    drop(mgr_seed);
    let sets_before = fgo.set_calls.load(Ordering::SeqCst);
    let dels_before = fgo.delete_calls.load(Ordering::SeqCst);
    let cold_mgr = TokenManager::new(
        OidcClient::hardened().unwrap(),
        OidcConfig::default(),
        fgo.clone(),
    )
    .unwrap();
    fgo.fail_get.store(true, Ordering::SeqCst);
    assert!(matches!(
        cold_mgr.set_session(make_sess("new", "at-new")).await,
        Err(DomainError::Storage(_))
    ));
    assert_eq!(
        fgo.set_calls.load(Ordering::SeqCst),
        sets_before,
        "failed cold pre-write get() must perform ZERO set() calls"
    );
    assert_eq!(
        fgo.delete_calls.load(Ordering::SeqCst),
        dels_before,
        "failed cold pre-write get() must perform ZERO delete() calls"
    );
    fgo.fail_get.store(false, Ordering::SeqCst);
    assert_eq!(
        cold_mgr
            .read_stored_session()
            .unwrap()
            .unwrap()
            .access_token,
        "at-keep"
    );

    // 7. Dirty rotated refresh token (`dirty-rot-rt`) in RAM while disk holds WAL-erased `None`:
    //    failed switch MUST NOT clear `SaveCurrent`, AND refresh WAL followed by restart MUST
    //    NEVER resurrect `R0` from inactive slot or legacy key!
    let rot_listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let rot_addr = rot_listener.local_addr().unwrap();
    let rot_base = Url::parse(&format!("http://{rot_addr}")).unwrap();
    tokio::spawn(async move {
        loop {
            let Ok((mut s, _)) = rot_listener.accept().await else {
                break;
            };
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let _ = s.read(&mut buf).await;
                let body = r#"{"access_token":"dirty-rot-at","token_type":"Bearer","expires_in":600,"refresh_token":"dirty-rot-rt"}"#;
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = s.write_all(resp.as_bytes()).await;
            });
        }
    });
    struct FailSpecificWriteStore {
        inner: InMemorySecureStore,
        fail_substr: Mutex<Option<String>>,
    }
    impl SecureStore for FailSpecificWriteStore {
        fn get(&self, key: &str) -> DomainResult<Option<String>> {
            self.inner.get(key)
        }
        fn set(&self, key: &str, value: &str) -> DomainResult<()> {
            if let Some(ref sub) = *self.fail_substr.lock().unwrap()
                && value.contains(sub.as_str())
            {
                return Err(DomainError::Storage("targeted write failure".into()));
            }
            self.inner.set(key, value)
        }
        fn delete(&self, key: &str) -> DomainResult<()> {
            self.inner.delete(key)
        }
    }
    let dirty_store = Arc::new(FailSpecificWriteStore {
        inner: InMemorySecureStore::default(),
        fail_substr: Mutex::new(Some("dirty-rot-at".into())),
    });
    let dirty_mgr = Arc::new(
        TokenManager::new(
            OidcClient::hardened().unwrap(),
            OidcConfig::default(),
            dirty_store.clone(),
        )
        .unwrap(),
    );
    let mut dirty_sess = make_sess("dirty-a", "old-a");
    dirty_sess.homeserver_url = rot_base.clone();
    dirty_sess.expires_at_unix_secs = Some(1);
    let rot_meta = alkemio_auth::AuthMetadata {
        issuer: rot_base.to_string(),
        authorization_endpoint: rot_base.join("/auth").unwrap().to_string(),
        token_endpoint: rot_base.join("/token").unwrap().to_string(),
        revocation_endpoint: None,
        registration_endpoint: None,
        account_management_uri: None,
    };
    // Plant a stale legacy v1 key containing `R0` too — restart after WAL MUST NEVER fall back to it!
    dirty_store
        .set(
            "amsg.auth.session.v1",
            &serde_json::to_string(&dirty_sess).unwrap(),
        )
        .unwrap();
    let g_dirty = dirty_mgr
        .set_session_with_metadata(dirty_sess, Some(rot_meta))
        .await
        .unwrap();
    assert!(matches!(
        dirty_mgr.scoped_provider(g_dirty).access_token().await,
        Err(DomainError::Storage(_))
    ));
    // Restart snapshot right after WAL + failed rotated persist MUST have `refresh_token: None` (NEVER R0)!
    let crash_restored = alkemio_auth::read_stored_session_record(&*dirty_store)
        .unwrap()
        .unwrap()
        .session;
    assert!(
        crash_restored.refresh_token.is_none(),
        "restart after refresh WAL must never resurrect R0 from inactive slot or legacy key"
    );
    // Failed switch to B leaves `SaveCurrent` intact so `drain_inflight_refresh()` saves `dirty-rot-rt`!
    *dirty_store.fail_substr.lock().unwrap() = Some("at-switch-b".into());
    assert!(matches!(
        dirty_mgr
            .set_session(make_sess("switch-b", "at-switch-b"))
            .await,
        Err(DomainError::Storage(_))
    ));
    *dirty_store.fail_substr.lock().unwrap() = None;
    dirty_mgr.drain_inflight_refresh().await.unwrap();
    let recovered = dirty_mgr.read_stored_session().unwrap().unwrap();
    assert_eq!(recovered.access_token, "dirty-rot-at");
    assert_eq!(recovered.refresh_token.as_deref(), Some("dirty-rot-rt"));
}

#[tokio::test]
async fn timed_out_shutdown_does_not_close_token_manager_when_keychain_save_finishes_later() {
    use alkemio_auth::SecureStore;
    use alkemio_domain::DomainResult;
    use std::sync::atomic::AtomicU8;
    use std::sync::mpsc;

    // mode 0 = ok, mode 1 = fail rotated write, mode 2 = block next write until released
    struct DelayedRecoveryStore {
        inner: InMemorySecureStore,
        mode: AtomicU8,
        blocked_tx: Mutex<Option<mpsc::Sender<()>>>,
        release_rx: Mutex<Option<mpsc::Receiver<()>>>,
    }

    impl SecureStore for DelayedRecoveryStore {
        fn get(&self, key: &str) -> DomainResult<Option<String>> {
            self.inner.get(key)
        }
        fn set(&self, key: &str, value: &str) -> DomainResult<()> {
            match self.mode.load(Ordering::SeqCst) {
                1 if value.contains("rot-at-later") => {
                    Err(DomainError::Storage("temporary keychain lock".into()))
                }
                2 => {
                    self.mode.store(0, Ordering::SeqCst);
                    if let Some(tx) = self.blocked_tx.lock().unwrap().take() {
                        let _ = tx.send(());
                    }
                    if let Some(rx) = self.release_rx.lock().unwrap().take() {
                        let _ = rx.recv();
                    }
                    self.inner.set(key, value)
                }
                _ => self.inner.set(key, value),
            }
        }
        fn delete(&self, key: &str) -> DomainResult<()> {
            self.inner.delete(key)
        }
    }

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
                let _ = socket.read(&mut buf).await;
                let body = r#"{"access_token":"rot-at-later","token_type":"Bearer","expires_in":600,"refresh_token":"rot-rt-later"}"#;
                let resp = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    let (blocked_tx, blocked_rx) = mpsc::channel();
    let (release_tx, release_rx) = mpsc::channel();
    let store = Arc::new(DelayedRecoveryStore {
        inner: InMemorySecureStore::default(),
        mode: AtomicU8::new(0),
        blocked_tx: Mutex::new(Some(blocked_tx)),
        release_rx: Mutex::new(Some(release_rx)),
    });
    let mgr = Arc::new(
        TokenManager::new(
            OidcClient::hardened().unwrap(),
            OidcConfig::default(),
            store.clone(),
        )
        .unwrap(),
    );
    let meta = alkemio_auth::AuthMetadata {
        issuer: base.to_string(),
        authorization_endpoint: base.join("/auth").unwrap().to_string(),
        token_endpoint: base.join("/token").unwrap().to_string(),
        revocation_endpoint: None,
        registration_endpoint: None,
        account_management_uri: None,
    };
    let actor = ActorId(Uuid::new_v4());
    let g = mgr
        .set_session_with_metadata(
            AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor,
                matrix_user_id: format!("@{}:alkem.io", actor.0),
                device_id: DeviceId("dev-cancel-save".into()),
                access_token: "old-at".into(),
                refresh_token: Some("rt-0".into()),
                expires_at_unix_secs: Some(1),
            },
            Some(meta),
        )
        .await
        .unwrap();
    let p = mgr.scoped_provider(g);

    // Make session dirty via failed rotated write.
    store.mode.store(1, Ordering::SeqCst);
    assert!(matches!(
        p.access_token().await,
        Err(DomainError::Storage(_))
    ));

    // Next shutdown flush blocks in Keychain -> shutdown times out (user cancels quit).
    store.mode.store(2, Ordering::SeqCst);
    let shut_res = tokio::time::timeout(
        std::time::Duration::from_millis(80),
        mgr.shutdown_and_drain(),
    )
    .await;
    assert!(shut_res.is_err());
    tokio::task::spawn_blocking(move || blocked_rx.recv().unwrap())
        .await
        .unwrap();

    // Keychain save now finishes AFTER the shutdown caller timed out -> manager MUST stay OPEN
    // (still serving `rot-at-later`) AND credentials are durably persisted!
    let _ = release_tx.send(());
    assert_eq!(p.access_token().await.unwrap(), "rot-at-later");
    assert_eq!(
        mgr.read_stored_session().unwrap().unwrap().access_token,
        "rot-at-later"
    );
}

#[tokio::test]
async fn restore_head_preserved_across_refresh_legacy_absent_target_and_concurrent_managers() {
    use alkemio_auth::SecureStore;
    use alkemio_domain::DomainResult;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    // Mock OAuth token server for Part 1 (refresh during pending RestoreHead).
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let base_srv = base.to_string();
    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let b = base_srv.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 4096];
                let n = socket.read(&mut buf).await.unwrap_or(0);
                let req = String::from_utf8_lossy(&buf[..n]);
                let first = req.lines().next().unwrap_or("");
                let (status, body) = if first.starts_with("GET /_matrix/client/v1/auth_metadata") {
                    (
                        200,
                        format!(
                            r#"{{"issuer":"{b}","authorization_endpoint":"{b}auth","token_endpoint":"{b}token"}}"#
                        ),
                    )
                } else if first.starts_with("POST /token") {
                    (
                        200,
                        r#"{"access_token":"at-a-rotated","token_type":"Bearer","expires_in":600,"refresh_token":"rt-a-rotated"}"#
                            .to_string(),
                    )
                } else {
                    (404, "{}".to_string())
                };
                let resp = format!(
                    "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                    body.len()
                );
                let _ = socket.write_all(resp.as_bytes()).await;
            });
        }
    });

    // Store that can fail `amsg.auth.session.head` writes (post-write or outright) and deletes
    // while allowing slot writes to succeed.
    struct HeadFailureStore {
        inner: InMemorySecureStore,
        /// 0 = ok, 1 = write head then return Storage error (and fail subsequent head set/delete)
        mode: AtomicUsize,
        first_head_written: std::sync::atomic::AtomicBool,
    }
    impl SecureStore for HeadFailureStore {
        fn get(&self, key: &str) -> DomainResult<Option<String>> {
            self.inner.get(key)
        }
        fn set(&self, key: &str, value: &str) -> DomainResult<()> {
            if key == "amsg.auth.session.head" && self.mode.load(Ordering::SeqCst) == 1 {
                if !self.first_head_written.swap(true, Ordering::SeqCst) {
                    // Mutate disk first, then return uncertain Storage error.
                    let _ = self.inner.set(key, value);
                }
                return Err(DomainError::Storage("head write failed".into()));
            }
            self.inner.set(key, value)
        }
        fn delete(&self, key: &str) -> DomainResult<()> {
            if key == "amsg.auth.session.head" && self.mode.load(Ordering::SeqCst) == 1 {
                return Err(DomainError::Storage("head delete failed".into()));
            }
            self.inner.delete(key)
        }
    }

    let actor_a = ActorId(Uuid::new_v4());
    let actor_b = ActorId(Uuid::new_v4());
    let make_sess = |actor: ActorId, dev: &str, at: &str, rt: &str, exp: Option<i64>| AuthSession {
        homeserver_url: base.clone(),
        graphql_url: base.join("/graphql").unwrap(),
        server_name: "alkem.io".into(),
        actor_id: actor,
        matrix_user_id: format!("@{}:alkem.io", actor.0),
        device_id: DeviceId(dev.into()),
        access_token: at.into(),
        refresh_token: Some(rt.into()),
        expires_at_unix_secs: exp,
    };

    // Part 1 (Finding 1): Active session A -> failed switch to B leaves `RestoreHead(A)` pending.
    // Refreshing A while `head` writes still fail MUST NOT erase `RestoreHead(A)`!
    let store1 = Arc::new(HeadFailureStore {
        inner: InMemorySecureStore::default(),
        mode: AtomicUsize::new(0),
        first_head_written: std::sync::atomic::AtomicBool::new(false),
    });
    let mgr1 = Arc::new(
        TokenManager::new(
            OidcClient::hardened().unwrap(),
            OidcConfig::default(),
            store1.clone(),
        )
        .unwrap(),
    );
    let g_a = mgr1
        .set_session(make_sess(actor_a, "dev-a", "at-a1", "rt-a1", Some(1)))
        .await
        .unwrap();

    store1.mode.store(1, Ordering::SeqCst);
    let sw_err = mgr1
        .replace_session_with_metadata_checked(
            make_sess(actor_b, "dev-b", "at-b1", "rt-b1", Some(9_999_999_999)),
            None,
        )
        .await
        .err()
        .expect("head write must fail");
    assert!(sw_err.may_have_persisted());
    let rejected_b_id = sw_err.uncertain_slot_id.expect("uncertain slot id");
    // Disk currently points to B while RAM is still A!
    assert_eq!(
        alkemio_auth::read_stored_session_record(&*store1)
            .unwrap()
            .unwrap()
            .session
            .access_token,
        "at-b1"
    );

    // Trigger refresh on A while `head` writes STILL fail (slot writes succeed):
    let p_a = mgr1.scoped_provider(g_a);
    assert_eq!(p_a.access_token().await.unwrap(), "at-a-rotated");

    // `RestoreHead(A)` MUST STILL be pending: `shutdown_and_drain()` MUST fail while `head` fails!
    assert!(matches!(
        mgr1.shutdown_and_drain().await,
        Err(DomainError::Storage(_))
    ));

    // Once `head` writes heal, `shutdown_and_drain()` reconciles `head` back to A, emits
    // `rejected_b_id`, AND persists rotated `rt-a-rotated`!
    store1.mode.store(0, Ordering::SeqCst);
    mgr1.shutdown_and_drain().await.unwrap();
    assert_eq!(
        mgr1.take_reconciled_rejected_slots().await,
        vec![rejected_b_id]
    );
    let restored = alkemio_auth::read_stored_session_record(&*store1)
        .unwrap()
        .expect("session A must be restored, not B");
    assert_eq!(restored.session.actor_id, actor_a);
    assert_eq!(restored.session.access_token, "at-a-rotated");
    assert_eq!(
        restored.session.refresh_token.as_deref(),
        Some("rt-a-rotated")
    );

    // Part 2 (Finding 2): Legacy v1 session on disk with NO `amsg.auth.session.head`.
    // Uncertain head write + failed immediate rollback MUST save `HeadTarget::Absent` and
    // delete `amsg.auth.session.head` on recovery (never writing `Head::Empty` to hide v1!).
    let store2 = Arc::new(HeadFailureStore {
        inner: InMemorySecureStore::default(),
        mode: AtomicUsize::new(0),
        first_head_written: std::sync::atomic::AtomicBool::new(false),
    });
    let legacy_sess = make_sess(
        actor_a,
        "dev-legacy",
        "at-legacy",
        "rt-legacy",
        Some(9_999_999_999),
    );
    store2
        .inner
        .set(
            "amsg.auth.session.v1",
            &serde_json::to_string(&legacy_sess).unwrap(),
        )
        .unwrap();
    let mgr2 = TokenManager::new(
        OidcClient::hardened().unwrap(),
        OidcConfig::default(),
        store2.clone(),
    )
    .unwrap();
    store2.mode.store(1, Ordering::SeqCst);
    let leg_err = mgr2
        .replace_session_with_metadata_checked(
            make_sess(actor_b, "dev-b2", "at-b2", "rt-b2", Some(9_999_999_999)),
            None,
        )
        .await
        .err()
        .expect("head write must fail");
    assert!(leg_err.may_have_persisted());
    // Heal head writes and recover -> `amsg.auth.session.head` MUST be deleted so v1 restores!
    store2.mode.store(0, Ordering::SeqCst);
    mgr2.drain_inflight_refresh().await.unwrap();
    assert!(
        store2
            .inner
            .get("amsg.auth.session.head")
            .unwrap()
            .is_none(),
        "rollback to absent selector must delete head key, not write Head::Empty"
    );
    let legacy_restored = alkemio_auth::read_stored_session_record(&*store2)
        .unwrap()
        .expect("valid legacy v1 session must remain restorable after rollback");
    assert_eq!(legacy_restored.session.access_token, "at-legacy");

    // Part 3 (Round 21 Findings 1, 2, 3):
    // 3a. Round 20 fixed-slot profile (`amsg.auth.session.b` + `{"Active":{"slot":"B","id":"..."}}`)
    //     MUST restore with preserved `oauth_client_id`, reject mismatched client_id, migrate
    //     transparently to UUID-keyed slot, and clean up `amsg.auth.session.b`!
    let r20_store = Arc::new(InMemorySecureStore::default());
    let r20_id = Uuid::new_v4();
    let r20_sess = make_sess(actor_a, "dev-r20", "at-r20", "rt-r20", Some(9_999_999_999));
    r20_store
        .set(
            "amsg.auth.session.b",
            &serde_json::json!({
                "id": r20_id,
                "record": {
                    "session": r20_sess,
                    "oauth_client_id": "client-r20"
                }
            })
            .to_string(),
        )
        .unwrap();
    r20_store
        .set(
            "amsg.auth.session.head",
            &serde_json::json!({"Active": {"slot": "B", "id": r20_id}}).to_string(),
        )
        .unwrap();
    let r20_read = alkemio_auth::read_stored_session_record(&*r20_store)
        .unwrap()
        .expect("Round 20 profile must be readable");
    assert_eq!(r20_read.session.access_token, "at-r20");
    assert_eq!(r20_read.oauth_client_id, "client-r20");

    // Wrong client_id MUST be rejected before migrating!
    let wrong_mgr = TokenManager::new(
        OidcClient::hardened().unwrap(),
        OidcConfig {
            client_id: "other-client".into(),
            ..OidcConfig::default()
        },
        r20_store.clone(),
    )
    .unwrap();
    assert!(matches!(
        wrong_mgr.restore_session().await,
        Err(DomainError::InvalidConfig(_))
    ));
    drop(wrong_mgr);

    // Matching client_id restores AND migrates cleanly to UUID slot, deleting `.b`.
    let right_mgr = TokenManager::new(
        OidcClient::hardened().unwrap(),
        OidcConfig {
            client_id: "client-r20".into(),
            ..OidcConfig::default()
        },
        r20_store.clone(),
    )
    .unwrap();
    let (migrated_sess, _) = right_mgr.restore_session().await.unwrap().unwrap();
    assert_eq!(migrated_sess.access_token, "at-r20");
    assert!(r20_store.get("amsg.auth.session.b").unwrap().is_none());
    let migrated_rec = alkemio_auth::read_stored_session_record(&*r20_store)
        .unwrap()
        .unwrap();
    assert_eq!(migrated_rec.oauth_client_id, "client-r20");
    drop(right_mgr);

    // 3b. Single-writer enforcement: two live `TokenManager` instances sharing either the same
    //     store pointer OR two distinct store objects with the same `writer_scope_id()` MUST
    //     be rejected immediately with `Unavailable`, and succeed once the owner drops!
    struct ScopedKeychainMock {
        inner: InMemorySecureStore,
        scope: String,
    }
    impl SecureStore for ScopedKeychainMock {
        fn get(&self, key: &str) -> DomainResult<Option<String>> {
            self.inner.get(key)
        }
        fn set(&self, key: &str, value: &str) -> DomainResult<()> {
            self.inner.set(key, value)
        }
        fn delete(&self, key: &str) -> DomainResult<()> {
            self.inner.delete(key)
        }
        fn writer_scope_id(&self) -> Option<String> {
            Some(self.scope.clone())
        }
    }
    let scope_id = format!("keychain:test-{}", Uuid::new_v4());
    let kc1 = Arc::new(ScopedKeychainMock {
        inner: InMemorySecureStore::default(),
        scope: scope_id.clone(),
    });
    let kc2 = Arc::new(ScopedKeychainMock {
        inner: InMemorySecureStore::default(),
        scope: scope_id,
    });
    let owner_mgr = TokenManager::new(
        OidcClient::hardened().unwrap(),
        OidcConfig::default(),
        kc1.clone(),
    )
    .unwrap();
    assert!(matches!(
        TokenManager::new(OidcClient::hardened().unwrap(), OidcConfig::default(), kc1),
        Err(DomainError::Unavailable(_))
    ));
    assert!(matches!(
        TokenManager::new(
            OidcClient::hardened().unwrap(),
            OidcConfig::default(),
            kc2.clone()
        ),
        Err(DomainError::Unavailable(_))
    ));
    drop(owner_mgr);
    let next_owner = TokenManager::new(OidcClient::hardened().unwrap(), OidcConfig::default(), kc2)
        .expect("writer lease must release on Drop");
    drop(next_owner);

    // 3c. Belt-and-suspenders store-boundary ownership check: if `head` is modified externally,
    //     `take_session_for_logout` refuses to clear/delete the foreign session's slot!
    let guard_store = Arc::new(InMemorySecureStore::default());
    let guard_mgr = TokenManager::new(
        OidcClient::hardened().unwrap(),
        OidcConfig::default(),
        guard_store.clone(),
    )
    .unwrap();
    guard_mgr
        .set_session(make_sess(actor_a, "dev-own", "at-own", "rt-own", None))
        .await
        .unwrap();
    let foreign_id = Uuid::new_v4();
    let foreign_key = format!("amsg.auth.session.slot.{foreign_id}");
    guard_store
        .set(
            &foreign_key,
            &serde_json::json!({
                "id": foreign_id,
                "record": {
                    "session": make_sess(actor_b, "dev-foreign", "at-foreign", "rt-foreign", None),
                    "oauth_client_id": "alkemio-messenger"
                }
            })
            .to_string(),
        )
        .unwrap();
    guard_store
        .set(
            "amsg.auth.session.head",
            &serde_json::json!({"Active": {"id": foreign_id}}).to_string(),
        )
        .unwrap();
    assert!(matches!(
        guard_mgr.take_session_for_logout().await,
        Err(DomainError::Storage(_))
    ));
    assert_eq!(
        alkemio_auth::read_stored_session_record(&*guard_store)
            .unwrap()
            .unwrap()
            .session
            .access_token,
        "at-foreign",
        "stale manager logout must never delete a foreign selector's slot"
    );
    drop(guard_mgr);

    // 3d (Round 22 Finding 2): A cancelled blocked `SecureStore` write MUST keep the
    // single-writer lease alive even after the last `TokenManager` handle is dropped,
    // preventing a replacement manager from racing the still-running blocking write!
    struct BlockingLeaseStore {
        inner: InMemorySecureStore,
        entered: Mutex<Option<std::sync::mpsc::Sender<()>>>,
        release: Mutex<Option<std::sync::mpsc::Receiver<()>>>,
    }
    impl SecureStore for BlockingLeaseStore {
        fn get(&self, key: &str) -> DomainResult<Option<String>> {
            self.inner.get(key)
        }
        fn set(&self, key: &str, value: &str) -> DomainResult<()> {
            if let Some(tx) = self.entered.lock().unwrap().take() {
                let _ = tx.send(());
            }
            if let Some(rx) = self.release.lock().unwrap().take() {
                let _ = rx.recv();
            }
            self.inner.set(key, value)
        }
        fn delete(&self, key: &str) -> DomainResult<()> {
            self.inner.delete(key)
        }
    }
    let (enter_tx, enter_rx) = std::sync::mpsc::channel();
    let (rel_tx, rel_rx) = std::sync::mpsc::channel();
    let blk_store = Arc::new(BlockingLeaseStore {
        inner: InMemorySecureStore::default(),
        entered: Mutex::new(Some(enter_tx)),
        release: Mutex::new(Some(rel_rx)),
    });
    let blk_mgr = TokenManager::new(
        OidcClient::hardened().unwrap(),
        OidcConfig::default(),
        blk_store.clone(),
    )
    .unwrap();
    let blk_sess = make_sess(actor_a, "dev-blk", "at-blk", "rt-blk", None);
    let blk_task = tokio::spawn(async move {
        let _ = blk_mgr.set_session(blk_sess).await;
    });
    tokio::task::spawn_blocking(move || enter_rx.recv().unwrap())
        .await
        .unwrap();
    // Abort caller so the last `TokenManager` handle drops while `spawn_blocking` is STILL running!
    blk_task.abort();
    let _ = blk_task.await;
    assert!(
        matches!(
            TokenManager::new(
                OidcClient::hardened().unwrap(),
                OidcConfig::default(),
                blk_store.clone()
            ),
            Err(DomainError::Unavailable(_))
        ),
        "writer lease must remain held while cancelled blocking write is still in progress"
    );
    // Unblock the write and wait briefly for the blocking worker to drop its `Arc<TokenManagerInner>`.
    let _ = rel_tx.send(());
    let mut reacquired = false;
    for _ in 0..40 {
        if TokenManager::new(
            OidcClient::hardened().unwrap(),
            OidcConfig::default(),
            blk_store.clone(),
        )
        .is_ok()
        {
            reacquired = true;
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
    }
    assert!(
        reacquired,
        "writer lease must be released once blocked storage job finishes"
    );
}

#[tokio::test]
async fn pre_dispatch_connect_error_preserves_refresh_token_and_recovers_when_online() {
    // Bind an ephemeral port and immediately drop it so `reqwest` hits `ECONNREFUSED`
    // (`is_connect() == true`) before any HTTP request bytes are sent.
    let probe = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = probe.local_addr().unwrap();
    drop(probe);

    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let meta = alkemio_auth::AuthMetadata {
        issuer: base.to_string(),
        authorization_endpoint: base.join("/oauth2/auth").unwrap().to_string(),
        token_endpoint: base.join("/oauth2/token").unwrap().to_string(),
        revocation_endpoint: None,
        registration_endpoint: None,
        account_management_uri: None,
    };

    let secure_store = Arc::new(InMemorySecureStore::default());
    let mgr = Arc::new(
        TokenManager::new(
            OidcClient::new(reqwest::Client::new()),
            OidcConfig::default(),
            secure_store.clone(),
        )
        .unwrap(),
    );
    let actor = ActorId(Uuid::new_v4());
    let session_gen = mgr
        .set_session_with_metadata(
            AuthSession {
                homeserver_url: base.clone(),
                graphql_url: base.join("/graphql").unwrap(),
                server_name: "alkem.io".into(),
                actor_id: actor,
                matrix_user_id: format!("@{}:alkem.io", actor.0),
                device_id: DeviceId("dev-offline-wake".into()),
                access_token: "expired-at".into(),
                refresh_token: Some("rt-survives-offline".into()),
                expires_at_unix_secs: Some(1),
            },
            Some(meta),
        )
        .await
        .unwrap();
    let provider = mgr.scoped_provider(session_gen);

    // Offline / connect failure must surface `Network`, NOT `Unauthenticated`, and MUST restore
    // `rt-survives-offline` in both RAM and `SecureStore` so the 14-day session survives.
    let err = provider.access_token().await.unwrap_err();
    assert!(
        matches!(err, DomainError::Network(_)),
        "expected Network error on connect failure, got {err:?}"
    );
    let stored = alkemio_auth::read_stored_session_record(&*secure_store)
        .unwrap()
        .expect("stored session must remain present");
    assert_eq!(
        stored.session.refresh_token.as_deref(),
        Some("rt-survives-offline"),
        "pre-dispatch connect failure must restore unspent refresh_token in SecureStore"
    );

    // Bring a mock OAuth token endpoint online on the same address; the next refresh succeeds!
    let listener = TcpListener::bind(addr).await.unwrap();
    let server = tokio::spawn(async move {
        if let Ok((mut socket, _)) = listener.accept().await {
            let mut buf = vec![0u8; 4096];
            let n = socket.read(&mut buf).await.unwrap_or(0);
            let req = String::from_utf8_lossy(&buf[..n]);
            assert!(
                req.contains("refresh_token=rt-survives-offline"),
                "expected restored refresh token in request: {req}"
            );
            let body = r#"{"access_token":"fresh-at-after-wake","token_type":"Bearer","expires_in":600,"refresh_token":"rt-rotated-2"}"#;
            let resp = format!(
                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                body.len()
            );
            let _ = socket.write_all(resp.as_bytes()).await;
        }
    });

    let recovered_at = provider.access_token().await.unwrap();
    assert_eq!(recovered_at, "fresh-at-after-wake");
    let after = alkemio_auth::read_stored_session_record(&*secure_store)
        .unwrap()
        .unwrap();
    assert_eq!(after.session.refresh_token.as_deref(), Some("rt-rotated-2"));

    // Verify generation-fenced clear refuses mismatched generation and clears matching generation.
    assert!(
        !mgr.clear_session_if_generation(session_gen + 99)
            .await
            .unwrap()
    );
    assert!(mgr.current_session().await.is_some());
    assert!(mgr.clear_session_if_generation(session_gen).await.unwrap());
    assert!(mgr.current_session().await.is_none());
    server.abort();
}
