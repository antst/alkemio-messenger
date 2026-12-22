use alkemio_domain::{
    ActorId, CallSummary, MatrixIdCodec, MediaAttachment, Mentions, MessageBody, MessageContent,
    MessageId, ReactionGroup, ReplyPreview, RoomId, SendState, ThreadSummary, TimelineItem,
    compute_avatar_color_index, compute_avatar_monogram,
};
use serde_json::Value;

/// Translates a raw Matrix room event JSON object from `alkem-io/server-go`
/// (sync, `/messages`, `/threads`, `/relations`, `/search`) into an Alkemio `TimelineItem`.
pub fn decode_timeline_event(
    codec: &MatrixIdCodec,
    room_id: RoomId,
    my_actor_id: ActorId,
    ev: &Value,
) -> Option<TimelineItem> {
    let event_type = ev.get("type")?.as_str()?;
    // Only room messages and call notifications are standalone timeline items.
    // Non-message events (such as `m.reaction`, `m.room.member`, etc.) must return `None`
    // even when redacted so they never appear as phantom redacted bubbles or mask
    // redacted-reaction fallback reconciliation.
    if !matches!(
        event_type,
        "m.room.message"
            | "m.call.notify"
            | "org.matrix.msc4075.call.notify"
            | "org.matrix.msc4075.rtc.notification"
    ) {
        return None;
    }
    let event_id_str = ev.get("event_id")?.as_str()?;
    let sender_str = ev.get("sender")?.as_str()?;
    let ts_ms = ev.get("origin_server_ts")?.as_i64()?;

    let id = codec.parse_event(event_id_str).ok()?;
    let sender_id = codec.parse_user(sender_str).ok()?;

    let unsigned = ev.get("unsigned");
    let raw_content = ev.get("content").unwrap_or(&Value::Null);

    // Edit replacement events (`rel_type: "m.replace"`) are mutations of an existing message,
    // never standalone timeline rows; their target is refreshed via `unsigned.m.relations.m.replace`.
    if raw_content
        .get("m.relates_to")
        .and_then(|r| r.get("rel_type"))
        .and_then(Value::as_str)
        == Some("m.replace")
    {
        return None;
    }

    // Bundled latest edit (`unsigned.m.relations.m.replace`) produced by `server-go`.
    let bundled_replace = unsigned
        .and_then(|u| u.get("m.relations"))
        .and_then(|r| r.get("m.replace"))
        .and_then(|rep| rep.get("content"))
        .and_then(|c| c.get("m.new_content"));

    let is_edited = bundled_replace.is_some();
    let effective_content = bundled_replace.unwrap_or(raw_content);

    let is_redacted = unsigned.and_then(|u| u.get("redacted_because")).is_some()
        || (event_type == "m.room.message"
            && raw_content.as_object().is_some_and(|m| m.is_empty()));

    let content = if is_redacted {
        MessageContent::Redacted
    } else {
        match event_type {
            "m.room.message" => decode_room_message(codec, effective_content)?,
            "m.call.notify"
            | "org.matrix.msc4075.call.notify"
            | "org.matrix.msc4075.rtc.notification" => MessageContent::Call(CallSummary {
                call_id: raw_content
                    .get("call_id")
                    .and_then(Value::as_str)
                    .unwrap_or_default()
                    .to_string(),
                active_participants: vec![sender_id],
                is_video: raw_content
                    .get("m.call.intent")
                    .and_then(Value::as_str)
                    .and_then(|intent| {
                        if intent.eq_ignore_ascii_case("video")
                            || intent.eq_ignore_ascii_case("m.video")
                        {
                            Some(true)
                        } else if intent.eq_ignore_ascii_case("audio")
                            || intent.eq_ignore_ascii_case("m.audio")
                        {
                            Some(false)
                        } else {
                            None
                        }
                    }),
            }),
            _ => return None,
        }
    };

    let relates_to = raw_content.get("m.relates_to");
    let thread_root_id = relates_to
        .filter(|r| r.get("rel_type").and_then(Value::as_str) == Some("m.thread"))
        .and_then(|r| r.get("event_id").and_then(Value::as_str))
        .and_then(|raw| codec.parse_event(raw).ok());

    let reply_to = relates_to
        .and_then(|r| r.get("m.in_reply_to"))
        .and_then(|r| r.get("event_id").and_then(Value::as_str))
        .and_then(|raw| codec.parse_event(raw).ok())
        .map(|target_message_id| ReplyPreview {
            target_message_id,
            sender_id,
            sender_name: None,
            snippet: String::new(),
            quoted_excerpt: None,
        });

    let thread_summary = decode_thread_summary(codec, unsigned);
    let reactions = decode_reactions(codec, my_actor_id, unsigned);

    let sender_seed = sender_id.0.to_string();
    Some(TimelineItem {
        id,
        matrix_event_id: event_id_str.to_string(),
        room_id,
        sender_id,
        sender_name: None,
        sender_avatar_mxc: None,
        sender_avatar_monogram: compute_avatar_monogram(&sender_seed),
        sender_avatar_color_index: compute_avatar_color_index(&sender_seed),
        sender_is_virtual_contributor: false,
        timestamp_ms: ts_ms,
        content,
        is_edited,
        reply_to,
        thread_root_id,
        thread_summary,
        reactions,
        send_state: SendState::Sent,
        local_echo_id: None,
        server_ts_observed: true,
    })
}

