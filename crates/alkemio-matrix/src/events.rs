use alkemio_domain::{
    ActorId, CallSummary, MatrixIdCodec, MediaAttachment, Mentions, MessageBody, MessageContent,
    MessageId, ReactionGroup, ReplyPreview, RoomId, SendState, ThreadSummary, TimelineItem,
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
        "m.room.message" | "m.call.notify" | "org.matrix.msc4075.call.notify"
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
            "m.call.notify" | "org.matrix.msc4075.call.notify" => {
                MessageContent::Call(CallSummary {
                    call_id: raw_content
                        .get("call_id")
                        .and_then(Value::as_str)
                        .unwrap_or_default()
                        .to_string(),
                    active_participants: vec![sender_id],
                })
            }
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
        });

    let thread_summary = decode_thread_summary(codec, unsigned);
    let reactions = decode_reactions(codec, my_actor_id, unsigned);

    Some(TimelineItem {
        id,
        matrix_event_id: event_id_str.to_string(),
        room_id,
        sender_id,
        sender_name: None,
        sender_avatar_mxc: None,
        timestamp_ms: ts_ms,
        content,
        is_edited,
        reply_to,
        thread_root_id,
        thread_summary,
        reactions,
        send_state: SendState::Sent,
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
    let filename = content.get("filename").and_then(Value::as_str);
    if body.plain.is_empty() || filename == Some(body.plain.as_str()) {
        None
    } else {
        Some(body)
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
    /// Authoritative bundled latest edit (`unsigned.m.relations.m.replace`) when present on
    /// `/event/{id}` (`server-go`'s `render.timeline`).
    pub bundled_edit: Option<ChunkReplacement>,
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
    let bundled_edit = item
        .as_ref()
        .and_then(|it| extract_bundled_replacement(codec, it, raw));
    FetchedEventInfo {
        item,
        origin_server_ts,
        parent_target,
        is_redacted_reaction,
        bundled_edit,
    }
}

fn extract_bundled_replacement(
    codec: &MatrixIdCodec,
    item: &TimelineItem,
    raw: &Value,
) -> Option<ChunkReplacement> {
    if !item.is_edited || item.content == MessageContent::Redacted {
        return None;
    }
    let rep = raw.get("unsigned")?.get("m.relations")?.get("m.replace")?;
    let sender_id = rep
        .get("sender")
        .and_then(Value::as_str)
        .and_then(|s| codec.parse_user(s).ok())
        .unwrap_or(item.sender_id);
    if sender_id != item.sender_id {
        return None;
    }
    let edit_event_id = rep
        .get("event_id")
        .and_then(Value::as_str)
        .and_then(|s| codec.parse_event(s).ok())
        .unwrap_or(item.id);
    let edit_ts_ms = rep
        .get("origin_server_ts")
        .and_then(Value::as_i64)
        .unwrap_or(item.timestamp_ms.saturating_add(1));
    Some(ChunkReplacement {
        target_id: item.id,
        sender_id,
        event_id: edit_event_id,
        timestamp_ms: edit_ts_ms,
        content: item.content.clone(),
    })
}

/// Non-redacted `m.replace` edit event extracted from a raw Matrix event chunk
/// (`/messages`, `/threads`, `/relations`) where `server-go`'s `render.record` emits
/// replacement events as standalone timeline rows rather than bundling them into
/// `unsigned.m.relations.m.replace`.
#[derive(Debug, Clone)]
pub struct ChunkReplacement {
    pub target_id: MessageId,
    pub sender_id: ActorId,
    pub event_id: MessageId,
    pub timestamp_ms: i64,
    pub content: MessageContent,
}

/// Extracts a non-redacted `m.replace` edit payload from a raw Matrix event if present.
pub fn extract_chunk_replacement(codec: &MatrixIdCodec, ev: &Value) -> Option<ChunkReplacement> {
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
    let content = ev.get("content")?;
    let relates = content.get("m.relates_to")?;
    if relates.get("rel_type")?.as_str()? != "m.replace" {
        return None;
    }
    let target_id = codec.parse_event(relates.get("event_id")?.as_str()?).ok()?;
    let event_id = codec.parse_event(ev.get("event_id")?.as_str()?).ok()?;
    let sender_id = codec.parse_user(ev.get("sender")?.as_str()?).ok()?;
    let timestamp_ms = ev.get("origin_server_ts")?.as_i64()?;
    let new_content = content.get("m.new_content")?;
    let decoded = decode_room_message(codec, new_content)?;
    Some(ChunkReplacement {
        target_id,
        sender_id,
        event_id,
        timestamp_ms,
        content: decoded,
    })
}

/// Folds the latest non-redacted `m.replace` edits onto matching non-redacted `TimelineItem`s
/// (enforcing Matrix spec sender equality `item.sender_id == edit.sender_id`).
pub fn apply_chunk_replacements(items: &mut [TimelineItem], replacements: &[ChunkReplacement]) {
    if items.is_empty() || replacements.is_empty() {
        return;
    }
    let mut latest: std::collections::HashMap<(MessageId, ActorId), &ChunkReplacement> =
        std::collections::HashMap::new();
    for rep in replacements {
        let key = (rep.target_id, rep.sender_id);
        match latest.get(&key) {
            Some(cur)
                if (cur.timestamp_ms, cur.event_id.0) >= (rep.timestamp_ms, rep.event_id.0) => {}
            _ => {
                latest.insert(key, rep);
            }
        }
    }
    for item in items.iter_mut() {
        if item.content == MessageContent::Redacted {
            continue;
        }
        if let Some(rep) = latest.get(&(item.id, item.sender_id)) {
            item.content = rep.content.clone();
            item.is_edited = true;
        }
    }
}

/// Extracts `(relation_event_id, target_event_id)` for any relation event (`m.replace`,
/// `m.annotation`, `m.thread`) so the local store can remember parent associations before
/// a future redaction strips `content` to `{}`.
pub fn extract_relation_link(codec: &MatrixIdCodec, ev: &Value) -> Option<(MessageId, MessageId)> {
    let rel_id = codec.parse_event(ev.get("event_id")?.as_str()?).ok()?;
    let target_id = extract_relation_parent_event(codec, ev)?;
    (rel_id != target_id).then_some((rel_id, target_id))
}

/// Extracts the target `MessageId` mutated by an incoming Matrix event:
/// - `m.room.redaction`: returns the redacted event ID (`redacts` or `content.redacts`).
/// - Relation events (`m.replace`, `m.annotation`, `m.thread`): returns `content.m.relates_to.event_id`.
pub fn extract_mutated_target_event(codec: &MatrixIdCodec, ev: &Value) -> Option<MessageId> {
    let ev_type = ev.get("type")?.as_str()?;
    if ev_type == "m.room.redaction" {
        let target = ev
            .get("redacts")
            .or_else(|| ev.get("content").and_then(|c| c.get("redacts")))
            .and_then(Value::as_str)?;
        return codec.parse_event(target).ok();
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
    fn folds_unbundled_chunk_replacements_enforcing_sender_and_redaction() {
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        let room_id = RoomId(Uuid::new_v4());
        let alice = ActorId(Uuid::new_v4());
        let mallory = ActorId(Uuid::new_v4());
        let msg_id = MessageId(Uuid::new_v4());
        let edit1_id = MessageId(Uuid::new_v4());
        let edit2_id = MessageId(Uuid::new_v4());
        let spoof_id = MessageId(Uuid::new_v4());
        let redacted_edit_id = MessageId(Uuid::new_v4());

        let orig_raw = json!({
            "type": "m.room.message",
            "event_id": codec.format_event(msg_id),
            "sender": codec.format_user(alice),
            "origin_server_ts": 1000,
            "content": { "msgtype": "m.text", "body": "original" }
        });
        let edit1_raw = json!({
            "type": "m.room.message",
            "event_id": codec.format_event(edit1_id),
            "sender": codec.format_user(alice),
            "origin_server_ts": 2000,
            "content": {
                "msgtype": "m.text",
                "body": "* edit 1",
                "m.new_content": { "msgtype": "m.text", "body": "edit 1" },
                "m.relates_to": { "rel_type": "m.replace", "event_id": codec.format_event(msg_id) }
            }
        });
        let edit2_raw = json!({
            "type": "m.room.message",
            "event_id": codec.format_event(edit2_id),
            "sender": codec.format_user(alice),
            "origin_server_ts": 3000,
            "content": {
                "msgtype": "m.text",
                "body": "* edit 2",
                "m.new_content": { "msgtype": "m.text", "body": "edit 2" },
                "m.relates_to": { "rel_type": "m.replace", "event_id": codec.format_event(msg_id) }
            }
        });
        let spoof_raw = json!({
            "type": "m.room.message",
            "event_id": codec.format_event(spoof_id),
            "sender": codec.format_user(mallory),
            "origin_server_ts": 4000,
            "content": {
                "msgtype": "m.text",
                "body": "* spoofed",
                "m.new_content": { "msgtype": "m.text", "body": "spoofed" },
                "m.relates_to": { "rel_type": "m.replace", "event_id": codec.format_event(msg_id) }
            }
        });
        let redacted_edit_raw = json!({
            "type": "m.room.message",
            "event_id": codec.format_event(redacted_edit_id),
            "sender": codec.format_user(alice),
            "origin_server_ts": 5000,
            "content": {},
            "unsigned": { "redacted_because": { "type": "m.room.redaction" } }
        });

        let mut items = vec![decode_timeline_event(&codec, room_id, alice, &orig_raw).unwrap()];
        let replacements: Vec<_> = [&edit1_raw, &edit2_raw, &spoof_raw, &redacted_edit_raw]
            .into_iter()
            .filter_map(|ev| extract_chunk_replacement(&codec, ev))
            .collect();
        apply_chunk_replacements(&mut items, &replacements);
        assert!(items[0].is_edited);
        assert!(matches!(&items[0].content, MessageContent::Text(b) if b.plain == "edit 2"));
    }
}
