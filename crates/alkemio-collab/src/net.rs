// SPDX-License-Identifier: EUPL-1.2

use std::sync::{Arc, OnceLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use alkemio_auth::TokenProvider;
use alkemio_domain::{CollabBanner, CollabPhase, DocumentId, DomainError, DomainResult};
use futures_util::{SinkExt, StreamExt};
use tokio::net::TcpStream;
use tokio::sync::watch;
use tokio::time::{Instant, sleep_until};
use tokio_tungstenite::tungstenite::client::IntoClientRequest;
use tokio_tungstenite::tungstenite::http::{HeaderValue, StatusCode};
use tokio_tungstenite::tungstenite::protocol::{
    CloseFrame, WebSocketConfig, frame::coding::CloseCode,
};
use tokio_tungstenite::tungstenite::{Error, Message};
use tokio_tungstenite::{
    Connector, MaybeTlsStream, WebSocketStream, connect_async_tls_with_config,
};
use url::Url;

use crate::session::{Incoming, Shared};
use crate::wire;

const HEARTBEAT_IDLE: Duration = Duration::from_secs(15);
const HEARTBEAT_TIMEOUT: Duration = Duration::from_secs(10);
const AWARENESS_RENEW: Duration = Duration::from_secs(15);

type Socket = WebSocketStream<MaybeTlsStream<TcpStream>>;

pub fn endpoint(origin: &Url, id: DocumentId) -> DomainResult<Url> {
    let mut url = origin
        .join(&format!("/collab/{}", id.0))
        .map_err(crate::protocol)?;
    let scheme = match url.scheme() {
        "http" => "ws",
        "https" => "wss",
        _ => {
            return Err(DomainError::InvalidConfig(
                "collaboration requires an HTTP(S) deployment".into(),
            ));
        }
    };
    url.set_scheme(scheme)
        .map_err(|_| DomainError::InvalidConfig("invalid collaboration deployment".into()))?;
    url.query_pairs_mut().append_pair("type", "memo");
    Ok(url)
}

enum Exit {
    Retry,
    Offline,
    RoomFull,
    End(CollabBanner),
    Changed,
    Closed,
}

async fn connect(endpoint: &Url, tokens: &dyn TokenProvider) -> Result<Socket, Exit> {
    let map_auth = |error| match error {
        DomainError::Unauthenticated(_)
        | DomainError::Forbidden(_)
        | DomainError::SecondFactorRequired => Exit::End(CollabBanner::Unavailable),
        _ => Exit::Offline,
    };
    let token = tokens.access_token().await.map_err(map_auth)?;
    match dial(endpoint, &token).await {
        Err(Error::Http(response)) if response.status() == StatusCode::UNAUTHORIZED => {
            let new = tokens.refresh_rejected(&token).await.map_err(map_auth)?;
            dial(endpoint, &new).await.map_err(dial_error)
        }
        result => result.map_err(dial_error),
    }
}

fn tls_connector() -> Result<Connector, Error> {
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
    .map_err(|err| Error::Io(std::io::Error::other(err)))?
    .with_root_certificates(roots)
    .with_no_client_auth();
    let config = Arc::new(config);
    let _ = TLS_CONFIG.set(Arc::clone(&config));
    Ok(Connector::Rustls(config))
}

async fn dial(endpoint: &Url, token: &str) -> Result<Socket, Error> {
    let mut request = endpoint.as_str().into_client_request()?;
    let header = HeaderValue::from_str(&format!("Bearer {token}"))?;
    request.headers_mut().insert("authorization", header);
    // The audited service accepts documents larger than tungstenite's default
    // frame size. Document size policy and rejection live on the server.
    let config = WebSocketConfig::default()
        .max_frame_size(None)
        .max_message_size(None);
    let connector = if endpoint.scheme() == "wss" {
        Some(tls_connector()?)
    } else {
        None
    };
    connect_async_tls_with_config(request, Some(config), true, connector)
        .await
        .map(|(socket, _)| socket)
}

fn dial_error(error: Error) -> Exit {
    match error {
        Error::Http(response)
            if matches!(
                response.status(),
                StatusCode::UNAUTHORIZED | StatusCode::FORBIDDEN | StatusCode::NOT_FOUND
            ) =>
        {
            Exit::End(CollabBanner::Unavailable)
        }
        _ => Exit::Offline,
    }
}

pub async fn run(
    shared: Arc<Shared>,
    endpoint: Url,
    tokens: Arc<dyn TokenProvider>,
    mut cancel: watch::Receiver<bool>,
) {
    tokio::select! {
        _ = cancel.wait_for(|&stop| stop) => {}
        _ = reconnect(&shared, endpoint, tokens) => {}
    }
    let mut state = shared.lock();
    if state.phase != CollabPhase::Closed {
        shared.finish(&mut state);
    }
}

async fn reconnect(shared: &Shared, endpoint: Url, tokens: Arc<dyn TokenProvider>) {
    let mut attempt = 0u32;
    loop {
        let version = {
            let mut state = shared.lock();
            if state.closing {
                shared.finish(&mut state);
                return;
            }
            state.phase = CollabPhase::Connecting;
            state.retry
        };
        shared.changed.send_modify(|rev| *rev += 1);
        let mut connecting = std::pin::pin!(connect(&endpoint, tokens.as_ref()));
        let connected = loop {
            tokio::select! {
                result = &mut connecting => break result,
                _ = shared.notify.notified() => {
                    let state = shared.lock();
                    if state.closing || state.retry != version { break Err(Exit::Changed); }
                }
            }
        };
        let mut live = false;
        let exit = match connected {
            Ok(socket) => pump(shared, socket, version, &mut live).await,
            Err(exit) => exit,
        };
        {
            let mut state = shared.lock();
            if state.closing || matches!(exit, Exit::Closed) {
                shared.finish(&mut state);
                return;
            }
            state.disconnected();
            if state.retry != version {
                continue;
            }
            match exit {
                Exit::End(banner) => {
                    state.phase = CollabPhase::Ended;
                    state.banner = Some(banner);
                }
                Exit::RoomFull => {
                    state.phase = CollabPhase::Reconnecting;
                    state.banner = Some(CollabBanner::RoomFull);
                }
                Exit::Offline => {
                    state.phase = CollabPhase::Offline;
                    state.banner = Some(CollabBanner::Offline);
                }
                Exit::Retry => {
                    state.phase = CollabPhase::Reconnecting;
                    state.banner = Some(CollabBanner::Offline);
                }
                Exit::Changed => continue,
                Exit::Closed => unreachable!(),
            }
        }
        shared.changed.send_modify(|rev| *rev += 1);
        if matches!(exit, Exit::End(_)) {
            loop {
                shared.notify.notified().await;
                let mut state = shared.lock();
                if state.closing {
                    shared.finish(&mut state);
                    return;
                }
                if state.retry != version {
                    break;
                }
            }
            attempt = 0;
            continue;
        }
        if live {
            attempt = 0;
        }
        let max_ms = (1000u64 << attempt.min(5)).min(30_000);
        let delay = Duration::from_millis(rand::random_range(0..=max_ms));
        let next = Instant::now() + delay;
        attempt = attempt.saturating_add(1);
        loop {
            tokio::select! {
                _ = sleep_until(next) => break,
                _ = shared.notify.notified() => {
                    let mut state = shared.lock();
                    if state.closing {
                        shared.finish(&mut state);
                        return;
                    }
                    if state.retry != version { attempt = 0; break; }
                }
            }
        }
        let mut state = shared.lock();
        if state.banner == Some(CollabBanner::Offline) {
            state.banner = None;
        }
    }
}

async fn pump(shared: &Shared, mut socket: Socket, version: u64, was_live: &mut bool) -> Exit {
    let mut last_traffic = Instant::now();
    let mut awareness = last_traffic + AWARENESS_RENEW;
    let mut heartbeat = None::<(String, Instant)>;
    let mut sequence = 0u64;
    let mut refused = false;
    loop {
        let now = Instant::now();
        if heartbeat
            .as_ref()
            .is_some_and(|(_, deadline)| *deadline <= now)
        {
            let _ = socket
                .close(Some(CloseFrame {
                    code: CloseCode::Library(4000),
                    reason: "heartbeat timeout".into(),
                }))
                .await;
            return Exit::Offline;
        }
        let renew = awareness <= now;
        if renew {
            awareness = now + AWARENESS_RENEW;
            shared.changed.send_modify(|rev| *rev += 1);
        }
        let outgoing = {
            let mut state = shared.lock();
            if state.retry != version {
                return Exit::Changed;
            }
            let outgoing = shared.outgoing(&mut state, renew);
            if outgoing.as_ref().is_ok_and(|value| value.close) {
                shared.finish(&mut state);
            }
            outgoing
        };
        let Ok(outgoing) = outgoing else {
            return Exit::Offline;
        };
        for frame in outgoing.frames {
            if socket.send(Message::Binary(frame.into())).await.is_err() {
                return Exit::Offline;
            }
            last_traffic = Instant::now();
        }
        if outgoing.close {
            let _ = socket.close(None).await;
            return Exit::Closed;
        }
        if heartbeat.is_none() && last_traffic + HEARTBEAT_IDLE <= Instant::now() {
            sequence += 1;
            let ms = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_millis();
            let id = format!("{ms}-{sequence}");
            if socket
                .send(Message::Binary(wire::heartbeat(&id).into()))
                .await
                .is_err()
            {
                return Exit::Offline;
            }
            heartbeat = Some((id, Instant::now() + HEARTBEAT_TIMEOUT));
        }
        let deadline = {
            let state = shared.lock();
            let heartbeat = heartbeat
                .as_ref()
                .map_or(last_traffic + HEARTBEAT_IDLE, |(_, until)| *until);
            state
                .next_deadline()
                .chain([heartbeat, awareness])
                .min()
                .unwrap()
        };
        let message = tokio::select! {
            message = socket.next() => message,
            _ = shared.notify.notified() => continue,
            _ = sleep_until(deadline) => continue,
        };
        last_traffic = Instant::now();
        let data = match message {
            Some(Ok(Message::Binary(data))) => data,
            Some(Ok(Message::Close(frame))) => {
                let _ = socket.flush().await;
                return match frame {
                    Some(frame)
                        if frame.code == CloseCode::Again
                            && frame.reason == "room-capacity-reached" =>
                    {
                        Exit::RoomFull
                    }
                    Some(frame) if frame.code == CloseCode::Policy => Exit::End(if refused {
                        CollabBanner::ContentRefused
                    } else {
                        CollabBanner::Unavailable
                    }),
                    Some(frame) if frame.code == CloseCode::Size => {
                        Exit::End(CollabBanner::ContentRefused)
                    }
                    Some(_) => Exit::Retry,
                    None if refused => Exit::End(CollabBanner::ContentRefused),
                    None => Exit::Offline,
                };
            }
            Some(Ok(Message::Ping(_))) => {
                if socket.flush().await.is_err() {
                    return Exit::Offline;
                }
                continue;
            }
            Some(Ok(Message::Text(_))) => return Exit::End(CollabBanner::ContentRefused),
            Some(Ok(_)) => continue,
            _ if refused => return Exit::End(CollabBanner::ContentRefused),
            _ => return Exit::Offline,
        };
        let incoming = {
            let mut state = shared.lock();
            if state.retry != version {
                return Exit::Changed;
            }
            let incoming = wire::decode(&data).and_then(|frame| shared.handle(&mut state, frame));
            *was_live |= state.phase == CollabPhase::Live;
            incoming
        };
        shared.changed.send_modify(|rev| *rev += 1);
        match incoming {
            Ok(Incoming::Continue) => {}
            Ok(Incoming::Heartbeat(id)) => {
                if heartbeat
                    .as_ref()
                    .is_some_and(|(expected, _)| *expected == id)
                {
                    heartbeat = None;
                }
            }
            Ok(Incoming::Send(frame)) => {
                if socket.send(Message::Binary(frame.into())).await.is_err() {
                    return Exit::Offline;
                }
                last_traffic = Instant::now();
            }
            Ok(Incoming::Refused) => {
                refused = true;
                shared.refuse_updates();
            }
            Ok(Incoming::Finish) => {
                let leave = {
                    let mut state = shared.lock();
                    if !state.closing {
                        continue;
                    }
                    let leave = state.leave();
                    shared.finish(&mut state);
                    leave
                };
                if let Some(frame) = leave {
                    let _ = socket.send(Message::Binary(frame.into())).await;
                }
                let _ = socket.close(None).await;
                return Exit::Closed;
            }
            Ok(Incoming::Reconnect) => return Exit::Retry,
            Ok(Incoming::End(banner)) => return Exit::End(banner),
            Err(DomainError::Storage(_)) => return Exit::Offline,
            Err(_) => return Exit::End(CollabBanner::ContentRefused),
        }
    }
}