fn decode_room_message(codec: &MatrixIdCodec, content: &Value) -> Option<MessageContent> {
    let msgtype = content.get("msgtype")?.as_str()?;
    let body = extract_body(codec, content);

    match msgtype {
        "m.text" | "m.notice" | "m.emote" => Some(MessageContent::Text(body)),
        "m.image" => Some(MessageContent::Image {
            caption: optional_caption(content, body),
            media: extract_media(content)?,
        }),
        "m.file" => Some(MessageContent::File {
            caption: optional_caption(content, body),
            media: extract_media(content)?,
        }),
        "m.audio" => Some(MessageContent::Audio {
            caption: optional_caption(content, body),
            media: extract_media(content)?,
            is_voice_note: content.get("org.matrix.msc3245.voice").is_some(),
        }),
        "m.video" => Some(MessageContent::Video {
            caption: optional_caption(content, body),
            media: extract_media(content)?,
        }),
        _ => None,
    }
}

fn extract_body(codec: &MatrixIdCodec, content: &Value) -> MessageBody {
    let plain = content
        .get("body")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_string();
    let html = content
        .get("formatted_body")
        .and_then(Value::as_str)
        .map(ToOwned::to_owned);

    let mentions = content
        .get("m.mentions")
        .map(|m| {
            let user_ids = m
                .get("user_ids")
                .and_then(Value::as_array)
                .map(|arr| {
                    arr.iter()
                        .filter_map(Value::as_str)
                        .filter_map(|s| codec.parse_user(s).ok())
                        .collect()
                })
                .unwrap_or_default();
            let room = m.get("room").and_then(Value::as_bool).unwrap_or(false);
            Mentions { user_ids, room }
        })
        .unwrap_or_default();

    MessageBody {
        plain,
        html,
        mentions,
    }
}

fn optional_caption(content: &Value, body: MessageBody) -> Option<MessageBody> {
    let explicit_filename = content.get("filename").and_then(Value::as_str);
    let has_rich_or_mentions =
        body.html.is_some() || !body.mentions.user_ids.is_empty() || body.mentions.room;
    if body.plain.is_empty() {
        return None;
    }
    match explicit_filename {
        Some(filename) => {
            if !has_rich_or_mentions && filename == body.plain.as_str() {
                None
            } else {
                Some(body)
            }
        }
        // Standard Matrix media events without an explicit `filename` key put the filename
        // directly in `body` (which `extract_media` already surfaces as `media.filename`).
        // Avoid duplicating that filename as a caption unless rich formatting or mentions exist.
        None => {
            if has_rich_or_mentions {
                Some(body)
            } else {
                None
            }
        }
    }
}

