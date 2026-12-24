use serde::{Deserialize, Serialize};
use url::Url;
use uuid::Uuid;

use crate::{BadgeSummary, DocumentId, DocumentKind, RoomId, RoomKind};

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum SendKeyBehavior {
    #[default]
    Enter,
    ModifierEnter,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum AppearancePreference {
    #[default]
    System,
    Light,
    Dark,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum NotificationScope {
    #[default]
    AllMessages,
    MentionsAndPeople,
    Nothing,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum NotificationSound {
    #[default]
    Default,
    Pop,
    Bell,
    Soft,
    None,
}

impl NotificationSound {
    pub fn asset_key(self) -> Option<&'static str> {
        match self {
            Self::Default => Some("clarity-chime"),
            Self::Pop => Some("clarity-pop"),
            Self::Bell => Some("clarity-bell"),
            Self::Soft => Some("clarity-soft"),
            Self::None => None,
        }
    }
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
pub enum AppBadgeMode {
    #[default]
    UnreadMessages,
    UnreadChats,
    Off,
}

fn default_true() -> bool {
    true
}

/// Device-local messenger preferences persisted in `alkemio-store`.
/// Distinct from Alkemio web-client / server-wide account notification settings.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AppPreferences {
    #[serde(default)]
    pub send_key: SendKeyBehavior,
    #[serde(default = "default_true")]
    pub show_link_previews: bool,
    #[serde(default)]
    pub show_archived_chats: bool,
    #[serde(default)]
    pub appearance: AppearancePreference,
    #[serde(default = "default_true")]
    pub close_to_tray: bool,
    #[serde(default)]
    pub launch_at_login: bool,
    #[serde(default = "default_true")]
    pub send_read_receipts: bool,
    #[serde(default = "default_true")]
    pub send_typing_indicators: bool,
    #[serde(default = "default_true")]
    pub notifications_enabled: bool,
    #[serde(default)]
    pub notification_scope: NotificationScope,
    #[serde(default = "default_true")]
    pub show_message_preview: bool,
    #[serde(default = "default_true")]
    pub play_sound: bool,
    #[serde(default)]
    pub sound: NotificationSound,
    #[serde(default)]
    pub play_sound_in_open_chat: bool,
    #[serde(default = "default_true")]
    pub mute_sounds_in_call: bool,
    #[serde(default)]
    pub badge_mode: AppBadgeMode,
}

impl Default for AppPreferences {
    fn default() -> Self {
        Self {
            send_key: SendKeyBehavior::Enter,
            show_link_previews: true,
            show_archived_chats: false,
            appearance: AppearancePreference::System,
            close_to_tray: true,
            launch_at_login: false,
            send_read_receipts: true,
            send_typing_indicators: true,
            notifications_enabled: true,
            notification_scope: NotificationScope::AllMessages,
            show_message_preview: true,
            play_sound: true,
            sound: NotificationSound::Default,
            play_sound_in_open_chat: false,
            mute_sounds_in_call: true,
            badge_mode: AppBadgeMode::UnreadMessages,
        }
    }
}

/// Computes the exact numeric Dock/taskbar badge count for the user's chosen `AppBadgeMode`.
pub fn compute_effective_badge_count(summary: BadgeSummary, mode: AppBadgeMode) -> u32 {
    match mode {
        AppBadgeMode::UnreadMessages => summary.unread_messages,
        AppBadgeMode::UnreadChats => summary.unread_chats,
        AppBadgeMode::Off => 0,
    }
}

#[derive(Debug, Clone)]
pub struct NotificationPolicyInput<'a> {
    pub prefs: &'a AppPreferences,
    pub room_kind: RoomKind,
    pub room_title: &'a str,
    pub room_is_muted: bool,
    pub room_is_archived: bool,
    pub sender_name: &'a str,
    pub message_preview: &'a str,
    pub mentions_me: bool,
    pub is_self: bool,
    pub is_open_focused_room: bool,
    pub is_in_active_call: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NotificationDecision {
    pub show_banner: bool,
    pub play_sound: bool,
    pub sound: NotificationSound,
    pub banner_title: String,
    pub banner_body: String,
}

/// Pure, cross-platform desktop/mobile notification policy shared by macOS, Qt, iOS, and Android.
pub fn evaluate_message_notification(input: &NotificationPolicyInput<'_>) -> NotificationDecision {
    let silent = NotificationDecision {
        show_banner: false,
        play_sound: false,
        sound: NotificationSound::None,
        banner_title: String::new(),
        banner_body: String::new(),
    };

    if input.is_self || input.room_is_muted || input.room_is_archived {
        return silent;
    }

    let prefs = input.prefs;
    if !prefs.notifications_enabled || prefs.notification_scope == NotificationScope::Nothing {
        return silent;
    }

    let scope_matches = match prefs.notification_scope {
        NotificationScope::AllMessages => true,
        NotificationScope::MentionsAndPeople => {
            input.room_kind == RoomKind::Direct || input.mentions_me
        }
        NotificationScope::Nothing => false,
    };
    if !scope_matches {
        return silent;
    }

    let sound_allowed_by_call = !(input.is_in_active_call && prefs.mute_sounds_in_call);
    let sound_enabled =
        prefs.play_sound && prefs.sound != NotificationSound::None && sound_allowed_by_call;

    if input.is_open_focused_room {
        let play_open_sound = sound_enabled && prefs.play_sound_in_open_chat;
        return NotificationDecision {
            show_banner: false,
            play_sound: play_open_sound,
            sound: if play_open_sound {
                prefs.sound
            } else {
                NotificationSound::None
            },
            banner_title: String::new(),
            banner_body: String::new(),
        };
    }

    let trimmed_title = input.room_title.trim();
    let banner_title = if trimmed_title.is_empty() {
        "Alkemio".to_string()
    } else {
        trimmed_title.to_string()
    };

    let banner_body = if !prefs.show_message_preview {
        "New message".to_string()
    } else {
        let preview = input.message_preview.trim();
        let preview_or_fallback = if preview.is_empty() {
            "New message"
        } else {
            preview
        };
        if input.room_kind == RoomKind::Direct {
            preview_or_fallback.to_string()
        } else {
            let sender = input.sender_name.trim();
            if sender.is_empty() {
                preview_or_fallback.to_string()
            } else {
                format!("{sender}: {preview_or_fallback}")
            }
        }
    };

    NotificationDecision {
        show_banner: true,
        play_sound: sound_enabled,
        sound: if sound_enabled {
            prefs.sound
        } else {
            NotificationSound::None
        },
        banner_title,
        banner_body,
    }
}

/// Native Alkemio collaborative document (Memo or Whiteboard) resolved from a notification's
/// `payload.refs` (`Document` or `Post.content` `DocumentContent`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct NotificationDocumentTarget {
    pub id: DocumentId,
    pub kind: DocumentKind,
    pub title: String,
    pub url: Option<String>,
}

/// Non-chat Alkemio in-app notification item resolved from GraphQL `Notification.payload.refs`
/// (with any notification tied to a locally synced Matrix room deduplicated out).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AlkemioNotificationItem {
    pub id: Uuid,
    pub category: String,
    pub kind: String,
    pub title: String,
    pub body: String,
    pub actor_name: Option<String>,
    pub actor_avatar_mxc: Option<String>,
    pub actor_avatar_monogram: String,
    pub actor_avatar_color_index: u8,
    pub is_read: bool,
    pub created_at_ms: i64,
    /// Validated `https://` (or local `http://`) Alkemio web URL opened in the default browser.
    pub browser_url: Option<String>,
    /// Native Yjs Memo or Whiteboard target when this notification references a readable
    /// collaborative document (`engine == "yjs"`, `RICHTEXT` or `EXCALIDRAW`).
    #[serde(default)]
    pub document_target: Option<NotificationDocumentTarget>,
    /// Referenced Matrix room UUIDs (used to deduplicate notifications already shown in Chats).
    #[serde(default)]
    pub referenced_room_ids: Vec<RoomId>,
    /// Exact referenced Matrix message UUID (`payload.refs.messages`) for direct `/context/{eventId}`
    /// deep-linking without backfilling from the newest message (`ADR-0018`).
    #[serde(default)]
    pub target_message_id: Option<crate::MessageId>,
    /// Referenced Space UUID (`payload.refs.spaces`) for 1-tap breadcrumb/lens jump.
    #[serde(default)]
    pub target_space_id: Option<Uuid>,
    /// Referenced Post UUID (`payload.refs.posts`) for native Post/Response reader landing.
    #[serde(default)]
    pub target_post_id: Option<Uuid>,
    /// Referenced MembershipRequest UUID (`payload.refs.requests`) for inline accept/decline.
    #[serde(default)]
    pub target_request_id: Option<Uuid>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AlkemioNotificationsPage {
    pub items: Vec<AlkemioNotificationItem>,
    pub unread_count: u32,
    pub end_cursor: Option<String>,
    pub has_next_page: bool,
}

/// Unified push & deep-link routing target (`/?chat=<uuid>` -> in-app chat, other Alkemio paths -> browser).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum PushRouteTarget {
    OpenChat { room_id: RoomId },
    OpenExternalUrl { url: String },
    None,
}

