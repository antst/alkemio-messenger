// SPDX-License-Identifier: EUPL-1.2

use std::collections::{HashMap, HashSet};

use alkemio_domain::{
    AlkemioSearchBucket, AlkemioSearchHit, AlkemioSearchQuery, CreateStandaloneDocumentRequest,
    CreatedPostResult, DocumentId, DocumentKind, DomainError, DomainResult, EventContentView,
    ForumCategoryView, ForumView, GalleryImageView, JoiningSpacePreview, LinkContentView,
    PlatformConfigPointers, PollContentView, PollOptionItem, PollResultsVisibility, PollStatus,
    PostCan, PostContentKind, PostDraftKind, PostItem, PostOrder, PostPage, PostReactionSummary,
    PostRoomRef, PostStatus, RoomId, RoomKind, SpaceActivityItem, SpaceActivityPage,
    SpaceActorSummary, SpaceApplicationAnswer, SpaceApplicationForm, SpaceApplicationQuestion,
    SpaceApplicationResult, SpaceAudience, SpaceCan, SpaceDetail, SpaceDocumentSummary, SpaceKind,
    SpaceMemberItem, SpaceMemberPage, SpaceMembershipStatus, SpaceMembershipSummary,
    SpacePostDraft, SpaceStage, SpaceStatus, SpaceSummary, UpdatePostRequest, WopiDocumentSession,
    compute_avatar_color_index, compute_avatar_monogram, resolve_same_origin_url,
};
use serde::Deserialize;
use serde_json::{Value, json};
use url::Url;
use uuid::Uuid;

use crate::AlkemioGraphqlClient;

pub(crate) const SPACE_SUMMARY_FIELDS: &str = r#"
fragment SpaceSummaryFields on Space {
    id
    handle
    url
    kind
    status
    depth
    audience
    memberCount
    about { displayName tagline description }
    parent { id about { displayName } }
    currentStage { id name }
}
"#;

pub(crate) const SPACE_ACTOR_FIELDS: &str = r#"
fragment SpaceActorFields on Actor {
    id
    actorType
    about { displayName }
    ... on User { handle }
    ... on Organization { handle }
}
"#;

pub(crate) const ACTIVITY_NODE_FIELDS: &str = r#"
fragment ActivityNodeFields on Activity {
    id
    type
    createdAt
    actor { ...SpaceActorFields }
    space { id about { displayName } }
    subject {
        id
        entityType
        ... on Post { about { displayName } }
        ... on Space { about { displayName } }
        ... on Document { docType documentAbout: about { displayName } }
    }
}
"#;

pub(crate) const POST_ITEM_FIELDS: &str = r#"
fragment PostItemFields on Post {
    id
    handle
    url
    sortOrder
    status
    availableEvents
    contentKind
    responseKind
    responseCount
    commentsEnabled
    tags
    createdAt
    updatedAt
    about { displayName tagline description }
    space { id about { displayName } }
    parentPost { id }
    stage { id name }
    author { ...SpaceActorFields }
    reactions { total emojis myReactionEmoji allowed }
    room {
        id
        kind
        messageCount
        lastMessageAt
        can { createMessage react }
    }
    can { read update delete respond readAllResponses comment react vote publish }
    content {
        __typename
        ... on DocumentContent {
            document {
                id
                docType
                engine
                url
                updatedAt
                about { displayName }
                preview { url }
                can { read edit }
            }
        }
        ... on PollContent {
            question
            status
            deadline
            totalVotes
            myVotes
            settings
            options { id value sortOrder votes percentage mine }
        }
        ... on EventContent {
            startsAt
            endsAt
            startsOn
            endsOn
            allDay
            timezone
            location
            type
        }
        ... on LinkContent {
            link { uri title description }
        }
        ... on GalleryContent {
            images { alt file { url mime } }
        }
        ... on ContributorsContent {
            contributors { ...SpaceActorFields }
        }
        ... on SpacesContent {
            spaces { ...SpaceSummaryFields }
        }
    }
}
"#;

fn parse_rfc3339_ms(raw: Option<&str>) -> Option<i64> {
    let s = raw?.trim();
    if s.len() < 20 {
        return None;
    }
    let bytes = s.as_bytes();
    if bytes[4] != b'-' || bytes[7] != b'-' || (bytes[10] != b'T' && bytes[10] != b't') {
        return None;
    }
    let year: i64 = s.get(0..4)?.parse().ok()?;
    let month: u32 = s.get(5..7)?.parse().ok()?;
    let day: u32 = s.get(8..10)?.parse().ok()?;
    let hour: i64 = s.get(11..13)?.parse().ok()?;
    let min: i64 = s.get(14..16)?.parse().ok()?;
    let sec: i64 = s.get(17..19)?.parse().ok()?;
    if !(1..=12).contains(&month)
        || !(1..=31).contains(&day)
        || !(0..=23).contains(&hour)
        || !(0..=59).contains(&min)
        || !(0..=60).contains(&sec)
    {
        return None;
    }
    let mut rest = &s[19..];
    let mut millis: i64 = 0;
    if let Some(after_dot) = rest.strip_prefix('.') {
        let digits_len = after_dot.bytes().take_while(|b| b.is_ascii_digit()).count();
        let frac = &after_dot[..digits_len];
        let mut padded = [b'0'; 3];
        for (i, b) in frac.bytes().take(3).enumerate() {
            padded[i] = b;
        }
        millis = std::str::from_utf8(&padded).ok()?.parse().ok()?;
        rest = &after_dot[digits_len..];
    }
    let tz_offset_secs: i64 = if rest.eq_ignore_ascii_case("Z") {
        0
    } else if rest.len() >= 6 && (rest.starts_with('+') || rest.starts_with('-')) {
        let sign = if rest.starts_with('-') { -1 } else { 1 };
        let tz_h: i64 = rest.get(1..3)?.parse().ok()?;
        let tz_m: i64 = rest.get(4..6)?.parse().ok()?;
        sign * (tz_h * 3600 + tz_m * 60)
    } else {
        return None;
    };
    // Howard Hinnant's civil-from-days formula (days since 1970-01-01).
    let y = year - if month <= 2 { 1 } else { 0 };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = (y - era * 400) as u32;
    let m = month;
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146_097 + i64::from(doe) - 719_468;
    let total_secs = days * 86_400 + hour * 3_600 + min * 60 + sec - tz_offset_secs;
    Some(total_secs * 1_000 + millis)
}

fn is_loopback_http(url: &Url) -> bool {
    if url.scheme() != "http" {
        return false;
    }
    match url.host() {
        Some(url::Host::Domain(d)) => d.eq_ignore_ascii_case("localhost"),
        Some(url::Host::Ipv4(ip)) => ip.is_loopback(),
        Some(url::Host::Ipv6(ip)) => ip.is_loopback(),
        None => false,
    }
}

fn validate_external_or_same_origin_https_url(raw: &str, endpoint: &Url) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.starts_with("//") {
        return None;
    }
    if trimmed.starts_with('/') {
        return resolve_same_origin_url(trimmed, endpoint.as_str());
    }
    let parsed = Url::parse(trimmed).ok()?;
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return None;
    }
    match parsed.scheme() {
        "https" => Some(parsed.to_string()),
        "http" if is_loopback_http(&parsed) && is_loopback_http(endpoint) => {
            Some(parsed.to_string())
        }
        _ => None,
    }
}

fn validate_post_link_url(raw: &str, endpoint: &Url) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.starts_with("//") {
        return None;
    }
    if trimmed.starts_with('/') {
        return resolve_same_origin_url(trimmed, endpoint.as_str());
    }
    let parsed = Url::parse(trimmed).ok()?;
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return None;
    }
    match parsed.scheme() {
        "https" | "http" | "mailto" => Some(parsed.to_string()),
        _ => None,
    }
}

fn parse_application_form(raw: &Value) -> Option<SpaceApplicationForm> {
    let obj = raw.as_object()?;
    let description = obj
        .get("description")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string);
    let message_max_length = obj
        .get("message_max_length")
        .or_else(|| obj.get("messageMaxLength"))
        .and_then(Value::as_u64)
        .and_then(|v| u32::try_from(v).ok())
        .unwrap_or(0);
    let mut questions = Vec::new();
    if let Some(arr) = obj.get("questions").and_then(Value::as_array) {
        for (idx, entry) in arr.iter().enumerate() {
            let Some(qobj) = entry.as_object() else {
                continue;
            };
            // Preserve the verbatim `question` string because `server-go` matches submitted
            // answers on the exact `(question, sort_order)` pair (`membership_apply.go:172`).
            let Some(question) = qobj
                .get("question")
                .and_then(Value::as_str)
                .filter(|s| !s.trim().is_empty())
            else {
                continue;
            };
            let explanation = qobj
                .get("explanation")
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_string);
            let required = qobj
                .get("required")
                .and_then(Value::as_bool)
                .unwrap_or(false);
            let max_length = qobj
                .get("max_length")
                .or_else(|| qobj.get("maxLength"))
                .and_then(Value::as_u64)
                .and_then(|v| u32::try_from(v).ok())
                .unwrap_or(0);
            let sort_order = qobj
                .get("sort_order")
                .or_else(|| qobj.get("sortOrder"))
                .and_then(Value::as_f64)
                .filter(|v| v.is_finite())
                .unwrap_or(idx as f64);
            questions.push(SpaceApplicationQuestion {
                question: question.to_string(),
                explanation,
                required,
                max_length,
                sort_order,
            });
        }
    }
    questions.sort_by(|a, b| a.sort_order.total_cmp(&b.sort_order));
    Some(SpaceApplicationForm {
        description,
        questions,
        message_max_length,
    })
}

fn parse_space_kind(raw: &str) -> SpaceKind {
    match raw.trim().to_ascii_uppercase().as_str() {
        "KNOWLEDGE_BASE" => SpaceKind::KnowledgeBase,
        "PACK" => SpaceKind::Pack,
        "HOMEPAGE" => SpaceKind::Homepage,
        "FORUM" => SpaceKind::Forum,
        _ => SpaceKind::Space,
    }
}

fn parse_space_status(raw: &str) -> SpaceStatus {
    match raw.trim().to_ascii_uppercase().as_str() {
        "DEMO" => SpaceStatus::Demo,
        "ARCHIVED" => SpaceStatus::Archived,
        "INACTIVE" => SpaceStatus::Inactive,
        _ => SpaceStatus::Active,
    }
}

fn parse_audience(raw: Option<&str>) -> Option<SpaceAudience> {
    match raw?.trim().to_ascii_uppercase().as_str() {
        "PUBLIC" => Some(SpaceAudience::Public),
        "REGISTERED" => Some(SpaceAudience::Registered),
        "RESTRICTED" => Some(SpaceAudience::Restricted),
        _ => None,
    }
}

fn parse_membership_status(raw: Option<&str>) -> Option<SpaceMembershipStatus> {
    match raw?.trim().to_ascii_uppercase().as_str() {
        "NONE" => Some(SpaceMembershipStatus::None),
        "MEMBER" => Some(SpaceMembershipStatus::Member),
        "INVITED" => Some(SpaceMembershipStatus::Invited),
        "APPLIED" => Some(SpaceMembershipStatus::Applied),
        _ => None,
    }
}

fn parse_room_kind(raw: &str) -> RoomKind {
    match raw.trim().to_ascii_uppercase().as_str() {
        "UPDATES" => RoomKind::Updates,
        "COMMENTS" => RoomKind::Comments,
        "DISCUSSION" => RoomKind::Discussion,
        "DIRECT" => RoomKind::Direct,
        "GROUP" => RoomKind::Group,
        // Never misclassify an unknown non-standard room kind as a conversation (`Group`).
        _ => RoomKind::Discussion,
    }
}

fn parse_post_status(raw: &str) -> PostStatus {
    match raw.trim().to_ascii_uppercase().as_str() {
        "DRAFT" => PostStatus::Draft,
        "ARCHIVED" => PostStatus::Archived,
        _ => PostStatus::Published,
    }
}