fn extract_media(content: &Value) -> Option<MediaAttachment> {
    let mxc_uri = content.get("url")?.as_str()?.to_string();
    let info = content.get("info");
    Some(MediaAttachment {
        mxc_uri,
        filename: content
            .get("filename")
            .or_else(|| content.get("body"))
            .and_then(Value::as_str)
            .map(ToOwned::to_owned),
        mime_type: info
            .and_then(|i| i.get("mimetype"))
            .and_then(Value::as_str)
            .map(ToOwned::to_owned),
        size_bytes: info.and_then(|i| i.get("size")).and_then(Value::as_u64),
        width: info
            .and_then(|i| i.get("w"))
            .and_then(Value::as_u64)
            .map(|v| v as u32),
        height: info
            .and_then(|i| i.get("h"))
            .and_then(Value::as_u64)
            .map(|v| v as u32),
        duration_ms: info.and_then(|i| i.get("duration")).and_then(Value::as_u64),
        thumbnail_mxc_uri: info
            .and_then(|i| i.get("thumbnail_url"))
            .and_then(Value::as_str)
            .map(ToOwned::to_owned),
    })
}

fn decode_thread_summary(codec: &MatrixIdCodec, unsigned: Option<&Value>) -> Option<ThreadSummary> {
    let thread = unsigned?.get("m.relations")?.get("m.thread")?;
    let reply_count = thread.get("count").and_then(Value::as_u64).unwrap_or(0) as u32;
    let latest = thread.get("latest_event");
    let latest_reply_id = latest
        .and_then(|e| e.get("event_id"))
        .and_then(Value::as_str)
        .and_then(|raw| codec.parse_event(raw).ok());
    let latest_reply_ts_ms = latest
        .and_then(|e| e.get("origin_server_ts"))
        .and_then(Value::as_i64);
    Some(ThreadSummary {
        reply_count,
        latest_reply_id,
        latest_reply_ts_ms,
        has_unread: false,
    })
}

fn decode_reactions(
    codec: &MatrixIdCodec,
    my_actor_id: ActorId,
    unsigned: Option<&Value>,
) -> Vec<ReactionGroup> {
    let Some(chunks) = unsigned
        .and_then(|u| u.get("m.relations"))
        .and_then(|r| r.get("m.annotation"))
        .and_then(|a| a.get("chunk"))
        .and_then(Value::as_array)
    else {
        return Vec::new();
    };

    chunks
        .iter()
        .filter_map(|chunk| {
            let key = chunk.get("key")?.as_str()?.to_string();
            let count = chunk.get("count")?.as_u64()? as u32;
            let my_id: Option<MessageId> = chunk
                .get("sender")
                .and_then(Value::as_str)
                .and_then(|s| codec.parse_user(s).ok())
                .filter(|&actor| actor == my_actor_id)
                .and_then(|_| chunk.get("event_id").and_then(Value::as_str))
                .and_then(|raw| codec.parse_event(raw).ok());
            Some(ReactionGroup {
                key,
                count,
                reacted_by_me: my_id.is_some(),
                my_reaction_event_id: my_id,
                preview_senders: Vec::new(),
            })
        })
        .collect()
}

/// Result of fetching a single room event via `/_matrix/client/v3/rooms/{room}/event/{id}`.
#[derive(Debug, Clone)]
pub struct FetchedEventInfo {
    pub item: Option<TimelineItem>,
    /// Raw `origin_server_ts` (ms) of the fetched event, preserved even for non-message
    /// timeline events (e.g. `m.reaction`) that intentionally decode to `item = None`.
    pub origin_server_ts: Option<i64>,
    pub parent_target: Option<MessageId>,
    /// True when the fetched event is a redacted `m.reaction` (which `alkem-io/server-go`
    /// renders with `content: {}` so `parent_target` cannot be recovered from the event body).
    pub is_redacted_reaction: bool,
    /// Event ID of the `m.replace` edit event whose content was applied to `item`, when known
    /// (from `unsigned.m.relations.m.replace.event_id` or `/relations/{id}/m.replace`).
    /// Used by `alkemio-store` to reject stale in-flight edit bodies if the edit was tombstoned.
    pub applied_edit_event_id: Option<MessageId>,
}

