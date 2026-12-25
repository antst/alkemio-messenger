// SPDX-License-Identifier: EUPL-1.2

use std::collections::HashMap;
use std::sync::{Arc, OnceLock};
use std::time::Duration;

use alkemio_auth::TokenProvider;
use alkemio_domain::{DomainError, DomainResult, SpaceLiveContext, SpaceLiveEvent};
use futures_util::{SinkExt, StreamExt};
use http::header::{AUTHORIZATION, SEC_WEBSOCKET_PROTOCOL};
use serde::Deserialize;
use serde_json::{Value, json};
use tokio::sync::{mpsc, watch};
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::{Error as WsError, Message};
use tokio_tungstenite::{Connector, connect_async_tls_with_config};
use tracing::{debug, warn};
use url::Url;
use uuid::Uuid;

use crate::spaces::{
    ACTIVITY_NODE_FIELDS, POST_ITEM_FIELDS, SPACE_ACTOR_FIELDS, SPACE_SUMMARY_FIELDS, WireActivity,
    WirePost,
};

const SUB_UNREAD: &str = "unread";
const SUB_SPACE_ACTIVITY: &str = "space_activity";
const SUB_POST_CHANGED: &str = "post_changed";
const SUB_RESPONSE_CREATED: &str = "response_created";
const SUB_FORUM_DISCUSSION: &str = "forum_discussion";

/// Server sends WebSocket pings every 25s (`server-go/internal/adapter/graphql/server.go:40`);
/// 75s of complete read silence reliably detects half-open sockets after mobile network switches.
const READ_IDLE_TIMEOUT: Duration = Duration::from_secs(75);
/// Bounded handshake timeout for `connection_ack` after TCP/TLS upgrade succeeds.
const HANDSHAKE_ACK_TIMEOUT: Duration = Duration::from_secs(10);
/// Exponential reconnect backoff bounds (`1s..=30s`) with per-client jitter.
const INITIAL_BACKOFF: Duration = Duration::from_secs(1);
const MAX_BACKOFF: Duration = Duration::from_secs(30);
/// Bounded timeout for graceful WebSocket close / pong writes so stalled sockets never leak tasks.
const SOCKET_WRITE_TIMEOUT: Duration = Duration::from_secs(2);

/// Builds a provider-pinned `rustls` TLS connector (`aws_lc_rs` + `webpki-roots`), matching
/// `crates/alkemio-collab/src/net.rs`: prevents panics when both `aws-lc-rs` and `ring` exist in
/// `Cargo.lock` without a global process default crypto provider.
pub(crate) fn tls_connector() -> DomainResult<Connector> {
    static TLS_CONFIG: OnceLock<Arc<rustls::ClientConfig>> = OnceLock::new();
    if let Some(config) = TLS_CONFIG.get() {
        return Ok(Connector::Rustls(Arc::clone(config)));
    }
    let roots = rustls::RootCertStore {
        roots: webpki_roots::TLS_SERVER_ROOTS.to_vec(),
    };
    let config = rustls::ClientConfig::builder_with_provider(Arc::new(
        rustls::crypto::aws_lc_rs::default_provider(),
    ))
    .with_safe_default_protocol_versions()
    .map_err(|err| DomainError::Protocol(format!("rustls TLS config failed: {err}")))?
    .with_root_certificates(roots)
    .with_no_client_auth();
    let config = Arc::new(config);
    let _ = TLS_CONFIG.set(Arc::clone(&config));
    Ok(Connector::Rustls(config))
}

fn jittered_backoff(base: Duration, attempt: u64, client_seed: u64) -> Duration {
    // Per-client 0..=25% spread capped at `MAX_BACKOFF` (`<= 30s`) to prevent synchronized
    // reconnect bursts across clients after a server restart.
    let spread_ms = (base.as_millis() as u64 / 4).max(1);
    let hash = attempt
        .wrapping_add(client_seed)
        .wrapping_mul(6364136223846793005)
        .wrapping_add(1);
    let jitter_ms = hash % spread_ms;
    (base + Duration::from_millis(jitter_ms)).min(MAX_BACKOFF)
}

fn connection_error_looks_unauthorized(payload: Option<&Value>) -> bool {
    let Some(p) = payload else {
        return false;
    };
    let text = p.to_string().to_ascii_lowercase();
    text.contains("401")
        || text.contains("4401")
        || text.contains("unauth")
        || text.contains("token")
        || text.contains("forbidden")
}

/// Targeted visible-context GraphQL WebSocket subscription client (`graphql-transport-ws`,
/// matching `server-go/internal/adapter/graphql/server.go` `admitSocket` & `subscription.graphql`).
///
/// Subscribes ONLY to:
/// - `notificationsUnreadCount` while authenticated
/// - `activityCreated(scope)` when `context.space_id` is set
/// - `postChanged(post)` & `responseCreated(post)` when `context.post_id` is set
/// - `forumDiscussionCreated(forum)` when `context.forum_id` is set
///
/// Switching visible context sends `complete` for departed subscriptions and `subscribe` for new
/// ones on the same WebSocket connection without reconnecting.
#[derive(Clone)]
pub struct GraphqlSubscriptionClient {
    endpoint: Url,
    tokens: Arc<dyn TokenProvider>,
    jitter_seed: u64,
}