fn is_loopback_host(url: &Url) -> bool {
    match url.host() {
        Some(url::Host::Domain(domain)) => domain.eq_ignore_ascii_case("localhost"),
        Some(url::Host::Ipv4(ip)) => ip.is_loopback(),
        Some(url::Host::Ipv6(ip)) => ip.is_loopback(),
        None => false,
    }
}

/// Validates and resolves `raw_url` strictly against `homeserver_url`:
/// - Rejects empty strings, protocol-relative URLs (`//evil.example/...`), and non-HTTP(S) schemes.
/// - Joins single-leading-slash relative paths (`/hub/...`, `/?chat=...`) onto `homeserver_url`.
/// - Requires exact same origin (`parsed.origin() == base.origin()`).
/// - Allows `http://` ONLY for loopback hosts (`localhost`, `127.0.0.1`, `::1`).
pub fn resolve_same_origin_url(raw_url: &str, homeserver_url: &str) -> Option<String> {
    let trimmed = raw_url.trim();
    if trimmed.is_empty() || trimmed.starts_with("//") {
        return None;
    }
    let base = Url::parse(homeserver_url.trim()).ok()?;
    let base_scheme_ok = match base.scheme() {
        "https" => true,
        "http" => is_loopback_host(&base),
        _ => false,
    };
    if !base_scheme_ok {
        return None;
    }

    let parsed = if trimmed.starts_with('/') {
        base.join(trimmed).ok()?
    } else {
        Url::parse(trimmed).ok()?
    };

    let parsed_scheme_ok = match parsed.scheme() {
        "https" => true,
        "http" => is_loopback_host(&parsed),
        _ => false,
    };
    if !parsed_scheme_ok || parsed.origin() != base.origin() {
        return None;
    }

    Some(parsed.to_string())
}

