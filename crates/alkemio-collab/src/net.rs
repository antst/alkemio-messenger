// SPDX-License-Identifier: EUPL-1.2

use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use alkemio_auth::TokenProvider;
use alkemio_domain::{CollabBanner, CollabPhase, DocumentId, DomainError, DomainResult};
use futures_util::{SinkExt, StreamExt};
use tokio::net::TcpStream;
use tokio::sync::{Notify, watch};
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

use crate::wire::{self, Frame};

const HEARTBEAT_IDLE: Duration = Duration::from_secs(15);
const HEARTBEAT_TIMEOUT: Duration = Duration::from_secs(10);
const AWARENESS_RENEW: Duration = Duration::from_secs(15);

type Socket = WebSocketStream<MaybeTlsStream<TcpStream>>;

pub(crate) fn endpoint(
    origin: &Url,
    id: DocumentId,
    content_type: &str,
    intent: alkemio_domain::DocumentIntent,
) -> DomainResult<Url> {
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
    url.query_pairs_mut().append_pair("type", content_type);
    if content_type == "whiteboard" && intent == alkemio_domain::DocumentIntent::View {
        // Current servers may ignore the admission hint. The board session
        // enforces a read-only wire path independently of the admitted role.
        url.query_pairs_mut().append_pair("mode", "view");
    }
    Ok(url)
}

pub(crate) struct Connection {
    pub phase: CollabPhase,
    pub banner: Option<CollabBanner>,
    pub end_error: Option<DomainError>,
    pub closing: bool,
    pub background: bool,
    pub retry: u64,
}

impl Default for Connection {
    fn default() -> Self {
        Self {
            phase: CollabPhase::Connecting,
            banner: None,
            end_error: None,
            closing: false,
            background: false,
            retry: 0,
        }
    }
}

pub(crate) trait ConnectionState {
    fn connection(&mut self) -> &mut Connection;
    fn disconnected(&mut self);
    fn next_deadline(&self) -> impl Iterator<Item = Instant>;
    fn leave(&self) -> Vec<Vec<u8>>;
}

pub(crate) struct Outgoing {
    pub frames: Vec<Vec<u8>>,
    pub close: bool,
}

pub(crate) enum Incoming {
    Continue,
    Send(Vec<u8>),
    Heartbeat(String),
    Refused,
    Finish,
    Reconnect,
    End(SessionEnd),
}

pub(crate) struct SessionEnd {
    pub banner: CollabBanner,
    pub error: DomainError,
}

impl SessionEnd {
    pub fn from_code(code: &str) -> Self {
        let (banner, error) = match code {
            "document-deleted" => (
                CollabBanner::DocumentDeleted,
                DomainError::NotFound("the collaboration document was deleted".into()),
            ),
            "edits-not-saved" => (
                CollabBanner::EditsNotSaved,
                crate::protocol(
                    "the collaboration service ended the session without saving its edits",
                ),
            ),
            "document-size-limit-exceeded" => (
                CollabBanner::SizeLimit,
                DomainError::InvalidConfig(
                    "the collaboration document exceeds the server's size limit".into(),
                ),
            ),
            "content-refused" => (
                CollabBanner::ContentRefused,
                crate::protocol("the collaboration service refused the document content"),
            ),
            "forbidden" => (
                CollabBanner::Unavailable,
                DomainError::Forbidden(
                    "the collaboration service denied access to the document".into(),
                ),
            ),
            _ => (
                CollabBanner::Unavailable,
                crate::protocol("the collaboration service ended the session"),
            ),
        };
        Self { banner, error }
    }

    fn admission(error: DomainError) -> Self {
        Self {
            banner: CollabBanner::Unavailable,
            error,
        }
    }
}