impl GraphqlSubscriptionClient {
    pub fn new(endpoint: Url, tokens: Arc<dyn TokenProvider>) -> Self {
        let jitter_seed = (Uuid::new_v4().as_u128() as u64) ^ 0x9e37_79b9_7f4a_7c15;
        Self {
            endpoint,
            tokens,
            jitter_seed,
        }
    }

    pub fn websocket_url(&self) -> DomainResult<Url> {
        let mut ws = self.endpoint.clone();
        let next_scheme = match ws.scheme() {
            "https" => "wss",
            "http" => "ws",
            "wss" | "ws" => return Ok(ws),
            other => {
                return Err(DomainError::InvalidConfig(format!(
                    "unsupported GraphQL endpoint scheme for WebSocket: {other}"
                )));
            }
        };
        ws.set_scheme(next_scheme)
            .map_err(|_| DomainError::InvalidConfig("failed to derive WebSocket URL".into()))?;
        Ok(ws)
    }

    /// Runs the targeted subscription loop until `shutdown` fires or `events_tx` closes.
    /// Automatically reconnects with jittered exponential backoff on transient failures, and
    /// refreshes the Bearer token once on HTTP `401` upgrade refusal or WS close `4401`.
    pub async fn run(
        self,
        mut context_rx: watch::Receiver<SpaceLiveContext>,
        mut shutdown_rx: watch::Receiver<bool>,
        events_tx: mpsc::UnboundedSender<SpaceLiveEvent>,
    ) {
        let ws_url = match self.websocket_url() {
            Ok(u) => u,
            Err(err) => {
                warn!(error = %err, "GraphQL subscription endpoint invalid; live updates disabled");
                return;
            }
        };
        let mut backoff = INITIAL_BACKOFF;
        let mut attempt: u64 = 0;
        let mut auth_retry_pending: Option<String> = None;

        loop {
            if *shutdown_rx.borrow() || events_tx.is_closed() {
                return;
            }
            attempt = attempt.wrapping_add(1);

            let token = match auth_retry_pending.take() {
                Some(rejected) => match self.tokens.refresh_rejected(&rejected).await {
                    Ok(t) => t,
                    Err(e) => {
                        warn!(error = %e, "GraphQL subscription token refresh failed; backing off");
                        if !sleep_or_shutdown(
                            &mut shutdown_rx,
                            jittered_backoff(backoff, attempt, self.jitter_seed),
                        )
                        .await
                        {
                            return;
                        }
                        backoff = (backoff * 2).min(MAX_BACKOFF);
                        continue;
                    }
                },
                None => match self.tokens.access_token().await {
                    Ok(t) => t,
                    Err(e) => {
                        warn!(error = %e, "GraphQL subscription access_token unavailable; backing off");
                        if !sleep_or_shutdown(
                            &mut shutdown_rx,
                            jittered_backoff(backoff, attempt, self.jitter_seed),
                        )
                        .await
                        {
                            return;
                        }
                        backoff = (backoff * 2).min(MAX_BACKOFF);
                        continue;
                    }
                },
            };

            match self
                .run_single_connection(
                    &ws_url,
                    &token,
                    &mut context_rx,
                    &mut shutdown_rx,
                    &events_tx,
                )
                .await
            {
                ConnectionOutcome::Shutdown => return,
                ConnectionOutcome::Unauthorized => {
                    warn!(
                        "GraphQL subscription unauthorized (HTTP 401 / WS 4401); refreshing token once"
                    );
                    auth_retry_pending = Some(token);
                    // Retry promptly on first auth rejection; back off if rejected repeatedly.
                    let delay = if attempt <= 1 {
                        Duration::from_millis(200)
                    } else {
                        jittered_backoff(backoff, attempt, self.jitter_seed)
                    };
                    if !sleep_or_shutdown(&mut shutdown_rx, delay).await {
                        return;
                    }
                    backoff = (backoff * 2).min(MAX_BACKOFF);
                }
                ConnectionOutcome::Disconnected { was_connected } => {
                    if was_connected {
                        backoff = INITIAL_BACKOFF;
                    }
                    if !sleep_or_shutdown(
                        &mut shutdown_rx,
                        jittered_backoff(backoff, attempt, self.jitter_seed),
                    )
                    .await
                    {
                        return;
                    }
                    backoff = (backoff * 2).min(MAX_BACKOFF);
                }
            }
        }
    }

