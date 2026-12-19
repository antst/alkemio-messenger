use std::collections::HashMap;
use std::time::Duration;

use alkemio_domain::{DomainError, DomainResult};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio::sync::watch;
use url::Url;

const MAX_REQUEST_BYTES: usize = 8192;

/// RFC 8252 IPv4 loopback OAuth 2.0 callback receiver (`http://127.0.0.1:<port>/callback`).
///
/// Matches `alkem-io/server-go#263` redirect contract: `127.0.0.1` IP literal with
/// ephemeral port and exact `/callback` path (never `localhost` or `[::1]`).
pub struct LoopbackCallbackServer {
    listener: TcpListener,
    redirect_uri: Url,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OAuthCallbackResult {
    pub code: String,
    pub state: String,
}

impl LoopbackCallbackServer {
    pub async fn bind() -> DomainResult<Self> {
        let listener = TcpListener::bind("127.0.0.1:0")
            .await
            .map_err(|e| DomainError::Network(format!("bind loopback listener: {e}")))?;
        let port = listener
            .local_addr()
            .map_err(|e| DomainError::Network(format!("read loopback addr: {e}")))?
            .port();
        let redirect_uri = Url::parse(&format!("http://127.0.0.1:{port}/callback"))
            .map_err(|e| DomainError::InvalidConfig(format!("invalid loopback uri: {e}")))?;
        Ok(Self {
            listener,
            redirect_uri,
        })
    }

    pub fn redirect_uri(&self) -> &Url {
        &self.redirect_uri
    }

    /// Waits for the browser / headless driver to hit `/callback`, validates `state`
    /// BEFORE accepting either `code` or `error`, writes a clean HTML response, and
    /// returns `(code, state)`.
    ///
    /// Non-`/callback` requests (e.g. `/favicon.ico`) and stray requests with missing or
    /// mismatched `state` receive HTTP 400/404 and do NOT abort the pending sign-in.
    pub async fn wait_for_callback(
        self,
        expected_state: &str,
        timeout: Duration,
    ) -> DomainResult<OAuthCallbackResult> {
        tokio::time::timeout(timeout, self.accept_loop(expected_state))
            .await
            .map_err(|_| {
                DomainError::Unavailable("timed out waiting for OAuth loopback callback".into())
            })?
    }

    /// Same as [`Self::wait_for_callback`], plus immediate cancellation via `cancel_rx`
    /// (dropping and closing the loopback listener immediately when `*cancel_rx.borrow()`
    /// becomes `true` or the sender is dropped).
    pub async fn wait_for_callback_cancellable(
        self,
        expected_state: &str,
        timeout: Duration,
        mut cancel_rx: watch::Receiver<bool>,
    ) -> DomainResult<OAuthCallbackResult> {
        if *cancel_rx.borrow() {
            return Err(DomainError::Unauthenticated(
                "OAuth sign-in cancelled".into(),
            ));
        }
        tokio::select! {
            biased;
            _ = async {
                loop {
                    if *cancel_rx.borrow() {
                        break;
                    }
                    if cancel_rx.changed().await.is_err() {
                        break;
                    }
                }
            } => {
                Err(DomainError::Unauthenticated("OAuth sign-in cancelled".into()))
            }
            res = tokio::time::timeout(timeout, self.accept_loop(expected_state)) => {
                res.map_err(|_| {
                    DomainError::Unavailable("timed out waiting for OAuth loopback callback".into())
                })?
            }
        }
    }

