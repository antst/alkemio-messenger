use std::sync::Arc;

use alkemio_auth::TokenProvider;
use alkemio_domain::{ActorId, DeviceId, DomainError, DomainResult, MatrixIdCodec};
use reqwest::{Method, StatusCode};
use serde::Deserialize;
use serde::de::DeserializeOwned;
use url::Url;

/// Verified identity returned by `GET /_matrix/client/v3/account/whoami`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WhoAmI {
    pub actor_id: ActorId,
    pub matrix_user_id: String,
    pub device_id: DeviceId,
}

/// Authenticated HTTP client for `alkem-io/server-go`'s strict Matrix Client-Server routes.
/// Uses `Authorization: Bearer <token>` on every call (including media routes where
/// `server-go` explicitly refuses `?access_token=`), and performs a single-flight token
/// refresh retry on `401 M_UNKNOWN_TOKEN` coalesced by the rejected bearer.
#[derive(Clone)]
pub struct MatrixHttp {
    http: reqwest::Client,
    base_url: Url,
    tokens: Arc<dyn TokenProvider>,
}

#[derive(Debug, Deserialize)]
struct MatrixErrorBody {
    errcode: Option<String>,
    error: Option<String>,
    retry_after_ms: Option<u64>,
}

#[derive(Debug, Deserialize)]
struct WhoAmIResp {
    user_id: String,
    device_id: Option<String>,
}

/// Resolves and verifies the authenticated Matrix actor and device via
/// `GET /_matrix/client/v3/account/whoami` using a newly exchanged access token.
pub async fn fetch_whoami(
    http: &reqwest::Client,
    homeserver_url: &Url,
    codec: &MatrixIdCodec,
    access_token: &str,
) -> DomainResult<WhoAmI> {
    let url = homeserver_url
        .join("/_matrix/client/v3/account/whoami")
        .map_err(|e| DomainError::InvalidConfig(format!("invalid whoami url: {e}")))?;

    let resp = http
        .get(url)
        .bearer_auth(access_token)
        .send()
        .await
        .map_err(|e| DomainError::Network(format!("whoami request failed: {e}")))?;

    let resp = check_matrix_status(resp).await?;
    let parsed: WhoAmIResp = parse_json_response(resp).await?;
    let actor_id = codec.parse_user(&parsed.user_id)?;
    let device_id = parsed
        .device_id
        .filter(|d| !d.trim().is_empty())
        .map(DeviceId)
        .ok_or_else(|| DomainError::Protocol("whoami response missing device_id".into()))?;

    Ok(WhoAmI {
        actor_id,
        matrix_user_id: parsed.user_id,
        device_id,
    })
}

impl MatrixHttp {
    pub fn client(&self) -> &reqwest::Client {
        &self.http
    }

    pub fn new(http: reqwest::Client, base_url: Url, tokens: Arc<dyn TokenProvider>) -> Self {
        Self {
            http,
            base_url,
            tokens,
        }
    }

    pub fn base_url(&self) -> &Url {
        &self.base_url
    }

    pub async fn get_json<T: DeserializeOwned>(&self, path: &str) -> DomainResult<T> {
        self.request_json(Method::GET, path, Option::<&()>::None)
            .await
    }

    /// Performs an unauthenticated GET relative to `base_url` (e.g., `/.well-known/matrix/client`).
    pub async fn get_public_json<T: DeserializeOwned>(&self, path: &str) -> DomainResult<T> {
        let url = self.join(path)?;
        let resp = self
            .http
            .get(url.clone())
            .send()
            .await
            .map_err(|e| DomainError::Network(format!("GET {url} failed: {e}")))?;
        let resp = check_matrix_status(resp).await?;
        parse_json_response(resp).await
    }

    pub async fn post_json<B: serde::Serialize, T: DeserializeOwned>(
        &self,
        path: &str,
        body: &B,
    ) -> DomainResult<T> {
        self.request_json(Method::POST, path, Some(body)).await
    }

    pub async fn put_json<B: serde::Serialize, T: DeserializeOwned>(
        &self,
        path: &str,
        body: &B,
    ) -> DomainResult<T> {
        self.request_json(Method::PUT, path, Some(body)).await
    }

    pub async fn delete_json<T: DeserializeOwned>(&self, path: &str) -> DomainResult<T> {
        self.request_json(Method::DELETE, path, Option::<&()>::None)
            .await
    }

    pub async fn get_bytes(&self, path: &str) -> DomainResult<(Vec<u8>, Option<String>)> {
        self.get_bytes_with_progress(path, |_, _| {}).await
    }