    async fn run_single_connection(
        &self,
        ws_url: &Url,
        token: &str,
        context_rx: &mut watch::Receiver<SpaceLiveContext>,
        shutdown_rx: &mut watch::Receiver<bool>,
        events_tx: &mpsc::UnboundedSender<SpaceLiveEvent>,
    ) -> ConnectionOutcome {
        let mut req = match ws_url.as_str().into_client_request() {
            Ok(r) => r,
            Err(err) => {
                warn!(error = %err, "GraphQL subscription request construction failed");
                return ConnectionOutcome::Disconnected {
                    was_connected: false,
                };
            }
        };
        let auth_val = match format!("Bearer {token}").parse() {
            Ok(v) => v,
            Err(err) => {
                warn!(error = %err, "GraphQL subscription Authorization header invalid");
                return ConnectionOutcome::Disconnected {
                    was_connected: false,
                };
            }
        };
        let proto_val = match "graphql-transport-ws".parse() {
            Ok(v) => v,
            Err(err) => {
                warn!(error = %err, "GraphQL subscription Sec-WebSocket-Protocol header invalid");
                return ConnectionOutcome::Disconnected {
                    was_connected: false,
                };
            }
        };
        req.headers_mut().insert(AUTHORIZATION, auth_val);
        req.headers_mut().insert(SEC_WEBSOCKET_PROTOCOL, proto_val);

        let connector = if ws_url.scheme() == "wss" {
            match tls_connector() {
                Ok(c) => Some(c),
                Err(e) => {
                    warn!(error = %e, "GraphQL subscription TLS connector setup failed");
                    return ConnectionOutcome::Disconnected {
                        was_connected: false,
                    };
                }
            }
        } else {
            None
        };

        let connect_fut = connect_async_tls_with_config(req, None, false, connector);
        let (ws_stream, _) = tokio::select! {
            biased;
            _ = wait_shutdown(shutdown_rx) => return ConnectionOutcome::Shutdown,
            res = connect_fut => match res {
                Ok(pair) => pair,
                Err(WsError::Http(resp)) if resp.status().as_u16() == 401 => {
                    return ConnectionOutcome::Unauthorized;
                }
                Err(e) => {
                    debug!(error = %e, "GraphQL subscription WebSocket connect failed");
                    return ConnectionOutcome::Disconnected { was_connected: false };
                }
            }
        };

        let (mut write, mut read) = ws_stream.split();

        if write
            .send(Message::Text(
                json!({ "type": "connection_init" }).to_string().into(),
            ))
            .await
            .is_err()
        {
            return ConnectionOutcome::Disconnected {
                was_connected: false,
            };
        }

        let ack_deadline = tokio::time::sleep(HANDSHAKE_ACK_TIMEOUT);
        tokio::pin!(ack_deadline);
        loop {
            tokio::select! {
                biased;
                _ = wait_shutdown(shutdown_rx) => {
                    let _ = tokio::time::timeout(SOCKET_WRITE_TIMEOUT, write.close()).await;
                    return ConnectionOutcome::Shutdown;
                }
                _ = &mut ack_deadline => {
                    let _ = tokio::time::timeout(SOCKET_WRITE_TIMEOUT, write.close()).await;
                    return ConnectionOutcome::Disconnected { was_connected: false };
                }
                msg = read.next() => {
                    match msg {
                        Some(Ok(Message::Text(txt))) => {
                            let Ok(v) = serde_json::from_str::<Value>(&txt) else { continue; };
                            match v.get("type").and_then(Value::as_str) {
                                Some("connection_ack") => break,
                                Some("ping") => {
                                    let _ = tokio::time::timeout(
                                        SOCKET_WRITE_TIMEOUT,
                                        write.send(Message::Text(json!({ "type": "pong" }).to_string().into())),
                                    ).await;
                                }
                                Some("connection_error") => {
                                    if connection_error_looks_unauthorized(v.get("payload")) {
                                        return ConnectionOutcome::Unauthorized;
                                    }
                                    warn!(payload = ?v.get("payload"), "GraphQL subscription connection_error");
                                    return ConnectionOutcome::Disconnected { was_connected: false };
                                }
                                _ => {}
                            }
                        }
                        Some(Ok(Message::Close(frame))) => {
                            if frame.as_ref().is_some_and(|f| u16::from(f.code) == 4401) {
                                return ConnectionOutcome::Unauthorized;
                            }
                            return ConnectionOutcome::Disconnected { was_connected: false };
                        }
                        Some(Ok(Message::Ping(p))) => {
                            let _ = tokio::time::timeout(SOCKET_WRITE_TIMEOUT, write.send(Message::Pong(p))).await;
                        }
                        Some(Err(_)) | None => {
                            return ConnectionOutcome::Disconnected { was_connected: false };
                        }
                        _ => {}
                    }
                }
            }
        }

        // Connected & acknowledged! Maintain active subscriptions keyed by logical slot.
        let mut active: HashMap<&'static str, ActiveSub> = HashMap::new();
        let mut next_sub_seq: u64 = 1;
        // Track server-ended (`complete` / `error`) slots so they are resubscribed with backoff
        // while still wanted by the current visible context.
        let mut slot_retry_attempts: HashMap<&'static str, u64> = HashMap::new();
        let mut pending_resubscribe: Option<tokio::time::Instant> = None;

        let initial_ctx = context_rx.borrow_and_update().clone();
        if reconcile_subscriptions(&mut write, &mut active, &mut next_sub_seq, &initial_ctx)
            .await
            .is_err()
        {
            return ConnectionOutcome::Disconnected {
                was_connected: true,
            };
        }

        let idle_timer = tokio::time::sleep(READ_IDLE_TIMEOUT);
        tokio::pin!(idle_timer);

        loop {
            tokio::select! {
                biased;
                _ = wait_shutdown(shutdown_rx) => {
                    let _ = tokio::time::timeout(SOCKET_WRITE_TIMEOUT, write.close()).await;
                    return ConnectionOutcome::Shutdown;
                }
                _ = &mut idle_timer => {
                    debug!("GraphQL subscription read-idle timeout reached; reconnecting");
                    let _ = tokio::time::timeout(SOCKET_WRITE_TIMEOUT, write.close()).await;
                    return ConnectionOutcome::Disconnected { was_connected: true };
                }
                _ = async {
                    match pending_resubscribe {
                        Some(deadline) => tokio::time::sleep_until(deadline).await,
                        None => std::future::pending::<()>().await,
                    }
                } => {
                    pending_resubscribe = None;
                    let ctx = context_rx.borrow().clone();
                    if reconcile_subscriptions(
                        &mut write,
                        &mut active,
                        &mut next_sub_seq,
                        &ctx,
                    )
                    .await
                    .is_err()
                    {
                        return ConnectionOutcome::Disconnected { was_connected: true };
                    }
                }
                changed = context_rx.changed() => {
                    if changed.is_err() {
                        let _ = tokio::time::timeout(SOCKET_WRITE_TIMEOUT, write.close()).await;
                        return ConnectionOutcome::Shutdown;
                    }
                    slot_retry_attempts.clear();
                    pending_resubscribe = None;
                    let ctx = context_rx.borrow_and_update().clone();
                    if reconcile_subscriptions(
                        &mut write,
                        &mut active,
                        &mut next_sub_seq,
                        &ctx,
                    )
                    .await
                    .is_err()
                    {
                        return ConnectionOutcome::Disconnected { was_connected: true };
                    }
                }
                msg = read.next() => {
                    idle_timer.as_mut().reset(tokio::time::Instant::now() + READ_IDLE_TIMEOUT);
                    match msg {
                        Some(Ok(Message::Text(txt))) => {
                            let Ok(v) = serde_json::from_str::<Value>(&txt) else { continue; };
                            match v.get("type").and_then(Value::as_str) {
                                Some("ping") => {
                                    let send_res = tokio::time::timeout(
                                        SOCKET_WRITE_TIMEOUT,
                                        write.send(Message::Text(json!({ "type": "pong" }).to_string().into())),
                                    ).await;
                                    if !matches!(send_res, Ok(Ok(()))) {
                                        return ConnectionOutcome::Disconnected { was_connected: true };
                                    }
                                }
                                Some("next") => {
                                    if let Some(id) = v.get("id").and_then(Value::as_str) {
                                        if let Some((&slot, _)) = active.iter().find(|(_, sub)| sub.wire_id == id) {
                                            slot_retry_attempts.remove(slot);
                                        }
                                        if let Some(payload) = v.get("payload")
                                            && let Some(event) = parse_next_payload(id, payload, &active, &self.endpoint)
                                            && events_tx.send(event).is_err()
                                        {
                                            let _ = tokio::time::timeout(SOCKET_WRITE_TIMEOUT, write.close()).await;
                                            return ConnectionOutcome::Shutdown;
                                        }
                                    }
                                }
                                Some("error") | Some("complete") => {
                                    if v.get("type").and_then(Value::as_str) == Some("error") {
                                        debug!(payload = ?v.get("payload"), "GraphQL subscription operation error; scheduling resubscribe");
                                    }
                                    if let Some(id) = v.get("id").and_then(Value::as_str)
                                        && let Some(slot) = active
                                            .iter()
                                            .find(|(_, sub)| sub.wire_id == id)
                                            .map(|(&slot, _)| slot)
                                    {
                                        active.remove(slot);
                                        let tries = slot_retry_attempts
                                            .entry(slot)
                                            .and_modify(|n| *n = n.saturating_add(1))
                                            .or_insert(1);
                                        let base = INITIAL_BACKOFF
                                            .saturating_mul(1u32.checked_shl((*tries).min(5) as u32 - 1).unwrap_or(32))
                                            .min(MAX_BACKOFF);
                                        let delay = jittered_backoff(base, *tries, self.jitter_seed);
                                        let candidate = tokio::time::Instant::now() + delay;
                                        pending_resubscribe = Some(match pending_resubscribe {
                                            Some(existing) => existing.min(candidate),
                                            None => candidate,
                                        });
                                    }
                                }
                                _ => {}
                            }
                        }
                        Some(Ok(Message::Ping(p))) => {
                            let send_res = tokio::time::timeout(
                                SOCKET_WRITE_TIMEOUT,
                                write.send(Message::Pong(p)),
                            ).await;
                            if !matches!(send_res, Ok(Ok(()))) {
                                return ConnectionOutcome::Disconnected { was_connected: true };
                            }
                        }
                        Some(Ok(Message::Pong(_))) => {}
                        Some(Ok(Message::Close(frame))) => {
                            if frame.as_ref().is_some_and(|f| u16::from(f.code) == 4401) {
                                return ConnectionOutcome::Unauthorized;
                            }
                            return ConnectionOutcome::Disconnected { was_connected: true };
                        }
                        Some(Err(_)) | None => {
                            return ConnectionOutcome::Disconnected { was_connected: true };
                        }
                        _ => {}
                    }
                }
            }
        }
    }
}