/// Returns true when `ev` is a redacted `m.reaction` (which `alkem-io/server-go` renders
/// with `content: {}` and `unsigned.redacted_because`).
pub fn is_redacted_reaction_event(ev: &Value) -> bool {
    ev.get("type").and_then(Value::as_str) == Some("m.reaction")
        && (ev
            .get("unsigned")
            .and_then(|u| u.get("redacted_because"))
            .is_some()
            || ev
                .get("content")
                .and_then(Value::as_object)
                .is_some_and(|m| m.is_empty()))
}

/// Decodes a raw event returned by `/event/{id}` into a `FetchedEventInfo`.
pub fn decode_fetched_event_info(
    codec: &MatrixIdCodec,
    room_id: RoomId,
    my_actor_id: ActorId,
    event_id: MessageId,
    raw: &Value,
) -> FetchedEventInfo {
    let item = decode_timeline_event(codec, room_id, my_actor_id, raw);
    let origin_server_ts = raw.get("origin_server_ts").and_then(Value::as_i64);
    let parent_target = extract_relation_parent_event(codec, raw).filter(|&p| p != event_id);
    let is_redacted_reaction = is_redacted_reaction_event(raw);
    let applied_edit_event_id = item
        .as_ref()
        .filter(|it| it.is_edited && it.content != MessageContent::Redacted)
        .and_then(|_| {
            raw.get("unsigned")?
                .get("m.relations")?
                .get("m.replace")?
                .get("event_id")?
                .as_str()
                .and_then(|s| codec.parse_event(s).ok())
        });
    FetchedEventInfo {
        item,
        origin_server_ts,
        parent_target,
        is_redacted_reaction,
        applied_edit_event_id,
    }
}

/// Extracts the target `MessageId` of a non-redacted `m.replace` edit event in a raw Matrix chunk
/// so `alkemio-core` can fetch the server's authoritative state via `GET /event/{id}` +
/// `GET /relations/{id}/m.replace` (`alkem-io/server-go`'s `/messages` calls `eventRender.record`
/// without bundling `m.replace`).
pub fn extract_edit_target_event(codec: &MatrixIdCodec, ev: &Value) -> Option<MessageId> {
    if ev.get("type")?.as_str()? != "m.room.message" {
        return None;
    }
    if ev
        .get("unsigned")
        .and_then(|u| u.get("redacted_because"))
        .is_some()
    {
        return None;
    }
    let relates = ev.get("content")?.get("m.relates_to")?;
    if relates.get("rel_type")?.as_str()? != "m.replace" {
        return None;
    }
    codec.parse_event(relates.get("event_id")?.as_str()?).ok()
}

/// Decodes a non-redacted `m.replace` relation event for `(target_id, expected_sender)` returned
/// by `GET /_matrix/client/v1/rooms/{room}/relations/{event}/m.replace`, returning
/// `(origin_server_ts, edit_event_id, MessageContent)`.
pub fn decode_replacement_relation_event(
    codec: &MatrixIdCodec,
    ev: &Value,
    target_id: MessageId,
    expected_sender: ActorId,
) -> Option<(i64, MessageId, MessageContent)> {
    if ev.get("type")?.as_str()? != "m.room.message" {
        return None;
    }
    if ev
        .get("unsigned")
        .and_then(|u| u.get("redacted_because"))
        .is_some()
    {
        return None;
    }
    let sender = codec.parse_user(ev.get("sender")?.as_str()?).ok()?;
    if sender != expected_sender {
        return None;
    }
    let edit_id = codec.parse_event(ev.get("event_id")?.as_str()?).ok()?;
    let ts_ms = ev.get("origin_server_ts")?.as_i64()?;
    let content = ev.get("content")?;
    let relates = content.get("m.relates_to")?;
    if relates.get("rel_type")?.as_str()? != "m.replace" {
        return None;
    }
    if codec.parse_event(relates.get("event_id")?.as_str()?).ok()? != target_id {
        return None;
    }
    let decoded = decode_room_message(codec, content.get("m.new_content")?)?;
    Some((ts_ms, edit_id, decoded))
}

