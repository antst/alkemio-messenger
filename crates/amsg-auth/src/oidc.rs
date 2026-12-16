use std::time::Duration;

use amsg_domain::{DeviceId, DomainError, DomainResult};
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

/// Configuration for the Alkemio Messenger OAuth 2.0 public native client.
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
    ) -> DomainResult<TokenResponse> {
        let resp = self
            .http
            .post(token_endpoint)
            .form(form)
            .send()
            .await
            .map_err(|e| DomainError::Network(format!("token endpoint error: {e}")))?;

        let status = resp.status();
        if matches!(status.as_u16(), 400 | 401 | 403) {
            let body = resp.text().await.unwrap_or_default();
            return Err(DomainError::Unauthenticated(format!(
                "token exchange rejected ({status}): {body}"
            )));
        }
        if !status.is_success() {
            return Err(DomainError::Unavailable(format!(
                "token endpoint returned HTTP {status}"
            )));
        }

        resp.json::<TokenResponse>()
            .await
            .map_err(|e| DomainError::Protocol(format!("invalid token response JSON: {e}")))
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
}