enum ConnectionOutcome {
    Shutdown,
    Unauthorized,
    Disconnected { was_connected: bool },
}

#[derive(Clone, PartialEq, Eq)]
struct ActiveSub {
    wire_id: String,
    target_uuid: Option<Uuid>,
}

async fn wait_shutdown(shutdown_rx: &mut watch::Receiver<bool>) {
    let _ = shutdown_rx.wait_for(|&v| v).await;
}

async fn sleep_or_shutdown(shutdown_rx: &mut watch::Receiver<bool>, delay: Duration) -> bool {
    tokio::select! {
        biased;
        _ = wait_shutdown(shutdown_rx) => false,
        _ = tokio::time::sleep(delay) => true,
    }
}

async fn reconcile_subscriptions<S>(
    write: &mut S,
    active: &mut HashMap<&'static str, ActiveSub>,
    next_seq: &mut u64,
    ctx: &SpaceLiveContext,
) -> Result<(), ()>
where
    S: SinkExt<Message> + Unpin,
{
    let desired: [(&'static str, Option<Uuid>, bool); 5] = [
        (SUB_UNREAD, None, true),
        (SUB_SPACE_ACTIVITY, ctx.space_id, ctx.space_id.is_some()),
        (SUB_POST_CHANGED, ctx.post_id, ctx.post_id.is_some()),
        (SUB_RESPONSE_CREATED, ctx.post_id, ctx.post_id.is_some()),
        (SUB_FORUM_DISCUSSION, ctx.forum_id, ctx.forum_id.is_some()),
    ];

    for (slot, target_uuid, want) in desired {
        let already_matches = active
            .get(slot)
            .is_some_and(|cur| want && cur.target_uuid == target_uuid);
        if already_matches {
            continue;
        }
        if let Some(old) = active.remove(slot) {
            let msg = json!({ "id": old.wire_id, "type": "complete" });
            write
                .send(Message::Text(msg.to_string().into()))
                .await
                .map_err(|_| ())?;
        }
        if !want {
            continue;
        }
        let wire_id = format!("{slot}-{}", *next_seq);
        *next_seq = next_seq.wrapping_add(1);
        let payload = subscription_payload(slot, target_uuid);
        let msg = json!({
            "id": wire_id,
            "type": "subscribe",
            "payload": payload,
        });
        write
            .send(Message::Text(msg.to_string().into()))
            .await
            .map_err(|_| ())?;
        active.insert(
            slot,
            ActiveSub {
                wire_id,
                target_uuid,
            },
        );
    }
    Ok(())
}

fn subscription_payload(slot: &'static str, target_uuid: Option<Uuid>) -> Value {
    match slot {
        SUB_UNREAD => json!({
            "query": "subscription NativeNotificationsUnreadCount { notificationsUnreadCount }",
            "variables": {},
        }),
        SUB_SPACE_ACTIVITY => json!({
            "query": format!(
                "subscription NativeSpaceActivityCreated($scope: UUID!) {{
                    activityCreated(scope: $scope) {{ ...ActivityNodeFields }}
                }} {SPACE_ACTOR_FIELDS} {ACTIVITY_NODE_FIELDS}"
            ),
            "variables": { "scope": target_uuid },
        }),
        SUB_POST_CHANGED => json!({
            "query": format!(
                "subscription NativePostChanged($post: UUID!) {{
                    postChanged(post: $post) {{ ...PostItemFields }}
                }} {SPACE_ACTOR_FIELDS} {SPACE_SUMMARY_FIELDS} {POST_ITEM_FIELDS}"
            ),
            "variables": { "post": target_uuid },
        }),
        SUB_RESPONSE_CREATED => json!({
            "query": format!(
                "subscription NativeResponseCreated($post: UUID!) {{
                    responseCreated(post: $post) {{ ...PostItemFields }}
                }} {SPACE_ACTOR_FIELDS} {SPACE_SUMMARY_FIELDS} {POST_ITEM_FIELDS}"
            ),
            "variables": { "post": target_uuid },
        }),
        SUB_FORUM_DISCUSSION => json!({
            "query": format!(
                "subscription NativeForumDiscussionCreated($forum: UUID!) {{
                    forumDiscussionCreated(forum: $forum) {{ ...PostItemFields }}
                }} {SPACE_ACTOR_FIELDS} {SPACE_SUMMARY_FIELDS} {POST_ITEM_FIELDS}"
            ),
            "variables": { "forum": target_uuid },
        }),
        _ => json!({ "query": "", "variables": {} }),
    }
}