    pub async fn get_bytes_with_progress(
        &self,
        path: &str,
        mut on_progress: impl FnMut(u64, Option<u64>) + Send,
    ) -> DomainResult<(Vec<u8>, Option<String>)> {
        let url = self.join(path)?;
        let mut resp = self
            .send_authed(url, |client, url, token| client.get(url).bearer_auth(token))
            .await?;
        let content_type = resp
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .map(ToOwned::to_owned);
        let total = resp.content_length();
        let mut buf = Vec::with_capacity(
            total
                .and_then(|n| usize::try_from(n).ok())
                .map_or(0, |n| n.min(4 * 1024 * 1024)),
        );
        let mut downloaded: u64 = 0;
        let mut last_reported: u64 = 0;
        on_progress(0, total);
        while let Some(chunk) = resp
            .chunk()
            .await
            .map_err(|e| DomainError::Network(format!("read response bytes: {e}")))?
        {
            buf.extend_from_slice(&chunk);
            downloaded = downloaded.saturating_add(chunk.len() as u64);
            if downloaded.saturating_sub(last_reported) >= 32 * 1024 {
                last_reported = downloaded;
                on_progress(downloaded, total);
            }
        }
        if downloaded != last_reported || downloaded == 0 {
            on_progress(downloaded, total.or(Some(downloaded)));
        }
        Ok((buf, content_type))
    }

    pub async fn post_bytes<T: DeserializeOwned>(
        &self,
        path: &str,
        content_type: &str,
        bytes: Vec<u8>,
    ) -> DomainResult<T> {
        self.post_bytes_with_progress(path, content_type, bytes, std::sync::Arc::new(|_, _| {}))
            .await
    }

    pub async fn post_bytes_with_progress<T: DeserializeOwned>(
        &self,
        path: &str,
        content_type: &str,
        bytes: Vec<u8>,
        on_progress: std::sync::Arc<dyn Fn(u64, u64) + Send + Sync>,
    ) -> DomainResult<T> {
        const CHUNK_SIZE: usize = 64 * 1024;
        let url = self.join(path)?;
        let total = bytes.len() as u64;
        let shared_bytes = std::sync::Arc::new(bytes);
        let resp = self
            .send_authed(url, |client, url, token| {
                let data = shared_bytes.clone();
                let progress = on_progress.clone();
                let mut offset: usize = 0;
                let mut sent: u64 = 0;
                progress(0, total);
                let chunk_stream = futures_util::stream::poll_fn(move |_cx| {
                    if offset >= data.len() {
                        return std::task::Poll::Ready(None);
                    }
                    let end = (offset + CHUNK_SIZE).min(data.len());
                    let slice = data[offset..end].to_vec();
                    offset = end;
                    sent = sent.saturating_add(slice.len() as u64);
                    progress(sent, total);
                    std::task::Poll::Ready(Some(Ok::<Vec<u8>, std::io::Error>(slice)))
                });
                client
                    .post(url)
                    .bearer_auth(token)
                    .header(reqwest::header::CONTENT_TYPE, content_type)
                    .header(reqwest::header::CONTENT_LENGTH, total)
                    .body(reqwest::Body::wrap_stream(chunk_stream))
            })
            .await?;
        parse_json_response(resp).await
    }

    pub async fn request_json<B: serde::Serialize, T: DeserializeOwned>(
        &self,
        method: Method,
        path: &str,
        body: Option<&B>,
    ) -> DomainResult<T> {
        let url = self.join(path)?;
        let serialized = body
            .map(serde_json::to_vec)
            .transpose()
            .map_err(|e| DomainError::Protocol(format!("serialize matrix request: {e}")))?;

        let resp = self
            .send_authed(url, |client, url, token| {
                let mut req = client.request(method.clone(), url).bearer_auth(token);
                if let Some(ref raw) = serialized {
                    req = req
                        .header(reqwest::header::CONTENT_TYPE, "application/json")
                        .body(raw.clone());
                }
                req
            })
            .await?;

        parse_json_response(resp).await
    }

    /// Calls an external absolute URL (e.g., LiveKit `lk-jwt-service` `/sfu/get`).
    pub async fn post_external_json<B: serde::Serialize, T: DeserializeOwned>(
        &self,
        url: &Url,
        body: &B,
    ) -> DomainResult<T> {
        let resp = self
            .http
            .post(url.clone())
            .json(body)
            .send()
            .await
            .map_err(|e| DomainError::Network(format!("external POST {url} failed: {e}")))?;
        if !resp.status().is_success() {
            let status = resp.status();
            let content_type = resp
                .headers()
                .get(reqwest::header::CONTENT_TYPE)
                .and_then(|v| v.to_str().ok())
                .map(ToOwned::to_owned);
            let text = resp.text().await.unwrap_or_default();
            let summary = summarize_http_error(status, content_type.as_deref(), &text);
            return Err(DomainError::Protocol(format!(
                "external POST {url} failed: {summary}"
            )));
        }
        resp.json::<T>()
            .await
            .map_err(|e| DomainError::Protocol(format!("invalid JSON from {url}: {e}")))
    }