fn post_order_wire(order: PostOrder) -> &'static str {
    match order {
        PostOrder::Manual => "MANUAL",
        PostOrder::Newest => "NEWEST",
        PostOrder::Oldest => "OLDEST",
        PostOrder::MostActive => "MOST_ACTIVE",
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireAbout {
    display_name: Option<String>,
    tagline: Option<String>,
    description: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireParentSpace {
    id: Uuid,
    about: Option<WireAbout>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireStageBrief {
    id: Uuid,
    name: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireStageFull {
    id: Uuid,
    name: String,
    description: Option<String>,
    #[serde(default)]
    sort_order: i32,
    settings: Option<Value>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireActor {
    id: Uuid,
    #[serde(default)]
    actor_type: String,
    about: Option<WireAbout>,
    handle: Option<String>,
}

impl WireActor {
    fn into_summary(self) -> SpaceActorSummary {
        let display_name = self
            .about
            .and_then(|a| a.display_name)
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .or_else(|| self.handle.clone())
            .unwrap_or_else(|| "Unknown person".to_string());
        SpaceActorSummary {
            id: self.id,
            avatar_monogram: compute_avatar_monogram(&display_name),
            avatar_color_index: compute_avatar_color_index(&self.id.to_string()),
            display_name,
            handle: self.handle,
            actor_type: self.actor_type,
            avatar_mxc: None,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireSpaceSummary {
    id: Uuid,
    #[serde(default)]
    handle: String,
    url: Option<String>,
    #[serde(default)]
    kind: String,
    #[serde(default)]
    status: String,
    #[serde(default)]
    depth: u32,
    audience: Option<String>,
    member_count: Option<i64>,
    about: Option<WireAbout>,
    parent: Option<WireParentSpace>,
    current_stage: Option<WireStageBrief>,
}

impl WireSpaceSummary {
    fn into_domain(self, endpoint: &Url, recent_ts_ms: Option<i64>) -> SpaceSummary {
        let display_name = self
            .about
            .as_ref()
            .and_then(|a| a.display_name.as_deref())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string)
            .unwrap_or_else(|| self.handle.clone());
        let tagline = self
            .about
            .as_ref()
            .and_then(|a| a.tagline.as_deref())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string);
        let parent_id = self.parent.as_ref().map(|p| p.id);
        let parent_title = self
            .parent
            .and_then(|p| p.about)
            .and_then(|a| a.display_name)
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        SpaceSummary {
            id: self.id,
            parent_id,
            parent_title,
            handle: self.handle,
            avatar_monogram: compute_avatar_monogram(&display_name),
            avatar_color_index: compute_avatar_color_index(&self.id.to_string()),
            display_name,
            tagline,
            url: self
                .url
                .as_deref()
                .and_then(|u| resolve_same_origin_url(u, endpoint.as_str())),
            kind: parse_space_kind(&self.kind),
            status: parse_space_status(&self.status),
            depth: self.depth,
            audience: parse_audience(self.audience.as_deref()),
            member_count: self.member_count.and_then(|v| u32::try_from(v).ok()),
            current_stage_name: self.current_stage.map(|s| s.name),
            is_pinned_local: false,
            last_participated_at_ms: recent_ts_ms,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireSpaceCan {
    #[serde(default)]
    read: bool,
    #[serde(default)]
    update: bool,
    #[serde(default)]
    create_post: bool,
    #[serde(default)]
    create_event: bool,
    #[serde(default)]
    create_document: bool,
    #[serde(default)]
    invite: bool,
    #[serde(default)]
    read_activity: bool,
    #[serde(default)]
    join: bool,
    #[serde(default)]
    apply: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireJoiningSpace {
    display_name: String,
    url: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireMembershipRequestBrief {
    id: Uuid,
    #[serde(default)]
    available_events: Vec<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireSpaceMembership {
    status: Option<String>,
    #[serde(default)]
    roles: Vec<String>,
    request: Option<WireMembershipRequestBrief>,
    #[serde(default)]
    would_join: Vec<WireJoiningSpace>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireSpaceDetailNode {
    #[serde(flatten)]
    summary: WireSpaceSummary,
    #[serde(default)]
    tags: Vec<String>,
    #[serde(default)]
    stages: Option<Vec<WireStageFull>>,
    #[serde(default)]
    subspaces: Option<Vec<WireSpaceSummary>>,
    #[serde(default)]
    leads: Option<Vec<WireActor>>,
    host: Option<WireActor>,
    video_call_url: Option<String>,
    application_form: Option<Value>,
    membership: Option<WireSpaceMembership>,
    can: Option<WireSpaceCan>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WirePostCan {
    #[serde(default)]
    read: bool,
    #[serde(default)]
    update: bool,
    #[serde(default)]
    delete: bool,
    #[serde(default)]
    respond: bool,
    #[serde(default)]
    read_all_responses: bool,
    #[serde(default)]
    comment: bool,
    #[serde(default)]
    react: bool,
    #[serde(default)]
    vote: bool,
    #[serde(default)]
    publish: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireRoomCan {
    #[serde(default)]
    create_message: bool,
    #[serde(default)]
    react: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WirePostRoom {
    id: Uuid,
    kind: String,
    #[serde(default)]
    message_count: i64,
    last_message_at: Option<String>,
    can: WireRoomCan,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireReactionsSummary {
    #[serde(default)]
    total: i64,
    #[serde(default)]
    emojis: Vec<String>,
    my_reaction_emoji: Option<String>,
    #[serde(default)]
    allowed: Vec<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireDocumentCanBrief {
    #[serde(default)]
    read: bool,
    #[serde(default)]
    edit: bool,
}

#[derive(Deserialize)]
struct WireFileUrl {
    url: String,
    #[serde(default)]
    mime: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireSpaceDocument {
    id: Uuid,
    doc_type: String,
    engine: String,
    url: Option<String>,
    updated_at: Option<String>,
    about: Option<WireAbout>,
    preview: Option<WireFileUrl>,
    can: WireDocumentCanBrief,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WirePollOption {
    id: Uuid,
    value: String,
    #[serde(default)]
    sort_order: i32,
    votes: Option<i64>,
    percentage: Option<i64>,
    #[serde(default)]
    mine: bool,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WireLink {
    uri: String,
    title: Option<String>,
    description: Option<String>,
}

#[derive(Deserialize)]
struct WireGalleryRef {
    alt: Option<String>,
    file: WireFileUrl,
}

#[derive(Deserialize)]
#[serde(tag = "__typename")]
enum WirePostContent {
    DocumentContent {
        document: WireSpaceDocument,
    },
    PollContent {
        question: String,
        status: String,
        deadline: Option<String>,
        #[serde(rename = "totalVotes")]
        total_votes: Option<i64>,
        #[serde(rename = "myVotes", default)]
        my_votes: Vec<Uuid>,
        settings: Option<Value>,
        #[serde(default)]
        options: Vec<WirePollOption>,
    },
    EventContent {
        #[serde(rename = "startsAt")]
        starts_at: Option<String>,
        #[serde(rename = "endsAt")]
        ends_at: Option<String>,
        #[serde(rename = "startsOn")]
        starts_on: Option<String>,
        #[serde(rename = "endsOn")]
        ends_on: Option<String>,
        #[serde(rename = "allDay", default)]
        all_day: bool,
        timezone: Option<String>,
        location: Option<String>,
        #[serde(rename = "type")]
        event_type: Option<String>,
    },
    LinkContent {
        link: WireLink,
    },
    GalleryContent {
        #[serde(default)]
        images: Vec<WireGalleryRef>,
    },
    ContributorsContent {
        #[serde(default)]
        contributors: Option<Vec<WireActor>>,
    },
    SpacesContent {
        #[serde(default)]
        spaces: Vec<WireSpaceSummary>,
    },
    #[serde(other)]
    Other,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct WirePost {
    id: Uuid,
    #[serde(default)]
    handle: String,
    url: Option<String>,
    #[serde(default)]
    sort_order: i32,
    #[serde(default)]
    status: String,
    #[serde(default)]
    available_events: Vec<String>,
    #[serde(default)]
    content_kind: String,
    response_kind: Option<String>,
    #[serde(default)]
    response_count: i64,
    #[serde(default)]
    comments_enabled: bool,
    #[serde(default)]
    tags: Vec<String>,
    created_at: Option<String>,
    updated_at: Option<String>,
    about: Option<WireAbout>,
    space: Option<WireParentSpace>,
    parent_post: Option<WireIdOnly>,
    stage: Option<WireStageBrief>,
    author: Option<WireActor>,
    reactions: Option<WireReactionsSummary>,
    room: Option<WirePostRoom>,
    can: Option<WirePostCan>,
    content: Option<WirePostContent>,
}

#[derive(Deserialize)]
struct WireIdOnly {
    id: Uuid,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct WirePageInfo {
    end_cursor: Option<String>,
    #[serde(default)]
    has_next_page: bool,
}

impl WirePost {
    pub(crate) fn into_domain(self, endpoint: &Url) -> PostItem {
        let title = self
            .about
            .as_ref()
            .and_then(|a| a.display_name.as_deref())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string)
            .unwrap_or_else(|| self.handle.clone());
        let tagline = self
            .about
            .as_ref()
            .and_then(|a| a.tagline.as_deref())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string);
        let description = self
            .about
            .as_ref()
            .and_then(|a| a.description.as_deref())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string);

        let mut document = None;
        let mut poll = None;
        let mut event = None;
        let mut link = None;
        let mut gallery = Vec::new();
        let mut curated_contributors = Vec::new();
        let mut curated_spaces = Vec::new();

        if let Some(content) = self.content {
            match content {
                WirePostContent::DocumentContent { document: doc } => {
                    let doc_title = doc
                        .about
                        .and_then(|a| a.display_name)
                        .map(|s| s.trim().to_string())
                        .filter(|s| !s.is_empty())
                        .unwrap_or_else(|| title.clone());
                    document = Some(SpaceDocumentSummary {
                        id: DocumentId(doc.id),
                        doc_type: DocumentKind::from_wire(&doc.doc_type),
                        engine: doc.engine,
                        title: doc_title,
                        url: doc
                            .url
                            .as_deref()
                            .and_then(|u| resolve_same_origin_url(u, endpoint.as_str())),
                        preview_url: doc
                            .preview
                            .as_ref()
                            .and_then(|p| resolve_same_origin_url(&p.url, endpoint.as_str())),
                        can_read: doc.can.read,
                        can_edit: doc.can.edit,
                        updated_at_ms: parse_rfc3339_ms(doc.updated_at.as_deref()).unwrap_or(0),
                    });
                }
                WirePostContent::PollContent {
                    question,
                    status,
                    deadline,
                    total_votes,
                    my_votes,
                    settings,
                    options,
                } => {
                    // Server poll settings schema (`attribute_type_settings` `core/poll_option`)
                    // defines integer `min` (default 1, >= 1) and `max` (default 1, 0 = unlimited).
                    let min_choices = settings
                        .as_ref()
                        .and_then(|s| s.get("min"))
                        .and_then(Value::as_u64)
                        .and_then(|v| u32::try_from(v).ok())
                        .unwrap_or(1)
                        .max(1);
                    let max_choices = settings
                        .as_ref()
                        .and_then(|s| s.get("max"))
                        .and_then(Value::as_u64)
                        .and_then(|v| u32::try_from(v).ok())
                        .unwrap_or(1);
                    let allows_multiple = max_choices == 0 || max_choices > 1;
                    let results_visibility = PollResultsVisibility::from_wire(
                        settings
                            .as_ref()
                            .and_then(|s| s.get("results_visibility"))
                            .and_then(Value::as_str),
                    );
                    poll = Some(PollContentView {
                        question,
                        status: if status.eq_ignore_ascii_case("CLOSED") {
                            PollStatus::Closed
                        } else {
                            PollStatus::Open
                        },
                        deadline_ms: parse_rfc3339_ms(deadline.as_deref()),
                        options: options
                            .into_iter()
                            .map(|o| PollOptionItem {
                                id: o.id,
                                value: o.value,
                                sort_order: o.sort_order,
                                votes: o.votes.and_then(|v| u32::try_from(v).ok()),
                                percentage: o.percentage.and_then(|v| u32::try_from(v).ok()),
                                mine: o.mine,
                            })
                            .collect(),
                        total_votes: total_votes.and_then(|v| u32::try_from(v).ok()),
                        my_votes,
                        allows_multiple,
                        min_choices,
                        max_choices,
                        results_visibility,
                    });
                }
                WirePostContent::EventContent {
                    starts_at,
                    ends_at,
                    starts_on,
                    ends_on,
                    all_day,
                    timezone,
                    location,
                    event_type,
                } => {
                    event = Some(EventContentView {
                        starts_at,
                        ends_at,
                        starts_on,
                        ends_on,
                        all_day,
                        timezone,
                        location,
                        event_type,
                    });
                }
                WirePostContent::LinkContent { link: wire_link } => {
                    if let Some(safe_url) = validate_post_link_url(&wire_link.uri, endpoint) {
                        link = Some(LinkContentView {
                            url: safe_url,
                            title: wire_link.title,
                            description: wire_link.description,
                        });
                    }
                }
                WirePostContent::GalleryContent { images } => {
                    gallery = images
                        .into_iter()
                        .filter_map(|img| {
                            let url = resolve_same_origin_url(&img.file.url, endpoint.as_str())?;
                            Some(GalleryImageView {
                                url,
                                mime: img.file.mime,
                                alt: img.alt,
                            })
                        })
                        .collect();
                }
                WirePostContent::ContributorsContent { contributors } => {
                    curated_contributors = contributors
                        .unwrap_or_default()
                        .into_iter()
                        .map(WireActor::into_summary)
                        .collect();
                }
                WirePostContent::SpacesContent { spaces } => {
                    curated_spaces = spaces
                        .into_iter()
                        .map(|s| s.into_domain(endpoint, None))
                        .collect();
                }
                WirePostContent::Other => {}
            }
        }

        let space_id = self.space.as_ref().map(|s| s.id);
        let space_title = self
            .space
            .and_then(|s| s.about)
            .and_then(|a| a.display_name)
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());

        let (stage_id, stage_name) = match self.stage {
            Some(st) => (Some(st.id), Some(st.name)),
            None => (None, None),
        };

        let room = self.room.map(|r| PostRoomRef {
            id: RoomId(r.id),
            kind: parse_room_kind(&r.kind),
            message_count: u32::try_from(r.message_count.max(0)).unwrap_or(0),
            last_message_at_ms: parse_rfc3339_ms(r.last_message_at.as_deref()),
            can_create_message: r.can.create_message,
            can_react: r.can.react,
        });

        let can = self
            .can
            .map(|c| PostCan {
                read: c.read,
                update: c.update,
                delete: c.delete,
                respond: c.respond,
                read_all_responses: c.read_all_responses,
                comment: c.comment,
                react: c.react,
                vote: c.vote,
                publish: c.publish,
            })
            .unwrap_or_default();

        let (reaction_total, my_reaction_emoji, reaction_emojis, allowed_reaction_emojis) =
            match self.reactions {
                Some(r) => (
                    u32::try_from(r.total.max(0)).unwrap_or(0),
                    r.my_reaction_emoji,
                    r.emojis,
                    r.allowed,
                ),
                None => (0, None, Vec::new(), Vec::new()),
            };

        PostItem {
            id: self.id,
            space_id,
            space_title,
            parent_post_id: self.parent_post.map(|p| p.id),
            stage_id,
            stage_name,
            handle: self.handle,
            url: self
                .url
                .as_deref()
                .and_then(|u| resolve_same_origin_url(u, endpoint.as_str())),
            title,
            tagline,
            description,
            tags: self.tags,
            sort_order: self.sort_order,
            status: parse_post_status(&self.status),
            content_kind: PostContentKind::from_wire(&self.content_kind),
            response_kind: self.response_kind,
            response_count: u32::try_from(self.response_count.max(0)).unwrap_or(0),
            comments_enabled: self.comments_enabled,
            author: self.author.map(WireActor::into_summary),
            created_at_ms: parse_rfc3339_ms(self.created_at.as_deref()).unwrap_or(0),
            updated_at_ms: parse_rfc3339_ms(self.updated_at.as_deref()).unwrap_or(0),
            reaction_total,
            my_reaction_emoji,
            reaction_emojis,
            allowed_reaction_emojis,
            available_events: self.available_events,
            room,
            can,
            document,
            poll,
            event,
            link,
            gallery,
            curated_contributors,
            curated_spaces,
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct WireActivitySubject {
    id: Uuid,
    entity_type: String,
    about: Option<WireAbout>,
    document_about: Option<WireAbout>,
    doc_type: Option<String>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct WireActivity {
    id: Uuid,
    #[serde(rename = "type")]
    kind: String,
    actor: Option<WireActor>,
    subject: Option<WireActivitySubject>,
    space: Option<WireParentSpace>,
    created_at: Option<String>,
}

impl WireActivity {
    pub(crate) fn into_domain(self) -> SpaceActivityItem {
        let space_id = self.space.as_ref().map(|s| s.id);
        let space_title = self
            .space
            .and_then(|s| s.about)
            .and_then(|a| a.display_name)
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty());
        let (subject_id, subject_type, subject_doc_type, subject_title) = match self.subject {
            Some(subj) => {
                let title = subj
                    .document_about
                    .or(subj.about)
                    .and_then(|a| a.display_name)
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty());
                (
                    Some(subj.id),
                    Some(subj.entity_type),
                    subj.doc_type.as_deref().map(DocumentKind::from_wire),
                    title,
                )
            }
            None => (None, None, None, None),
        };
        SpaceActivityItem {
            id: self.id,
            kind: self.kind,
            actor: self.actor.map(WireActor::into_summary),
            space_id,
            space_title,
            subject_id,
            subject_type,
            subject_doc_type,
            subject_title,
            created_at_ms: parse_rfc3339_ms(self.created_at.as_deref()).unwrap_or(0),
        }
    }
}

impl AlkemioGraphqlClient {
    /// Lists all Spaces the current viewer is a member of (including subspaces), paginating
    /// until `hasNextPage == false`, and enriched with `viewer.recentSpaces` participation
    /// timestamps.
    ///
    /// Note: `server-go` preflight (`resolver/explorer_selection.go:192-197`) only permits
    /// `membership`, `includeChildren`, and `public` in `SpaceFilter` when `membership: true`,
    /// so we filter `SpaceKind::Space` client-side.
    pub async fn list_my_spaces(&self) -> DomainResult<Vec<SpaceSummary>> {
        let first_page_query = format!(
            "query NativeMySpaces($after: String) {{
                spaces(filter: {{ membership: true, includeChildren: true }}, order: PROMOTED_OLDEST, first: 500, after: $after) {{
                    edges {{ node {{ ...SpaceSummaryFields }} }}
                    pageInfo {{ endCursor hasNextPage }}
                }}
                viewer {{
                    recentSpaces(first: 20) {{
                        lastParticipatedAt
                        space {{ id }}
                    }}
                }}
            }} {SPACE_SUMMARY_FIELDS}"
        );
        let next_page_query = format!(
            "query NativeMySpacesPage($after: String) {{
                spaces(filter: {{ membership: true, includeChildren: true }}, order: PROMOTED_OLDEST, first: 500, after: $after) {{
                    edges {{ node {{ ...SpaceSummaryFields }} }}
                    pageInfo {{ endCursor hasNextPage }}
                }}
            }} {SPACE_SUMMARY_FIELDS}"
        );
        #[derive(Deserialize)]
        struct Edge {
            node: WireSpaceSummary,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Conn {
            #[serde(default)]
            edges: Vec<Edge>,
            #[serde(default)]
            page_info: Option<WirePageInfo>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct RecentEntry {
            last_participated_at: Option<String>,
            space: WireIdOnly,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct ViewerSlice {
            #[serde(default)]
            recent_spaces: Vec<RecentEntry>,
        }
        #[derive(Deserialize)]
        struct Data {
            spaces: Conn,
            viewer: Option<ViewerSlice>,
        }

        let mut all_nodes: Vec<WireSpaceSummary> = Vec::new();
        let mut recent_by_id: HashMap<Uuid, i64> = HashMap::new();
        let mut seen_cursors: HashSet<String> = HashSet::new();
        let mut after: Option<String> = None;
        let mut is_first = true;
        loop {
            let query = if is_first {
                &first_page_query
            } else {
                &next_page_query
            };
            let data: Data = self
                .execute_allow_partial_errors(query, json!({ "after": after }))
                .await?;
            if is_first && let Some(viewer) = data.viewer {
                for entry in viewer.recent_spaces {
                    if let Some(ts) = parse_rfc3339_ms(entry.last_participated_at.as_deref()) {
                        recent_by_id.insert(entry.space.id, ts);
                    }
                }
            }
            is_first = false;
            all_nodes.extend(data.spaces.edges.into_iter().map(|e| e.node));
            match data.spaces.page_info {
                Some(pi) if pi.has_next_page => {
                    let Some(cursor) = pi.end_cursor.filter(|c| !c.is_empty()) else {
                        break;
                    };
                    if !seen_cursors.insert(cursor.clone()) {
                        return Err(DomainError::Protocol(
                            "spaces pagination repeated an earlier cursor".into(),
                        ));
                    }
                    after = Some(cursor);
                }
                _ => break,
            }
        }
        Ok(all_nodes
            .into_iter()
            .filter_map(|node| {
                let ts = recent_by_id.get(&node.id).copied();
                let summary = node.into_domain(&self.endpoint, ts);
                (summary.kind == SpaceKind::Space).then_some(summary)
            })
            .collect())
    }

    /// Loads full Space orientation details (stages, subspaces, leads, external videoCallUrl,
    /// membership/wouldJoin consequences, capabilities, and Updates Matrix room).
    pub async fn get_space_detail(&self, space_id: Uuid) -> DomainResult<Option<SpaceDetail>> {
        let query = format!(
            "query NativeSpaceDetail($id: UUID!) {{
                node(id: $id) {{
                    __typename
                    ... on Space {{
                        ...SpaceSummaryFields
                        tags
                        videoCallUrl
                        applicationForm
                        stages {{ id name description sortOrder settings }}
                        subspaces(first: 60) {{ ...SpaceSummaryFields }}
                        leads {{ ...SpaceActorFields }}
                        host {{ ...SpaceActorFields }}
                        membership {{
                            status
                            roles
                            wouldJoin {{ displayName url }}
                            request {{ id availableEvents }}
                        }}
                        can {{ read update createPost createEvent createDocument invite readActivity join apply }}
                    }}
                }}
                subtree(root: $id, maxDepth: 1, types: [\"room\"], kinds: [\"updates\"], first: 5) {{
                    edges {{ node {{ id }} }}
                }}
            }} {SPACE_SUMMARY_FIELDS} {SPACE_ACTOR_FIELDS}"
        );
        #[derive(Deserialize)]
        #[serde(tag = "__typename")]
        enum SpaceNode {
            Space(Box<WireSpaceDetailNode>),
            #[serde(other)]
            Other,
        }
        #[derive(Deserialize)]
        struct RoomEdge {
            node: WireIdOnly,
        }
        #[derive(Deserialize)]
        struct RoomConn {
            #[serde(default)]
            edges: Vec<RoomEdge>,
        }
        #[derive(Deserialize)]
        struct Data {
            node: Option<SpaceNode>,
            subtree: Option<RoomConn>,
        }

        let data: Data = self
            .execute_allow_partial_errors(&query, json!({ "id": space_id }))
            .await?;
        let Some(SpaceNode::Space(wire)) = data.node else {
            return Ok(None);
        };
        let updates_room_id = data
            .subtree
            .and_then(|c| c.edges.into_iter().next())
            .map(|e| RoomId(e.node.id));

        let current_stage_id = wire.summary.current_stage.as_ref().map(|s| s.id);
        let description = wire
            .summary
            .about
            .as_ref()
            .and_then(|a| a.description.as_deref())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string);
        let summary = wire.summary.into_domain(&self.endpoint, None);
        let mut stages: Vec<SpaceStage> = wire
            .stages
            .unwrap_or_default()
            .into_iter()
            .map(|st| {
                // Stage settings schema (`core/stage`) uses `visible: boolean` (default true).
                let is_hidden = st
                    .settings
                    .as_ref()
                    .and_then(|s| s.get("visible"))
                    .and_then(Value::as_bool)
                    == Some(false);
                SpaceStage {
                    is_current: current_stage_id == Some(st.id),
                    id: st.id,
                    name: st.name,
                    description: st
                        .description
                        .map(|d| d.trim().to_string())
                        .filter(|d| !d.is_empty()),
                    sort_order: st.sort_order,
                    is_hidden,
                }
            })
            .collect();
        stages.sort_by_key(|s| s.sort_order);

        let subspaces = wire
            .subspaces
            .unwrap_or_default()
            .into_iter()
            .map(|s| s.into_domain(&self.endpoint, None))
            .collect();
        let leads = wire
            .leads
            .unwrap_or_default()
            .into_iter()
            .map(WireActor::into_summary)
            .collect();
        let host = wire.host.map(WireActor::into_summary);
        let video_call_url = wire
            .video_call_url
            .as_deref()
            .and_then(|u| validate_external_or_same_origin_https_url(u, &self.endpoint));
        let membership = wire
            .membership
            .map(|m| SpaceMembershipSummary {
                status: parse_membership_status(m.status.as_deref()),
                roles: m.roles,
                request_id: m.request.as_ref().map(|r| r.id),
                request_available_events: m.request.map(|r| r.available_events).unwrap_or_default(),
                would_join: m
                    .would_join
                    .into_iter()
                    .map(|j| JoiningSpacePreview {
                        display_name: j.display_name,
                        url: resolve_same_origin_url(&j.url, self.endpoint.as_str())
                            .unwrap_or(j.url),
                    })
                    .collect(),
            })
            .unwrap_or_default();
        let can = wire
            .can
            .map(|c| SpaceCan {
                read: c.read,
                update: c.update,
                create_post: c.create_post,
                create_event: c.create_event,
                create_document: c.create_document,
                invite: c.invite,
                read_activity: c.read_activity,
                join: c.join,
                apply: c.apply,
            })
            .unwrap_or_default();

        let application_form = wire
            .application_form
            .as_ref()
            .and_then(parse_application_form);

        Ok(Some(SpaceDetail {
            summary,
            description,
            tags: wire.tags,
            stages,
            current_stage_id,
            subspaces,
            leads,
            host,
            video_call_url,
            updates_room_id,
            membership,
            can,
            application_form,
        }))
    }

    /// Fetches ordered Posts for a Space (optionally filtered by Stage and `contentKind`s).
    pub async fn list_space_posts(
        &self,
        space_id: Uuid,
        stage_id: Option<Uuid>,
        kinds: Option<&[String]>,
        order: PostOrder,
        first: u32,
        after: Option<&str>,
    ) -> DomainResult<PostPage> {
        let query = format!(
            "query NativeSpacePosts($space: UUID!, $stage: UUID, $kinds: [String!], $order: PostOrder!, $first: Int!, $after: String) {{
                spacePosts(space: $space, stage: $stage, kinds: $kinds, order: $order, first: $first, after: $after) {{
                    edges {{ node {{ ...PostItemFields }} }}
                    pageInfo {{ endCursor hasNextPage }}
                }}
            }} {SPACE_ACTOR_FIELDS} {SPACE_SUMMARY_FIELDS} {POST_ITEM_FIELDS}"
        );
        #[derive(Deserialize)]
        struct Edge {
            node: WirePost,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Conn {
            #[serde(default)]
            edges: Vec<Edge>,
            page_info: WirePageInfo,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Data {
            space_posts: Conn,
        }

        let data: Data = self
            .execute(
                &query,
                json!({
                    "space": space_id,
                    "stage": stage_id,
                    "kinds": kinds,
                    "order": post_order_wire(order),
                    "first": first.clamp(1, 100),
                    "after": after,
                }),
            )
            .await?;

        Ok(PostPage {
            items: data
                .space_posts
                .edges
                .into_iter()
                .map(|e| e.node.into_domain(&self.endpoint))
                .collect(),
            end_cursor: data.space_posts.page_info.end_cursor,
            has_next_page: data.space_posts.page_info.has_next_page,
        })
    }

    /// Loads a single Post (or Forum post / structured Response) by UUID.
    pub async fn get_post_detail(&self, post_id: Uuid) -> DomainResult<Option<PostItem>> {
        let query = format!(
            "query NativePostDetail($id: UUID!) {{
                post(id: $id) {{ ...PostItemFields }}
            }} {SPACE_ACTOR_FIELDS} {SPACE_SUMMARY_FIELDS} {POST_ITEM_FIELDS}"
        );
        #[derive(Deserialize)]
        struct Data {
            post: Option<WirePost>,
        }
        let data: Data = self.execute(&query, json!({ "id": post_id })).await?;
        Ok(data.post.map(|p| p.into_domain(&self.endpoint)))
    }

    /// Loads paginated structured Responses under a Callout / Post (`Post.responses`).
    pub async fn list_post_responses(
        &self,
        post_id: Uuid,
        mine_only: bool,
        order: PostOrder,
        first: u32,
        after: Option<&str>,
    ) -> DomainResult<PostPage> {
        let query = format!(
            "query NativePostResponses($id: UUID!, $mine: Boolean!, $order: PostOrder!, $first: Int!, $after: String) {{
                post(id: $id) {{
                    responses(mine: $mine, order: $order, first: $first, after: $after) {{
                        edges {{ node {{ ...PostItemFields }} }}
                        pageInfo {{ endCursor hasNextPage }}
                    }}
                }}
            }} {SPACE_ACTOR_FIELDS} {SPACE_SUMMARY_FIELDS} {POST_ITEM_FIELDS}"
        );
        #[derive(Deserialize)]
        struct Edge {
            node: WirePost,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Conn {
            #[serde(default)]
            edges: Vec<Edge>,
            page_info: WirePageInfo,
        }
        #[derive(Deserialize)]
        struct PostSlice {
            responses: Conn,
        }
        #[derive(Deserialize)]
        struct Data {
            post: Option<PostSlice>,
        }

        let data: Data = self
            .execute(
                &query,
                json!({
                    "id": post_id,
                    "mine": mine_only,
                    "order": post_order_wire(order),
                    "first": first.clamp(1, 100),
                    "after": after,
                }),
            )
            .await?;

        match data.post {
            Some(p) => Ok(PostPage {
                items: p
                    .responses
                    .edges
                    .into_iter()
                    .map(|e| e.node.into_domain(&self.endpoint))
                    .collect(),
                end_cursor: p.responses.page_info.end_cursor,
                has_next_page: p.responses.page_info.has_next_page,
            }),
            None => Ok(PostPage {
                items: Vec::new(),
                end_cursor: None,
                has_next_page: false,
            }),
        }
    }

    /// Submits a Poll vote (`Mutation.vote(post, options)`) and returns the refreshed Post.
    pub async fn vote_poll(&self, post_id: Uuid, option_ids: &[Uuid]) -> DomainResult<PostItem> {
        let query = format!(
            "mutation NativeVotePoll($post: UUID!, $options: [UUID!]!) {{
                vote(post: $post, options: $options) {{ ...PostItemFields }}
            }} {SPACE_ACTOR_FIELDS} {SPACE_SUMMARY_FIELDS} {POST_ITEM_FIELDS}"
        );
        #[derive(Deserialize)]
        struct Data {
            vote: WirePost,
        }
        let data: Data = self
            .execute(&query, json!({ "post": post_id, "options": option_ids }))
            .await?;
        Ok(data.vote.into_domain(&self.endpoint))
    }

    /// Fetches cross-device personal activity (`activity(mine: true)`) or Space-scoped activity
    /// (`spaceActivity(space)`).
    pub async fn list_activity(
        &self,
        space_id: Option<Uuid>,
        mine_only: bool,
        first: u32,
        after: Option<&str>,
    ) -> DomainResult<SpaceActivityPage> {
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct WireSubject {
            id: Uuid,
            entity_type: String,
            about: Option<WireAbout>,
            document_about: Option<WireAbout>,
            doc_type: Option<String>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct WireActivity {
            id: Uuid,
            #[serde(rename = "type")]
            kind: String,
            actor: Option<WireActor>,
            subject: Option<WireSubject>,
            space: Option<WireParentSpace>,
            created_at: Option<String>,
        }
        #[derive(Deserialize)]
        struct Edge {
            node: WireActivity,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Conn {
            #[serde(default)]
            edges: Vec<Edge>,
            page_info: WirePageInfo,
        }

        let conn = if let Some(sid) = space_id {
            let query = format!(
                "query NativeSpaceActivity($space: UUID!, $first: Int!, $after: String) {{
                    spaceActivity(space: $space, first: $first, after: $after) {{
                        edges {{
                            node {{
                                id type createdAt
                                actor {{ ...SpaceActorFields }}
                                space {{ id about {{ displayName }} }}
                                subject {{
                                    id entityType
                                    ... on Post {{ about {{ displayName }} }}
                                    ... on Space {{ about {{ displayName }} }}
                                    ... on Document {{ docType documentAbout: about {{ displayName }} }}
                                }}
                            }}
                        }}
                        pageInfo {{ endCursor hasNextPage }}
                    }}
                }} {SPACE_ACTOR_FIELDS}"
            );
            #[derive(Deserialize)]
            #[serde(rename_all = "camelCase")]
            struct Data {
                space_activity: Conn,
            }
            let data: Data = self
                .execute(
                    &query,
                    json!({ "space": sid, "first": first.clamp(1, 100), "after": after }),
                )
                .await?;
            data.space_activity
        } else {
            let query = format!(
                "query NativePersonalActivity($mine: Boolean, $first: Int!, $after: String) {{
                    activity(mine: $mine, first: $first, after: $after) {{
                        edges {{
                            node {{
                                id type createdAt
                                actor {{ ...SpaceActorFields }}
                                space {{ id about {{ displayName }} }}
                                subject {{
                                    id entityType
                                    ... on Post {{ about {{ displayName }} }}
                                    ... on Space {{ about {{ displayName }} }}
                                    ... on Document {{ docType documentAbout: about {{ displayName }} }}
                                }}
                            }}
                        }}
                        pageInfo {{ endCursor hasNextPage }}
                    }}
                }} {SPACE_ACTOR_FIELDS}"
            );
            #[derive(Deserialize)]
            struct Data {
                activity: Conn,
            }
            let data: Data = self
                .execute(
                    &query,
                    json!({ "mine": mine_only, "first": first.clamp(1, 100), "after": after }),
                )
                .await?;
            data.activity
        };

        let items = conn
            .edges
            .into_iter()
            .map(|e| {
                let n = e.node;
                let space_id = n.space.as_ref().map(|s| s.id);
                let space_title = n
                    .space
                    .and_then(|s| s.about)
                    .and_then(|a| a.display_name)
                    .map(|s| s.trim().to_string())
                    .filter(|s| !s.is_empty());
                let (subject_id, subject_type, subject_doc_type, subject_title) = match n.subject {
                    Some(sub) => (
                        Some(sub.id),
                        Some(sub.entity_type),
                        sub.doc_type.as_deref().map(DocumentKind::from_wire),
                        sub.about
                            .or(sub.document_about)
                            .and_then(|a| a.display_name)
                            .map(|s| s.trim().to_string())
                            .filter(|s| !s.is_empty()),
                    ),
                    None => (None, None, None, None),
                };
                SpaceActivityItem {
                    id: n.id,
                    kind: n.kind,
                    actor: n.actor.map(WireActor::into_summary),
                    space_id,
                    space_title,
                    subject_id,
                    subject_type,
                    subject_doc_type,
                    subject_title,
                    created_at_ms: parse_rfc3339_ms(n.created_at.as_deref()).unwrap_or(0),
                }
            })
            .collect();

        Ok(SpaceActivityPage {
            items,
            end_cursor: conn.page_info.end_cursor,
            has_next_page: conn.page_info.has_next_page,
        })
    }

    /// Lists readable members of a Space (`members(resource, terms, first, after)`).
    pub async fn list_space_members(
        &self,
        space_id: Uuid,
        terms: Option<&str>,
        first: u32,
        after: Option<&str>,
    ) -> DomainResult<SpaceMemberPage> {
        let query = format!(
            "query NativeSpaceMembers($resource: UUID!, $terms: String, $first: Int!, $after: String) {{
                members(resource: $resource, terms: $terms, first: $first, after: $after) {{
                    edges {{
                        node {{
                            id roles joinedAt
                            actor {{ ...SpaceActorFields }}
                        }}
                    }}
                    pageInfo {{ endCursor hasNextPage }}
                }}
            }} {SPACE_ACTOR_FIELDS}"
        );
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct WireMember {
            id: Uuid,
            #[serde(default)]
            roles: Vec<String>,
            joined_at: Option<String>,
            actor: WireActor,
        }
        #[derive(Deserialize)]
        struct Edge {
            node: WireMember,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Conn {
            #[serde(default)]
            edges: Vec<Edge>,
            page_info: WirePageInfo,
        }
        #[derive(Deserialize)]
        struct Data {
            members: Conn,
        }

        let data: Data = self
            .execute(
                &query,
                json!({
                    "resource": space_id,
                    "terms": terms.map(str::trim).filter(|s| !s.is_empty()),
                    "first": first.clamp(1, 200),
                    "after": after,
                }),
            )
            .await?;

        Ok(SpaceMemberPage {
            items: data
                .members
                .edges
                .into_iter()
                .map(|e| SpaceMemberItem {
                    id: e.node.id,
                    actor: e.node.actor.into_summary(),
                    roles: e.node.roles,
                    joined_at_ms: parse_rfc3339_ms(e.node.joined_at.as_deref()),
                })
                .collect(),
            end_cursor: data.members.page_info.end_cursor,
            has_next_page: data.members.page_info.has_next_page,
        })
    }

    /// Joins an open Space (`Mutation.joinSpace(actor, space)`).
    pub async fn join_space(&self, actor_id: Uuid, space_id: Uuid) -> DomainResult<()> {
        #[derive(Deserialize)]
        struct Data {
            #[serde(rename = "joinSpace")]
            _join_space: Value,
        }
        let _: Data = self
            .execute(
                "mutation NativeJoinSpace($actor: UUID!, $space: UUID!) { joinSpace(actor: $actor, space: $space) { node { id } } }",
                json!({ "actor": actor_id, "space": space_id }),
            )
            .await?;
        Ok(())
    }

    /// Responds to a Space membership invitation/request (`Mutation.respondToRequest(id, event)`),
    /// e.g. `"ACCEPT"` or `"DECLINE"` / `"REJECT"`.
    pub async fn respond_to_membership_request(
        &self,
        request_id: Uuid,
        event: &str,
    ) -> DomainResult<()> {
        let trimmed = event.trim();
        if trimmed.is_empty() {
            return Err(DomainError::InvalidConfig(
                "membership response event cannot be empty".into(),
            ));
        }
        #[derive(Deserialize)]
        struct Data {
            #[serde(rename = "respondToRequest")]
            _respond: Value,
        }
        let _: Data = self
            .execute(
                "mutation NativeRespondToRequest($id: UUID!, $event: String!) { respondToRequest(id: $id, event: $event) { request { id state } } }",
                json!({ "id": request_id, "event": trimmed }),
            )
            .await?;
        Ok(())
    }

    /// Mints a Collabora Online WOPI session (`DocumentSessionKind::WOPI`) for an Office document
    /// (`OFFICE_TEXT`, `OFFICE_SHEET`, `OFFICE_SLIDES`, `OFFICE_DRAWING`) and strictly validates
    /// that `editorUrl` is an HTTPS (or loopback HTTP) URL (`ADR-0018`).
    pub async fn open_wopi_document(
        &self,
        document_id: DocumentId,
    ) -> DomainResult<WopiDocumentSession> {
        let meta_query = "query NativeWopiDocMeta($id: UUID!) {
            node(id: $id) {
                __typename
                ... on Document {
                    id docType engine
                    about { displayName }
                    can { read edit }
                }
            }
        }";
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct WireDocMeta {
            id: Uuid,
            doc_type: String,
            about: Option<WireAbout>,
            can: WireDocumentCanBrief,
        }
        #[derive(Deserialize)]
        #[serde(tag = "__typename")]
        enum DocNode {
            Document(WireDocMeta),
            #[serde(other)]
            Other,
        }
        #[derive(Deserialize)]
        struct MetaData {
            node: Option<DocNode>,
        }

        let meta_data: MetaData = self
            .execute(meta_query, json!({ "id": document_id.0 }))
            .await?;
        let Some(DocNode::Document(doc)) = meta_data.node else {
            return Err(DomainError::NotFound("document not found".into()));
        };
        if !doc.can.read {
            return Err(DomainError::Forbidden("document access denied".into()));
        }
        let doc_type = DocumentKind::from_wire(&doc.doc_type);
        if !doc_type.is_office_wopi() {
            return Err(DomainError::InvalidConfig(format!(
                "document {} ({}) is not a Collabora WOPI Office document",
                doc.id, doc.doc_type
            )));
        }
        let title = doc
            .about
            .and_then(|a| a.display_name)
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| "Document".to_string());

        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct WireSession {
            kind: String,
            editor_url: String,
            token: String,
            expires_at: String,
            edit_denied_reason: Option<String>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct OpenData {
            open_document: WireSession,
        }
        let open_data: OpenData = self
            .execute(
                "mutation NativeOpenWopiDocument($id: UUID!) {
                    openDocument(id: $id) { kind editorUrl token expiresAt editDeniedReason }
                }",
                json!({ "id": doc.id }),
            )
            .await?;

        let sess = open_data.open_document;
        if !sess.kind.eq_ignore_ascii_case("WOPI") {
            return Err(DomainError::Protocol(format!(
                "expected WOPI document session, received {}",
                sess.kind
            )));
        }
        let editor_url =
            validate_external_or_same_origin_https_url(&sess.editor_url, &self.endpoint)
                .ok_or_else(|| {
                    DomainError::Protocol("WOPI editorUrl failed HTTPS/loopback validation".into())
                })?;
        if sess.token.trim().is_empty() {
            return Err(DomainError::Protocol("WOPI session token is empty".into()));
        }
        let expires_at_ms = parse_rfc3339_ms(Some(&sess.expires_at)).ok_or_else(|| {
            DomainError::Protocol("WOPI session expiresAt is not a valid RFC3339 timestamp".into())
        })?;

        Ok(WopiDocumentSession {
            document_id: DocumentId(doc.id),
            doc_type,
            title,
            editor_url,
            token: sess.token,
            expires_at: sess.expires_at,
            expires_at_ms,
            can_edit: doc.can.edit && sess.edit_denied_reason.is_none(),
            edit_denied_reason: sess.edit_denied_reason,
        })
    }

    // =========================================================================
    // WP-M7-2: Spaces Phase 2 — Contribute, React, Search, Apply, Platform Forum
    // =========================================================================

    /// Validates a post/response draft against `server-go` creation rules without exposing
    /// internal blueprint JSON across crate boundaries.
    pub fn validate_post_draft(draft: &SpacePostDraft) -> DomainResult<()> {
        Self::build_post_blueprint(draft).map(|_| ())
    }

    /// Builds a `server-go`-validated v1 `CreatePostInput.blueprint` envelope matching
    /// `internal/app/content_create.go::postBlueprintEnvelope`.
    pub(crate) fn build_post_blueprint(draft: &SpacePostDraft) -> DomainResult<Value> {
        let title = draft.title.trim();
        if title.is_empty() {
            return Err(DomainError::InvalidConfig(
                "post title cannot be empty".into(),
            ));
        }

        let mut profile = serde_json::Map::new();
        profile.insert("display_name".into(), json!(title));
        if let Some(tagline) = draft
            .tagline
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            profile.insert("tagline".into(), json!(tagline));
        }
        if let Some(description) = draft
            .description
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            profile.insert("description".into(), json!(description));
        }

        let content_kind = match draft.kind {
            PostDraftKind::Text => "text",
            PostDraftKind::Link => "link",
            PostDraftKind::Memo
            | PostDraftKind::Whiteboard
            | PostDraftKind::OfficeText
            | PostDraftKind::OfficeSheet
            | PostDraftKind::OfficeSlides
            | PostDraftKind::OfficeDrawing => "document",
        };

        let mut data = serde_json::Map::new();
        data.insert("content_kind".into(), json!(content_kind));
        data.insert("settings".into(), json!({}));
        data.insert("response_policy".into(), json!({}));
        data.insert("comments_enabled".into(), json!(draft.comments_enabled));

        let mut nodes = vec![json!({
            "key": "post",
            "type": "post",
            "parent": null,
            "profile": Value::Object(profile),
            "attributes": [],
            "data": Value::Object(data),
        })];

        let mut links: Vec<Value> = Vec::new();
        if draft.kind == PostDraftKind::Link {
            let raw_url = draft
                .link_url
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .ok_or_else(|| {
                    DomainError::InvalidConfig("link post requires a valid URL".into())
                })?;
            let parsed = Url::parse(raw_url)
                .map_err(|_| DomainError::InvalidConfig("link post URL is invalid".into()))?;
            if !matches!(parsed.scheme(), "https" | "http")
                || !parsed.username().is_empty()
                || parsed.password().is_some()
            {
                return Err(DomainError::InvalidConfig(
                    "link post URL must be an uncredentialed http(s) URL".into(),
                ));
            }
            let mut link_obj = serde_json::Map::new();
            link_obj.insert("owner".into(), json!("post"));
            link_obj.insert("role".into(), json!("item"));
            link_obj.insert("uri".into(), json!(parsed.as_str()));
            link_obj.insert("title".into(), json!(title));
            if let Some(desc) = draft
                .description
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
            {
                link_obj.insert("description".into(), json!(desc));
            }
            links.push(Value::Object(link_obj));
        } else if let Some((doc_type, engine)) = match draft.kind {
            PostDraftKind::Memo => Some(("richtext", "yjs")),
            PostDraftKind::Whiteboard => Some(("excalidraw", "yjs")),
            PostDraftKind::OfficeText => Some(("office_text", "wopi")),
            PostDraftKind::OfficeSheet => Some(("office_sheet", "wopi")),
            PostDraftKind::OfficeSlides => Some(("office_slides", "wopi")),
            PostDraftKind::OfficeDrawing => Some(("office_drawing", "wopi")),
            PostDraftKind::Text | PostDraftKind::Link => None,
        } {
            nodes.push(json!({
                "key": "doc",
                "type": "document",
                "parent": "post",
                "profile": { "display_name": title },
                "attributes": [],
                "data": {
                    "doc_type": doc_type,
                    "engine": engine,
                    "role": "content",
                    "has_content": false,
                }
            }));
        }

        Ok(json!({
            "v": 1,
            "root": "post",
            "nodes": nodes,
            "choiceSets": [],
            "labels": [],
            "references": [],
            "links": links,
            "defaults": [],
            "files": [],
            "assets": {},
            "artifacts": {},
            "bindings": { "assets": {}, "documents": {} },
        }))
    }

    /// Creates a new Space Post, structured Response, or Forum discussion (`Mutation.createPost`).
    /// Never automatically retried on error — callers invoke this strictly on explicit publish.
    pub async fn create_post(&self, draft: &SpacePostDraft) -> DomainResult<CreatedPostResult> {
        let blueprint = Self::build_post_blueprint(draft)?;
        let query = format!(
            "mutation NativeCreatePost($input: CreatePostInput!) {{
                createPost(input: $input) {{
                    node {{
                        __typename
                        ... on Post {{ ...PostItemFields }}
                    }}
                    omissions {{ path code }}
                }}
            }} {SPACE_ACTOR_FIELDS} {SPACE_SUMMARY_FIELDS} {POST_ITEM_FIELDS}"
        );
        #[derive(Deserialize)]
        #[serde(tag = "__typename")]
        enum CreatedNode {
            Post(Box<WirePost>),
            #[serde(other)]
            Other,
        }
        #[derive(Deserialize)]
        struct WireOmission {
            path: String,
            code: String,
        }
        #[derive(Deserialize)]
        struct WireBlueprintResult {
            node: CreatedNode,
            #[serde(default)]
            omissions: Vec<WireOmission>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Data {
            create_post: WireBlueprintResult,
        }

        let mut input = serde_json::Map::new();
        input.insert("parent".into(), json!(draft.parent_id));
        if let Some(stage_id) = draft.stage_id {
            input.insert("stage".into(), json!(stage_id));
        }
        input.insert("blueprint".into(), blueprint);
        input.insert("publish".into(), json!(draft.publish_immediately));
        input.insert("notify".into(), json!(draft.notify_members));

        let data: Data = self
            .execute(&query, json!({ "input": Value::Object(input) }))
            .await?;

        let CreatedNode::Post(wire_post) = data.create_post.node else {
            return Err(DomainError::Protocol(
                "createPost did not return a Post node".into(),
            ));
        };
        let post = wire_post.into_domain(&self.endpoint);
        let created_document_id = post.document.as_ref().map(|d| d.id);
        let omissions = data
            .create_post
            .omissions
            .into_iter()
            .map(|o| format!("{}: {}", o.code, o.path))
            .collect();
        Ok(CreatedPostResult {
            post,
            created_document_id,
            omissions,
        })
    }

    /// Creates a standalone Document (Memo with optional `initialMarkdown`, Whiteboard, or blank
    /// Collabora Office document) under a Space or Post (`Mutation.createDocument`).
    pub async fn create_standalone_document(
        &self,
        req: &CreateStandaloneDocumentRequest,
    ) -> DomainResult<SpaceDocumentSummary> {
        let name = req.display_name.trim();
        if name.is_empty() {
            return Err(DomainError::InvalidConfig(
                "document name cannot be empty".into(),
            ));
        }
        let doc_type_wire = match req.doc_type {
            DocumentKind::Memo => "RICHTEXT",
            DocumentKind::Whiteboard => "EXCALIDRAW",
            DocumentKind::OfficeText => "OFFICE_TEXT",
            DocumentKind::OfficeSheet => "OFFICE_SHEET",
            DocumentKind::OfficeSlides => "OFFICE_SLIDES",
            DocumentKind::OfficeDrawing => "OFFICE_DRAWING",
            DocumentKind::Pdf | DocumentKind::Other => {
                return Err(DomainError::InvalidConfig(
                    "cannot create an empty PDF or unknown document kind".into(),
                ));
            }
        };
        let query = "mutation NativeCreateDocument($input: CreateDocumentInput!) {
            createDocument(input: $input) {
                node {
                    __typename
                    ... on Document {
                        id docType engine url updatedAt
                        about { displayName }
                        preview { url }
                        can { read edit }
                    }
                }
                omissions { path code }
            }
        }";
        #[derive(Deserialize)]
        #[serde(tag = "__typename")]
        enum DocNode {
            Document(Box<WireSpaceDocument>),
            #[serde(other)]
            Other,
        }
        #[derive(Deserialize)]
        struct WireResult {
            node: DocNode,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Data {
            create_document: WireResult,
        }

        let mut input = serde_json::Map::new();
        input.insert("parent".into(), json!(req.parent_id));
        input.insert("displayName".into(), json!(name));
        input.insert("docType".into(), json!(doc_type_wire));
        input.insert("role".into(), json!("STANDALONE"));
        if req.doc_type == DocumentKind::Memo
            && let Some(md) = req
                .initial_markdown
                .as_deref()
                .filter(|s| !s.trim().is_empty())
        {
            input.insert("initialMarkdown".into(), json!(md));
        }

        let data: Data = self
            .execute(query, json!({ "input": Value::Object(input) }))
            .await?;
        let DocNode::Document(doc) = data.create_document.node else {
            return Err(DomainError::Protocol(
                "createDocument did not return a Document node".into(),
            ));
        };
        let title = doc
            .about
            .and_then(|a| a.display_name)
            .map(|s| s.trim().to_string())
            .filter(|s| !s.is_empty())
            .unwrap_or_else(|| name.to_string());
        Ok(SpaceDocumentSummary {
            id: DocumentId(doc.id),
            doc_type: DocumentKind::from_wire(&doc.doc_type),
            engine: doc.engine,
            title,
            url: doc
                .url
                .as_deref()
                .and_then(|u| resolve_same_origin_url(u, self.endpoint.as_str())),
            preview_url: doc
                .preview
                .as_ref()
                .and_then(|p| resolve_same_origin_url(&p.url, self.endpoint.as_str())),
            can_read: doc.can.read,
            can_edit: doc.can.edit,
            updated_at_ms: parse_rfc3339_ms(doc.updated_at.as_deref()).unwrap_or(0),
        })
    }

    /// Updates an existing Post/Response's title, tagline, description, tags, or comments setting
    /// (`Mutation.updatePost`).
    pub async fn update_post(&self, req: &UpdatePostRequest) -> DomainResult<PostItem> {
        let query = format!(
            "mutation NativeUpdatePost($id: UUID!, $about: UpdateAboutInput, $tags: [String!], $commentsEnabled: Boolean) {{
                updatePost(id: $id, about: $about, tags: $tags, commentsEnabled: $commentsEnabled) {{
                    node {{
                        __typename
                        ... on Post {{ ...PostItemFields }}
                    }}
                }}
            }} {SPACE_ACTOR_FIELDS} {SPACE_SUMMARY_FIELDS} {POST_ITEM_FIELDS}"
        );
        #[derive(Deserialize)]
        #[serde(tag = "__typename")]
        enum UpdatedNode {
            Post(Box<WirePost>),
            #[serde(other)]
            Other,
        }
        #[derive(Deserialize)]
        struct WireResult {
            node: UpdatedNode,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Data {
            update_post: WireResult,
        }

        let mut about = serde_json::Map::new();
        if let Some(dn) = req.display_name.as_deref().map(str::trim) {
            if dn.is_empty() {
                return Err(DomainError::InvalidConfig(
                    "post title cannot be empty".into(),
                ));
            }
            about.insert("displayName".into(), json!(dn));
        }
        if let Some(tl) = req.tagline.as_deref() {
            about.insert("tagline".into(), json!(tl.trim()));
        }
        if let Some(desc) = req.description.as_deref() {
            about.insert("description".into(), json!(desc.trim()));
        }

        let about_var = if about.is_empty() {
            Value::Null
        } else {
            Value::Object(about)
        };
        let data: Data = self
            .execute(
                &query,
                json!({
                    "id": req.post_id,
                    "about": about_var,
                    "tags": req.tags,
                    "commentsEnabled": req.comments_enabled,
                }),
            )
            .await?;
        let UpdatedNode::Post(wire) = data.update_post.node else {
            return Err(DomainError::Protocol(
                "updatePost did not return a Post node".into(),
            ));
        };
        Ok(wire.into_domain(&self.endpoint))
    }

    /// Deletes a Post or Response (`Mutation.deletePost`).
    pub async fn delete_post(&self, post_id: Uuid) -> DomainResult<Uuid> {
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct WireDelete {
            deleted_id: Uuid,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Data {
            delete_post: WireDelete,
        }
        let data: Data = self
            .execute(
                "mutation NativeDeletePost($id: UUID!) { deletePost(id: $id) { deletedId } }",
                json!({ "id": post_id }),
            )
            .await?;
        Ok(data.delete_post.deleted_id)
    }

    /// Transitions a Post lifecycle status using one of `Post.availableEvents`
    /// (`Mutation.setPostStatus`).
    pub async fn set_post_status(
        &self,
        post_id: Uuid,
        event: &str,
        notify: Option<bool>,
    ) -> DomainResult<PostItem> {
        let trimmed = event.trim();
        if trimmed.is_empty() {
            return Err(DomainError::InvalidConfig(
                "post status event cannot be empty".into(),
            ));
        }
        let query = format!(
            "mutation NativeSetPostStatus($id: UUID!, $event: String!, $notify: Boolean) {{
                setPostStatus(id: $id, event: $event, notify: $notify) {{ ...PostItemFields }}
            }} {SPACE_ACTOR_FIELDS} {SPACE_SUMMARY_FIELDS} {POST_ITEM_FIELDS}"
        );
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct Data {
            set_post_status: WirePost,
        }
        let data: Data = self
            .execute(
                &query,
                json!({ "id": post_id, "event": trimmed, "notify": notify }),
            )
            .await?;
        Ok(data.set_post_status.into_domain(&self.endpoint))
    }

    /// Sets or clears (`emoji: None`) the viewer's reaction on a Post/Response (`Mutation.react`).
    pub async fn react_to_post(
        &self,
        post_id: Uuid,
        emoji: Option<&str>,
    ) -> DomainResult<PostReactionSummary> {
        let normalized = emoji.map(str::trim).filter(|s| !s.is_empty());
        let query = "mutation NativeReactToPost($post: UUID!, $emoji: String) {
            react(post: $post, emoji: $emoji) {
                id
                reactions { total emojis myReactionEmoji allowed }
            }
        }";
        #[derive(Deserialize)]
        struct WireReactedPost {
            id: Uuid,
            reactions: WireReactionsSummary,
        }
        #[derive(Deserialize)]
        struct Data {
            react: WireReactedPost,
        }
        let data: Data = self
            .execute(query, json!({ "post": post_id, "emoji": normalized }))
            .await?;
        Ok(PostReactionSummary {
            post_id: data.react.id,
            total: u32::try_from(data.react.reactions.total.max(0)).unwrap_or(0),
            emojis: data.react.reactions.emojis,
            my_reaction_emoji: data.react.reactions.my_reaction_emoji,
            allowed: data.react.reactions.allowed,
        })
    }

    /// Executes server-backed scoped search across Spaces, Posts, Documents, and Actors
    /// (`Query.search` in `search.graphql`).
    pub async fn search_alkemio(
        &self,
        query_input: &AlkemioSearchQuery,
    ) -> DomainResult<Vec<AlkemioSearchBucket>> {
        let terms: Vec<String> = query_input
            .terms
            .iter()
            .map(|t| t.trim().to_string())
            .filter(|t| !t.is_empty())
            .collect();
        if terms.is_empty() {
            return Ok(Vec::new());
        }
        // Mirror `server-go` `internal/app/search.go`: at most 5 terms, each <= 128 chars.
        if terms.len() > 5 {
            return Err(DomainError::InvalidConfig(
                "search accepts at most 5 terms".into(),
            ));
        }
        if terms.iter().any(|t| t.chars().count() > 128) {
            return Err(DomainError::InvalidConfig(
                "each search term must be at most 128 characters".into(),
            ));
        }
        let gql = "query NativeSearch($input: SearchInput!) {
            search(input: $input) {
                category
                total
                cursor
                hits {
                    score
                    matched
                    snippet
                    room { id }
                    space { id about { displayName } }
                    parentPost { id about { displayName } }
                    node {
                        id
                        entityType
                        ... on Space { url about { displayName } }
                        ... on Post { url about { displayName } }
                        ... on Document { docType url documentAbout: about { displayName } }
                        ... on Actor { actorAbout: about { displayName } }
                    }
                }
            }
        }";
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct WireSearchNode {
            id: Uuid,
            entity_type: String,
            url: Option<String>,
            about: Option<WireAbout>,
            document_about: Option<WireAbout>,
            actor_about: Option<WireAbout>,
            doc_type: Option<String>,
        }
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct WireSearchHit {
            #[serde(default)]
            score: f64,
            #[serde(default)]
            matched: Vec<String>,
            snippet: Option<String>,
            room: Option<WireIdOnly>,
            space: Option<WireParentSpace>,
            parent_post: Option<WireParentSpace>,
            node: Option<WireSearchNode>,
        }
        #[derive(Deserialize)]
        struct WireSearchBucket {
            category: String,
            total: Option<i64>,
            cursor: Option<String>,
            #[serde(default)]
            hits: Vec<WireSearchHit>,
        }
        #[derive(Deserialize)]
        struct Data {
            #[serde(default)]
            search: Vec<WireSearchBucket>,
        }

        let mut input = serde_json::Map::new();
        input.insert("terms".into(), json!(terms));
        if let Some(scope) = query_input.scope_id {
            input.insert("scope".into(), json!(scope));
        }
        if let Some(stage) = query_input.stage_id {
            input.insert("stage".into(), json!(stage));
        }
        // Validate, normalize, and deduplicate search categories against the 5 seeded `server-go`
        // categories (`SPACES`, `COLLABORATION_TOOLS`, `FRAMINGS`, `CONTRIBUTIONS`, `CONTRIBUTORS`)
        // so unknown or duplicate values are rejected cleanly and the `size` budget is exact.
        const VALID_SEARCH_CATEGORIES: &[&str] = &[
            "SPACES",
            "COLLABORATION_TOOLS",
            "FRAMINGS",
            "CONTRIBUTIONS",
            "CONTRIBUTORS",
        ];
        let mut categories: Vec<String> = Vec::new();
        for raw in &query_input.categories {
            let normalized = raw.trim().to_ascii_uppercase();
            if normalized.is_empty() {
                continue;
            }
            if !VALID_SEARCH_CATEGORIES.contains(&normalized.as_str()) {
                return Err(DomainError::InvalidConfig(format!(
                    "unknown search category `{normalized}`; expected one of: {}",
                    VALID_SEARCH_CATEGORIES.join(", ")
                )));
            }
            if !categories.contains(&normalized) {
                categories.push(normalized);
            }
        }
        if !categories.is_empty() {
            input.insert("categories".into(), json!(categories));
        }
        if !query_input.types.is_empty() {
            let wire_types: Vec<&str> = query_input.types.iter().map(|t| t.to_wire()).collect();
            input.insert("types".into(), json!(wire_types));
        }
        // `server-go` (`internal/app/search.go:24,245`) enforces `size * categories <= 40` with
        // 5 seeded categories when `categories` is omitted (server default `size` is 4).
        // Omit `size` when unset (`0`) so the server applies its canonical default, and cap
        // explicit sizes to the server's budget for the requested category count.
        if query_input.size > 0 {
            let cat_count = if categories.is_empty() {
                5u32
            } else {
                u32::try_from(categories.len()).unwrap_or(5).max(1)
            };
            let max_size = (40 / cat_count).max(1);
            input.insert("size".into(), json!(query_input.size.clamp(1, max_size)));
        }
        if let Some(raw_cursors) = query_input
            .cursors_json
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            let parsed_cursors: Value = serde_json::from_str(raw_cursors).map_err(|e| {
                DomainError::InvalidConfig(format!("invalid search cursors JSON: {e}"))
            })?;
            input.insert("cursors".into(), parsed_cursors);
        }

        let data: Data = self
            .execute(gql, json!({ "input": Value::Object(input) }))
            .await?;

        let buckets = data
            .search
            .into_iter()
            .map(|b| {
                let hits = b
                    .hits
                    .into_iter()
                    .filter_map(|h| {
                        let node = h.node?;
                        let title = node
                            .document_about
                            .or(node.about)
                            .or(node.actor_about)
                            .and_then(|a| a.display_name)
                            .map(|s| s.trim().to_string())
                            .filter(|s| !s.is_empty())
                            .unwrap_or_else(|| node.entity_type.clone());
                        let url = node
                            .url
                            .as_deref()
                            .and_then(|u| resolve_same_origin_url(u, self.endpoint.as_str()));
                        let score_millis =
                            (h.score.clamp(0.0, 1_000_000.0) * 1000.0).round() as u32;
                        let space_id = h.space.as_ref().map(|s| s.id);
                        let space_title = h
                            .space
                            .and_then(|s| s.about)
                            .and_then(|a| a.display_name)
                            .map(|s| s.trim().to_string())
                            .filter(|s| !s.is_empty());
                        let parent_post_id = h.parent_post.as_ref().map(|p| p.id);
                        let parent_post_title = h
                            .parent_post
                            .and_then(|p| p.about)
                            .and_then(|a| a.display_name)
                            .map(|s| s.trim().to_string())
                            .filter(|s| !s.is_empty());
                        Some(AlkemioSearchHit {
                            id: node.id,
                            entity_type: node.entity_type,
                            title,
                            snippet: h
                                .snippet
                                .map(|s| s.trim().to_string())
                                .filter(|s| !s.is_empty()),
                            url,
                            score_millis,
                            matched_fields: h.matched,
                            space_id,
                            space_title,
                            parent_post_id,
                            parent_post_title,
                            document_kind: node.doc_type.as_deref().map(DocumentKind::from_wire),
                            room_id: h.room.map(|r| RoomId(r.id)),
                        })
                    })
                    .collect();
                AlkemioSearchBucket {
                    category: b.category,
                    total: b.total.and_then(|v| u32::try_from(v).ok()),
                    cursor: b.cursor,
                    hits,
                }
            })
            .collect();
        Ok(buckets)
    }

    /// Submits a Space membership application (`Mutation.apply(actor, target, answers)`).
    /// `answers` MUST be a JSON array matching `membership.graphql:51` and
    /// `internal/app/membership_apply.go` (`[{question, value, sort_order}]`).
    pub async fn apply_to_space(
        &self,
        actor_id: Uuid,
        space_id: Uuid,
        answers: &[SpaceApplicationAnswer],
    ) -> DomainResult<SpaceApplicationResult> {
        let answers_json: Vec<Value> = answers
            .iter()
            .map(|a| {
                json!({
                    "question": a.question,
                    "value": a.value,
                    "sort_order": a.sort_order,
                })
            })
            .collect();
        let query = "mutation NativeApplyToSpace($actor: UUID!, $target: UUID!, $answers: JSON!) {
            apply(actor: $actor, target: $target, answers: $answers) {
                request { id state }
                node {
                    __typename
                    ... on Space { id membership { status } }
                }
            }
        }";
        #[derive(Deserialize)]
        struct WireReq {
            id: Uuid,
        }
        #[derive(Deserialize)]
        struct WireMemberStatus {
            status: Option<String>,
        }
        #[derive(Deserialize)]
        #[serde(tag = "__typename")]
        enum AppliedNode {
            Space {
                membership: Option<WireMemberStatus>,
            },
            #[serde(other)]
            Other,
        }
        #[derive(Deserialize)]
        struct WireApply {
            request: Option<WireReq>,
            node: Option<AppliedNode>,
        }
        #[derive(Deserialize)]
        struct Data {
            apply: WireApply,
        }
        let data: Data = self
            .execute(
                query,
                json!({
                    "actor": actor_id,
                    "target": space_id,
                    "answers": answers_json,
                }),
            )
            .await?;
        let status = match data.apply.node {
            Some(AppliedNode::Space { membership }) => membership
                .and_then(|m| parse_membership_status(m.status.as_deref()))
                .unwrap_or(SpaceMembershipStatus::Applied),
            _ => SpaceMembershipStatus::Applied,
        };
        Ok(SpaceApplicationResult {
            space_id,
            status,
            request_id: data.apply.request.map(|r| r.id),
        })
    }

    /// Fetches platform singleton pointers (`Query.config.pointers` in `public.graphql`).
    pub async fn get_platform_config_pointers(&self) -> DomainResult<PlatformConfigPointers> {
        let query = "query NativePlatformConfigPointers {
            config {
                pointers {
                    forumSpace
                    releasesCategory
                    guidanceVirtualContributor
                }
            }
        }";
        #[derive(Deserialize)]
        #[serde(rename_all = "camelCase")]
        struct WirePointers {
            forum_space: Option<Uuid>,
            releases_category: Option<Uuid>,
            guidance_virtual_contributor: Option<Uuid>,
        }
        #[derive(Deserialize)]
        struct WireConfig {
            pointers: WirePointers,
        }
        #[derive(Deserialize)]
        struct Data {
            config: WireConfig,
        }
        let data: Data = self.execute(query, json!({})).await?;
        Ok(PlatformConfigPointers {
            forum_space_id: data.config.pointers.forum_space,
            releases_category_id: data.config.pointers.releases_category,
            guidance_virtual_contributor_id: data.config.pointers.guidance_virtual_contributor,
        })
    }

    /// Loads the platform Forum, its categories, and each readable category's discussions
    /// (`forums.graphql` `node(id: forumSpace)`).
    pub async fn get_forum(&self, forum_id: Uuid) -> DomainResult<Option<ForumView>> {
        let query = format!(
            "query NativeForum($id: UUID!) {{
                node(id: $id) {{
                    __typename
                    ... on Forum {{
                        id
                        can {{ privileges }}
                        categories {{
                            id
                            handle
                            archived
                            can {{ privileges }}
                            posts {{ ...PostItemFields }}
                        }}
                    }}
                }}
            }} {SPACE_ACTOR_FIELDS} {SPACE_SUMMARY_FIELDS} {POST_ITEM_FIELDS}"
        );
        #[derive(Deserialize)]
        struct WireForumCan {
            #[serde(default)]
            privileges: Vec<String>,
        }
        #[derive(Deserialize)]
        struct WireForumCategory {
            id: Uuid,
            handle: String,
            archived: Option<bool>,
            can: WireForumCan,
            posts: Option<Vec<WirePost>>,
        }
        #[derive(Deserialize)]
        struct WireForum {
            id: Uuid,
            can: WireForumCan,
            categories: Option<Vec<WireForumCategory>>,
        }
        #[derive(Deserialize)]
        #[serde(tag = "__typename")]
        enum ForumNode {
            Forum(WireForum),
            #[serde(other)]
            Other,
        }
        #[derive(Deserialize)]
        struct Data {
            node: Option<ForumNode>,
        }
        let data: Data = self.execute(&query, json!({ "id": forum_id })).await?;
        let Some(ForumNode::Forum(forum)) = data.node else {
            return Ok(None);
        };
        let can_read = forum
            .can
            .privileges
            .iter()
            .any(|p| p.eq_ignore_ascii_case("READ"))
            || forum.categories.is_some();
        let categories = forum
            .categories
            .unwrap_or_default()
            .into_iter()
            .map(|cat| {
                let can_create_post = cat.can.privileges.iter().any(|p| {
                    p.eq_ignore_ascii_case("CREATE_POST")
                        || p.eq_ignore_ascii_case("CONTRIBUTE")
                        || p.eq_ignore_ascii_case("CREATE")
                });
                let title = cat
                    .handle
                    .split(['-', '_'])
                    .filter(|seg| !seg.is_empty())
                    .map(|seg| {
                        let mut chars = seg.chars();
                        match chars.next() {
                            Some(first) => {
                                format!("{}{}", first.to_uppercase(), chars.as_str())
                            }
                            None => String::new(),
                        }
                    })
                    .collect::<Vec<_>>()
                    .join(" ");
                ForumCategoryView {
                    id: cat.id,
                    title: if title.is_empty() {
                        cat.handle.clone()
                    } else {
                        title
                    },
                    handle: cat.handle,
                    archived: cat.archived.unwrap_or(false),
                    can_create_post,
                    posts: cat
                        .posts
                        .unwrap_or_default()
                        .into_iter()
                        .map(|p| p.into_domain(&self.endpoint))
                        .collect(),
                }
            })
            .collect();
        Ok(Some(ForumView {
            id: forum.id,
            can_read,
            categories,
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use alkemio_auth::TokenProvider;
    use async_trait::async_trait;
    use std::sync::Arc;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::net::TcpListener;

    struct StaticToken(&'static str);

    #[async_trait]
    impl TokenProvider for StaticToken {
        async fn access_token(&self) -> DomainResult<String> {
            Ok(self.0.to_string())
        }
        async fn refresh_rejected(&self, _rejected: &str) -> DomainResult<String> {
            Ok(self.0.to_string())
        }
    }

    async fn spawn_gql_mock<F>(handler: F) -> Url
    where
        F: Fn(&str, &Value) -> (u16, Value) + Send + Sync + 'static,
    {
        let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        let handler = Arc::new(handler);
        tokio::spawn(async move {
            while let Ok((mut stream, _)) = listener.accept().await {
                let handler = handler.clone();
                tokio::spawn(async move {
                    let mut buf = vec![0u8; 65_536];
                    let n = stream.read(&mut buf).await.unwrap_or(0);
                    let raw = String::from_utf8_lossy(&buf[..n]);
                    let (headers, body) = raw.split_once("\r\n\r\n").unwrap_or((&raw, "{}"));
                    let auth = headers
                        .lines()
                        .find(|l| l.to_ascii_lowercase().starts_with("authorization:"))
                        .map(|l| l.split_once(':').map(|(_, v)| v.trim()).unwrap_or(""))
                        .unwrap_or("");
                    let json_body: Value = serde_json::from_str(body).unwrap_or(Value::Null);
                    let (status, resp_body) = handler(auth, &json_body);
                    let payload = serde_json::to_string(&resp_body).unwrap();
                    let resp = format!(
                        "HTTP/1.1 {status} OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{payload}",
                        payload.len()
                    );
                    let _ = stream.write_all(resp.as_bytes()).await;
                });
            }
        });
        Url::parse(&format!("http://{addr}/graphql")).unwrap()
    }

    #[tokio::test]
    async fn list_my_spaces_and_open_wopi_document_contract() {
        let space_id = Uuid::new_v4();
        let pack_id = Uuid::new_v4();
        let doc_id = Uuid::new_v4();
        let endpoint = spawn_gql_mock(move |auth, body| {
            assert_eq!(auth, "Bearer tok-spaces");
            let query = body["query"].as_str().unwrap_or_default();
            if query.contains("NativeMySpaces") {
                // Server preflight rejects `kind:` alongside `membership: true`.
                assert!(
                    !query.contains("kind: SPACE"),
                    "spaces(filter: membership: true) must never include kind:"
                );
                let after = body["variables"]["after"].as_str();
                if after.is_none() {
                    (
                        200,
                        json!({
                            "data": {
                                "spaces": {
                                    "edges": [{
                                        "node": {
                                            "id": space_id,
                                            "handle": "coastal-lab",
                                            "url": "/hub/coastal-lab",
                                            "kind": "SPACE",
                                            "status": "ACTIVE",
                                            "depth": 0,
                                            "audience": "REGISTERED",
                                            "memberCount": 42,
                                            "about": { "displayName": "Coastal Lab", "tagline": "Tidal resilience" },
                                            "parent": null,
                                            "currentStage": { "id": Uuid::new_v4(), "name": "Evaluate submissions" }
                                        }
                                    }],
                                    "pageInfo": { "endCursor": "c1", "hasNextPage": true }
                                },
                                "viewer": {
                                    "recentSpaces": [{
                                        "lastParticipatedAt": "2026-12-24T10:00:00Z",
                                        "space": { "id": space_id }
                                    }]
                                }
                            }
                        }),
                    )
                } else {
                    assert_eq!(after, Some("c1"));
                    (
                        200,
                        json!({
                            "data": {
                                "spaces": {
                                    "edges": [{
                                        "node": {
                                            "id": pack_id,
                                            "handle": "starter-pack",
                                            "url": "/pack/starter-pack",
                                            "kind": "PACK",
                                            "status": "ACTIVE",
                                            "depth": 0,
                                            "audience": "PUBLIC",
                                            "memberCount": 3,
                                            "about": { "displayName": "Starter Pack" },
                                            "parent": null,
                                            "currentStage": null
                                        }
                                    }],
                                    "pageInfo": { "endCursor": "c2", "hasNextPage": false }
                                }
                            }
                        }),
                    )
                }
            } else if query.contains("NativeWopiDocMeta") {
                (
                    200,
                    json!({
                        "data": {
                            "node": {
                                "__typename": "Document",
                                "id": doc_id,
                                "docType": "OFFICE_SHEET",
                                "engine": "wopi",
                                "about": { "displayName": "Budget 2027.xlsx" },
                                "can": { "read": true, "edit": true }
                            }
                        }
                    }),
                )
            } else if query.contains("NativeOpenWopiDocument") {
                (
                    200,
                    json!({
                        "data": {
                            "openDocument": {
                                "kind": "WOPI",
                                "editorUrl": "https://collabora.alkem.io/browser/dist/cool.html?WOPISrc=https://alkem.io/wopi/files/1",
                                "token": "wopi-secret-token",
                                "expiresAt": "2026-12-24T18:00:00Z",
                                "editDeniedReason": null
                            }
                        }
                    }),
                )
            } else {
                (400, json!({}))
            }
        })
        .await;

        let client = AlkemioGraphqlClient::new(
            reqwest::Client::new(),
            endpoint,
            Arc::new(StaticToken("tok-spaces")),
        );

        let spaces = client.list_my_spaces().await.unwrap();
        assert_eq!(spaces.len(), 1);
        assert_eq!(spaces[0].id, space_id);
        assert_eq!(spaces[0].display_name, "Coastal Lab");
        assert_eq!(spaces[0].member_count, Some(42));
        assert!(spaces[0].last_participated_at_ms.is_some());

        let wopi = client.open_wopi_document(DocumentId(doc_id)).await.unwrap();
        assert_eq!(wopi.doc_type, DocumentKind::OfficeSheet);
        assert_eq!(wopi.title, "Budget 2027.xlsx");
        assert!(wopi.can_edit);
        assert!(wopi.editor_url.starts_with("https://collabora.alkem.io/"));
        assert!(wopi.expires_at_ms > 0);
        // Debug output must redact both token and editor_url.
        let dbg = format!("{wopi:?}");
        assert!(!dbg.contains("wopi-secret-token"));
        assert!(!dbg.contains("collabora.alkem.io"));
    }

    #[tokio::test]
    async fn space_posts_poll_min_max_link_uri_and_activity_document_alias_contract() {
        let space_id = Uuid::new_v4();
        let poll_post_id = Uuid::new_v4();
        let link_post_id = Uuid::new_v4();
        let opt_a = Uuid::new_v4();
        let opt_b = Uuid::new_v4();
        let act_id = Uuid::new_v4();
        let doc_id = Uuid::new_v4();

        let endpoint = spawn_gql_mock(move |_auth, body| {
            let query = body["query"].as_str().unwrap_or_default();
            if query.contains("NativeSpacePosts") {
                assert!(
                    query.contains("link { uri title description }"),
                    "LinkContent must query Link.uri, not Link.url"
                );
                (
                    200,
                    json!({
                        "data": {
                            "spacePosts": {
                                "edges": [
                                    {
                                        "node": {
                                            "id": poll_post_id,
                                            "handle": "q4-poll",
                                            "url": "/hub/lab/posts/q4-poll",
                                            "sortOrder": 1,
                                            "status": "PUBLISHED",
                                            "contentKind": "poll",
                                            "responseCount": 0,
                                            "commentsEnabled": true,
                                            "tags": [],
                                            "createdAt": "2026-12-24T10:00:00Z",
                                            "updatedAt": "2026-12-24T10:00:00Z",
                                            "about": { "displayName": "Priorities Poll" },
                                            "can": { "read": true, "vote": true },
                                            "content": {
                                                "__typename": "PollContent",
                                                "question": "Pick two",
                                                "status": "OPEN",
                                                "totalVotes": 4,
                                                "myVotes": [opt_a],
                                                "settings": { "min": 2, "max": 3 },
                                                "options": [
                                                    { "id": opt_a, "value": "Option A", "sortOrder": 0, "votes": 2, "percentage": 50, "mine": true },
                                                    { "id": opt_b, "value": "Option B", "sortOrder": 1, "votes": 2, "percentage": 50, "mine": false }
                                                ]
                                            }
                                        }
                                    },
                                    {
                                        "node": {
                                            "id": link_post_id,
                                            "handle": "spec-link",
                                            "url": "/hub/lab/posts/spec-link",
                                            "sortOrder": 2,
                                            "status": "PUBLISHED",
                                            "contentKind": "cta",
                                            "responseCount": 0,
                                            "commentsEnabled": false,
                                            "tags": [],
                                            "createdAt": "2026-12-24T10:05:00Z",
                                            "updatedAt": "2026-12-24T10:05:00Z",
                                            "about": { "displayName": "External Link" },
                                            "can": { "read": true },
                                            "content": {
                                                "__typename": "LinkContent",
                                                "link": { "uri": "https://example.org/doc", "title": "Spec", "description": "Details" }
                                            }
                                        }
                                    }
                                ],
                                "pageInfo": { "endCursor": null, "hasNextPage": false }
                            }
                        }
                    }),
                )
            } else if query.contains("NativeSpaceActivity") {
                assert!(
                    query.contains("documentAbout: about"),
                    "Document.about must be aliased to avoid nullability conflict with Post/Space.about"
                );
                (
                    200,
                    json!({
                        "data": {
                            "spaceActivity": {
                                "edges": [{
                                    "node": {
                                        "id": act_id,
                                        "type": "document.updated",
                                        "createdAt": "2026-12-24T12:00:00Z",
                                        "space": { "id": space_id, "about": { "displayName": "Lab" } },
                                        "subject": {
                                            "id": doc_id,
                                            "entityType": "document",
                                            "docType": "OFFICE_SHEET",
                                            "documentAbout": { "displayName": "Budget.xlsx" }
                                        }
                                    }
                                }],
                                "pageInfo": { "endCursor": null, "hasNextPage": false }
                            }
                        }
                    }),
                )
            } else {
                (400, json!({}))
            }
        })
        .await;

        let client = AlkemioGraphqlClient::new(
            reqwest::Client::new(),
            endpoint,
            Arc::new(StaticToken("tok")),
        );

        let page = client
            .list_space_posts(space_id, None, None, PostOrder::Manual, 20, None)
            .await
            .unwrap();
        assert_eq!(page.items.len(), 2);
        let poll = page.items[0].poll.as_ref().expect("poll parsed");
        assert!(poll.allows_multiple);
        assert_eq!(poll.min_choices, 2);
        assert_eq!(poll.max_choices, 3);
        assert_eq!(poll.results_visibility, PollResultsVisibility::Visible);
        let link = page.items[1].link.as_ref().expect("link parsed");
        assert_eq!(link.url, "https://example.org/doc");

        let act = client
            .list_activity(Some(space_id), false, 20, None)
            .await
            .unwrap();
        assert_eq!(act.items.len(), 1);
        assert_eq!(act.items[0].subject_title.as_deref(), Some("Budget.xlsx"));
        assert_eq!(
            act.items[0].subject_doc_type,
            Some(DocumentKind::OfficeSheet)
        );
    }

    #[tokio::test]
    async fn open_wopi_document_rejects_unsafe_urls_and_non_office_docs() {
        let remote_ep = Url::parse("https://alkem.io/graphql").unwrap();
        assert!(
            validate_external_or_same_origin_https_url("javascript:alert(1)", &remote_ep).is_none()
        );
        assert!(
            validate_external_or_same_origin_https_url("file:///etc/passwd", &remote_ep).is_none()
        );
        assert!(
            validate_external_or_same_origin_https_url(
                "http://collabora.alkem.io/cool",
                &remote_ep
            )
            .is_none()
        );
        assert!(
            validate_external_or_same_origin_https_url("http://127.0.0.1:9980/cool", &remote_ep)
                .is_none()
        );
        assert!(
            validate_external_or_same_origin_https_url(
                "https://alkem.io@evil.example/cool",
                &remote_ep
            )
            .is_none()
        );
        assert!(
            validate_external_or_same_origin_https_url(
                "https://collabora.alkem.io/cool",
                &remote_ep
            )
            .is_some()
        );

        // Non-Office (RICHTEXT) document must fail BEFORE calling openDocument mutation.
        let doc_id = Uuid::new_v4();
        let endpoint = spawn_gql_mock(move |_auth, body| {
            let query = body["query"].as_str().unwrap_or_default();
            if query.contains("NativeWopiDocMeta") {
                (
                    200,
                    json!({
                        "data": {
                            "node": {
                                "__typename": "Document",
                                "id": doc_id,
                                "docType": "RICHTEXT",
                                "engine": "yjs",
                                "about": { "displayName": "Memo" },
                                "can": { "read": true, "edit": true }
                            }
                        }
                    }),
                )
            } else {
                panic!("openDocument must NOT be called for non-WOPI RICHTEXT document");
            }
        })
        .await;

        let client = AlkemioGraphqlClient::new(
            reqwest::Client::new(),
            endpoint,
            Arc::new(StaticToken("tok")),
        );
        let err = client
            .open_wopi_document(DocumentId(doc_id))
            .await
            .unwrap_err();
        assert!(matches!(err, DomainError::InvalidConfig(_)));
    }

    #[tokio::test]
    async fn list_my_spaces_paginates_past_20_pages_and_rejects_cursor_loops() {
        // 1) 25 sequential pages must all be fetched with zero silent truncation.
        let total_pages = 25usize;
        let endpoint = spawn_gql_mock(move |_auth, body| {
            let after = body["variables"]["after"].as_str();
            let page_idx: usize = after
                .and_then(|c| c.strip_prefix("p"))
                .and_then(|n| n.parse().ok())
                .unwrap_or(0);
            let next_idx = page_idx + 1;
            let has_next = next_idx < total_pages;
            (
                200,
                json!({
                    "data": {
                        "spaces": {
                            "edges": [{
                                "node": {
                                    "id": Uuid::new_v4(),
                                    "handle": format!("space-{page_idx}"),
                                    "url": format!("/hub/space-{page_idx}"),
                                    "kind": "SPACE",
                                    "status": "ACTIVE",
                                    "depth": 0,
                                    "about": { "displayName": format!("Space {page_idx}") }
                                }
                            }],
                            "pageInfo": {
                                "endCursor": has_next.then(|| format!("p{next_idx}")),
                                "hasNextPage": has_next
                            }
                        }
                    }
                }),
            )
        })
        .await;
        let client = AlkemioGraphqlClient::new(
            reqwest::Client::new(),
            endpoint,
            Arc::new(StaticToken("tok")),
        );
        let spaces = client.list_my_spaces().await.unwrap();
        assert_eq!(spaces.len(), total_pages);

        // 2) A server that cycles cursors (c1 -> c2 -> c1) must fail explicitly instead of looping.
        let loop_endpoint = spawn_gql_mock(move |_auth, body| {
            let next_cursor = match body["variables"]["after"].as_str() {
                None => "c1",
                Some("c1") => "c2",
                _ => "c1",
            };
            (
                200,
                json!({
                    "data": {
                        "spaces": {
                            "edges": [],
                            "pageInfo": { "endCursor": next_cursor, "hasNextPage": true }
                        }
                    }
                }),
            )
        })
        .await;
        let loop_client = AlkemioGraphqlClient::new(
            reqwest::Client::new(),
            loop_endpoint,
            Arc::new(StaticToken("tok")),
        );
        let err = loop_client.list_my_spaces().await.unwrap_err();
        assert!(matches!(err, DomainError::Protocol(_)));
    }

    #[tokio::test]
    async fn phase2_contribute_mutations_search_apply_and_forum_contract_roundtrip() {
        let space_id = Uuid::new_v4();
        let post_id = Uuid::new_v4();
        let doc_id = Uuid::new_v4();
        let forum_id = Uuid::new_v4();
        let cat_id = Uuid::new_v4();
        let req_id = Uuid::new_v4();
        let actor_id = Uuid::new_v4();

        let endpoint = spawn_gql_mock(move |auth, body| {
            assert_eq!(auth, "Bearer tok-p2");
            let q = body["query"].as_str().unwrap_or("");
            if q.contains("mutation NativeCreatePost") {
                let input = &body["variables"]["input"];
                assert_eq!(input["parent"], json!(space_id));
                assert_eq!(input["blueprint"]["v"], json!(1));
                assert_eq!(input["blueprint"]["root"], json!("post"));
                assert_eq!(input["blueprint"]["nodes"][0]["data"]["content_kind"], json!("document"));
                assert_eq!(input["blueprint"]["nodes"][1]["data"]["doc_type"], json!("richtext"));
                assert_eq!(input["blueprint"]["nodes"][1]["data"]["engine"], json!("yjs"));
                (
                    200,
                    json!({
                        "data": {
                            "createPost": {
                                "node": {
                                    "__typename": "Post",
                                    "id": post_id,
                                    "handle": "memo-post",
                                    "status": "PUBLISHED",
                                    "availableEvents": ["ARCHIVE"],
                                    "contentKind": "document",
                                    "responseCount": 0,
                                    "commentsEnabled": true,
                                    "about": { "displayName": "Flood Memo" },
                                    "reactions": { "total": 0, "emojis": [], "myReactionEmoji": null, "allowed": ["👍", "❤️"] },
                                    "can": { "read": true, "update": true, "delete": true, "respond": false, "readAllResponses": false, "comment": true, "react": true, "vote": false, "publish": true },
                                    "content": {
                                        "__typename": "DocumentContent",
                                        "document": {
                                            "id": doc_id,
                                            "docType": "RICHTEXT",
                                            "engine": "yjs",
                                            "about": { "displayName": "Flood Memo" },
                                            "can": { "read": true, "edit": true }
                                        }
                                    }
                                },
                                "omissions": []
                            }
                        }
                    }),
                )
            } else if q.contains("mutation NativeCreateDocument") {
                assert_eq!(body["variables"]["input"]["docType"], json!("RICHTEXT"));
                assert_eq!(body["variables"]["input"]["initialMarkdown"], json!("# Hello"));
                (
                    200,
                    json!({
                        "data": {
                            "createDocument": {
                                "node": {
                                    "__typename": "Document",
                                    "id": doc_id,
                                    "docType": "RICHTEXT",
                                    "engine": "yjs",
                                    "about": { "displayName": "Standalone Memo" },
                                    "can": { "read": true, "edit": true }
                                },
                                "omissions": []
                            }
                        }
                    }),
                )
            } else if q.contains("mutation NativeReactToPost") {
                assert_eq!(body["variables"]["post"], json!(post_id));
                assert_eq!(body["variables"]["emoji"], json!("👍"));
                (
                    200,
                    json!({
                        "data": {
                            "react": {
                                "id": post_id,
                                "reactions": { "total": 1, "emojis": ["👍"], "myReactionEmoji": "👍", "allowed": ["👍", "🔥"] }
                            }
                        }
                    }),
                )
            } else if q.contains("query NativeSearch") {
                assert_eq!(body["variables"]["input"]["scope"], json!(space_id));
                assert_eq!(body["variables"]["input"]["terms"], json!(["flood"]));
                (
                    200,
                    json!({
                        "data": {
                            "search": [{
                                "category": "FRAMINGS",
                                "total": 1,
                                "cursor": "cur-1",
                                "hits": [{
                                    "score": 0.912,
                                    "matched": ["displayName"],
                                    "snippet": "Coastal flood mitigation",
                                    "space": { "id": space_id, "about": { "displayName": "Coastal" } },
                                    "node": { "id": post_id, "entityType": "post", "url": "/coastal/posts/flood", "about": { "displayName": "Flood Memo" } }
                                }]
                            }]
                        }
                    }),
                )
            } else if q.contains("mutation NativeApplyToSpace") {
                assert_eq!(body["variables"]["actor"], json!(actor_id));
                assert_eq!(body["variables"]["target"], json!(space_id));
                assert!(body["variables"]["answers"].is_array());
                (
                    200,
                    json!({
                        "data": {
                            "apply": {
                                "request": { "id": req_id, "state": "NEW" },
                                "node": { "__typename": "Space", "id": space_id, "membership": { "status": "APPLIED" } }
                            }
                        }
                    }),
                )
            } else if q.contains("query NativePlatformConfigPointers") {
                (
                    200,
                    json!({
                        "data": {
                            "config": {
                                "pointers": {
                                    "forumSpace": forum_id,
                                    "releasesCategory": cat_id,
                                    "guidanceVirtualContributor": null
                                }
                            }
                        }
                    }),
                )
            } else if q.contains("query NativeForum") {
                (
                    200,
                    json!({
                        "data": {
                            "node": {
                                "__typename": "Forum",
                                "id": forum_id,
                                "can": { "privileges": ["READ"] },
                                "categories": [{
                                    "id": cat_id,
                                    "handle": "release-notes",
                                    "archived": false,
                                    "can": { "privileges": ["READ", "CREATE_POST"] },
                                    "posts": [{
                                        "id": post_id,
                                        "handle": "v1",
                                        "status": "PUBLISHED",
                                        "contentKind": "text",
                                        "responseCount": 0,
                                        "commentsEnabled": true,
                                        "about": { "displayName": "Welcome Discussion" }
                                    }]
                                }]
                            }
                        }
                    }),
                )
            } else if q.contains("mutation NativeDeletePost") {
                (200, json!({ "data": { "deletePost": { "deletedId": post_id } } }))
            } else {
                panic!("unexpected query: {q}");
            }
        })
        .await;

        let client = AlkemioGraphqlClient::new(
            reqwest::Client::new(),
            endpoint,
            Arc::new(StaticToken("tok-p2")),
        );

        // Verify link blueprint uses declared role `"item"` and rejects credentialed URLs.
        let bad_link = SpacePostDraft {
            kind: PostDraftKind::Link,
            title: "Bad".into(),
            link_url: Some("https://user:pass@example.org".into()),
            ..SpacePostDraft::default()
        };
        assert!(AlkemioGraphqlClient::build_post_blueprint(&bad_link).is_err());

        let good_link = SpacePostDraft {
            kind: PostDraftKind::Link,
            title: "Report".into(),
            link_url: Some("https://example.org/report".into()),
            ..SpacePostDraft::default()
        };
        let link_bp = AlkemioGraphqlClient::build_post_blueprint(&good_link).unwrap();
        assert_eq!(link_bp["links"][0]["role"], json!("item"));
        assert_eq!(
            link_bp["links"][0]["uri"],
            json!("https://example.org/report")
        );

        let memo_draft = SpacePostDraft {
            id: Uuid::new_v4(),
            space_id,
            parent_id: space_id,
            kind: PostDraftKind::Memo,
            title: "Flood Memo".into(),
            ..SpacePostDraft::default()
        };
        let created = client.create_post(&memo_draft).await.unwrap();
        assert_eq!(created.post.id, post_id);
        assert_eq!(created.created_document_id, Some(DocumentId(doc_id)));
        assert_eq!(created.post.allowed_reaction_emojis, vec!["👍", "❤️"]);

        let standalone = client
            .create_standalone_document(&CreateStandaloneDocumentRequest {
                parent_id: space_id,
                display_name: "Standalone Memo".into(),
                doc_type: DocumentKind::Memo,
                initial_markdown: Some("# Hello".into()),
            })
            .await
            .unwrap();
        assert_eq!(standalone.id, DocumentId(doc_id));

        let reacted = client.react_to_post(post_id, Some("👍")).await.unwrap();
        assert_eq!(reacted.total, 1);
        assert_eq!(reacted.my_reaction_emoji.as_deref(), Some("👍"));

        let buckets = client
            .search_alkemio(&AlkemioSearchQuery {
                terms: vec!["flood".into()],
                scope_id: Some(space_id),
                size: 0,
                ..AlkemioSearchQuery::default()
            })
            .await
            .unwrap();
        assert_eq!(buckets.len(), 1);
        assert_eq!(buckets[0].hits[0].id, post_id);
        assert_eq!(buckets[0].hits[0].score_millis, 912);

        let applied = client
            .apply_to_space(
                actor_id,
                space_id,
                &[SpaceApplicationAnswer {
                    question: "Why would you like to join?".into(),
                    value: "Happy to contribute".into(),
                    sort_order: 0.0,
                }],
            )
            .await
            .unwrap();
        assert_eq!(applied.status, SpaceMembershipStatus::Applied);
        assert_eq!(applied.request_id, Some(req_id));

        let ptrs = client.get_platform_config_pointers().await.unwrap();
        assert_eq!(ptrs.forum_space_id, Some(forum_id));

        let forum = client.get_forum(forum_id).await.unwrap().unwrap();
        assert_eq!(forum.categories.len(), 1);
        assert_eq!(forum.categories[0].title, "Release Notes");
        assert!(forum.categories[0].can_create_post);
        assert_eq!(forum.categories[0].posts[0].title, "Welcome Discussion");

        assert_eq!(client.delete_post(post_id).await.unwrap(), post_id);
    }
}