fn parse_next_payload(
    wire_id: &str,
    payload: &Value,
    active: &HashMap<&'static str, ActiveSub>,
    endpoint: &Url,
) -> Option<SpaceLiveEvent> {
    let data = payload.get("data")?;
    let (&slot, sub) = active.iter().find(|(_, s)| s.wire_id == wire_id)?;
    match slot {
        SUB_UNREAD => {
            let count = data.get("notificationsUnreadCount")?.as_u64()?;
            Some(SpaceLiveEvent::NotificationsUnreadCountChanged {
                count: u32::try_from(count).unwrap_or(u32::MAX),
            })
        }
        SUB_SPACE_ACTIVITY => {
            #[derive(Deserialize)]
            #[serde(rename_all = "camelCase")]
            struct Wrap {
                activity_created: WireActivity,
            }
            let w: Wrap = serde_json::from_value(data.clone()).ok()?;
            Some(SpaceLiveEvent::SpaceActivityCreated {
                space_id: sub.target_uuid?,
                activity: w.activity_created.into_domain(),
            })
        }
        SUB_POST_CHANGED => {
            #[derive(Deserialize)]
            #[serde(rename_all = "camelCase")]
            struct Wrap {
                post_changed: WirePost,
            }
            let w: Wrap = serde_json::from_value(data.clone()).ok()?;
            Some(SpaceLiveEvent::PostChanged {
                post: w.post_changed.into_domain(endpoint),
            })
        }
        SUB_RESPONSE_CREATED => {
            #[derive(Deserialize)]
            #[serde(rename_all = "camelCase")]
            struct Wrap {
                response_created: WirePost,
            }
            let w: Wrap = serde_json::from_value(data.clone()).ok()?;
            Some(SpaceLiveEvent::ResponseCreated {
                parent_post_id: sub.target_uuid?,
                response: w.response_created.into_domain(endpoint),
            })
        }
        SUB_FORUM_DISCUSSION => {
            #[derive(Deserialize)]
            #[serde(rename_all = "camelCase")]
            struct Wrap {
                forum_discussion_created: WirePost,
            }
            let w: Wrap = serde_json::from_value(data.clone()).ok()?;
            Some(SpaceLiveEvent::ForumDiscussionCreated {
                forum_id: sub.target_uuid?,
                post: w.forum_discussion_created.into_domain(endpoint),
            })
        }
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use async_trait::async_trait;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use tokio::io::AsyncWriteExt;
    use tokio::net::TcpListener;
    use tokio_tungstenite::tungstenite::handshake::server::{Request, Response};

    struct RefreshableTokens {
        refreshes: AtomicUsize,
    }

    #[async_trait]
    impl TokenProvider for RefreshableTokens {
        async fn access_token(&self) -> DomainResult<String> {
            Ok("tok-initial".into())
        }
        async fn refresh_rejected(&self, _rejected: &str) -> DomainResult<String> {
            let n = self.refreshes.fetch_add(1, Ordering::SeqCst) + 1;
            Ok(format!("tok-refreshed-{n}"))
        }
    }

    #[tokio::test]
    async fn wss_tls_connector_builds_and_dials_without_rustls_provider_panic() {
        // Proves provider-pinned rustls connector succeeds even without a global default crypto
        // provider installed (matching `alkemio-collab` regression guard).
        assert!(tls_connector().is_ok());
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            if let Ok((mut s, _)) = listener.accept().await {
                let _ = s.shutdown().await;
            }
        });
        let endpoint = Url::parse(&format!("https://{addr}/api/private/graphql")).unwrap();
        let tokens = Arc::new(RefreshableTokens {
            refreshes: AtomicUsize::new(0),
        });
        let client = GraphqlSubscriptionClient::new(endpoint, tokens);
        let ws_url = client.websocket_url().unwrap();
        assert_eq!(ws_url.scheme(), "wss");
        let (_ctx_tx, mut ctx_rx) = watch::channel(SpaceLiveContext::default());
        let (_stop_tx, mut stop_rx) = watch::channel(false);
        let (ev_tx, _ev_rx) = mpsc::unbounded_channel();
        // Should return a clean Disconnected outcome (TLS EOF) — NEVER panic!
        let outcome = client
            .run_single_connection(&ws_url, "tok", &mut ctx_rx, &mut stop_rx, &ev_tx)
            .await;
        assert!(matches!(
            outcome,
            ConnectionOutcome::Disconnected {
                was_connected: false
            }
        ));
    }

    #[tokio::test]
    async fn http_401_upgrade_refusal_triggers_single_token_refresh_and_connects() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();

        tokio::spawn(async move {
            // 1st attempt: reject with HTTP 401 (exactly what `server-go` auth middleware sends).
            let (mut s1, _) = listener.accept().await.unwrap();
            let mut buf = [0u8; 4096];
            let _ = tokio::io::AsyncReadExt::read(&mut s1, &mut buf).await;
            let _ = s1
                .write_all(b"HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\n\r\n")
                .await;
            let _ = s1.shutdown().await;

            // 2nd attempt: expect refreshed token and accept WebSocket!
            let (s2, _) = listener.accept().await.unwrap();
            let ws =
                tokio_tungstenite::accept_hdr_async(s2, |req: &Request, mut resp: Response| {
                    assert_eq!(
                        req.headers()
                            .get("authorization")
                            .and_then(|v| v.to_str().ok()),
                        Some("Bearer tok-refreshed-1")
                    );
                    resp.headers_mut().insert(
                        "sec-websocket-protocol",
                        "graphql-transport-ws".parse().unwrap(),
                    );
                    Ok(resp)
                })
                .await
                .unwrap();
            let (mut tx, mut rx) = ws.split();
            let _ = rx.next().await;
            tx.send(Message::Text(
                json!({ "type": "connection_ack" }).to_string().into(),
            ))
            .await
            .unwrap();
            if let Some(Ok(Message::Text(txt))) = rx.next().await {
                let v: Value = serde_json::from_str(&txt).unwrap();
                let id = v["id"].as_str().unwrap().to_string();
                tx.send(Message::Text(
                    json!({
                        "id": id,
                        "type": "next",
                        "payload": { "data": { "notificationsUnreadCount": 3 } }
                    })
                    .to_string()
                    .into(),
                ))
                .await
                .unwrap();
            }
        });

        let endpoint = Url::parse(&format!("http://{addr}/api/private/graphql")).unwrap();
        let tokens = Arc::new(RefreshableTokens {
            refreshes: AtomicUsize::new(0),
        });
        let client = GraphqlSubscriptionClient::new(endpoint, Arc::clone(&tokens) as _);
        let (_ctx_tx, ctx_rx) = watch::channel(SpaceLiveContext::default());
        let (stop_tx, stop_rx) = watch::channel(false);
        let (ev_tx, mut ev_rx) = mpsc::unbounded_channel();

        let task = tokio::spawn(client.run(ctx_rx, stop_rx, ev_tx));
        let ev = tokio::time::timeout(Duration::from_secs(3), ev_rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(
            ev,
            SpaceLiveEvent::NotificationsUnreadCountChanged { count: 3 }
        );
        assert_eq!(tokens.refreshes.load(Ordering::SeqCst), 1);
        let _ = stop_tx.send(true);
        tokio::time::timeout(Duration::from_secs(2), task)
            .await
            .unwrap()
            .unwrap();
    }

    #[tokio::test]
    async fn graphql_transport_ws_sends_bearer_header_reconciles_context_and_emits_events() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let space_id = Uuid::new_v4();
        let post_id = Uuid::new_v4();
        let resp_id = Uuid::new_v4();

        let (seen_sub_tx, mut seen_sub_rx) = mpsc::unbounded_channel::<(String, String)>();

        tokio::spawn(async move {
            let (stream, _) = listener.accept().await.unwrap();
            let ws =
                tokio_tungstenite::accept_hdr_async(stream, |req: &Request, mut resp: Response| {
                    assert_eq!(
                        req.headers()
                            .get("authorization")
                            .and_then(|v| v.to_str().ok()),
                        Some("Bearer tok-initial")
                    );
                    assert_eq!(
                        req.headers()
                            .get("sec-websocket-protocol")
                            .and_then(|v| v.to_str().ok()),
                        Some("graphql-transport-ws")
                    );
                    resp.headers_mut().insert(
                        "sec-websocket-protocol",
                        "graphql-transport-ws".parse().unwrap(),
                    );
                    Ok(resp)
                })
                .await
                .unwrap();
            let (mut tx, mut rx) = ws.split();

            let init = rx.next().await.unwrap().unwrap();
            let init_v: Value = serde_json::from_str(init.to_text().unwrap()).unwrap();
            assert_eq!(init_v["type"], "connection_init");
            tx.send(Message::Text(
                json!({ "type": "connection_ack" }).to_string().into(),
            ))
            .await
            .unwrap();

            while let Some(Ok(Message::Text(txt))) = rx.next().await {
                let v: Value = serde_json::from_str(&txt).unwrap();
                let kind = v["type"].as_str().unwrap_or("").to_string();
                let id = v["id"].as_str().unwrap_or("").to_string();
                let _ = seen_sub_tx.send((kind.clone(), id.clone()));
                if kind == "subscribe" && id.starts_with("unread-") {
                    tx.send(Message::Text(
                        json!({
                            "id": id,
                            "type": "next",
                            "payload": { "data": { "notificationsUnreadCount": 7 } }
                        })
                        .to_string()
                        .into(),
                    ))
                    .await
                    .unwrap();
                } else if kind == "subscribe" && id.starts_with("response_created-") {
                    tx.send(Message::Text(
                        json!({
                            "id": id,
                            "type": "next",
                            "payload": {
                                "data": {
                                    "responseCreated": {
                                        "id": resp_id,
                                        "handle": "resp-1",
                                        "status": "PUBLISHED",
                                        "contentKind": "text",
                                        "responseCount": 0,
                                        "commentsEnabled": true,
                                        "about": { "displayName": "Live Response" },
                                        "parentPost": { "id": post_id }
                                    }
                                }
                            }
                        })
                        .to_string()
                        .into(),
                    ))
                    .await
                    .unwrap();
                }
            }
        });

        let endpoint = Url::parse(&format!("http://{addr}/api/private/graphql")).unwrap();
        let tokens = Arc::new(RefreshableTokens {
            refreshes: AtomicUsize::new(0),
        });
        let client = GraphqlSubscriptionClient::new(endpoint, tokens);
        let (ctx_tx, ctx_rx) = watch::channel(SpaceLiveContext::default());
        let (stop_tx, stop_rx) = watch::channel(false);
        let (ev_tx, mut ev_rx) = mpsc::unbounded_channel();

        let task = tokio::spawn(client.run(ctx_rx, stop_rx, ev_tx));

        let ev1 = tokio::time::timeout(Duration::from_secs(3), ev_rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(
            ev1,
            SpaceLiveEvent::NotificationsUnreadCountChanged { count: 7 }
        );

        ctx_tx
            .send(SpaceLiveContext {
                space_id: Some(space_id),
                post_id: Some(post_id),
                forum_id: None,
            })
            .unwrap();
        let ev2 = tokio::time::timeout(Duration::from_secs(3), ev_rx.recv())
            .await
            .unwrap()
            .unwrap();
        match ev2 {
            SpaceLiveEvent::ResponseCreated {
                parent_post_id,
                response,
            } => {
                assert_eq!(parent_post_id, post_id);
                assert_eq!(response.id, resp_id);
                assert_eq!(response.title, "Live Response");
            }
            other => panic!("unexpected event: {other:?}"),
        }

        ctx_tx.send(SpaceLiveContext::default()).unwrap();
        let mut saw_complete = false;
        let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
        while tokio::time::Instant::now() < deadline {
            if let Ok(Some((kind, _))) =
                tokio::time::timeout(Duration::from_millis(200), seen_sub_rx.recv()).await
                && kind == "complete"
            {
                saw_complete = true;
                break;
            }
        }
        assert!(saw_complete);

        let _ = stop_tx.send(true);
        tokio::time::timeout(Duration::from_secs(2), task)
            .await
            .unwrap()
            .unwrap();
    }

    #[tokio::test]
    async fn resubscribes_after_server_complete_or_error_while_context_stays_active() {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();

        tokio::spawn(async move {
            let (stream, _) = listener.accept().await.unwrap();
            let ws = tokio_tungstenite::accept_hdr_async(
                stream,
                |_req: &tokio_tungstenite::tungstenite::handshake::server::Request,
                 mut resp: tokio_tungstenite::tungstenite::handshake::server::Response| {
                    resp.headers_mut()
                        .insert("Sec-WebSocket-Protocol", "graphql-transport-ws".parse().unwrap());
                    Ok(resp)
                },
            )
            .await
            .unwrap();
            let (mut write, mut read) = ws.split();
            let mut unread_sub_count = 0usize;
            while let Some(Ok(Message::Text(txt))) = read.next().await {
                let v: Value = serde_json::from_str(&txt).unwrap();
                match v["type"].as_str() {
                    Some("connection_init") => {
                        write
                            .send(Message::Text(
                                json!({ "type": "connection_ack" }).to_string().into(),
                            ))
                            .await
                            .unwrap();
                    }
                    Some("subscribe") => {
                        let id = v["id"].as_str().unwrap().to_string();
                        unread_sub_count += 1;
                        match unread_sub_count {
                            1 => {
                                // First attempt: server terminates slot with `error`.
                                write
                                    .send(Message::Text(
                                        json!({ "id": id, "type": "error", "payload": [{"message": "transient"}] })
                                            .to_string()
                                            .into(),
                                    ))
                                    .await
                                    .unwrap();
                            }
                            2 => {
                                // Second attempt: server terminates slot with `complete`.
                                write
                                    .send(Message::Text(
                                        json!({ "id": id, "type": "complete" }).to_string().into(),
                                    ))
                                    .await
                                    .unwrap();
                            }
                            _ => {
                                // Third attempt succeeds and delivers an unread count event.
                                write
                                    .send(Message::Text(
                                        json!({
                                            "id": id,
                                            "type": "next",
                                            "payload": { "data": { "notificationsUnreadCount": 11 } }
                                        })
                                        .to_string()
                                        .into(),
                                    ))
                                    .await
                                    .unwrap();
                            }
                        }
                    }
                    _ => {}
                }
            }
        });

        let endpoint = Url::parse(&format!("http://{addr}/api/private/graphql")).unwrap();
        let tokens = Arc::new(RefreshableTokens {
            refreshes: AtomicUsize::new(0),
        });
        let client = GraphqlSubscriptionClient::new(endpoint, tokens);
        let (_ctx_tx, ctx_rx) = watch::channel(SpaceLiveContext::default());
        let (stop_tx, stop_rx) = watch::channel(false);
        let (ev_tx, mut ev_rx) = mpsc::unbounded_channel();

        let task = tokio::spawn(client.run(ctx_rx, stop_rx, ev_tx));

        // 1st retry (~1s) + 2nd retry (~2s) -> recovers automatically without any context change!
        let ev = tokio::time::timeout(Duration::from_secs(6), ev_rx.recv())
            .await
            .unwrap()
            .unwrap();
        assert_eq!(
            ev,
            SpaceLiveEvent::NotificationsUnreadCountChanged { count: 11 }
        );

        let _ = stop_tx.send(true);
        tokio::time::timeout(Duration::from_secs(2), task)
            .await
            .unwrap()
            .unwrap();
    }
}
