use std::time::Duration;

use alkemio_domain::{DeviceId, DomainError, DomainResult};
use serde::{Deserialize, Serialize};
use url::Url;
use uuid::Uuid;

use crate::PkcePair;

/// Subset of Matrix OIDC `GET /_matrix/client/v1/auth_metadata` served by `alkem-io/server-go`.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AuthMetadata {
    pub issuer: String,
    pub authorization_endpoint: String,
    pub token_endpoint: String,
    pub registration_endpoint: Option<String>,
    pub revocation_endpoint: Option<String>,
    pub account_management_uri: Option<String>,
}

/// Configuration for the Alkemio OAuth 2.0 public native client.
#[derive(Debug, Clone)]
pub struct OidcConfig {
    pub client_id: String,
    pub redirect_uri: Url,
    /// Additional audiences to request when using combined Matrix + GraphQL bearer tokens.
    pub audiences: Vec<String>,
}

impl Default for OidcConfig {
    fn default() -> Self {
        Self {
            client_id: "alkemio-messenger".to_string(),
            redirect_uri: Url::parse("io.alkem.messenger:/callback")
                .expect("valid default redirect"),
            // `alkem-io/server-go` (#263) grants both `urn:alkemio:matrix` and `alkemio-web`
            // audiences automatically for `alkemio-messenger`; omit `audience` by default.
            audiences: Vec::new(),
        }
    }
}

/// Pending PKCE authorization request returned to the native shell so it can launch
/// `ASWebAuthenticationSession` / Chrome Custom Tabs / loopback browser.
#[derive(Debug, Clone)]
pub struct AuthorizationRequest {
    pub authorize_url: Url,
    pub state: String,
    pub pkce_verifier: String,
    pub device_id: DeviceId,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct TokenResponse {
    pub access_token: String,
    pub token_type: String,
    pub expires_in: Option<u64>,
    pub refresh_token: Option<String>,
    pub scope: Option<String>,
}

/// Typed classification of OAuth 2.0 token endpoint failures.
///
/// Only an HTTP `400` response whose parsed JSON body carries `"error": "invalid_grant"`
/// maps to [`Self::InvalidGrant`]. A transport failure where TCP/DNS/TLS connection never
/// succeeded (`reqwest::Error::is_connect()`) maps to [`Self::PreDispatchNetwork`] so
/// `TokenManager` can safely restore the unspent single-use refresh token. All other
/// rejections (`invalid_client`, 401/403, 5xx, malformed JSON, post-connect timeouts) map
/// to [`Self::Other`].
#[derive(Debug, Clone)]
pub enum TokenEndpointError {
    /// Confirmed HTTP 400 with parsed OAuth JSON `error == "invalid_grant"`.
    InvalidGrant,
    /// Connection failed before any HTTP request bytes reached the token endpoint
    /// (offline, DNS failure, refused connection, TLS handshake failure).
    PreDispatchNetwork(String),
    /// Any other token endpoint error; does NOT prove `invalid_grant`, and does NOT prove
    /// the request was never delivered to the server.
    Other(DomainError),
}

impl TokenEndpointError {
    pub fn into_domain_error(self) -> DomainError {
        match self {
            Self::InvalidGrant => {
                DomainError::Unauthenticated("OAuth grant rejected (invalid_grant)".into())
            }
            Self::PreDispatchNetwork(msg) => DomainError::Network(msg),
            Self::Other(err) => err,
        }
    }
}

#[derive(Deserialize)]
struct OAuthErrorBody {
    error: Option<String>,
}

#[derive(Clone)]
pub struct OidcClient {
    http: reqwest::Client,
}

impl OidcClient {
    pub fn new(http: reqwest::Client) -> Self {
        Self { http }
    }

    /// Builds a dedicated OIDC HTTP client with redirects and automatic protocol retries
    /// disabled so single-use PKCE codes and rotating Hydra refresh tokens are never silently
    /// replayed or redirected to another origin, plus bounded connect/request timeouts so
    /// short-lived OAuth RPCs cannot hang indefinitely on a dead socket.
    pub fn hardened() -> DomainResult<Self> {
        let http = reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .retry(reqwest::retry::never())
            .connect_timeout(Duration::from_secs(10))
            .timeout(Duration::from_secs(30))
            .build()
            .map_err(|e| DomainError::InvalidConfig(format!("build OIDC HTTP client: {e}")))?;
        Ok(Self { http })
    }

    /// Discovers Matrix OIDC metadata from `alkem-io/server-go`.
    pub async fn discover(&self, homeserver_url: &Url) -> DomainResult<AuthMetadata> {
        let endpoint = homeserver_url
            .join("/_matrix/client/v1/auth_metadata")
            .map_err(|e| DomainError::InvalidConfig(e.to_string()))?;

        let resp = self
            .http
            .get(endpoint)
            .send()
            .await
            .map_err(|e| DomainError::Network(format!("auth_metadata fetch failed: {e}")))?;

        if !resp.status().is_success() {
            return Err(DomainError::Protocol(format!(
                "auth_metadata returned HTTP {}",
                resp.status()
            )));
        }

        resp.json::<AuthMetadata>()
            .await
            .map_err(|e| DomainError::Protocol(format!("invalid auth_metadata JSON: {e}")))
    }