pub(crate) trait Transport: Send + Sync + 'static {
    type State: ConnectionState + Send;
    fn state(&self) -> &Mutex<Self::State>;
    fn notify(&self) -> &Notify;
    fn changed(&self) -> &watch::Sender<u64>;
    fn handle(&self, state: &mut Self::State, frame: Frame) -> DomainResult<Incoming>;
    fn outgoing(&self, state: &mut Self::State, renew: bool) -> DomainResult<Outgoing>;

    fn state_changed(&self, _state: &mut Self::State) {}

    /// Return false if a terminal journal could not be marked for recovery.
    /// Keep a headless owner in that case so the coordinator cannot retry it
    /// in a loop as soon as the transport disappears.
    fn ended(&self, _state: &mut Self::State, _end: &SessionEnd) -> bool {
        true
    }

    fn lock(&self) -> MutexGuard<'_, Self::State> {
        self.state().lock().unwrap_or_else(|e| e.into_inner())
    }
    fn signal(&self) {
        self.changed().send_modify(|rev| *rev += 1);
    }
    fn signal_incoming(&self) {
        self.signal();
    }
    /// Hand off a headless document to an interactive session of another intent.
    /// Fencing the old transport keeps late replies from touching the journal.
    fn release_background(&self) -> bool {
        let mut state = self.lock();
        if state.connection().phase == CollabPhase::Closed {
            return true;
        }
        if !state.connection().background {
            return false;
        }
        state.connection().closing = true;
        state.connection().retry += 1;
        self.finish(&mut state);
        self.notify().notify_one();
        true
    }

    fn finish(&self, state: &mut Self::State) {
        state.disconnected();
        state.connection().phase = CollabPhase::Closed;
        self.state_changed(state);
        self.signal();
    }
}

enum Exit {
    Retry,
    Offline,
    RoomFull,
    End(SessionEnd),
    Changed,
    Closed,
}