    async fn accept_loop(self, expected_state: &str) -> DomainResult<OAuthCallbackResult> {
        loop {
            let (mut socket, _) =
                self.listener.accept().await.map_err(|e| {
                    DomainError::Network(format!("accept loopback connection: {e}"))
                })?;

            let Some(request_line) = read_request_line(&mut socket).await else {
                continue;
            };

            let mut parts = request_line.split_whitespace();
            let method = parts.next().unwrap_or("");
            let target = parts.next().unwrap_or("");

            if method != "GET" {
                let _ = write_http_response(
                    &mut socket,
                    "405 Method Not Allowed",
                    "Method not allowed.",
                )
                .await;
                continue;
            }

            let parsed = match Url::parse(&format!("http://127.0.0.1{target}")) {
                Ok(u) => u,
                Err(_) => {
                    let _ = write_http_response(&mut socket, "400 Bad Request", "Invalid request.")
                        .await;
                    continue;
                }
            };

            if parsed.path() != "/callback" {
                let _ = write_http_response(&mut socket, "404 Not Found", "Not found.").await;
                continue;
            }

            let params: HashMap<String, String> = parsed
                .query_pairs()
                .map(|(k, v)| (k.into_owned(), v.into_owned()))
                .collect();

            // Validate `state` FIRST for both success and error callbacks so an unrelated
            // local request (e.g. `/callback?error=access_denied` without the matching state)
            // cannot abort an active sign-in flow.
            let Some(state) = params.get("state").cloned() else {
                let _ = write_http_response(&mut socket, "400 Bad Request", "Missing OAuth state.")
                    .await;
                continue;
            };

            if state != expected_state {
                let _ = write_http_response(
                    &mut socket,
                    "400 Bad Request",
                    "OAuth state mismatch. Ignoring unexpected callback.",
                )
                .await;
                continue;
            }

            if let Some(error) = params.get("error") {
                let desc = params
                    .get("error_description")
                    .map(String::as_str)
                    .unwrap_or("authorization rejected");
                let _ = write_http_response(
                    &mut socket,
                    "400 Bad Request",
                    "Sign-in was cancelled or denied. You may close this window.",
                )
                .await;
                return Err(DomainError::Unauthenticated(format!(
                    "OAuth callback error={error}: {desc}"
                )));
            }

            let Some(code) = params.get("code").filter(|c| !c.is_empty()).cloned() else {
                let _ = write_http_response(
                    &mut socket,
                    "400 Bad Request",
                    "Missing authorization code.",
                )
                .await;
                return Err(DomainError::Unauthenticated(
                    "OAuth callback missing code parameter".into(),
                ));
            };

            let _ = write_http_response(
                &mut socket,
                "200 OK",
                "Signed in to Alkemio. You may close this tab and return to the app.",
            )
            .await;

            return Ok(OAuthCallbackResult { code, state });
        }
    }
}

/// Reads bytes from `socket` across multiple TCP segments until the HTTP request line
/// (`\r\n` or `\n`) is complete or `MAX_REQUEST_BYTES` is reached.
async fn read_request_line(socket: &mut tokio::net::TcpStream) -> Option<String> {
    let mut buf = Vec::with_capacity(512);
    let mut chunk = [0u8; 512];
    let read_res = tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let n = socket.read(&mut chunk).await.ok()?;
            if n == 0 {
                break;
            }
            let remaining = MAX_REQUEST_BYTES.saturating_sub(buf.len());
            if remaining == 0 {
                break;
            }
            buf.extend_from_slice(&chunk[..n.min(remaining)]);
            if buf.windows(2).any(|w| w == b"\r\n") || buf.contains(&b'\n') {
                break;
            }
        }
        Some(())
    })
    .await;

    if read_res.is_err() || buf.is_empty() {
        return None;
    }
    let text = String::from_utf8_lossy(&buf);
    text.lines().next().map(str::to_string)
}

