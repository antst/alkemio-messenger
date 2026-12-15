use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use amsg_auth::{
    AuthMetadata, InMemorySecureStore, OidcClient, OidcConfig, TokenManager, TokenProvider,
};
use amsg_domain::{ActorId, AuthSession, DeviceId};
use serde_json::json;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use url::Url;
use uuid::Uuid;

#[tokio::test]
async fn token_manager_single_flight_refresh_hits_hydra_once_for_concurrent_callers() {
    let refresh_calls = Arc::new(AtomicUsize::new(0));
    let calls_clone = refresh_calls.clone();

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();

    tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let calls = calls_clone.clone();
            tokio::spawn(async move {
                let mut buf = vec![0u8; 8192];
                let _ = socket.read(&mut buf).await;
                let count = calls.fetch_add(1, Ordering::SeqCst) + 1;
                // Slight delay so concurrent tasks queue behind the refresh mutex.
                tokio::time::sleep(std::time::Duration::from_millis(25)).await;
                let body = serde_json::to_vec(&json!({
                    "access_token": format!("rotated-access-{count}"),
                    "token_type": "Bearer",
                    "expires_in": 600,
                    "refresh_token": format!("rotated-refresh-{count}")
                }))
                .unwrap();
                let header = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&body).await;
            });
        }
    });

    let base = Url::parse(&format!("http://{addr}")).unwrap();
    let store = Arc::new(InMemorySecureStore::default());
    let oidc = OidcClient::new(reqwest::Client::new());
    let mgr = Arc::new(TokenManager::new(oidc, OidcConfig::default(), store));

    mgr.set_metadata(AuthMetadata {
        issuer: base.to_string(),
        authorization_endpoint: format!("{base}oauth2/auth"),
        token_endpoint: format!("{base}oauth2/token"),
        registration_endpoint: None,
        revocation_endpoint: None,
        account_management_uri: None,
    })
    .await;

    let actor = ActorId(Uuid::new_v4());
    mgr.set_session(AuthSession {
        homeserver_url: base.clone(),
        graphql_url: base.join("/graphql").unwrap(),
        server_name: "alkem.io".into(),
        actor_id: actor,
        matrix_user_id: format!("@{}:alkem.io", actor.0),
        device_id: DeviceId("dev-1".into()),
        access_token: "expired-access".into(),
        refresh_token: Some("initial-refresh".into()),
        expires_at_unix_secs: Some(1), // already expired
    })
    .await
    .unwrap();

    let (t1, t2, t3) = tokio::join!(mgr.access_token(), mgr.access_token(), mgr.access_token());
    assert_eq!(t1.unwrap(), "rotated-access-1");
    assert_eq!(t2.unwrap(), "rotated-access-1");
    assert_eq!(t3.unwrap(), "rotated-access-1");
    assert_eq!(refresh_calls.load(Ordering::SeqCst), 1);
}