/// Routes a push notification or Alkemio link URL cleanly:
/// - `/?chat=<uuid>` (relative or same-origin on `homeserver_url`) -> `PushRouteTarget::OpenChat`
/// - Any other valid same-origin `https://` (or loopback `http://`) path on `homeserver_url`
///   -> `PushRouteTarget::OpenExternalUrl`
/// - Rejects cross-origin hosts, protocol-relative URLs, non-loopback `http://`, and non-HTTP(S) schemes.
pub fn classify_push_url(raw_url: &str, homeserver_url: &str) -> PushRouteTarget {
    let Some(resolved) = resolve_same_origin_url(raw_url, homeserver_url) else {
        return PushRouteTarget::None;
    };
    let Ok(parsed) = Url::parse(&resolved) else {
        return PushRouteTarget::None;
    };

    // Check `/?chat=<uuid>` query param first (canonical Alkemio push URL for chats).
    for (k, v) in parsed.query_pairs() {
        if k == "chat"
            && let Ok(uuid) = Uuid::parse_str(v.trim())
        {
            return PushRouteTarget::OpenChat {
                room_id: RoomId(uuid),
            };
        }
    }

    PushRouteTarget::OpenExternalUrl { url: resolved }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn notification_policy_honors_preview_scope_sound_and_in_call_mute() {
        let mut prefs = AppPreferences::default();

        // 1. Default: group message in background shows sender + preview + chime sound.
        let d = evaluate_message_notification(&NotificationPolicyInput {
            prefs: &prefs,
            room_kind: RoomKind::Group,
            room_title: "Product Design",
            room_is_muted: false,
            room_is_archived: false,
            sender_name: "Maya",
            message_preview: "Ship it!",
            mentions_me: false,
            is_self: false,
            is_open_focused_room: false,
            is_in_active_call: false,
        });
        assert!(d.show_banner);
        assert!(d.play_sound);
        assert_eq!(d.sound, NotificationSound::Default);
        assert_eq!(d.banner_title, "Product Design");
        assert_eq!(d.banner_body, "Maya: Ship it!");

        // 2. Preview off hides message text.
        prefs.show_message_preview = false;
        let d = evaluate_message_notification(&NotificationPolicyInput {
            prefs: &prefs,
            room_kind: RoomKind::Group,
            room_title: "Product Design",
            room_is_muted: false,
            room_is_archived: false,
            sender_name: "Maya",
            message_preview: "Secret text",
            mentions_me: false,
            is_self: false,
            is_open_focused_room: false,
            is_in_active_call: false,
        });
        assert!(d.show_banner);
        assert_eq!(d.banner_body, "New message");

        // 3. MentionsAndPeople suppresses unmentioned group chatter, allows DMs & mentions.
        prefs.notification_scope = NotificationScope::MentionsAndPeople;
        let suppressed = evaluate_message_notification(&NotificationPolicyInput {
            prefs: &prefs,
            room_kind: RoomKind::Group,
            room_title: "Product Design",
            room_is_muted: false,
            room_is_archived: false,
            sender_name: "Maya",
            message_preview: "Chatter",
            mentions_me: false,
            is_self: false,
            is_open_focused_room: false,
            is_in_active_call: false,
        });
        assert!(!suppressed.show_banner);
        assert!(!suppressed.play_sound);

        let dm_allowed = evaluate_message_notification(&NotificationPolicyInput {
            prefs: &prefs,
            room_kind: RoomKind::Direct,
            room_title: "Maya",
            room_is_muted: false,
            room_is_archived: false,
            sender_name: "Maya",
            message_preview: "Ping",
            mentions_me: false,
            is_self: false,
            is_open_focused_room: false,
            is_in_active_call: false,
        });
        assert!(dm_allowed.show_banner);

        // 4. Mute sounds while in a call silences sound while still allowing banner.
        let in_call = evaluate_message_notification(&NotificationPolicyInput {
            prefs: &prefs,
            room_kind: RoomKind::Direct,
            room_title: "Maya",
            room_is_muted: false,
            room_is_archived: false,
            sender_name: "Maya",
            message_preview: "Ping",
            mentions_me: false,
            is_self: false,
            is_open_focused_room: false,
            is_in_active_call: true,
        });
        assert!(in_call.show_banner);
        assert!(!in_call.play_sound);
        assert_eq!(in_call.sound, NotificationSound::None);

        // 5. Open focused chat suppresses banner and only plays sound if enabled.
        let open_silent = evaluate_message_notification(&NotificationPolicyInput {
            prefs: &prefs,
            room_kind: RoomKind::Direct,
            room_title: "Maya",
            room_is_muted: false,
            room_is_archived: false,
            sender_name: "Maya",
            message_preview: "Ping",
            mentions_me: false,
            is_self: false,
            is_open_focused_room: true,
            is_in_active_call: false,
        });
        assert!(!open_silent.show_banner);
        assert!(!open_silent.play_sound);
    }

    #[test]
    fn badge_mode_and_push_url_routing_work_deterministically() {
        let summary = BadgeSummary {
            unread_chats: 3,
            unread_messages: 11,
            mentions: 2,
        };
        assert_eq!(
            compute_effective_badge_count(summary, AppBadgeMode::UnreadMessages),
            11
        );
        assert_eq!(
            compute_effective_badge_count(summary, AppBadgeMode::UnreadChats),
            3
        );
        assert_eq!(compute_effective_badge_count(summary, AppBadgeMode::Off), 0);

        let room_uuid = Uuid::new_v4();
        assert_eq!(
            classify_push_url(&format!("/?chat={room_uuid}"), "https://alkem.io"),
            PushRouteTarget::OpenChat {
                room_id: RoomId(room_uuid)
            }
        );
        assert_eq!(
            classify_push_url("/hub/climate-lab/callout/123", "https://alkem.io"),
            PushRouteTarget::OpenExternalUrl {
                url: "https://alkem.io/hub/climate-lab/callout/123".into()
            }
        );
        assert_eq!(
            classify_push_url("javascript:alert(1)", "https://alkem.io"),
            PushRouteTarget::None
        );
        // Same-origin & security rejections:
        assert_eq!(
            classify_push_url(
                &format!("https://evil.example/?chat={room_uuid}"),
                "https://alkem.io"
            ),
            PushRouteTarget::None
        );
        assert_eq!(
            classify_push_url("https://evil.example/hub/x", "https://alkem.io"),
            PushRouteTarget::None
        );
        assert_eq!(
            classify_push_url("//evil.example/hub/x", "https://alkem.io"),
            PushRouteTarget::None
        );
        assert_eq!(
            classify_push_url("http://alkem.io/hub/x", "https://alkem.io"),
            PushRouteTarget::None
        );
        assert_eq!(
            classify_push_url("/hub/x", "http://alkem.io"),
            PushRouteTarget::None
        );
        // Loopback HTTP dev server is explicitly allowed when matching origin:
        assert_eq!(
            classify_push_url("/hub/dev-space", "http://127.0.0.1:8080"),
            PushRouteTarget::OpenExternalUrl {
                url: "http://127.0.0.1:8080/hub/dev-space".into()
            }
        );
        assert_eq!(
            classify_push_url("http://localhost:3000/hub/dev", "http://localhost:3000"),
            PushRouteTarget::OpenExternalUrl {
                url: "http://localhost:3000/hub/dev".into()
            }
        );
    }
}
