mod document;
mod spaces;
pub mod subscriptions;

pub use subscriptions::GraphqlSubscriptionClient;

use std::collections::HashMap;
use std::sync::Arc;

use alkemio_auth::TokenProvider;
use alkemio_domain::{
    AccountPrivacySettings, ActorCapabilities, ActorId, ActorKind, ActorLink, ActorLocation,
    ActorProfile, AgentKind, DocumentId, DocumentKind, DomainError, DomainResult,
    ProfileVisibility, PushSubscriptionInfo, PushTransport, RoomCapabilities, RoomId,
    UpdateActorProfileInput, UserContactPolicy, ViewerProfile, compute_avatar_color_index,
    compute_avatar_monogram, resolve_same_origin_url,
};
use serde::{Deserialize, Serialize};
use serde_json::json;
use url::Url;
use uuid::Uuid;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawNotificationNode {
    pub id: Uuid,
    pub kind: String,
    pub category: String,
    pub payload: serde_json::Value,
    pub state: String,
    pub created_at: String,
    pub read_at: Option<String>,
    pub message_text: Option<String>,
    pub message_media_kind: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawPendingInvitation {
    pub id: Uuid,
    pub space_id: Option<Uuid>,
    pub available_events: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawNotificationsPage {
    pub items: Vec<RawNotificationNode>,
    pub pending_invitations: Vec<RawPendingInvitation>,
    pub end_cursor: Option<String>,
    pub has_next_page: bool,
    pub total_count: u32,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ResolvedNotificationDocument {
    pub id: DocumentId,
    pub kind: DocumentKind,
    pub title: Option<String>,
    pub url: Option<String>,
    pub discussion_room_id: Option<RoomId>,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ResolvedNotificationRef {
    pub display_name: Option<String>,
    pub url: Option<String>,
    pub type_name: Option<String>,
    pub document: Option<ResolvedNotificationDocument>,
}

/// Signed 5-minute file upload grant returned by `Mutation.requestUpload` (`files.graphql`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UploadGrant {
    pub token: String,
    pub url: String,
    pub expires_at: String,
    pub max_size: u64,
    pub allowed_mime: Vec<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct UploadGrantData {
    request_upload: WireUploadToken,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireUploadToken {
    token: String,
    url: String,
    #[serde(default)]
    expires_at: String,
    max_size: i64,
    #[serde(default)]
    allowed_mime: Vec<String>,
}

impl From<UploadGrantData> for UploadGrant {
    fn from(data: UploadGrantData) -> Self {
        let wire = data.request_upload;
        Self {
            token: wire.token,
            url: wire.url,
            expires_at: wire.expires_at,
            max_size: wire.max_size.max(0) as u64,
            allowed_mime: wire.allowed_mime,
        }
    }
}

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

    pub fn endpoint(&self) -> &Url {
        &self.endpoint
    }

    pub fn token_provider(&self) -> Arc<dyn TokenProvider> {
        Arc::clone(&self.tokens)
    }

    pub fn subscription_client(&self) -> GraphqlSubscriptionClient {
        GraphqlSubscriptionClient::new(self.endpoint.clone(), Arc::clone(&self.tokens))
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

    /// Loads a rich Alkemio actor profile (`User`, `Agent`, `Organization`, or `GenericActor`)
    /// via `Query.node(id: UUID!)` (ADR-0007).
    pub async fn actor_profile(&self, actor_id: ActorId) -> DomainResult<ActorProfile> {
        const QUERY: &str = r#"
            query AlkemioActorProfile($id: UUID!) {
                node(id: $id) {
                    __typename
                    ... on Actor {
                        id
                        actorType
                        about {
                            displayName
                            tagline
                            description
                            location
                            facets(namespace: "profile", names: ["avatar"]) {
                                namespace
                                name
                                value
                            }
                        }
                        can { read update delete message invite }
                    }
                    ... on User {
                        handle
                        firstName
                        lastName
                        email
                        phone
                        skills
                        keywords
                        links { id role uri title description sortOrder }
                    }
                    ... on Agent {
                        handle
                        kind
                        knowledgeDescription
                        keywords
                        links { id role uri title description sortOrder }
                    }
                    ... on Organization {
                        handle
                        legalName
                        domain
                        website
                        contactEmail
                        links { id role uri title description sortOrder }
                    }
                }
            }
        "#;

        #[derive(Deserialize)]
        struct Data {
            node: Option<WireActorNode>,
        }

        let data: Data = self
            .execute(QUERY, json!({ "id": actor_id.0.to_string() }))
            .await?;

        let node = data
            .node
            .ok_or_else(|| DomainError::NotFound(format!("actor {}", actor_id.0)))?;
        node.into_domain(actor_id)
    }

    /// Resolves canonical `actor_kind` strings (`"user"`, `"organization"`,
    /// `"virtual_contributor"`, `"agent"`, or fallback `actorType`) for up to many actors
    /// in batched GraphQL alias queries (40 per request), allowing partial errors so one
    /// missing or inaccessible actor never fails the batch.
    pub async fn resolve_actor_kinds(
        &self,
        actor_ids: &[ActorId],
    ) -> DomainResult<HashMap<ActorId, String>> {
        if actor_ids.is_empty() {
            return Ok(HashMap::new());
        }
        let mut unique: Vec<ActorId> = Vec::with_capacity(actor_ids.len());
        let mut seen: std::collections::HashSet<ActorId> = std::collections::HashSet::new();
        for &id in actor_ids {
            if seen.insert(id) {
                unique.push(id);
            }
        }

        let mut out: HashMap<ActorId, String> = HashMap::with_capacity(unique.len());
        for chunk in unique.chunks(40) {
            let mut query = String::from("query AlkemioResolveActorKinds(");
            for idx in 0..chunk.len() {
                if idx > 0 {
                    query.push_str(", ");
                }
                query.push_str(&format!("$n{idx}: UUID!"));
            }
            query.push_str(") {");
            for idx in 0..chunk.len() {
                query.push_str(&format!(
                    " n{idx}: node(id: $n{idx}) {{ __typename ... on Actor {{ actorType }} ... on Agent {{ kind }} }}"
                ));
            }
            query.push_str(" }");

            let mut vars = serde_json::Map::new();
            for (idx, id) in chunk.iter().enumerate() {
                vars.insert(format!("n{idx}"), json!(id.0.to_string()));
            }

            let data: serde_json::Value = self
                .execute_allow_partial_errors(&query, serde_json::Value::Object(vars))
                .await?;

            for (idx, &actor_id) in chunk.iter().enumerate() {
                let key = format!("n{idx}");
                let Some(node) = data.get(&key).filter(|v| v.is_object()) else {
                    continue;
                };
                let typename = node.get("__typename").and_then(|v| v.as_str());
                let actor_type = node.get("actorType").and_then(|v| v.as_str());
                let agent_kind = node.get("kind").and_then(|v| v.as_str());
                let canonical = classify_wire_actor_kind(typename, actor_type, agent_kind);
                if !canonical.is_empty() {
                    out.insert(actor_id, canonical);
                }
            }
        }
        Ok(out)
    }

    /// Updates an actor profile via `Mutation.updateActor` (ADR-0007) and returns the
    /// refreshed [`ActorProfile`]. Only non-`None` fields in `input` are transmitted.
    pub async fn update_actor_profile(
        &self,
        actor_id: ActorId,
        input: &UpdateActorProfileInput,
    ) -> DomainResult<ActorProfile> {
        if input.is_empty() {
            return Err(DomainError::InvalidConfig(
                "update_actor_profile requires at least one field".into(),
            ));
        }

        const MUTATION: &str = r#"
            mutation AlkemioUpdateActor($id: UUID!, $about: UpdateAboutInput, $handle: String, $fields: JSON) {
                updateActor(id: $id, about: $about, handle: $handle, fields: $fields) {
                    __typename
                    id
                    actorType
                    about {
                        displayName
                        tagline
                        description
                        location
                        facets(namespace: "profile", names: ["avatar"]) {
                            namespace
                            name
                            value
                        }
                    }
                    can { read update delete message invite }
                    ... on User {
                        handle
                        firstName
                        lastName
                        email
                        phone
                        skills
                        keywords
                        links { id role uri title description sortOrder }
                    }
                    ... on Agent {
                        handle
                        kind
                        knowledgeDescription
                        keywords
                        links { id role uri title description sortOrder }
                    }
                    ... on Organization {
                        handle
                        legalName
                        domain
                        website
                        contactEmail
                        links { id role uri title description sortOrder }
                    }
                }
            }
        "#;

        let mut about_map = serde_json::Map::new();
        if let Some(ref v) = input.display_name {
            about_map.insert("displayName".into(), json!(v));
        }
        if let Some(ref v) = input.tagline {
            about_map.insert("tagline".into(), json!(v));
        }
        if let Some(ref v) = input.description {
            about_map.insert("description".into(), json!(v));
        }
        let about_val = if about_map.is_empty() {
            serde_json::Value::Null
        } else {
            serde_json::Value::Object(about_map)
        };

        let mut fields_map = serde_json::Map::new();
        if let Some(ref v) = input.first_name {
            fields_map.insert("firstName".into(), json!(v));
        }
        if let Some(ref v) = input.last_name {
            fields_map.insert("lastName".into(), json!(v));
        }
        if let Some(ref v) = input.phone {
            fields_map.insert("phone".into(), json!(v));
        }
        let fields_val = if fields_map.is_empty() {
            serde_json::Value::Null
        } else {
            serde_json::Value::Object(fields_map)
        };

        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Data {
            update_actor: WireActorNode,
        }

        let data: Data = self
            .execute(
                MUTATION,
                json!({
                    "id": actor_id.0.to_string(),
                    "about": about_val,
                    "handle": input.handle,
                    "fields": fields_val,
                }),
            )
            .await?;

        data.update_actor.into_domain(actor_id)
    }

    /// Lists Alkemio in-app notifications (`notifications(categories, first, after)` per
    /// `server-go` `internal/adapter/graphql/schema/notifications.graphql`).
    pub async fn list_notifications(
        &self,
        first: u32,
        after: Option<&str>,
    ) -> DomainResult<RawNotificationsPage> {
        const QUERY: &str = r#"
            query AlkemioNotifications($first: Int, $after: String) {
                viewer {
                    pageStatus {
                        pendingInvitations {
                            id
                            space { id }
                            availableEvents
                        }
                    }
                }
                notifications(first: $first, after: $after) {
                    totalCount
                    pageInfo {
                        hasNextPage
                        endCursor
                    }
                    edges {
                        cursor
                        node {
                            id
                            type
                            category
                            payload
                            state
                            createdAt
                            readAt
                            messageText
                            messageMediaKind
                        }
                    }
                }
            }
        "#;

        #[derive(Deserialize)]
        struct Data {
            #[serde(default)]
            viewer: Option<ViewerWrap>,
            notifications: Option<Connection>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct ViewerWrap {
            #[serde(default)]
            page_status: Option<ViewerPageStatusWrap>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct ViewerPageStatusWrap {
            #[serde(default)]
            pending_invitations: Option<Vec<WirePendingInvitation>>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct WirePendingInvitation {
            id: Uuid,
            space: Option<IdOnly>,
            #[serde(default)]
            available_events: Vec<String>,
        }
        #[derive(Deserialize)]
        struct IdOnly {
            id: Uuid,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Connection {
            #[serde(default)]
            total_count: Option<u32>,
            page_info: Option<PageInfo>,
            #[serde(default)]
            edges: Option<Vec<Edge>>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct PageInfo {
            #[serde(default)]
            has_next_page: Option<bool>,
            end_cursor: Option<String>,
        }
        #[derive(Deserialize)]
        struct Edge {
            node: Option<WireNotification>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct WireNotification {
            id: Uuid,
            #[serde(rename = "type")]
            kind: String,
            category: String,
            #[serde(default)]
            payload: Option<serde_json::Value>,
            state: String,
            #[serde(default)]
            created_at: Option<String>,
            read_at: Option<String>,
            message_text: Option<String>,
            message_media_kind: Option<String>,
        }

        // `viewer.pageStatus.pendingInvitations` is an auxiliary fault-isolated field
        // (`viewer.graphql:19-22`): use `execute_allow_partial_errors` so a transient failure
        // there degrades gracefully to empty `pending_invitations` instead of breaking Activity.
        let data: Data = self
            .execute_allow_partial_errors(
                QUERY,
                json!({
                    "first": first.clamp(1, 50),
                    "after": after,
                }),
            )
            .await?;

        let pending_invitations = data
            .viewer
            .and_then(|v| v.page_status)
            .and_then(|ps| ps.pending_invitations)
            .unwrap_or_default()
            .into_iter()
            .map(|inv| RawPendingInvitation {
                id: inv.id,
                space_id: inv.space.map(|s| s.id),
                available_events: inv.available_events,
            })
            .collect();

        let Some(conn) = data.notifications else {
            return Ok(RawNotificationsPage {
                items: Vec::new(),
                pending_invitations,
                end_cursor: None,
                has_next_page: false,
                total_count: 0,
            });
        };

        let page_info = conn.page_info;
        Ok(RawNotificationsPage {
            items: conn
                .edges
                .unwrap_or_default()
                .into_iter()
                .filter_map(|e| e.node)
                .map(|n| RawNotificationNode {
                    id: n.id,
                    kind: n.kind,
                    category: n.category,
                    payload: n.payload.unwrap_or(serde_json::Value::Null),
                    state: n.state,
                    created_at: n.created_at.unwrap_or_default(),
                    read_at: n.read_at,
                    message_text: n.message_text,
                    message_media_kind: n.message_media_kind,
                })
                .collect(),
            pending_invitations,
            end_cursor: page_info.as_ref().and_then(|p| p.end_cursor.clone()),
            has_next_page: page_info.and_then(|p| p.has_next_page).unwrap_or(false),
            total_count: conn.total_count.unwrap_or(0),
        })
    }

    /// Marks specific Alkemio notifications as `READ` via `markNotifications(ids, state: READ)`
    /// and returns the server's updated `viewer.unread.notifications` count.
    pub async fn mark_notifications_read(&self, ids: &[Uuid]) -> DomainResult<u32> {
        self.mark_notifications_state(
            ids,
            r#"
            mutation AlkemioMarkNotificationsRead($ids: [UUID!]) {
                markNotifications(ids: $ids, state: READ) {
                    unread {
                        notifications
                    }
                }
            }
        "#,
        )
        .await
    }

    /// Marks specific Alkemio notifications as `UNREAD` via `markNotifications(ids, state: UNREAD)`
    /// and returns the server's updated `viewer.unread.notifications` count.
    pub async fn mark_notifications_unread(&self, ids: &[Uuid]) -> DomainResult<u32> {
        self.mark_notifications_state(
            ids,
            r#"
            mutation AlkemioMarkNotificationsUnread($ids: [UUID!]) {
                markNotifications(ids: $ids, state: UNREAD) {
                    unread {
                        notifications
                    }
                }
            }
        "#,
        )
        .await
    }

    async fn mark_notifications_state(&self, ids: &[Uuid], mutation: &str) -> DomainResult<u32> {
        if ids.is_empty() {
            return Ok(0);
        }

        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Data {
            mark_notifications: Option<ViewerUnreadWrap>,
        }
        #[derive(Deserialize)]
        struct ViewerUnreadWrap {
            unread: Option<UnreadCount>,
        }
        #[derive(Deserialize)]
        struct UnreadCount {
            notifications: Option<u32>,
        }

        let id_strings: Vec<String> = ids.iter().map(Uuid::to_string).collect();
        let data: Data = self.execute(mutation, json!({ "ids": id_strings })).await?;
        Ok(data
            .mark_notifications
            .and_then(|v| v.unread)
            .and_then(|u| u.notifications)
            .unwrap_or(0))
    }

    /// Batch-resolves display names (`readMeta(ids:)`) and server-owned web `url`s (aliased
    /// `node(id:)`) for UUIDs referenced in `Notification.payload.refs` in chunked GraphQL calls
    /// (40 unique UUIDs per batch so large pages never silently lose names, and tolerating partial
    /// node-level GraphQL errors when an individual referenced object was deleted or forbidden).
    pub async fn resolve_notification_refs(
        &self,
        ids: &[Uuid],
    ) -> DomainResult<HashMap<Uuid, ResolvedNotificationRef>> {
        if ids.is_empty() {
            return Ok(HashMap::new());
        }
        let mut unique: Vec<Uuid> = Vec::with_capacity(ids.len());
        let mut seen: std::collections::HashSet<Uuid> = std::collections::HashSet::new();
        for &id in ids {
            if seen.insert(id) {
                unique.push(id);
            }
        }

        let mut out: HashMap<Uuid, ResolvedNotificationRef> = HashMap::new();
        for chunk in unique.chunks(40) {
            let mut query = String::from("query AlkemioResolveRefs($ids: [UUID!]!");
            for idx in 0..chunk.len() {
                query.push_str(&format!(", $n{idx}: UUID!"));
            }
            query.push_str(") { readMeta(ids: $ids) { id meta { displayName } }");
            for idx in 0..chunk.len() {
                query.push_str(&format!(
                    " n{idx}: node(id: $n{idx}) {{ __typename ... on Actor {{ url }} ... on Space {{ url about {{ displayName }} }} ... on Document {{ id docType engine url docAbout: about {{ displayName }} }} ... on Post {{ url about {{ displayName }} room {{ id }} content {{ __typename ... on DocumentContent {{ document {{ id docType engine url about {{ displayName }} }} }} }} }} }}"
                ));
            }
            query.push_str(" }");

            let mut vars = serde_json::Map::new();
            vars.insert(
                "ids".to_string(),
                json!(chunk.iter().map(Uuid::to_string).collect::<Vec<_>>()),
            );
            for (idx, id) in chunk.iter().enumerate() {
                vars.insert(format!("n{idx}"), json!(id.to_string()));
            }

            let data: serde_json::Value = self
                .execute_allow_partial_errors(&query, serde_json::Value::Object(vars))
                .await?;

            if let Some(meta_arr) = data.get("readMeta").and_then(|v| v.as_array()) {
                for entry in meta_arr {
                    let Some(id) = entry
                        .get("id")
                        .and_then(|v| v.as_str())
                        .and_then(|s| Uuid::parse_str(s).ok())
                    else {
                        continue;
                    };
                    let display_name = entry
                        .get("meta")
                        .and_then(|m| m.get("displayName"))
                        .and_then(|v| v.as_str())
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .map(str::to_string);
                    out.entry(id).or_default().display_name = display_name;
                }
            }

            for (idx, id) in chunk.iter().enumerate() {
                let alias = format!("n{idx}");
                let Some(node) = data.get(&alias).and_then(|v| v.as_object()) else {
                    continue;
                };
                let entry = out.entry(*id).or_default();
                let type_name = node.get("__typename").and_then(|v| v.as_str());
                if let Some(tn) = type_name {
                    entry.type_name = Some(tn.to_string());
                }
                let node_url = trimmed_non_empty(node.get("url"));
                if let Some(url) = node_url {
                    entry.url = Some(url.to_string());
                }
                let node_about_name = node
                    .get("about")
                    .or_else(|| node.get("docAbout"))
                    .and_then(|a| trimmed_non_empty(a.get("displayName")));
                if entry.display_name.is_none()
                    && let Some(name) = node_about_name
                {
                    entry.display_name = Some(name.to_string());
                }
                if type_name == Some("Document") {
                    entry.document = parse_resolved_notification_document(node, None, None, None);
                } else if type_name == Some("Post")
                    && let Some(content) = node.get("content").and_then(|v| v.as_object())
                    && content.get("__typename").and_then(|v| v.as_str()) == Some("DocumentContent")
                    && let Some(doc_obj) = content.get("document").and_then(|v| v.as_object())
                {
                    let discussion_room_id = node
                        .get("room")
                        .and_then(|r| r.get("id"))
                        .and_then(|v| v.as_str())
                        .and_then(|s| Uuid::parse_str(s.trim()).ok())
                        .map(RoomId);
                    entry.document = parse_resolved_notification_document(
                        doc_obj,
                        node_about_name,
                        node_url,
                        discussion_room_id,
                    );
                }
            }
        }

        Ok(out)
    }

    // ---- Slice 5: Own Profile Avatar Upload/Detach & Account Privacy Settings ----

    /// Requests a 5-minute Ed25519 upload grant for `CREATE_AND_ATTACH` onto the actor's
    /// `"avatar"` slot (`files.graphql` / `cmd/core/upload_test.go`).
    pub async fn request_avatar_upload(
        &self,
        owner: ActorId,
        mime: &str,
        size: u64,
        display_name: &str,
        aspect_ratio: Option<f64>,
    ) -> DomainResult<UploadGrant> {
        let mime_trimmed = mime.trim();
        if mime_trimmed.is_empty() || !mime_trimmed.starts_with("image/") {
            return Err(DomainError::InvalidConfig(
                "avatar mime type must be an image/* type".into(),
            ));
        }
        if size == 0 {
            return Err(DomainError::InvalidConfig(
                "avatar file cannot be empty".into(),
            ));
        }
        const MUTATION: &str = r#"
            mutation AlkemioRequestAvatarUpload(
                $owner: UUID!,
                $mime: String!,
                $size: Long!,
                $displayName: String,
                $aspectRatio: Float
            ) {
                requestUpload(
                    owner: $owner,
                    mime: $mime,
                    size: $size,
                    action: "CREATE_AND_ATTACH",
                    destination: "avatar",
                    displayName: $displayName,
                    aspectRatio: $aspectRatio
                ) {
                    token
                    url
                    expiresAt
                    maxSize
                    allowedMime
                }
            }
        "#;

        let clean_name = sanitize_upload_filename(display_name, mime_trimmed);
        let data: UploadGrantData = self
            .execute(
                MUTATION,
                json!({
                    "owner": owner.0.to_string(),
                    "mime": mime_trimmed,
                    "size": size,
                    "displayName": clean_name,
                    "aspectRatio": aspect_ratio,
                }),
            )
            .await?;

        Ok(data.into())
    }

    /// The document owns its inline asset under the server's FILE_UPLOAD verdict.
    pub async fn upload_board_image(
        &self,
        owner: alkemio_domain::DocumentId,
        mime: &str,
        filename: &str,
        bytes: Vec<u8>,
    ) -> DomainResult<Uuid> {
        let mime = mime.trim().to_ascii_lowercase();
        let mime = mime.as_str();
        if bytes.is_empty() || !mime.starts_with("image/") {
            return Err(DomainError::InvalidConfig(
                "whiteboard upload requires non-empty image bytes".into(),
            ));
        }
        const MUTATION: &str = r#"
            mutation AlkemioRequestWhiteboardImage($owner: UUID!, $mime: String!, $size: Long!, $displayName: String) {
                requestUpload(owner: $owner, mime: $mime, size: $size, action: "CREATE_AND_ATTACH",
                    destination: "inline", displayName: $displayName) { token url expiresAt maxSize allowedMime }
            }
        "#;
        let display_name = sanitize_upload_filename(filename, mime);
        let data:UploadGrantData=self.execute(MUTATION,json!({"owner":owner.0.to_string(),"mime":mime,"size":bytes.len(),"displayName":display_name})).await?;
        let grant: UploadGrant = data.into();
        let allowed = grant.allowed_mime.is_empty()
            || grant.allowed_mime.iter().any(|allowed| {
                allowed.trim().eq_ignore_ascii_case(mime)
                    || matches!(
                        allowed.trim().to_ascii_lowercase().as_str(),
                        "image/*" | "*/*"
                    )
            });
        if !allowed {
            return Err(DomainError::InvalidConfig(
                "whiteboard image format is not allowed by the upload grant".into(),
            ));
        }
        self.upload_file_with_grant(&grant, &self.endpoint, mime, filename, bytes)
            .await
    }

    /// Completes a signed `UploadGrant` with one raw HTTP `PUT` to `homeserver_url.join(grant.url)`,
    /// matching `cmd/file/upload.go` (`Authorization: Bearer <grant.token>`, `Content-Type`,
    /// `Content-Disposition: attachment; filename="..."`), and returns the published file UUID.
    pub async fn upload_file_with_grant(
        &self,
        grant: &UploadGrant,
        homeserver_url: &Url,
        mime: &str,
        filename: &str,
        bytes: Vec<u8>,
    ) -> DomainResult<Uuid> {
        if bytes.is_empty() {
            return Err(DomainError::InvalidConfig(
                "upload bytes cannot be empty".into(),
            ));
        }
        if grant.max_size > 0 && (bytes.len() as u64) > grant.max_size {
            return Err(DomainError::InvalidConfig(format!(
                "file exceeds maximum upload size ({} bytes)",
                grant.max_size
            )));
        }
        let Some(target_str) = resolve_same_origin_url(&grant.url, homeserver_url.as_str()) else {
            return Err(DomainError::Protocol(
                "upload grant URL failed same-origin validation".into(),
            ));
        };
        let target_url = Url::parse(&target_str)
            .map_err(|e| DomainError::Protocol(format!("invalid upload target URL: {e}")))?;
        let clean_name = sanitize_upload_filename(filename, mime.trim());
        let disposition = format!("attachment; filename=\"{clean_name}\"");

        let resp = self
            .http
            .put(target_url)
            .bearer_auth(&grant.token)
            .header(reqwest::header::CONTENT_TYPE, mime.trim())
            .header(reqwest::header::CONTENT_DISPOSITION, disposition)
            .body(bytes)
            .send()
            .await
            .map_err(|e| DomainError::Network(format!("file upload PUT failed: {e}")))?;

        match resp.status().as_u16() {
            200 | 201 => {
                #[derive(Deserialize)]
                struct UploadResp {
                    id: Uuid,
                }
                let parsed: UploadResp = resp.json().await.map_err(|e| {
                    DomainError::Protocol(format!("invalid file upload response JSON: {e}"))
                })?;
                Ok(parsed.id)
            }
            401 => Err(DomainError::Unauthenticated(
                "upload grant token rejected".into(),
            )),
            403 => Err(DomainError::Forbidden(
                "not authorized to upload this file".into(),
            )),
            413 => Err(DomainError::InvalidConfig("file is too large".into())),
            502..=504 => Err(DomainError::Unavailable(format!(
                "file server temporarily unavailable (HTTP {})",
                resp.status().as_u16()
            ))),
            code => Err(DomainError::Protocol(format!(
                "file upload failed with HTTP {code}"
            ))),
        }
    }

    /// Detaches an existing avatar file from the actor's `"avatar"` slot (`files.graphql`).
    pub async fn detach_avatar_file(&self, owner: ActorId, file_id: Uuid) -> DomainResult<()> {
        const MUTATION: &str = r#"
            mutation AlkemioDetachAvatar($owner: UUID!, $file: UUID!) {
                detachFile(owner: $owner, file: $file, destination: "avatar") {
                    ... on Actor {
                        id
                    }
                }
            }
        "#;

        let _: serde_json::Value = self
            .execute(
                MUTATION,
                json!({
                    "owner": owner.0.to_string(),
                    "file": file_id.to_string(),
                }),
            )
            .await?;
        Ok(())
    }

    /// Reads the signed-in user's Alkemio account privacy & contactability settings from
    /// `viewer.actor.settings`, returning both the typed DTO and the raw JSON map so updates to
    /// `core.user_settings` preserve unrelated web-client keys (`additionalProperties: false`).
    pub async fn get_account_privacy_settings(
        &self,
    ) -> DomainResult<(
        AccountPrivacySettings,
        serde_json::Map<String, serde_json::Value>,
    )> {
        const QUERY: &str = r#"
            query AlkemioAccountPrivacySettings {
                viewer {
                    actor {
                        id
                        ... on User {
                            settings
                        }
                    }
                }
            }
        "#;

        #[derive(Deserialize)]
        struct Data {
            viewer: Option<ViewerWrap>,
        }
        #[derive(Deserialize)]
        struct ViewerWrap {
            actor: Option<ActorWrap>,
        }
        #[derive(Deserialize)]
        struct ActorWrap {
            settings: Option<serde_json::Value>,
        }

        let data: Data = self.execute(QUERY, json!({})).await?;
        let raw_map = data
            .viewer
            .and_then(|v| v.actor)
            .and_then(|a| a.settings)
            .and_then(|v| v.as_object().cloned())
            .unwrap_or_default();
        let parsed = parse_account_privacy_settings(&raw_map);
        Ok((parsed, raw_map))
    }

    /// Writes a single declared actor setting (`Mutation.setSettings` in `notifications.graphql`),
    /// returning the server's refreshed `actor.settings` map.
    pub async fn set_actor_setting(
        &self,
        actor_id: ActorId,
        namespace: &str,
        name: &str,
        value: serde_json::Value,
    ) -> DomainResult<serde_json::Map<String, serde_json::Value>> {
        const MUTATION: &str = r#"
            mutation AlkemioSetActorSetting(
                $id: UUID!,
                $namespace: String!,
                $name: String!,
                $value: JSON!
            ) {
                setSettings(id: $id, namespace: $namespace, name: $name, value: $value) {
                    id
                    ... on User {
                        settings
                    }
                }
            }
        "#;

        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Data {
            set_settings: Option<ActorWrap>,
        }
        #[derive(Deserialize)]
        struct ActorWrap {
            settings: Option<serde_json::Value>,
        }

        let data: Data = self
            .execute(
                MUTATION,
                json!({
                    "id": actor_id.0.to_string(),
                    "namespace": namespace,
                    "name": name,
                    "value": value,
                }),
            )
            .await?;

        Ok(data
            .set_settings
            .and_then(|a| a.settings)
            .and_then(|v| v.as_object().cloned())
            .unwrap_or_default())
    }

    async fn execute<T: for<'de> Deserialize<'de>>(
        &self,
        query: &str,
        variables: serde_json::Value,
    ) -> DomainResult<T> {
        let (data, _) = self.execute_with_bearer(query, variables).await?;
        Ok(data)
    }

    async fn execute_allow_partial_errors<T: for<'de> Deserialize<'de>>(
        &self,
        query: &str,
        variables: serde_json::Value,
    ) -> DomainResult<T> {
        let (data, _) = self
            .execute_tracking_bearer_inner(query, variables, true)
            .await
            .map_err(|(err, _)| err)?;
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
        self.execute_tracking_bearer_inner(query, variables, false)
            .await
    }

    async fn execute_tracking_bearer_inner<T: for<'de> Deserialize<'de>>(
        &self,
        query: &str,
        variables: serde_json::Value,
        allow_partial_errors: bool,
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
                502..=504 => {
                    let status_code = resp.status().as_u16();
                    let body = resp.text().await.unwrap_or_default();
                    let msg = if body.contains("data-alkemio-maintenance") {
                        format!("Server temporarily unavailable (HTTP {status_code} — maintenance)")
                    } else {
                        format!("Server temporarily unavailable (HTTP {status_code})")
                    };
                    return Err((DomainError::Unavailable(msg), Some(token)));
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

            if allow_partial_errors && let Some(data) = envelope.data {
                return Ok((data, token));
            }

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

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireActorNode {
    #[serde(rename = "__typename")]
    typename: Option<String>,
    id: Option<Uuid>,
    actor_type: Option<String>,
    handle: Option<String>,
    about: Option<WireAbout>,
    can: Option<WireActorCan>,
    first_name: Option<String>,
    last_name: Option<String>,
    email: Option<String>,
    phone: Option<String>,
    #[serde(default)]
    skills: Vec<String>,
    #[serde(default)]
    keywords: Vec<String>,
    kind: Option<String>,
    knowledge_description: Option<String>,
    legal_name: Option<String>,
    domain: Option<String>,
    website: Option<String>,
    contact_email: Option<String>,
    #[serde(default)]
    links: Vec<WireActorLink>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireAbout {
    display_name: Option<String>,
    tagline: Option<String>,
    description: Option<String>,
    location: Option<serde_json::Value>,
    #[serde(default)]
    facets: Vec<WireAboutFacet>,
}

#[derive(Deserialize)]
struct WireAboutFacet {
    namespace: String,
    name: String,
    value: Option<serde_json::Value>,
}

#[derive(Deserialize)]
struct WireActorCan {
    read: bool,
    update: bool,
    delete: bool,
    message: bool,
    invite: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireActorLink {
    id: Uuid,
    role: String,
    uri: String,
    title: Option<String>,
    description: Option<String>,
    sort_order: i32,
}

impl WireActorNode {
    fn into_domain(self, requested_id: ActorId) -> DomainResult<ActorProfile> {
        let Some(id) = self.id else {
            return Err(DomainError::NotFound(format!("actor {}", requested_id.0)));
        };
        let actor_type = self.actor_type.unwrap_or_else(|| {
            self.typename
                .as_deref()
                .unwrap_or("actor")
                .to_ascii_lowercase()
        });
        let kind = match self.typename.as_deref() {
            Some("User") => ActorKind::User,
            Some("Agent") => ActorKind::Agent,
            Some("Organization") => ActorKind::Organization,
            _ => match actor_type.as_str() {
                "user" => ActorKind::User,
                "agent" => ActorKind::Agent,
                "organization" => ActorKind::Organization,
                other => ActorKind::Generic(other.to_string()),
            },
        };
        let agent_kind = self.kind.as_deref().and_then(|k| match k {
            "VC" => Some(AgentKind::Vc),
            "ASSISTANT" => Some(AgentKind::Assistant),
            "SERVICE" => Some(AgentKind::Service),
            "BOT" => Some(AgentKind::Bot),
            _ => None,
        });

        let (display_name, tagline, description, location, avatar_file_id) = match self.about {
            Some(about) => {
                let location = about.location.and_then(parse_actor_location);
                let avatar_file_id = extract_avatar_file_id(&about.facets);
                (
                    about.display_name,
                    about.tagline,
                    about.description,
                    location,
                    avatar_file_id,
                )
            }
            None => (None, None, None, None, None),
        };

        let can = self
            .can
            .map(|c| ActorCapabilities {
                read: c.read,
                update: c.update,
                delete: c.delete,
                message: c.message,
                invite: c.invite,
            })
            .unwrap_or_default();

        let links = self
            .links
            .into_iter()
            .map(|l| ActorLink {
                id: l.id,
                role: l.role,
                uri: l.uri,
                title: l.title,
                description: l.description,
                sort_order: l.sort_order,
            })
            .collect();

        let id_str = id.to_string();
        let label = display_name
            .as_deref()
            .filter(|s| !s.trim().is_empty())
            .or_else(|| self.handle.as_deref().filter(|s| !s.trim().is_empty()))
            .unwrap_or(&id_str);
        let avatar_monogram = compute_avatar_monogram(label);
        let avatar_color_index = compute_avatar_color_index(&id_str);

        Ok(ActorProfile {
            id: ActorId(id),
            is_self: false,
            actor_type,
            kind,
            handle: self.handle,
            display_name,
            tagline,
            description,
            avatar_file_id,
            avatar_mxc_uri: None,
            avatar_monogram,
            avatar_color_index,
            location,
            first_name: self.first_name,
            last_name: self.last_name,
            email: self.email,
            phone: self.phone,
            skills: self.skills,
            keywords: self.keywords,
            agent_kind,
            knowledge_description: self.knowledge_description,
            legal_name: self.legal_name,
            domain: self.domain,
            website: self.website,
            contact_email: self.contact_email,
            links,
            can,
        })
    }
}

fn parse_actor_location(val: serde_json::Value) -> Option<ActorLocation> {
    match val {
        serde_json::Value::Object(map) => {
            let city = map
                .get("city")
                .and_then(|v| v.as_str())
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_string);
            let country = map
                .get("country")
                .and_then(|v| v.as_str())
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_string);
            let raw_text = map
                .get("label")
                .or_else(|| map.get("name"))
                .and_then(|v| v.as_str())
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_string);
            if city.is_none() && country.is_none() && raw_text.is_none() {
                None
            } else {
                Some(ActorLocation {
                    city,
                    country,
                    raw_text,
                })
            }
        }
        serde_json::Value::String(s) => {
            let trimmed = s.trim();
            if trimmed.is_empty() {
                None
            } else {
                Some(ActorLocation {
                    city: None,
                    country: None,
                    raw_text: Some(trimmed.to_string()),
                })
            }
        }
        _ => None,
    }
}

fn extract_avatar_file_id(facets: &[WireAboutFacet]) -> Option<Uuid> {
    let facet = facets
        .iter()
        .find(|f| f.namespace == "profile" && f.name == "avatar")?;
    let value = facet.value.as_ref()?;
    if let Some(s) = value.as_str() {
        return Uuid::parse_str(s).ok();
    }
    let obj = value.as_object()?;
    let raw = obj
        .get("file_id")
        .or_else(|| obj.get("fileId"))
        .or_else(|| obj.get("id"))
        .and_then(|v| v.as_str())?;
    Uuid::parse_str(raw).ok()
}

fn trimmed_non_empty(val: Option<&serde_json::Value>) -> Option<&str> {
    val.and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|s| !s.is_empty())
}

fn parse_resolved_notification_document(
    doc: &serde_json::Map<String, serde_json::Value>,
    fallback_title: Option<&str>,
    fallback_url: Option<&str>,
    discussion_room_id: Option<RoomId>,
) -> Option<ResolvedNotificationDocument> {
    let id = doc
        .get("id")
        .and_then(|v| v.as_str())
        .and_then(|s| Uuid::parse_str(s.trim()).ok())?;
    let engine = trimmed_non_empty(doc.get("engine")).unwrap_or_default();
    let doc_type = trimmed_non_empty(doc.get("docType"))?;
    let kind = DocumentKind::from_engine_and_type(engine, doc_type)?;
    let title = doc
        .get("about")
        .or_else(|| doc.get("docAbout"))
        .and_then(|a| trimmed_non_empty(a.get("displayName")))
        .or(fallback_title)
        .map(str::to_string);
    let url = trimmed_non_empty(doc.get("url"))
        .or(fallback_url)
        .map(str::to_string);
    Some(ResolvedNotificationDocument {
        id: DocumentId(id),
        kind,
        title,
        url,
        discussion_room_id,
    })
}

fn sanitize_upload_filename(raw: &str, mime_type: &str) -> String {
    let cleaned: String = raw
        .trim()
        .chars()
        .filter(|&c| !c.is_control() && c != '"' && c != '\\' && c != '/' && c != ';')
        .take(128)
        .collect();
    let trimmed = cleaned.trim();
    if trimmed.is_empty() {
        let ext = match mime_type.trim().to_ascii_lowercase().as_str() {
            "image/jpeg" | "image/jpg" => "jpg",
            "image/webp" => "webp",
            "image/gif" => "gif",
            _ => "png",
        };
        format!("avatar.{ext}")
    } else {
        trimmed.to_string()
    }
}

pub fn parse_account_privacy_settings(
    raw: &serde_json::Map<String, serde_json::Value>,
) -> AccountPrivacySettings {
    let defaults = AccountPrivacySettings::default();
    let chat_contact = raw
        .get("user_contact")
        .and_then(|v| v.as_str())
        .and_then(UserContactPolicy::from_wire_str)
        .unwrap_or(defaults.chat_contact);
    let allow_email_contact = raw
        .get("email_contact")
        .and_then(|v| v.as_bool())
        .unwrap_or(defaults.allow_email_contact);
    let profile_visibility = raw
        .get("profile_visibility")
        .and_then(|v| v.as_str())
        .and_then(ProfileVisibility::from_wire_str)
        .unwrap_or(defaults.profile_visibility);
    let show_contribution_roles_publicly = raw
        .get("contribution_roles_publicly_visible")
        .and_then(|v| v.as_bool())
        .unwrap_or(defaults.show_contribution_roles_publicly);
    AccountPrivacySettings {
        chat_contact,
        allow_email_contact,
        profile_visibility,
        show_contribution_roles_publicly,
    }
}

/// Builds a strict `core.user_settings` JSON object (`additionalProperties: false`) preserving
/// existing unrelated web-client keys (`language`, `dashboard`, `home_space`,
/// `notification_sounds`, `language_offer_answered`) while updating `profile_visibility` and
/// `contribution_roles_publicly_visible`.
pub fn build_user_settings_object(
    existing_raw: &serde_json::Map<String, serde_json::Value>,
    settings: AccountPrivacySettings,
) -> serde_json::Value {
    const ALLOWED_SIBLING_KEYS: &[&str] = &[
        "language",
        "dashboard",
        "home_space",
        "notification_sounds",
        "language_offer_answered",
    ];
    let mut out = serde_json::Map::new();
    for &key in ALLOWED_SIBLING_KEYS {
        if let Some(val) = existing_raw.get(key)
            && !val.is_null()
        {
            out.insert(key.to_string(), val.clone());
        }
    }
    out.insert(
        "profile_visibility".to_string(),
        json!(settings.profile_visibility.as_wire_str()),
    );
    out.insert(
        "contribution_roles_publicly_visible".to_string(),
        json!(settings.show_contribution_roles_publicly),
    );
    serde_json::Value::Object(out)
}

fn classify_wire_actor_kind(
    typename: Option<&str>,
    actor_type: Option<&str>,
    agent_kind: Option<&str>,
) -> String {
    let normalized_type = actor_type
        .or(typename)
        .unwrap_or("")
        .trim()
        .to_ascii_lowercase();
    match typename {
        Some("User") => "user".to_string(),
        Some("Organization") => "organization".to_string(),
        Some("Agent") => match agent_kind {
            Some("VC") => "virtual_contributor".to_string(),
            _ => "agent".to_string(),
        },
        _ => match normalized_type.as_str() {
            "user" => "user".to_string(),
            "organization" => "organization".to_string(),
            "virtual_contributor" => "virtual_contributor".to_string(),
            "agent" => match agent_kind {
                Some("VC") => "virtual_contributor".to_string(),
                _ => "agent".to_string(),
            },
            other => other.to_string(),
        },
    }
}