async fn connect(endpoint: &Url, tokens: &dyn TokenProvider) -> Result<Socket, Exit> {
    let map_auth = |error| match error {
        DomainError::Unauthenticated(_) | DomainError::SecondFactorRequired => {
            Exit::End(SessionEnd::admission(DomainError::Forbidden(
                "the collaboration service could not authenticate this session".into(),
            )))
        }
        DomainError::Forbidden(_) => Exit::End(SessionEnd::admission(error)),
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
    let Error::Http(response) = error else {
        return Exit::Offline;
    };
    let error = match response.status() {
        StatusCode::UNAUTHORIZED | StatusCode::FORBIDDEN => {
            DomainError::Forbidden("the collaboration service refused admission".into())
        }
        StatusCode::NOT_FOUND => {
            DomainError::NotFound("the collaboration document was not found".into())
        }
        _ => return Exit::Offline,
    };
    Exit::End(SessionEnd::admission(error))
}

pub async fn run<T: Transport>(
    shared: Arc<T>,
    endpoint: Url,
    tokens: Arc<dyn TokenProvider>,
    mut cancel: watch::Receiver<bool>,
) {
    tokio::select! {
        _ = cancel.wait_for(|&stop| stop) => {}
        _ = reconnect(shared.as_ref(), endpoint, tokens) => {}
    }
    let mut state = shared.lock();
    if state.connection().phase != CollabPhase::Closed {
        shared.finish(&mut state);
    }
}

async fn reconnect(shared: &impl Transport, endpoint: Url, tokens: Arc<dyn TokenProvider>) {
    let mut attempt = 0u32;
    loop {
        let version = {
            let mut state = shared.lock();
            if state.connection().closing {
                shared.finish(&mut state);
                return;
            }
            if state.connection().phase == CollabPhase::Ended {
                None
            } else {
                state.connection().phase = CollabPhase::Connecting;
                state.connection().end_error = None;
                shared.state_changed(&mut state);
                Some(state.connection().retry)
            }
        };
        let Some(version) = version else {
            shared.notify().notified().await;
            attempt = 0;
            continue;
        };
        shared.signal();
        let mut connecting = std::pin::pin!(connect(&endpoint, tokens.as_ref()));
        let connected = loop {
            tokio::select! {
                result = &mut connecting => break result,
                _ = shared.notify().notified() => {
                    let mut state = shared.lock();
                    if state.connection().closing || state.connection().retry != version { break Err(Exit::Changed); }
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
            if state.connection().closing || matches!(exit, Exit::Closed) {
                shared.finish(&mut state);
                return;
            }
            if !matches!(exit, Exit::End(_)) {
                state.disconnected();
            }
            if state.connection().retry != version {
                continue;
            }
            match exit {
                Exit::End(ref end) => {
                    state.connection().phase = CollabPhase::Ended;
                    state.connection().banner = Some(end.banner);
                    state.connection().end_error = Some(end.error.clone());
                    if shared.ended(&mut state, end) && state.connection().background {
                        shared.finish(&mut state);
                        return;
                    }
                    state.disconnected();
                }
                Exit::RoomFull => {
                    state.connection().phase = CollabPhase::Reconnecting;
                    state.connection().banner = Some(CollabBanner::RoomFull);
                }
                Exit::Offline => {
                    state.connection().phase = CollabPhase::Offline;
                    state.connection().banner = Some(CollabBanner::Offline);
                }
                Exit::Retry => {
                    state.connection().phase = CollabPhase::Reconnecting;
                    state.connection().banner = Some(CollabBanner::Offline);
                }
                Exit::Changed => continue,
                Exit::Closed => unreachable!(),
            }
            shared.state_changed(&mut state);
        }
        shared.signal();
        if matches!(exit, Exit::End(_)) {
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
                _ = shared.notify().notified() => {
                    let mut state = shared.lock();
                    if state.connection().closing {
                        shared.finish(&mut state);
                        return;
                    }
                    if state.connection().retry != version { attempt = 0; break; }
                }
            }
        }
        let mut state = shared.lock();
        if state.connection().banner == Some(CollabBanner::Offline) {
            state.connection().banner = None;
        }
    }
}

async fn pump(
    shared: &impl Transport,
    mut socket: Socket,
    version: u64,
    was_live: &mut bool,
) -> Exit {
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
            shared.signal_incoming();
        }
        let outgoing = {
            let mut state = shared.lock();
            if state.connection().retry != version {
                return Exit::Changed;
            }
            let outgoing = shared.outgoing(&mut state, renew);
            shared.state_changed(&mut state);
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
            _ = shared.notify().notified() => continue,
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
                    Some(frame) if frame.code == CloseCode::Policy => {
                        let code = if frame.reason.is_empty() && refused {
                            "content-refused"
                        } else {
                            frame.reason.as_str()
                        };
                        Exit::End(SessionEnd::from_code(code))
                    }
                    Some(frame) if frame.code == CloseCode::Size => {
                        Exit::End(SessionEnd::from_code("document-size-limit-exceeded"))
                    }
                    Some(_) => Exit::Retry,
                    None if refused => Exit::End(SessionEnd::from_code("content-refused")),
                    None => Exit::Offline,
                };
            }
            Some(Ok(Message::Ping(_))) => {
                if socket.flush().await.is_err() {
                    return Exit::Offline;
                }
                continue;
            }
            Some(Ok(Message::Text(_))) => {
                return Exit::End(SessionEnd::from_code("content-refused"));
            }
            Some(Ok(_)) => continue,
            _ if refused => return Exit::End(SessionEnd::from_code("content-refused")),
            _ => return Exit::Offline,
        };
        let incoming = {
            let mut state = shared.lock();
            if state.connection().retry != version {
                return Exit::Changed;
            }
            let incoming = wire::decode(&data).and_then(|frame| shared.handle(&mut state, frame));
            shared.state_changed(&mut state);
            *was_live |= state.connection().phase == CollabPhase::Live;
            incoming
        };
        shared.signal_incoming();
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
                let mut state = shared.lock();
                state.connection().phase = CollabPhase::Ended;
                state.connection().banner = Some(CollabBanner::ContentRefused);
                state.connection().end_error = Some(SessionEnd::from_code("content-refused").error);
                shared.signal();
            }
            Ok(Incoming::Finish) => {
                let leave = {
                    let mut state = shared.lock();
                    if !state.connection().closing {
                        continue;
                    }
                    let leave = state.leave();
                    shared.finish(&mut state);
                    leave
                };
                for frame in leave {
                    let _ = socket.send(Message::Binary(frame.into())).await;
                }
                let _ = socket.close(None).await;
                return Exit::Closed;
            }
            Ok(Incoming::Reconnect) => return Exit::Retry,
            Ok(Incoming::End(banner)) => return Exit::End(banner),
            Err(DomainError::Storage(_)) => return Exit::Offline,
            Err(_) => return Exit::End(SessionEnd::from_code("content-refused")),
        }
    }
}
