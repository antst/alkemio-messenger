use std::time::Duration;

use alkemio_cli::harness::{
    LiveE2eConfig, LiveTwoPartyE2eConfig, default_graphql_url, default_server_name, run_live_e2e,
    run_live_two_party_e2e,
};
use url::Url;
use uuid::Uuid;

/// Live end-to-end verification against a running `alkem-io/server-go` dev stack
/// (e.g. `http://localhost:3620` with the `#263` `alkemio-messenger` OIDC client).
///
/// Run explicitly via:
/// ```bash
/// ALKEMIO_LIVE_HOMESERVER=http://localhost:3620 \
/// ALKEMIO_LIVE_EMAIL=admin@alkem.io \
/// ALKEMIO_LIVE_PASSWORD=... \
/// cargo test -p alkemio-cli --test live_e2e -- --ignored --nocapture
/// ```
///
/// To include the push subscription probe, set BOTH `ALKEMIO_LIVE_TEST_PUSH=1` AND
/// `ALKEMIO_LIVE_DISPOSABLE_PUSH_ACCOUNT=1` with a disposable test identity in `ALKEMIO_LIVE_EMAIL`.
#[tokio::test]
#[ignore = "requires a live alkem-io/server-go stack with alkemio-messenger OIDC client (#263)"]
async fn live_server_go_oidc_and_sync_e2e() {
    let homeserver_raw = std::env::var("ALKEMIO_LIVE_HOMESERVER")
        .unwrap_or_else(|_| "http://localhost:3620".to_string());
    let homeserver_url = Url::parse(&homeserver_raw).expect("valid ALKEMIO_LIVE_HOMESERVER");
    let graphql_url = std::env::var("ALKEMIO_LIVE_GRAPHQL")
        .ok()
        .map(|s| Url::parse(&s).expect("valid ALKEMIO_LIVE_GRAPHQL"))
        .unwrap_or_else(|| default_graphql_url(&homeserver_url).unwrap());
    let server_name = std::env::var("ALKEMIO_LIVE_SERVER_NAME")
        .ok()
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| default_server_name(&homeserver_url).unwrap());
    let client_id =
        std::env::var("ALKEMIO_LIVE_CLIENT_ID").unwrap_or_else(|_| "alkemio-messenger".to_string());
    let email =
        std::env::var("ALKEMIO_LIVE_EMAIL").unwrap_or_else(|_| "admin@alkem.io".to_string());
    let password = std::env::var("ALKEMIO_LIVE_PASSWORD")
        .expect("set ALKEMIO_LIVE_PASSWORD to run live_server_go_oidc_and_sync_e2e");
    let test_push = std::env::var("ALKEMIO_LIVE_TEST_PUSH")
        .ok()
        .is_some_and(|v| v == "1" || v.eq_ignore_ascii_case("true"));
    let disposable_push_account_confirmed = std::env::var("ALKEMIO_LIVE_DISPOSABLE_PUSH_ACCOUNT")
        .ok()
        .is_some_and(|v| v == "1" || v.eq_ignore_ascii_case("true"));

    let data_dir = std::env::temp_dir().join(format!("alkemio-live-e2e-{}", Uuid::new_v4()));
    let report = run_live_e2e(LiveE2eConfig {
        homeserver_url,
        graphql_url,
        server_name,
        client_id,
        email,
        password,
        data_dir: data_dir.clone(),
        test_push,
        disposable_push_account_confirmed,
        timeout: Duration::from_secs(30),
    })
    .await;

    match report {
        Ok(report) => {
            let _ = std::fs::remove_dir_all(&data_dir);
            println!(
                "{}",
                serde_json::to_string_pretty(&report).expect("serialize live report")
            );
            assert!(report.passed);
        }
        Err(err) => {
            if !err.to_string().contains("remote logout cleanup") {
                let _ = std::fs::remove_dir_all(&data_dir);
            }
            panic!(
                "live server-go e2e failed (data_dir={}): {err}",
                data_dir.display()
            );
        }
    }
}

/// Live two-party end-to-end verification across two independent `MessengerEngine` instances
/// (`alice` and `bob`) connected to a running `alkem-io/server-go` dev stack.
///
/// Run explicitly via:
/// ```bash
/// ALKEMIO_LIVE_HOMESERVER=http://localhost:3620 \
/// ALKEMIO_LIVE_ALICE_EMAIL=e2e-alice@example.test \
/// ALKEMIO_LIVE_ALICE_PASSWORD=... \
/// ALKEMIO_LIVE_BOB_EMAIL=e2e-bob@example.test \
/// ALKEMIO_LIVE_BOB_PASSWORD=... \
/// cargo test -p alkemio-cli --test live_e2e live_two_party_messenger_e2e -- --ignored --nocapture
/// ```
#[tokio::test]
#[ignore = "requires a live alkem-io/server-go stack and two throwaway test accounts"]
async fn live_two_party_messenger_e2e() {
    let homeserver_raw = std::env::var("ALKEMIO_LIVE_HOMESERVER")
        .unwrap_or_else(|_| "http://localhost:3620".to_string());
    let homeserver_url = Url::parse(&homeserver_raw).expect("valid ALKEMIO_LIVE_HOMESERVER");
    let graphql_url = std::env::var("ALKEMIO_LIVE_GRAPHQL")
        .ok()
        .map(|s| Url::parse(&s).expect("valid ALKEMIO_LIVE_GRAPHQL"))
        .unwrap_or_else(|| default_graphql_url(&homeserver_url).unwrap());
    let server_name = std::env::var("ALKEMIO_LIVE_SERVER_NAME")
        .ok()
        .filter(|s| !s.trim().is_empty())
        .unwrap_or_else(|| default_server_name(&homeserver_url).unwrap());
    let client_id =
        std::env::var("ALKEMIO_LIVE_CLIENT_ID").unwrap_or_else(|_| "alkemio-messenger".to_string());
    let alice_email =
        std::env::var("ALKEMIO_LIVE_ALICE_EMAIL").expect("set ALKEMIO_LIVE_ALICE_EMAIL");
    let alice_password =
        std::env::var("ALKEMIO_LIVE_ALICE_PASSWORD").expect("set ALKEMIO_LIVE_ALICE_PASSWORD");
    let bob_email = std::env::var("ALKEMIO_LIVE_BOB_EMAIL").expect("set ALKEMIO_LIVE_BOB_EMAIL");
    let bob_password =
        std::env::var("ALKEMIO_LIVE_BOB_PASSWORD").expect("set ALKEMIO_LIVE_BOB_PASSWORD");

    let data_dir = std::env::temp_dir().join(format!("alkemio-live-e2e-2p-{}", Uuid::new_v4()));
    let report = run_live_two_party_e2e(LiveTwoPartyE2eConfig {
        homeserver_url,
        graphql_url,
        server_name,
        client_id,
        alice_email,
        alice_password,
        bob_email,
        bob_password,
        data_dir: data_dir.clone(),
        timeout: Duration::from_secs(30),
    })
    .await;

    match report {
        Ok(report) => {
            let _ = std::fs::remove_dir_all(&data_dir);
            println!(
                "{}",
                serde_json::to_string_pretty(&report).expect("serialize live report")
            );
            assert!(report.passed);
        }
        Err(err) => {
            if !err.to_string().contains("remote logout cleanup") {
                let _ = std::fs::remove_dir_all(&data_dir);
            }
            panic!(
                "live two-party server-go e2e failed (data_dir={}): {err}",
                data_dir.display()
            );
        }
    }
}
