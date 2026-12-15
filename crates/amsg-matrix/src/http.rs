use std::sync::Arc;

use amsg_auth::TokenProvider;
use amsg_domain::{DomainError, DomainResult};
use reqwest::{Method, StatusCode};
use serde::Deserialize;
use serde::de::DeserializeOwned;
use url::Url;

/// Authenticated HTTP client for `alkem-io/server-go`'s strict Matrix Client-Server routes.
/// Uses `Authorization: Bearer <token>` on every call (including media routes where
/// `server-go` explicitly refuses `?access_token=`), and performs a single-flight token
/// refresh retry on `401 M_UNKNOWN_TOKEN`.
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

impl MatrixHttp {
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
        let resp = self
            .send_with_refresh(|client, url, token| client.get(url).bearer_auth(token))
            .await?;
        let resp = self.exec_path(path, resp).await?;
        let content_type = resp
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .map(ToOwned::to_owned);
        let bytes = resp
            .bytes()
            .await
            .map_err(|e| DomainError::Network(format!("read response bytes: {e}")))?;
        Ok((bytes.to_vec(), content_type))
    }

    pub async fn post_bytes<T: DeserializeOwned>(
        &self,
        path: &str,
        content_type: &str,
        bytes: Vec<u8>,
    ) -> DomainResult<T> {
        let url = self.join(path)?;
        let resp = self
            .send_authed(url, |client, url, token| {
                client
                    .post(url)
                    .bearer_auth(token)
                    .header(reqwest::header::CONTENT_TYPE, content_type)
                    .body(bytes.clone())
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
            let text = resp.text().await.unwrap_or_default();
            return Err(DomainError::Protocol(format!(
                "external POST {url} returned HTTP {status}: {text}"
            )));
        }
        resp.json::<T>()
            .await
            .map_err(|e| DomainError::Protocol(format!("invalid JSON from {url}: {e}")))
    }

    async fn exec_path(
        &self,
        path: &str,
        builder: impl Fn(&reqwest::Client, Url, &str) -> reqwest::RequestBuilder,
    ) -> DomainResult<reqwest::Response> {
        let url = self.join(path)?;
        self.send_authed(url, builder).await
    }

    async fn send_with_refresh<F>(&self, f: F) -> DomainResult<F>
    where
        F: Fn(&reqwest::Client, Url, &str) -> reqwest::RequestBuilder,
    {
        Ok(f)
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
            // Try a single-flight refresh once before surfacing Unauthenticated.
            if let Ok(refreshed) = self.tokens.force_refresh().await {
                let retry = build(&self.http, url, &refreshed)
                    .send()
                    .await
                    .map_err(|e| DomainError::Network(format!("matrix retry failed: {e}")))?;
                return check_matrix_status(retry).await;
            }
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
        .unwrap_or_else(|| format!("HTTP {status}: {body_text}"));

    if status == StatusCode::TOO_MANY_REQUESTS || errcode == "M_LIMIT_EXCEEDED" {
        return Err(DomainError::RateLimited {
            retry_after_ms: parsed.and_then(|b| b.retry_after_ms).unwrap_or(1000),
        });
    }

    Err(match status {
        StatusCode::UNAUTHORIZED => DomainError::Unauthenticated(message),
        StatusCode::FORBIDDEN => DomainError::Forbidden(message),
        StatusCode::NOT_FOUND => DomainError::NotFound(message),
        StatusCode::SERVICE_UNAVAILABLE => DomainError::Unavailable(message),
        _ => DomainError::Protocol(format!("{errcode} {message}").trim().to_string()),
    })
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