/// Extracts `(relation_event_id, target_event_id, is_reaction)` for any relation event
/// (`m.replace`, `m.annotation`, `m.thread`) so the local store can remember both the parent
/// association AND whether the relation was a reaction before a future redaction strips
/// `content` to `{}`.
pub fn extract_relation_link(
    codec: &MatrixIdCodec,
    ev: &Value,
) -> Option<(MessageId, MessageId, bool)> {
    let rel_id = codec.parse_event(ev.get("event_id")?.as_str()?).ok()?;
    let target_id = extract_relation_parent_event(codec, ev)?;
    if rel_id == target_id {
        return None;
    }
    let is_reaction = ev.get("type").and_then(Value::as_str) == Some("m.reaction")
        || ev
            .get("content")
            .and_then(|c| c.get("m.relates_to"))
            .and_then(|r| r.get("rel_type"))
            .and_then(Value::as_str)
            == Some("m.annotation");
    Some((rel_id, target_id, is_reaction))
}

/// Extracts the redacted target `MessageId` from an explicit `m.room.redaction` event
/// (`redacts` or `content.redacts`).
pub fn extract_redaction_target_event(codec: &MatrixIdCodec, ev: &Value) -> Option<MessageId> {
    if ev.get("type")?.as_str()? != "m.room.redaction" {
        return None;
    }
    let target = ev
        .get("redacts")
        .or_else(|| ev.get("content").and_then(|c| c.get("redacts")))
        .and_then(Value::as_str)?;
    codec.parse_event(target).ok()
}

/// Extracts the target `MessageId` mutated by an incoming Matrix event:
/// - `m.room.redaction`: returns the redacted event ID (`redacts` or `content.redacts`).
/// - Relation events (`m.replace`, `m.annotation`, `m.thread`): returns `content.m.relates_to.event_id`.
pub fn extract_mutated_target_event(codec: &MatrixIdCodec, ev: &Value) -> Option<MessageId> {
    if let Some(target) = extract_redaction_target_event(codec, ev) {
        return Some(target);
    }
    extract_relation_parent_event(codec, ev)
}