    /// Builds an OAuth 2.0 Authorization Code + PKCE request carrying Alkemio's Matrix device scope.
    /// Per `alkem-io/server-go#263`, requests ONLY `urn:matrix:client:api:*` and
    /// `urn:matrix:client:device:<fresh-id>` (never `offline_access`, `openid`, or `act-as`;
    /// the server grants `offline_access` and both Matrix + GraphQL audiences automatically).
    pub fn build_authorization_request(
        &self,
        metadata: &AuthMetadata,
        config: &OidcConfig,
        device_id: DeviceId,
    ) -> DomainResult<AuthorizationRequest> {
        let pkce = PkcePair::generate();
        let state = Uuid::new_v4().to_string();
        let scope = format!(
            "urn:matrix:client:api:* urn:matrix:client:device:{}",
            device_id.as_str()
        );

        let mut authorize_url = Url::parse(&metadata.authorization_endpoint)
            .map_err(|e| DomainError::Protocol(format!("bad authorization_endpoint: {e}")))?;

        {
            let mut pairs = authorize_url.query_pairs_mut();
            pairs.append_pair("response_type", "code");
            pairs.append_pair("client_id", &config.client_id);
            pairs.append_pair("redirect_uri", config.redirect_uri.as_str());
            pairs.append_pair("scope", &scope);
            pairs.append_pair("state", &state);
            pairs.append_pair("code_challenge", &pkce.challenge);
            pairs.append_pair("code_challenge_method", "S256");
            if !config.audiences.is_empty() {
                pairs.append_pair("audience", &config.audiences.join(" "));
            }
        }

        Ok(AuthorizationRequest {
            authorize_url,
            state,
            pkce_verifier: pkce.verifier,
            device_id,
        })
    }

    pub async fn exchange_code(
        &self,
        metadata: &AuthMetadata,
        config: &OidcConfig,
        code: &str,
        pkce_verifier: &str,
    ) -> DomainResult<TokenResponse> {
        self.exchange_code_typed(metadata, config, code, pkce_verifier)
            .await
            .map_err(TokenEndpointError::into_domain_error)
    }

    pub async fn exchange_code_typed(
        &self,
        metadata: &AuthMetadata,
        config: &OidcConfig,
        code: &str,
        pkce_verifier: &str,
    ) -> Result<TokenResponse, TokenEndpointError> {
        let form = [
            ("grant_type", "authorization_code"),
            ("client_id", config.client_id.as_str()),
            ("redirect_uri", config.redirect_uri.as_str()),
            ("code", code),
            ("code_verifier", pkce_verifier),
        ];

        self.post_token(&metadata.token_endpoint, &form).await
    }

    pub async fn refresh(
        &self,
        metadata: &AuthMetadata,
        config: &OidcConfig,
        refresh_token: &str,
    ) -> DomainResult<TokenResponse> {
        self.refresh_typed(metadata, config, refresh_token)
            .await
            .map_err(TokenEndpointError::into_domain_error)
    }

    pub async fn refresh_typed(
        &self,
        metadata: &AuthMetadata,
        config: &OidcConfig,
        refresh_token: &str,
    ) -> Result<TokenResponse, TokenEndpointError> {
        let form = [
            ("grant_type", "refresh_token"),
            ("client_id", config.client_id.as_str()),
            ("refresh_token", refresh_token),
        ];

        self.post_token(&metadata.token_endpoint, &form).await
    }