async fn write_http_response(
    socket: &mut tokio::net::TcpStream,
    status: &str,
    message: &str,
) -> std::io::Result<()> {
    let body = format!(
        "<!doctype html><html><head><meta charset=\"utf-8\"><title>Alkemio</title></head>\
         <body style=\"font-family:system-ui,sans-serif;padding:2rem;max-width:34rem;margin:auto\">\
         <h2>Alkemio</h2><p>{message}</p></body></html>"
    );
    let resp = format!(
        "HTTP/1.1 {status}\r\n\
         Content-Type: text/html; charset=utf-8\r\n\
         Content-Length: {}\r\n\
         Connection: close\r\n\r\n{body}",
        body.len()
    );
    socket.write_all(resp.as_bytes()).await?;
    socket.shutdown().await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn handles_split_tcp_reads_and_ignores_favicon_and_mismatched_state() {
        let server = LoopbackCallbackServer::bind().await.unwrap();
        let redirect = server.redirect_uri().clone();
        let port = redirect.port().unwrap();
        assert_eq!(redirect.host_str(), Some("127.0.0.1"));
        assert_eq!(redirect.path(), "/callback");

        let wait_task = tokio::spawn(async move {
            server
                .wait_for_callback("state-12345678", Duration::from_secs(5))
                .await
        });

        let client = reqwest::Client::new();
        // 1. /favicon.ico is ignored (404)
        let fav_resp = client
            .get(format!("http://127.0.0.1:{port}/favicon.ico"))
            .send()
            .await
            .unwrap();
        assert_eq!(fav_resp.status(), 404);

        // 2. Stray error callback with wrong/missing state MUST NOT abort sign-in
        let stray_err = client
            .get(format!("{redirect}?error=access_denied&state=wrong-state"))
            .send()
            .await
            .unwrap();
        assert_eq!(stray_err.status(), 400);

        let stray_no_state = client
            .get(format!("{redirect}?error=access_denied"))
            .send()
            .await
            .unwrap();
        assert_eq!(stray_no_state.status(), 400);

        // 3. Valid callback delivered across multiple split TCP writes
        let mut raw_stream = tokio::net::TcpStream::connect(("127.0.0.1", port))
            .await
            .unwrap();
        raw_stream
            .write_all(b"GET /callback?code=split")
            .await
            .unwrap();
        tokio::time::sleep(Duration::from_millis(20)).await;
        raw_stream
            .write_all(b"-code&state=state-12345678 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
            .await
            .unwrap();
        let mut resp_buf = Vec::new();
        raw_stream.read_to_end(&mut resp_buf).await.unwrap();
        assert!(String::from_utf8_lossy(&resp_buf).starts_with("HTTP/1.1 200 OK"));

        let result = wait_task.await.unwrap().unwrap();
        assert_eq!(result.code, "split-code");
        assert_eq!(result.state, "state-12345678");
    }

    #[tokio::test]
    async fn surfaces_access_denied_only_when_state_matches() {
        let server = LoopbackCallbackServer::bind().await.unwrap();
        let redirect = server.redirect_uri().clone();
        let wait_task = tokio::spawn(async move {
            server
                .wait_for_callback("state-12345678", Duration::from_secs(5))
                .await
        });

        let client = reqwest::Client::new();
        let denied_url = format!(
            "{redirect}?error=access_denied&error_description=user+cancelled&state=state-12345678"
        );
        let resp = client.get(&denied_url).send().await.unwrap();
        assert_eq!(resp.status(), 400);

        let err = wait_task.await.unwrap().unwrap_err();
        assert!(matches!(
            err,
            DomainError::Unauthenticated(msg) if msg.contains("access_denied")
        ));
    }

    #[tokio::test]
    async fn wait_for_callback_cancellable_aborts_immediately_and_closes_listener() {
        let server = LoopbackCallbackServer::bind().await.unwrap();
        let port = server.redirect_uri().port().unwrap();
        let (cancel_tx, cancel_rx) = watch::channel(false);

        let wait_task = tokio::spawn(async move {
            server
                .wait_for_callback_cancellable("state-cancel", Duration::from_secs(30), cancel_rx)
                .await
        });

        tokio::time::sleep(Duration::from_millis(20)).await;
        let _ = cancel_tx.send(true);

        let err = tokio::time::timeout(Duration::from_secs(2), wait_task)
            .await
            .expect("cancellation must return promptly")
            .unwrap()
            .unwrap_err();
        assert!(matches!(
            err,
            DomainError::Unauthenticated(msg) if msg.contains("cancelled")
        ));

        // Listener is dropped and closed immediately on cancel.
        assert!(
            tokio::net::TcpStream::connect(("127.0.0.1", port))
                .await
                .is_err()
        );
    }
}
