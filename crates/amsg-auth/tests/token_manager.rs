use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::{SystemTime, UNIX_EPOCH};

use amsg_auth::{InMemorySecureStore, OidcClient, OidcConfig, TokenManager, TokenProvider};
use amsg_domain::{ActorId, AuthSession, DeviceId};
use serde_json::json;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use url::Url;
use uuid::Uuid;

async fn spawn_oidc_mock() -> (Url, Arc<AtomicUsize>, Arc<AtomicUsize>) {
    let discover_calls = Arc::new(AtomicUsize::new(0));
    let refresh_calls = Arc::new(AtomicUsize::new(0));
    let d_clone = discover_calls.clone();
    let r_clone = refresh_calls.clone();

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
            let base = base_str.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let Ok(n) = socket.read(&mut buf).await else {
                    return;
                };
                let raw = String::from_utf8_lossy(&buf[..n]);
                let req_line = raw.lines().next().unwrap_or("");
                let path = req_line.split_whitespace().nth(1).unwrap_or("");

                let body = if path == "/_matrix/client/v1/auth_metadata" {
                    d.fetch_add(1, Ordering::SeqCst);
                    serde_json::to_vec(&json!({
                        "issuer": format!("{base}/"),
                        "authorization_endpoint": format!("{base}/oauth2/auth"),
                        "token_endpoint": format!("{base}/oauth2/token")
                    }))
                    .unwrap()
                } else if path == "/oauth2/token" {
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
                    body.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&body).await;
            });
        }
    });

    (
        Url::parse(&format!("http://{addr}")).unwrap(),
        discover_calls,
        refresh_calls,
    )
}

#[tokio::test]
async fn restore_then_refresh_discovers_metadata_without_deadlocking() {
    let (base, discover_calls, refresh_calls) = spawn_oidc_mock().await;
    let store = Arc::new(InMemorySecureStore::default());
    let actor = ActorId(Uuid::new_v4());

    // First instance writes an expired session.
    let mgr1 = TokenManager::new(
        OidcClient::new(reqwest::Client::new()),
        OidcConfig::default(),
        store.clone(),
    );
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
    let mgr2 = Arc::new(TokenManager::new(
        OidcClient::new(reqwest::Client::new()),
        OidcConfig::default(),
        store,
    ));
    assert!(mgr2.restore_session().await.unwrap().is_some());

    let (t1, t2, t3) = tokio::join!(
        mgr2.access_token(),
        mgr2.access_token(),
        mgr2.access_token()
    );
    assert_eq!(t1.unwrap(), "rotated-access-1");
    assert_eq!(t2.unwrap(), "rotated-access-1");
    assert_eq!(t3.unwrap(), "rotated-access-1");
    assert_eq!(discover_calls.load(Ordering::SeqCst), 1);
    assert_eq!(refresh_calls.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn refresh_rejected_rotates_non_expiring_bearer_and_coalesces_concurrent_401s() {
    let (base, _, refresh_calls) = spawn_oidc_mock().await;
    let store = Arc::new(InMemorySecureStore::default());
    let mgr = Arc::new(TokenManager::new(
        OidcClient::new(reqwest::Client::new()),
        OidcConfig::default(),
        store,
    ));

    let future_exp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_secs() as i64
        + 3600;
    let actor = ActorId(Uuid::new_v4());
    mgr.set_session(AuthSession {
        homeserver_url: base.clone(),
        graphql_url: base.join("/graphql").unwrap(),
        server_name: "alkem.io".into(),
        actor_id: actor,
        matrix_user_id: format!("@{}:alkem.io", actor.0),
        device_id: DeviceId("dev-401".into()),
        access_token: "revoked-early-token".into(),
        refresh_token: Some("refresh-401".into()),
        expires_at_unix_secs: Some(future_exp),
    })
    .await
    .unwrap();

    let (r1, r2) = tokio::join!(
        mgr.refresh_rejected("revoked-early-token"),
        mgr.refresh_rejected("revoked-early-token")
    );
    assert_eq!(r1.unwrap(), "rotated-access-1");
    assert_eq!(r2.unwrap(), "rotated-access-1");
    assert_eq!(refresh_calls.load(Ordering::SeqCst), 1);

    // Clear session (logout) serialized with refresh leaves no stored session.
    mgr.clear_session().await.unwrap();
    assert!(mgr.current_session().await.is_none());
    assert!(mgr.restore_session().await.unwrap().is_none());
}
