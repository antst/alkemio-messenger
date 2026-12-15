use std::collections::HashMap;
use std::time::Duration;

use amsg_domain::{DomainError, DomainResult};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use url::Url;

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

    /// Waits for the browser / headless driver to hit `/callback`, validates `state`,
    /// writes a clean HTML response, and returns `(code, state)`.
    ///
    /// Non-`/callback` requests (e.g. `/favicon.ico`) receive 404 and do not terminate the wait.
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

    async fn accept_loop(self, expected_state: &str) -> DomainResult<OAuthCallbackResult> {
        loop {
            let (mut socket, _) =
                self.listener.accept().await.map_err(|e| {
                    DomainError::Network(format!("accept loopback connection: {e}"))
                })?;

            let mut buf = vec![0u8; 8192];
            let n = match socket.read(&mut buf).await {
                Ok(0) => continue,
                Ok(n) => n,
                Err(_) => continue,
            };

            let req = String::from_utf8_lossy(&buf[..n]);
            let Some(request_line) = req.lines().next() else {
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

            let Some(state) = params.get("state").cloned() else {
                let _ = write_http_response(&mut socket, "400 Bad Request", "Missing OAuth state.")
                    .await;
                return Err(DomainError::Unauthenticated(
                    "OAuth callback missing state parameter".into(),
                ));
            };

            if state != expected_state {
                let _ = write_http_response(
                    &mut socket,
                    "400 Bad Request",
                    "OAuth state mismatch. Please restart sign-in.",
                )
                .await;
                return Err(DomainError::Unauthenticated(
                    "OAuth callback state mismatch".into(),
                ));
            }

            let _ = write_http_response(
                &mut socket,
                "200 OK",
                "Signed in to Alkemio Messenger. You may close this tab and return to the app.",
            )
            .await;

            return Ok(OAuthCallbackResult { code, state });
        }
    }
}

async fn write_http_response(
    socket: &mut tokio::net::TcpStream,
    status: &str,
    message: &str,
) -> std::io::Result<()> {
    let body = format!(
        "<!doctype html><html><head><meta charset=\"utf-8\"><title>Alkemio Messenger</title></head>\
         <body style=\"font-family:system-ui,sans-serif;padding:2rem;max-width:34rem;margin:auto\">\
         <h2>Alkemio Messenger</h2><p>{message}</p></body></html>"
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
    async fn ignores_favicon_and_captures_valid_callback() {
        let server = LoopbackCallbackServer::bind().await.unwrap();
        let redirect = server.redirect_uri().clone();
        assert_eq!(redirect.host_str(), Some("127.0.0.1"));
        assert_eq!(redirect.path(), "/callback");

        let wait_task = tokio::spawn(async move {
            server
                .wait_for_callback("state-12345678", Duration::from_secs(5))
                .await
        });

        let client = reqwest::Client::new();
        let favicon_url = format!("http://127.0.0.1:{}/favicon.ico", redirect.port().unwrap());
        let fav_resp = client.get(&favicon_url).send().await.unwrap();
        assert_eq!(fav_resp.status(), 404);

        let cb_url = format!("{redirect}?code=auth-code-xyz&state=state-12345678");
        let cb_resp = client.get(&cb_url).send().await.unwrap();
        assert_eq!(cb_resp.status(), 200);

        let result = wait_task.await.unwrap().unwrap();
        assert_eq!(result.code, "auth-code-xyz");
        assert_eq!(result.state, "state-12345678");
    }

    #[tokio::test]
    async fn surfaces_access_denied_and_state_mismatch() {
        // Case 1: access_denied (e.g. user clicks Cancel on consent page)
        let server = LoopbackCallbackServer::bind().await.unwrap();
        let redirect = server.redirect_uri().clone();
        let wait_task = tokio::spawn(async move {
            server
                .wait_for_callback("state-12345678", Duration::from_secs(5))
                .await
        });

        let client = reqwest::Client::new();
        let denied_url = format!("{redirect}?error=access_denied&error_description=user+cancelled");
        let resp = client.get(&denied_url).send().await.unwrap();
        assert_eq!(resp.status(), 400);

        let err = wait_task.await.unwrap().unwrap_err();
        assert!(matches!(err, DomainError::Unauthenticated(msg) if msg.contains("access_denied")));

        // Case 2: state mismatch
        let server2 = LoopbackCallbackServer::bind().await.unwrap();
        let redirect2 = server2.redirect_uri().clone();
        let wait_task2 = tokio::spawn(async move {
            server2
                .wait_for_callback("expected-state", Duration::from_secs(5))
                .await
        });

        let bad_url = format!("{redirect2}?code=abc&state=wrong-state");
        let resp2 = client.get(&bad_url).send().await.unwrap();
        assert_eq!(resp2.status(), 400);

        let err2 = wait_task2.await.unwrap().unwrap_err();
        assert!(
            matches!(err2, DomainError::Unauthenticated(msg) if msg.contains("state mismatch"))
        );
    }
}