/// Extracts the parent `MessageId` referenced by a relation event (`m.replace`, `m.annotation`,
/// `m.thread`).
pub fn extract_relation_parent_event(codec: &MatrixIdCodec, ev: &Value) -> Option<MessageId> {
    let relates = ev.get("content")?.get("m.relates_to")?;
    let rel_type = relates.get("rel_type")?.as_str()?;
    if matches!(rel_type, "m.replace" | "m.annotation" | "m.thread") {
        let target = relates.get("event_id")?.as_str()?;
        return codec.parse_event(target).ok();
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use uuid::Uuid;

    #[test]
    fn decodes_edited_threaded_message_with_reactions() {
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let sender = ActorId(Uuid::new_v4());
        let event_id = MessageId(Uuid::new_v4());
        let root_id = MessageId(Uuid::new_v4());

        let raw = json!({
            "type": "m.room.message",
            "event_id": codec.format_event(event_id),
            "sender": codec.format_user(sender),
            "origin_server_ts": 1730000000000i64,
            "content": {
                "msgtype": "m.text",
                "body": "original",
                "m.relates_to": {
                    "rel_type": "m.thread",
                    "event_id": codec.format_event(root_id),
                    "m.in_reply_to": { "event_id": codec.format_event(root_id) }
                }
            },
            "unsigned": {
                "m.relations": {
                    "m.replace": {
                        "content": {
                            "m.new_content": {
                                "msgtype": "m.text",
                                "body": "edited body",
                                "m.mentions": { "user_ids": [codec.format_user(sender)], "room": false }
                            }
                        }
                    },
                    "m.annotation": {
                        "chunk": [
                            { "type": "m.reaction", "key": "👍", "count": 3 }
                        ]
                    }
                }
            }
        });

        let item = decode_timeline_event(&codec, room_id, sender, &raw).unwrap();
        assert!(item.is_edited);
        assert_eq!(item.thread_root_id, Some(root_id));
        assert_eq!(item.reactions.len(), 1);
        assert_eq!(item.reactions[0].key, "👍");
        assert_eq!(item.reactions[0].count, 3);
        match item.content {
            MessageContent::Text(b) => {
                assert_eq!(b.plain, "edited body");
                assert_eq!(b.mentions.user_ids, vec![sender]);
            }
            other => panic!("expected text, got {other:?}"),
        }
    }

    #[test]
    fn extracts_non_redacted_edit_target_event_id() {
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        let alice = ActorId(Uuid::new_v4());
        let msg_id = MessageId(Uuid::new_v4());
        let edit_id = MessageId(Uuid::new_v4());
        let redacted_edit_id = MessageId(Uuid::new_v4());

        let edit_raw = json!({
            "type": "m.room.message",
            "event_id": codec.format_event(edit_id),
            "sender": codec.format_user(alice),
            "origin_server_ts": 2000,
            "content": {
                "msgtype": "m.text",
                "body": "* edit 1",
                "m.new_content": { "msgtype": "m.text", "body": "edit 1" },
                "m.relates_to": { "rel_type": "m.replace", "event_id": codec.format_event(msg_id) }
            }
        });
        let redacted_edit_raw = json!({
            "type": "m.room.message",
            "event_id": codec.format_event(redacted_edit_id),
            "sender": codec.format_user(alice),
            "origin_server_ts": 3000,
            "content": {},
            "unsigned": { "redacted_because": { "type": "m.room.redaction" } }
        });
        assert_eq!(extract_edit_target_event(&codec, &edit_raw), Some(msg_id));
        assert_eq!(extract_edit_target_event(&codec, &redacted_edit_raw), None);
        assert_eq!(
            extract_relation_link(&codec, &edit_raw),
            Some((edit_id, msg_id, false))
        );

        let peer_rxn_id = MessageId(Uuid::new_v4());
        let peer_rxn_raw = json!({
            "type": "m.reaction",
            "event_id": codec.format_event(peer_rxn_id),
            "sender": codec.format_user(ActorId(Uuid::new_v4())),
            "origin_server_ts": 4000,
            "content": {
                "m.relates_to": {
                    "rel_type": "m.annotation",
                    "event_id": codec.format_event(msg_id),
                    "key": "👍"
                }
            }
        });
        assert_eq!(
            extract_relation_link(&codec, &peer_rxn_raw),
            Some((peer_rxn_id, msg_id, true))
        );

        let redaction_raw = json!({
            "type": "m.room.redaction",
            "event_id": codec.format_event(MessageId(Uuid::new_v4())),
            "sender": codec.format_user(alice),
            "origin_server_ts": 5000,
            "redacts": codec.format_event(edit_id),
            "content": {}
        });
        assert_eq!(
            extract_redaction_target_event(&codec, &redaction_raw),
            Some(edit_id)
        );
    }

    #[test]
    fn decodes_call_notification_intent_for_human_readable_copy() {
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let me = ActorId(Uuid::new_v4());
        let caller = ActorId(Uuid::new_v4());

        for (intent, expected_video, expected_text) in [
            (Some("video"), Some(true), "Started a video call"),
            (Some("audio"), Some(false), "Started a voice call"),
            (None, None, "Started a call"),
        ] {
            let mut content = json!({ "call_id": "call-123" });
            if let Some(i) = intent {
                content["m.call.intent"] = json!(i);
            }
            let raw = json!({
                "type": "org.matrix.msc4075.rtc.notification",
                "event_id": codec.format_event(MessageId(Uuid::new_v4())),
                "sender": codec.format_user(caller),
                "origin_server_ts": 1000,
                "content": content,
            });
            let item = decode_timeline_event(&codec, room_id, me, &raw).expect("call event");
            match item.content {
                MessageContent::Call(summary) => {
                    assert_eq!(summary.is_video, expected_video);
                    assert_eq!(summary.display_text(), expected_text);
                }
                other => panic!("expected Call, got {other:?}"),
            }
        }
    }

    #[test]
    fn media_filename_only_body_is_not_duplicated_as_caption() {
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let me = ActorId(Uuid::new_v4());
        let sender = ActorId(Uuid::new_v4());

        // Standard Matrix `m.file` without explicit `filename` key: `body` is the filename.
        let file_no_explicit = json!({
            "type": "m.room.message",
            "event_id": codec.format_event(MessageId(Uuid::new_v4())),
            "sender": codec.format_user(sender),
            "origin_server_ts": 1000,
            "content": {
                "msgtype": "m.file",
                "body": "Q4-Design-Architecture.pdf",
                "url": "mxc://alkem.io/abc123"
            }
        });
        let item = decode_timeline_event(&codec, room_id, me, &file_no_explicit).unwrap();
        match item.content {
            MessageContent::File { media, caption } => {
                assert_eq!(
                    media.filename.as_deref(),
                    Some("Q4-Design-Architecture.pdf")
                );
                assert!(
                    caption.is_none(),
                    "filename-only body must not duplicate as caption"
                );
            }
            other => panic!("expected File, got {other:?}"),
        }

        // Explicit `filename` with distinct caption preserves both.
        let file_with_caption = json!({
            "type": "m.room.message",
            "event_id": codec.format_event(MessageId(Uuid::new_v4())),
            "sender": codec.format_user(sender),
            "origin_server_ts": 2000,
            "content": {
                "msgtype": "m.file",
                "filename": "spec.pdf",
                "body": "Please review section 3",
                "url": "mxc://alkem.io/def456"
            }
        });
        let item = decode_timeline_event(&codec, room_id, me, &file_with_caption).unwrap();
        match item.content {
            MessageContent::File { media, caption } => {
                assert_eq!(media.filename.as_deref(), Some("spec.pdf"));
                assert_eq!(
                    caption.as_ref().map(|c| c.plain.as_str()),
                    Some("Please review section 3")
                );
            }
            other => panic!("expected File, got {other:?}"),
        }

        // Explicit `filename` equal to plain `body` drops redundant caption.
        let image_dup_name = json!({
            "type": "m.room.message",
            "event_id": codec.format_event(MessageId(Uuid::new_v4())),
            "sender": codec.format_user(sender),
            "origin_server_ts": 3000,
            "content": {
                "msgtype": "m.image",
                "filename": "diagram.png",
                "body": "diagram.png",
                "url": "mxc://alkem.io/img789"
            }
        });
        let item = decode_timeline_event(&codec, room_id, me, &image_dup_name).unwrap();
        match item.content {
            MessageContent::Image { media, caption } => {
                assert_eq!(media.filename.as_deref(), Some("diagram.png"));
                assert!(caption.is_none());
            }
            other => panic!("expected Image, got {other:?}"),
        }

        // Media without explicit `filename` but with rich HTML caption keeps the caption.
        let image_html_caption = json!({
            "type": "m.room.message",
            "event_id": codec.format_event(MessageId(Uuid::new_v4())),
            "sender": codec.format_user(sender),
            "origin_server_ts": 4000,
            "content": {
                "msgtype": "m.image",
                "body": "Look at this!",
                "format": "org.matrix.custom.html",
                "formatted_body": "<strong>Look</strong> at this!",
                "url": "mxc://alkem.io/img999"
            }
        });
        let item = decode_timeline_event(&codec, room_id, me, &image_html_caption).unwrap();
        match item.content {
            MessageContent::Image { caption, .. } => {
                assert_eq!(
                    caption.as_ref().map(|c| c.plain.as_str()),
                    Some("Look at this!")
                );
            }
            other => panic!("expected Image, got {other:?}"),
        }
    }
}
