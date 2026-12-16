use std::sync::Arc;

use alkemio_auth::TokenProvider;
use alkemio_domain::{
    ActorId, DomainError, DomainResult, PushSubscriptionInfo, PushTransport, RoomCapabilities,
    RoomId, ViewerProfile,
};
use serde::{Deserialize, Serialize};
use serde_json::json;
use url::Url;
use uuid::Uuid;

/// Typed Alkemio GraphQL client sharing the same Bearer `TokenProvider` as `alkemio-matrix`.
/// Covers viewer state, native APNs/FCM push subscriptions, room capabilities,
/// virtual contributor conversation reset, and future non-chat Alkemio modules.
#[derive(Clone)]
pub struct AlkemioGraphqlClient {
    http: reqwest::Client,
    endpoint: Url,
    tokens: Arc<dyn TokenProvider>,
}

#[derive(Serialize)]
struct GraphqlRequest<'a> {
    query: &'a str,
    variables: serde_json::Value,
}

#[derive(Deserialize)]
struct GraphqlEnvelope<T> {
    data: Option<T>,
    errors: Option<Vec<GraphqlError>>,
}

#[derive(Deserialize)]
struct GraphqlErrorExtensions {
    code: Option<String>,
}

#[derive(Deserialize)]
struct GraphqlError {
    message: String,
    extensions: Option<GraphqlErrorExtensions>,
}

impl AlkemioGraphqlClient {
    pub fn new(http: reqwest::Client, endpoint: Url, tokens: Arc<dyn TokenProvider>) -> Self {
        Self {
            http,
            endpoint,
            tokens,
        }
    }