    async fn send_authed(
        &self,
        url: Url,
        build: impl Fn(&reqwest::Client, Url, &str) -> reqwest::RequestBuilder,
    ) -> DomainResult<reqwest::Response> {
        let token = self.tokens.access_token().await?;
        let resp = build(&self.http, url.clone(), &token)
            .send()
            .await
            .map_err(|e| DomainError::Network(format!("matrix request failed: {e}")))?;

        if resp.status() == StatusCode::UNAUTHORIZED {
            let refreshed = self.tokens.refresh_rejected(&token).await?;
            let retry = build(&self.http, url, &refreshed)
                .send()
                .await
                .map_err(|e| DomainError::Network(format!("matrix retry failed: {e}")))?;
            return check_matrix_status(retry).await;
        }

        check_matrix_status(resp).await
    }

    fn join(&self, path: &str) -> DomainResult<Url> {
        self.base_url
            .join(path)
            .map_err(|e| DomainError::InvalidConfig(format!("invalid matrix path {path}: {e}")))
    }
}

async fn check_matrix_status(resp: reqwest::Response) -> DomainResult<reqwest::Response> {
    let status = resp.status();
    if status.is_success() {
        return Ok(resp);
    }

    let content_type = resp
        .headers()
        .get(reqwest::header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .map(ToOwned::to_owned);
    let header_retry_after_ms = resp
        .headers()
        .get(reqwest::header::RETRY_AFTER)
        .and_then(|v| v.to_str().ok())
        .and_then(parse_retry_after_ms);

    let body_text = resp.text().await.unwrap_or_default();
    let parsed: Option<MatrixErrorBody> = serde_json::from_str(&body_text).ok();
    let errcode = parsed
        .as_ref()
        .and_then(|b| b.errcode.as_deref())
        .unwrap_or("");
    let message = parsed
        .as_ref()
        .and_then(|b| b.error.clone())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| summarize_http_error(status, content_type.as_deref(), &body_text));

    if status == StatusCode::TOO_MANY_REQUESTS || errcode == "M_LIMIT_EXCEEDED" {
        return Err(DomainError::RateLimited {
            retry_after_ms: parsed
                .and_then(|b| b.retry_after_ms)
                .or(header_retry_after_ms)
                .unwrap_or(1000),
        });
    }

    Err(match status {
        StatusCode::UNAUTHORIZED => DomainError::Unauthenticated(message),
        StatusCode::FORBIDDEN => DomainError::Forbidden(message),
        StatusCode::NOT_FOUND => DomainError::NotFound(message),
        StatusCode::BAD_GATEWAY | StatusCode::SERVICE_UNAVAILABLE | StatusCode::GATEWAY_TIMEOUT => {
            if let Some(ms) = header_retry_after_ms {
                let secs = ms.div_ceil(1000).max(1);
                DomainError::Unavailable(format!("{message} (retry after {secs}s)"))
            } else {
                DomainError::Unavailable(message)
            }
        }
        _ => DomainError::Protocol(format!("{errcode} {message}").trim().to_string()),
    })
}

/// Parses an integer-seconds `Retry-After` HTTP header value into milliseconds (clamped to 60s).
fn parse_retry_after_ms(raw: &str) -> Option<u64> {
    let secs: u64 = raw.trim().parse().ok()?;
    Some(secs.saturating_mul(1000).min(60_000))
}

/// Summarizes non-JSON HTTP error bodies cleanly so raw HTML pages (e.g. Traefik/Alkemio
/// `<!doctype html><html lang="en" data-alkemio-maintenance>`) never leak into UI banners.
pub(crate) fn summarize_http_error(
    status: StatusCode,
    content_type: Option<&str>,
    body: &str,
) -> String {
    let trimmed = body.trim();
    let lower_ct = content_type.map(str::to_ascii_lowercase);
    let prefix: String = trimmed
        .chars()
        .take(15)
        .collect::<String>()
        .to_ascii_lowercase();
    let is_html = lower_ct
        .as_deref()
        .is_some_and(|ct| ct.contains("text/html") || ct.contains("application/xhtml"))
        || prefix.starts_with("<!doctype html")
        || prefix.starts_with("<html");

    if is_html {
        if body.contains("data-alkemio-maintenance") {
            return format!(
                "Server temporarily unavailable (HTTP {} — maintenance)",
                status.as_u16()
            );
        }
        return format!("Server error (HTTP {status})");
    }

    if trimmed.is_empty() {
        return format!("HTTP {status}");
    }

    if trimmed.chars().count() > 512 {
        let truncated: String = trimmed.chars().take(512).collect();
        format!("HTTP {status}: {truncated}…")
    } else {
        format!("HTTP {status}: {trimmed}")
    }
}

async fn parse_json_response<T: DeserializeOwned>(resp: reqwest::Response) -> DomainResult<T> {
    let text = resp
        .text()
        .await
        .map_err(|e| DomainError::Network(format!("read matrix response body: {e}")))?;
    if text.trim().is_empty() {
        return serde_json::from_str("{}")
            .map_err(|e| DomainError::Protocol(format!("empty matrix JSON response: {e}")));
    }
    serde_json::from_str(&text)
        .map_err(|e| DomainError::Protocol(format!("decode matrix JSON: {e}")))
}