    async fn post_token(
        &self,
        token_endpoint: &str,
        form: &[(&str, &str)],
    ) -> Result<TokenResponse, TokenEndpointError> {
        let resp = self
            .http
            .post(token_endpoint)
            .form(form)
            .send()
            .await
            .map_err(|e| {
                if e.is_connect() {
                    TokenEndpointError::PreDispatchNetwork(format!(
                        "token endpoint connect error: {e}"
                    ))
                } else {
                    TokenEndpointError::Other(DomainError::Network(format!(
                        "token endpoint error: {e}"
                    )))
                }
            })?;

        let status = resp.status();
        if status == reqwest::StatusCode::BAD_REQUEST {
            let bytes = resp.bytes().await.unwrap_or_default();
            if let Ok(parsed) = serde_json::from_slice::<OAuthErrorBody>(&bytes) {
                if parsed.error.as_deref() == Some("invalid_grant") {
                    return Err(TokenEndpointError::InvalidGrant);
                }
                if let Some(code) = parsed.error {
                    return Err(TokenEndpointError::Other(DomainError::Unauthenticated(
                        format!("OAuth token request rejected (HTTP 400, error={code})"),
                    )));
                }
            }
            return Err(TokenEndpointError::Other(DomainError::Unauthenticated(
                "OAuth token request rejected (HTTP 400)".into(),
            )));
        }
        if matches!(status.as_u16(), 401 | 403) {
            return Err(TokenEndpointError::Other(DomainError::Unauthenticated(
                format!("OAuth token request rejected (HTTP {status})"),
            )));
        }
        if !status.is_success() {
            return Err(TokenEndpointError::Other(DomainError::Unavailable(
                format!("OAuth token endpoint returned HTTP {status}"),
            )));
        }

        resp.json::<TokenResponse>().await.map_err(|e| {
            TokenEndpointError::Other(DomainError::Protocol(format!(
                "invalid token response JSON: {e}"
            )))
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn builds_matrix_device_pkce_authorize_url() {
        let client = OidcClient::new(reqwest::Client::new());
        let metadata = AuthMetadata {
            issuer: "https://auth.alkem.io/".into(),
            authorization_endpoint: "https://auth.alkem.io/oauth2/auth".into(),
            token_endpoint: "https://auth.alkem.io/oauth2/token".into(),
            registration_endpoint: None,
            revocation_endpoint: None,
            account_management_uri: None,
        };
        let device = DeviceId("dev-123".into());
        let req = client
            .build_authorization_request(&metadata, &OidcConfig::default(), device)
            .unwrap();

        let query: std::collections::HashMap<_, _> =
            req.authorize_url.query_pairs().into_owned().collect();
        assert_eq!(
            query.get("client_id").map(String::as_str),
            Some("alkemio-messenger")
        );
        assert_eq!(
            query.get("code_challenge_method").map(String::as_str),
            Some("S256")
        );
        assert_eq!(
            query.get("scope").map(String::as_str),
            Some("urn:matrix:client:api:* urn:matrix:client:device:dev-123")
        );
        assert!(!query.contains_key("audience"));
    }

    #[tokio::test]
    async fn oauth_error_classification_matrix_only_maps_http_400_invalid_grant() {
        use std::sync::Arc;
        use std::sync::atomic::{AtomicUsize, Ordering};
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        use tokio::net::TcpListener;

        let cases: Vec<(u16, &'static str)> = vec![
            (
                400,
                r#"{"error":"invalid_grant","error_description":"revoked"}"#,
            ),
            (
                400,
                r#"{"error":"invalid_client","error_description":"bad client"}"#,
            ),
            (401, r#"{"error":"invalid_grant"}"#),
            (403, r#"{"error":"invalid_grant"}"#),
            (503, r#"{"error":"temporarily_unavailable"}"#),
            (200, "not-valid-json"),
        ];
        let cases_srv = Arc::new(cases);
        let idx = Arc::new(AtomicUsize::new(0));
        let idx_srv = idx.clone();

        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let base = Url::parse(&format!("http://{addr}")).unwrap();

        tokio::spawn(async move {
            loop {
                let Ok((mut sock, _)) = listener.accept().await else {
                    break;
                };
                let c = cases_srv.clone();
                let i = idx_srv.clone();
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 4096];
                    let _ = sock.read(&mut buf).await;
                    let n = i.fetch_add(1, Ordering::SeqCst);
                    let (status, body) = c[n];
                    let resp = format!(
                        "HTTP/1.1 {status} ERR\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    );
                    let _ = sock.write_all(resp.as_bytes()).await;
                });
            }
        });

        let client = OidcClient::hardened().unwrap();
        let meta = AuthMetadata {
            issuer: base.to_string(),
            authorization_endpoint: base.join("/auth").unwrap().to_string(),
            token_endpoint: base.join("/token").unwrap().to_string(),
            revocation_endpoint: None,
            registration_endpoint: None,
            account_management_uri: None,
        };
        let cfg = OidcConfig::default();

        // 0: HTTP 400 + error == "invalid_grant" -> InvalidGrant
        assert!(matches!(
            client.refresh_typed(&meta, &cfg, "rt").await,
            Err(TokenEndpointError::InvalidGrant)
        ));
        // 1: HTTP 400 + error == "invalid_client" -> Other(Unauthenticated)
        assert!(matches!(
            client.refresh_typed(&meta, &cfg, "rt").await,
            Err(TokenEndpointError::Other(DomainError::Unauthenticated(_)))
        ));
        // 2: HTTP 401 + body "invalid_grant" -> Other(Unauthenticated)
        assert!(matches!(
            client.refresh_typed(&meta, &cfg, "rt").await,
            Err(TokenEndpointError::Other(DomainError::Unauthenticated(_)))
        ));
        // 3: HTTP 403 + body "invalid_grant" -> Other(Unauthenticated)
        assert!(matches!(
            client.refresh_typed(&meta, &cfg, "rt").await,
            Err(TokenEndpointError::Other(DomainError::Unauthenticated(_)))
        ));
        // 4: HTTP 503 -> Other(Unavailable)
        assert!(matches!(
            client.refresh_typed(&meta, &cfg, "rt").await,
            Err(TokenEndpointError::Other(DomainError::Unavailable(_)))
        ));
        // 5: HTTP 200 malformed JSON -> Other(Protocol)
        assert!(matches!(
            client.refresh_typed(&meta, &cfg, "rt").await,
            Err(TokenEndpointError::Other(DomainError::Protocol(_)))
        ));
    }
}