    pub async fn viewer(&self) -> DomainResult<ViewerProfile> {
        const QUERY: &str = r#"
            query AlkemioViewer {
                viewer {
                    actor { id }
                    matrix { userId }
                    unread { notifications }
                    secondFactorRequirement { covered satisfied }
                }
            }
        "#;

        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Data {
            viewer: ViewerNode,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct ViewerNode {
            actor: Option<IdOnly>,
            matrix: Option<MatrixNode>,
            unread: Option<UnreadNode>,
            second_factor_requirement: Option<SecondFactorNode>,
        }
        #[derive(Deserialize)]
        struct IdOnly {
            id: Uuid,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct MatrixNode {
            user_id: String,
        }
        #[derive(Deserialize)]
        struct UnreadNode {
            notifications: u32,
        }
        #[derive(Deserialize)]
        struct SecondFactorNode {
            covered: bool,
            satisfied: bool,
        }

        let data: Data = self.execute(QUERY, json!({})).await?;
        let actor_id = data
            .viewer
            .actor
            .map(|a| ActorId(a.id))
            .ok_or_else(|| DomainError::Unauthenticated("viewer has no actor".into()))?;
        let matrix_user_id = data.viewer.matrix.map(|m| m.user_id).unwrap_or_default();
        let unread_notifications = data.viewer.unread.map(|u| u.notifications).unwrap_or(0);
        let second_factor_required = data
            .viewer
            .second_factor_requirement
            .map(|s| s.covered && !s.satisfied)
            .unwrap_or(false);

        Ok(ViewerProfile {
            actor_id,
            matrix_user_id,
            unread_notifications,
            second_factor_required,
        })
    }

    /// Registers an APNs or FCM native push token via `server-go`'s existing `subscribePush` mutation.
    pub async fn subscribe_push(
        &self,
        transport: PushTransport,
        device_token: &str,
        user_agent: Option<&str>,
    ) -> DomainResult<PushSubscriptionInfo> {
        let (info, _) = self
            .subscribe_push_with_bearer(transport, device_token, user_agent)
            .await?;
        Ok(info)
    }

    /// Subscribes for push notifications and also returns the exact bearer token that
    /// succeeded on `/graphql`, allowing callers to clean up an orphaned subscription if
    /// logout invalidated the session's `ScopedTokenProvider` while `subscribePush` was in flight.
    pub async fn subscribe_push_with_bearer(
        &self,
        transport: PushTransport,
        device_token: &str,
        user_agent: Option<&str>,
    ) -> DomainResult<(PushSubscriptionInfo, String)> {
        self.subscribe_push_tracking_bearer(transport, device_token, user_agent)
            .await
            .map_err(|(err, _)| err)
    }

    /// Like `subscribe_push_with_bearer`, and on transport/server failure also returns the
    /// last bearer token sent on `/graphql` (if any) so callers can recover and clean up an
    /// ambiguous/lost-response `subscribePush` commit even if logout raced concurrently.
    pub async fn subscribe_push_tracking_bearer(
        &self,
        transport: PushTransport,
        device_token: &str,
        user_agent: Option<&str>,
    ) -> Result<(PushSubscriptionInfo, String), (DomainError, Option<String>)> {
        const MUTATION: &str = r#"
            mutation AlkemioSubscribePush($transport: String!, $endpoint: String!, $userAgent: String) {
                subscribePush(transport: $transport, endpoint: $endpoint, userAgent: $userAgent) {
                    id
                    transport
                    status
                    userAgent
                }
            }
        "#;

        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Data {
            subscribe_push: SubNode,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct SubNode {
            id: Uuid,
            transport: String,
            status: String,
            user_agent: Option<String>,
        }

        let (data, used_bearer): (Data, String) = self
            .execute_tracking_bearer(
                MUTATION,
                json!({
                    "transport": transport.as_alkemio_wire(),
                    "endpoint": device_token,
                    "userAgent": user_agent,
                }),
            )
            .await?;

        Ok((
            PushSubscriptionInfo {
                id: data.subscribe_push.id.to_string(),
                transport: data.subscribe_push.transport,
                status: data.subscribe_push.status,
                user_agent: data.subscribe_push.user_agent,
            },
            used_bearer,
        ))
    }

    /// Lists the authenticated viewer's active push subscriptions (read-only; matches
    /// `server-go/internal/adapter/graphql/schema/notifications.graphql`: `viewer.pushSubscriptions`).
    pub async fn list_push_subscriptions(&self) -> DomainResult<Vec<PushSubscriptionInfo>> {
        const QUERY: &str = r#"
            query AlkemioPushSubscriptions {
                viewer {
                    pushSubscriptions {
                        id
                        transport
                        status
                        userAgent
                    }
                }
            }
        "#;

        #[derive(Deserialize)]
        struct Data {
            viewer: Option<ViewerNode>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct ViewerNode {
            push_subscriptions: Vec<SubNode>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct SubNode {
            id: Uuid,
            transport: String,
            status: String,
            user_agent: Option<String>,
        }

        let data: Data = self.execute(QUERY, json!({})).await?;
        Ok(data
            .viewer
            .map(|v| {
                v.push_subscriptions
                    .into_iter()
                    .map(|s| PushSubscriptionInfo {
                        id: s.id.to_string(),
                        transport: s.transport,
                        status: s.status,
                        user_agent: s.user_agent,
                    })
                    .collect()
            })
            .unwrap_or_default())
    }

    pub async fn unsubscribe_push(&self, subscription_id: Uuid) -> DomainResult<bool> {
        const MUTATION: &str = r#"
            mutation AlkemioUnsubscribePush($id: UUID!) {
                unsubscribePush(id: $id)
            }
        "#;

        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Data {
            unsubscribe_push: bool,
        }

        let data: Data = self
            .execute(MUTATION, json!({ "id": subscription_id }))
            .await?;
        Ok(data.unsubscribe_push)
    }

    /// Unsubscribes a push subscription directly with a previously validated bearer token
    /// (used for post-logout cleanup without touching `TokenProvider`).
    pub async fn unsubscribe_push_with_bearer(
        &self,
        subscription_id: Uuid,
        bearer: &str,
    ) -> DomainResult<bool> {
        let client = AlkemioGraphqlClient::new(
            self.http.clone(),
            self.endpoint.clone(),
            Arc::new(alkemio_auth::StaticTokenProvider::new(bearer)),
        );
        client.unsubscribe_push(subscription_id).await
    }

    pub async fn reset_push_badge_count(&self) -> DomainResult<bool> {
        const MUTATION: &str = r#"
            mutation AlkemioResetPushBadgeCount {
                resetPushBadgeCount
            }
        "#;

        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Data {
            reset_push_badge_count: bool,
        }

        let data: Data = self.execute(MUTATION, json!({})).await?;
        Ok(data.reset_push_badge_count)
    }

    /// Resets a direct conversation with a Virtual Contributor (AI agent).
    pub async fn reset_conversation(&self, room_id: RoomId) -> DomainResult<()> {
        const MUTATION: &str = r#"
            mutation AlkemioResetConversation($id: UUID!) {
                resetConversation(id: $id) { id }
            }
        "#;

        #[derive(Deserialize)]
        struct Data {}

        let _: Data = self.execute(MUTATION, json!({ "id": room_id.0 })).await?;
        Ok(())
    }

    /// Queries Alkemio-computed room capabilities (`Room.can`).
    pub async fn room_capabilities(&self, room_id: RoomId) -> DomainResult<RoomCapabilities> {
        const QUERY: &str = r#"
            query AlkemioRoomCan($id: ID!) {
                node(id: $id) {
                    ... on Room {
                        can { createMessage react deleteAny }
                    }
                }
            }
        "#;

        #[derive(Deserialize)]
        struct Data {
            node: Option<RoomNode>,
        }
        #[derive(Deserialize)]
        struct RoomNode {
            can: Option<CanNode>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct CanNode {
            create_message: bool,
            react: bool,
            delete_any: bool,
        }

        let data: Data = self
            .execute(QUERY, json!({ "id": room_id.0.to_string() }))
            .await?;

        let can = data
            .node
            .and_then(|n| n.can)
            .ok_or_else(|| DomainError::NotFound(format!("room {}", room_id.0)))?;

        Ok(RoomCapabilities {
            can_send_message: can.create_message,
            can_react: can.react,
            can_delete_any: can.delete_any,
            ..RoomCapabilities::default()
        })
    }

    async fn execute<T: for<'de> Deserialize<'de>>(
        &self,
        query: &str,
        variables: serde_json::Value,
    ) -> DomainResult<T> {
        let (data, _) = self.execute_with_bearer(query, variables).await?;
        Ok(data)
    }

    async fn execute_with_bearer<T: for<'de> Deserialize<'de>>(
        &self,
        query: &str,
        variables: serde_json::Value,
    ) -> DomainResult<(T, String)> {
        self.execute_tracking_bearer(query, variables)
            .await
            .map_err(|(err, _)| err)
    }

    async fn execute_tracking_bearer<T: for<'de> Deserialize<'de>>(
        &self,
        query: &str,
        variables: serde_json::Value,
    ) -> Result<(T, String), (DomainError, Option<String>)> {
        let mut token = self.tokens.access_token().await.map_err(|e| (e, None))?;

        for attempt in 0..2 {
            let resp = self
                .http
                .post(self.endpoint.clone())
                .bearer_auth(&token)
                .json(&GraphqlRequest {
                    query,
                    variables: variables.clone(),
                })
                .send()
                .await
                .map_err(|e| {
                    // Connection-refused / TCP connect errors happen strictly BEFORE any HTTP
                    // bytes reach the server, so return `None` for the sent bearer.
                    let maybe_sent = if e.is_connect() {
                        None
                    } else {
                        Some(token.clone())
                    };
                    (
                        DomainError::Network(format!("graphql request failed: {e}")),
                        maybe_sent,
                    )
                })?;

            match resp.status().as_u16() {
                401 if attempt == 0 => {
                    token = self
                        .tokens
                        .refresh_rejected(&token)
                        .await
                        .map_err(|e| (e, None))?;
                    continue;
                }
                401 => {
                    return Err((
                        DomainError::Unauthenticated("graphql bearer rejected".into()),
                        Some(token),
                    ));
                }
                403 => return Err((DomainError::SecondFactorRequired, Some(token))),
                503 => {
                    return Err((
                        DomainError::Unavailable("graphql backend unavailable".into()),
                        Some(token),
                    ));
                }
                s if !(200..300).contains(&s) => {
                    return Err((
                        DomainError::Protocol(format!("graphql HTTP {s}")),
                        Some(token),
                    ));
                }
                _ => {}
            }

            let envelope: GraphqlEnvelope<T> = resp.json().await.map_err(|e| {
                (
                    DomainError::Protocol(format!("invalid graphql JSON: {e}")),
                    Some(token.clone()),
                )
            })?;

            if let Some(errors) = envelope.errors
                && !errors.is_empty()
            {
                let first_code = errors
                    .iter()
                    .find_map(|e| e.extensions.as_ref().and_then(|ext| ext.code.as_deref()));
                let msg = errors
                    .iter()
                    .map(|e| e.message.as_str())
                    .collect::<Vec<_>>()
                    .join("; ");
                let err = match first_code {
                    Some("NOT_FOUND") => DomainError::NotFound(msg),
                    Some("FORBIDDEN") => DomainError::Forbidden(msg),
                    Some("UNAVAILABLE") => DomainError::Unavailable(msg),
                    _ if msg.eq_ignore_ascii_case("not found") => DomainError::NotFound(msg),
                    _ => DomainError::Protocol(format!("graphql error: {msg}")),
                };
                return Err((err, Some(token)));
            }

            let data = envelope.data.ok_or_else(|| {
                (
                    DomainError::Protocol("graphql response missing data".into()),
                    Some(token.clone()),
                )
            })?;
            return Ok((data, token));
        }

        Err((
            DomainError::Unauthenticated("graphql bearer rejected".into()),
            Some(token),
        ))
    }
}
