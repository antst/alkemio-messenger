use std::collections::HashSet;

use alkemio_domain::{
    ActorId, DomainError, DomainResult, MatrixIdCodec, MediaAttachment, Mentions, MessageBody,
    MessageContent, MessageId, PresenceState, RoomId, RoomMessageContextPage, TimelineItem,
    TimelinePage,
};
use serde::Deserialize;
use serde_json::{Value, json};
use uuid::Uuid;

use crate::events::{
    FetchedEventInfo, decode_fetched_event_info, decode_replacement_relation_event,
    decode_timeline_event, extract_edit_target_event, extract_mutated_target_event,
    extract_redaction_target_event, extract_relation_link, is_redacted_reaction_event,
};
use crate::http::MatrixHttp;

/// Result of a `/messages` catch-up backfill page, carrying decoded timeline messages,
/// mutated target IDs (edits/reactions/redactions), observed `(relation_id, target_id, is_reaction)`
/// links, redacted `m.reaction` event IDs, targets of explicit `m.room.redaction` events, and
/// targets of unbundled `m.replace` edits in the chunk.
#[derive(Debug, Clone)]
pub struct MessagesBackfillPage {
    pub page: TimelinePage,
    pub mutated_targets: Vec<MessageId>,
    pub relation_links: Vec<(MessageId, MessageId, bool)>,
    pub redacted_reactions: Vec<MessageId>,
    pub redacted_targets: Vec<MessageId>,
    pub edit_targets: Vec<MessageId>,
}

#[derive(Deserialize)]
struct EventIdResp {
    event_id: String,
}

#[derive(Deserialize)]
struct MessagesResp {
    #[serde(default)]
    chunk: Vec<Value>,
    end: Option<String>,
}

#[derive(Deserialize)]
struct ContextResp {
    #[serde(default)]
    events_before: Vec<Value>,
    event: Option<Value>,
    #[serde(default)]
    events_after: Vec<Value>,
    start: Option<String>,
    end: Option<String>,
}

#[derive(Deserialize)]
struct ThreadsResp {
    #[serde(default)]
    chunk: Vec<Value>,
    next_batch: Option<String>,
}

/// Non-redacted reaction event returned by
/// `GET /_matrix/client/v1/rooms/{room}/relations/{event}/m.annotation/m.reaction`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawReactionEvent {
    pub emoji_key: String,
    pub sender_id: ActorId,
    pub event_id: MessageId,
    pub timestamp_ms: i64,
}

#[derive(Debug, Clone)]
pub struct SendMediaRequest<'a> {
    pub room_id: RoomId,
    pub txn_id: Uuid,
    pub msgtype: &'a str,
    pub media: &'a MediaAttachment,
    pub caption: Option<&'a MessageBody>,
    pub is_voice_note: bool,
    pub reply_to: Option<MessageId>,
    pub thread_root: Option<MessageId>,
}

/// Complete Matrix messaging operations over `alkem-io/server-go` with explicit client `txn_id`
/// idempotency (aligning with `server-go`'s `dedupe_key` + `request_hash`).
pub struct MessagingOps<'a> {
    pub http: &'a MatrixHttp,
    pub codec: &'a MatrixIdCodec,
    pub my_actor_id: ActorId,
}

impl<'a> MessagingOps<'a> {
    pub async fn send_text(
        &self,
        room_id: RoomId,
        txn_id: Uuid,
        body: &MessageBody,
        reply_to: Option<MessageId>,
        thread_root: Option<MessageId>,
    ) -> DomainResult<MessageId> {
        let mut content = build_text_content(self.codec, body);
        attach_relations(self.codec, &mut content, reply_to, thread_root);
        self.send_event(room_id, "m.room.message", txn_id, &content)
            .await
    }

    pub async fn send_media(&self, req: SendMediaRequest<'_>) -> DomainResult<MessageId> {
        let mut info = serde_json::Map::new();
        if let Some(ref mime) = req.media.mime_type {
            info.insert("mimetype".into(), json!(mime));
        }
        if let Some(size) = req.media.size_bytes {
            info.insert("size".into(), json!(size));
        }
        if let Some(w) = req.media.width {
            info.insert("w".into(), json!(w));
        }
        if let Some(h) = req.media.height {
            info.insert("h".into(), json!(h));
        }
        if let Some(d) = req.media.duration_ms {
            info.insert("duration".into(), json!(d));
        }
        if let Some(ref thumb) = req.media.thumbnail_mxc_uri {
            info.insert("thumbnail_url".into(), json!(thumb));
        }

        let body_text = req
            .caption
            .map(|c| c.plain.as_str())
            .or(req.media.filename.as_deref())
            .unwrap_or("attachment");

        let mut content = json!({
            "msgtype": req.msgtype,
            "body": body_text,
            "url": req.media.mxc_uri,
            "info": Value::Object(info),
        });
        if let Some(ref filename) = req.media.filename {
            content["filename"] = json!(filename);
        }
        // Note: `alkem-io/server-go`'s strict media decoder (`send_content.go`) on older prod
        // deployments rejects `format`, `formatted_body`, and `org.matrix.msc3245.voice`
        // (tracked in server-go#266). Omit them for backward compatibility while emitting
        // `m.mentions` only when explicitly present (server-go#232).
        let _ = req.is_voice_note;
        if let Some(caption) = req.caption
            && let Some(mentions) = build_mentions_value(self.codec, &caption.mentions)
        {
            content["m.mentions"] = mentions;
        }
        attach_relations(self.codec, &mut content, req.reply_to, req.thread_root);
        self.send_event(req.room_id, "m.room.message", req.txn_id, &content)
            .await
    }

    pub async fn edit_text(
        &self,
        room_id: RoomId,
        txn_id: Uuid,
        target_message_id: MessageId,
        new_body: &MessageBody,
    ) -> DomainResult<MessageId> {
        let new_content = build_text_content(self.codec, new_body);
        let content = json!({
            "msgtype": "m.text",
            "body": format!("* {}", new_body.plain),
            "m.new_content": new_content,
            "m.relates_to": {
                "rel_type": "m.replace",
                "event_id": self.codec.format_event(target_message_id),
            }
        });
        self.send_event(room_id, "m.room.message", txn_id, &content)
            .await
    }

    pub async fn send_reaction(
        &self,
        room_id: RoomId,
        txn_id: Uuid,
        target_message_id: MessageId,
        key: &str,
    ) -> DomainResult<MessageId> {
        let content = json!({
            "m.relates_to": {
                "rel_type": "m.annotation",
                "event_id": self.codec.format_event(target_message_id),
                "key": key,
            }
        });
        self.send_event(room_id, "m.reaction", txn_id, &content)
            .await
    }

    pub async fn redact(
        &self,
        room_id: RoomId,
        txn_id: Uuid,
        target_message_id: MessageId,
        reason: Option<&str>,
    ) -> DomainResult<MessageId> {
        let room = self.codec.format_room(room_id);
        let event = self.codec.format_event(target_message_id);
        let path = format!(
            "/_matrix/client/v3/rooms/{}/redact/{}/{}",
            encode_seg(&room),
            encode_seg(&event),
            txn_id
        );
        let body = match reason {
            Some(r) => json!({ "reason": r }),
            None => json!({}),
        };
        let resp: EventIdResp = self.http.put_json(&path, &body).await?;
        self.codec.parse_event(&resp.event_id)
    }

    pub async fn fetch_event(
        &self,
        room_id: RoomId,
        event_id: MessageId,
    ) -> DomainResult<Option<TimelineItem>> {
        Ok(self.fetch_event_info(room_id, event_id).await?.item)
    }

    /// Fetches a single room event via `/event/{event_id}` WITHOUT issuing any secondary
    /// `/relations/.../m.replace` call (used inside the timeline reconciliation pass so slow
    /// or failing edit lookups never block message delivery or hold `reconcile_lock`).
    pub async fn fetch_event_info(
        &self,
        room_id: RoomId,
        event_id: MessageId,
    ) -> DomainResult<FetchedEventInfo> {
        let room = self.codec.format_room(room_id);
        let event = self.codec.format_event(event_id);
        let path = format!(
            "/_matrix/client/v3/rooms/{}/event/{}",
            encode_seg(&room),
            encode_seg(&event)
        );
        let raw: Value = self.http.get_json(&path).await?;
        Ok(decode_fetched_event_info(
            self.codec,
            room_id,
            self.my_actor_id,
            event_id,
            &raw,
        ))
    }

    /// Fetches a single room event via `/event/{event_id}` and, when it returns a non-redacted
    /// message without a bundled `unsigned.m.relations.m.replace` (current `alkem-io/server-go`
    /// `ReadConversationContext` behavior), queries `GET /relations/{event_id}/m.replace?dir=b&limit=5`
    /// so the returned `FetchedEventInfo` carries the server's latest non-redacted edit AND its
    /// `applied_edit_event_id` for atomic tombstone checking.
    pub async fn fetch_event_authoritative(
        &self,
        room_id: RoomId,
        event_id: MessageId,
    ) -> DomainResult<FetchedEventInfo> {
        let mut info = self.fetch_event_info(room_id, event_id).await?;
        if let Some(ref mut item) = info.item
            && item.content != MessageContent::Redacted
            && !item.is_edited
            && let Some((edit_id, content)) = self
                .fetch_latest_replacement(room_id, item.id, item.sender_id)
                .await?
        {
            item.content = content;
            item.is_edited = true;
            info.applied_edit_event_id = Some(edit_id);
        }
        Ok(info)
    }

    /// Queries `GET /_matrix/client/v1/rooms/{room}/relations/{event}/m.replace?dir=b&limit=5`
    /// and returns `Some((edit_event_id, MessageContent))` for the latest non-redacted edit
    /// authored by `expected_sender`, or `None` if no active edit exists.
    pub async fn fetch_latest_replacement(
        &self,
        room_id: RoomId,
        target_id: MessageId,
        expected_sender: ActorId,
    ) -> DomainResult<Option<(MessageId, MessageContent)>> {
        let room = self.codec.format_room(room_id);
        let target = self.codec.format_event(target_id);
        let path = format!(
            "/_matrix/client/v1/rooms/{}/relations/{}/m.replace?dir=b&limit=5",
            encode_seg(&room),
            encode_seg(&target)
        );
        let resp: ThreadsResp = match self.http.get_json(&path).await {
            Ok(r) => r,
            Err(DomainError::NotFound(_)) => return Ok(None),
            Err(err) => return Err(err),
        };
        let mut best: Option<(i64, MessageId, MessageContent)> = None;
        for ev in &resp.chunk {
            if let Some((ts_ms, edit_id, content)) =
                decode_replacement_relation_event(self.codec, ev, target_id, expected_sender)
            {
                let replace = match best {
                    Some((cur_ts, cur_id, _)) => (ts_ms, edit_id.0) > (cur_ts, cur_id.0),
                    None => true,
                };
                if replace {
                    best = Some((ts_ms, edit_id, content));
                }
            }
        }
        Ok(best.map(|(_, edit_id, content)| (edit_id, content)))
    }

    pub async fn fetch_messages(
        &self,
        room_id: RoomId,
        from_token: Option<&str>,
        limit: u32,
    ) -> DomainResult<TimelinePage> {
        Ok(self
            .fetch_messages_with_targets(room_id, from_token, limit)
            .await?
            .page)
    }

    /// Fetches a backward `/messages` page AND extracts every target `MessageId` mutated
    /// by edits, reactions, threads, or redactions plus every `(relation_id, target_id)` link
    /// within the raw chunk so multi-event catch-up never misses mutations or parent relations.
    pub async fn fetch_messages_with_targets(
        &self,
        room_id: RoomId,
        from_token: Option<&str>,
        limit: u32,
    ) -> DomainResult<MessagesBackfillPage> {
        let room = self.codec.format_room(room_id);
        let mut path = format!(
            "/_matrix/client/v3/rooms/{}/messages?dir=b&limit={}",
            encode_seg(&room),
            limit.clamp(1, 1000)
        );
        if let Some(from) = from_token {
            path.push_str("&from=");
            path.push_str(&encode_seg(from));
        }

        let resp: MessagesResp = self.http.get_json(&path).await?;
        let mut mutated_targets = Vec::new();
        let mut relation_links = Vec::new();
        let mut redacted_reactions = Vec::new();
        let mut redacted_targets = Vec::new();
        let mut edit_targets = Vec::new();
        let mut items: Vec<TimelineItem> = Vec::with_capacity(resp.chunk.len());
        for ev in &resp.chunk {
            if let Some(link) = extract_relation_link(self.codec, ev) {
                relation_links.push(link);
            }
            if let Some(redacted_target) = extract_redaction_target_event(self.codec, ev) {
                redacted_targets.push(redacted_target);
            }
            if let Some(target_id) = extract_mutated_target_event(self.codec, ev) {
                mutated_targets.push(target_id);
            }
            if let Some(edit_target) = extract_edit_target_event(self.codec, ev) {
                edit_targets.push(edit_target);
            }
            if is_redacted_reaction_event(ev)
                && let Some(raw_id) = ev.get("event_id").and_then(Value::as_str)
                && let Ok(rxn_id) = self.codec.parse_event(raw_id)
            {
                redacted_reactions.push(rxn_id);
            }
            if let Some(item) = decode_timeline_event(self.codec, room_id, self.my_actor_id, ev) {
                items.push(item);
            }
        }
        items.reverse();

        Ok(MessagesBackfillPage {
            page: TimelinePage {
                items,
                next_batch: resp.end,
                persisted_main_item_ids: Vec::new(),
            },
            mutated_targets,
            relation_links,
            redacted_reactions,
            redacted_targets,
            edit_targets,
        })
    }

    pub async fn fetch_threads(
        &self,
        room_id: RoomId,
        from_token: Option<&str>,
        limit: u32,
    ) -> DomainResult<TimelinePage> {
        let room = self.codec.format_room(room_id);
        let mut path = format!(
            "/_matrix/client/v1/rooms/{}/threads?limit={}",
            encode_seg(&room),
            limit.clamp(1, 100)
        );
        if let Some(from) = from_token {
            path.push_str("&from=");
            path.push_str(&encode_seg(from));
        }

        let resp: ThreadsResp = self.http.get_json(&path).await?;
        let items: Vec<TimelineItem> = resp
            .chunk
            .iter()
            .filter_map(|ev| decode_timeline_event(self.codec, room_id, self.my_actor_id, ev))
            .collect();

        Ok(TimelinePage {
            items,
            next_batch: resp.next_batch,
            persisted_main_item_ids: Vec::new(),
        })
    }

    /// Fetches surrounding timeline context around a specific event via
    /// `GET /_matrix/client/v3/rooms/{roomId}/context/{eventId}?limit={limit}` so notification
    /// deep-links jump directly to older comments without backfilling from the newest message
    /// (`ADR-0018`). Returns items in chronological order (`events_before` reversed + `event` +
    /// `events_after`) alongside `start`/`end` pagination tokens so the UI can page in either
    /// direction without mutating the contiguous local timeline cache.
    ///
    /// `limit` is clamped to `1..=100` (Matrix Client-Server API `/context` per-side window cap).
    pub async fn fetch_room_context(
        &self,
        room_id: RoomId,
        event_id: MessageId,
        limit: u32,
    ) -> DomainResult<RoomMessageContextPage> {
        let room = self.codec.format_room(room_id);
        let ev = self.codec.format_event(event_id);
        let path = format!(
            "/_matrix/client/v3/rooms/{}/context/{}?limit={}",
            encode_seg(&room),
            encode_seg(&ev),
            limit.clamp(1, 100)
        );
        let resp: ContextResp = self.http.get_json(&path).await?;
        let mut items: Vec<TimelineItem> = resp
            .events_before
            .iter()
            .filter_map(|raw| decode_timeline_event(self.codec, room_id, self.my_actor_id, raw))
            .collect();
        items.reverse();
        let target_event_found = if let Some(target) = resp
            .event
            .as_ref()
            .and_then(|raw| decode_timeline_event(self.codec, room_id, self.my_actor_id, raw))
        {
            items.push(target);
            true
        } else {
            false
        };
        for raw in &resp.events_after {
            if let Some(item) = decode_timeline_event(self.codec, room_id, self.my_actor_id, raw) {
                items.push(item);
            }
        }
        Ok(RoomMessageContextPage {
            items,
            target_event_found,
            start_token: resp.start,
            end_token: resp.end,
        })
    }

    pub async fn fetch_thread_replies(
        &self,
        room_id: RoomId,
        root_id: MessageId,
        from_token: Option<&str>,
        limit: u32,
    ) -> DomainResult<TimelinePage> {
        let room = self.codec.format_room(room_id);
        let root = self.codec.format_event(root_id);
        let mut path = format!(
            "/_matrix/client/v1/rooms/{}/relations/{}/m.thread?dir=f&limit={}",
            encode_seg(&room),
            encode_seg(&root),
            limit.clamp(1, 200)
        );
        if let Some(from) = from_token {
            path.push_str("&from=");
            path.push_str(&encode_seg(from));
        }

        let resp: ThreadsResp = self.http.get_json(&path).await?;
        let items: Vec<TimelineItem> = resp
            .chunk
            .iter()
            .filter_map(|ev| {
                let mut item = decode_timeline_event(self.codec, room_id, self.my_actor_id, ev)?;
                // `server-go` strips `m.relates_to` from redacted thread replies; restore
                // the requested thread root so redacted replies stay inside their thread.
                if item.id != root_id && item.thread_root_id.is_none() {
                    item.thread_root_id = Some(root_id);
                }
                Some(item)
            })
            .collect();

        Ok(TimelinePage {
            items,
            next_batch: resp.next_batch,
            persisted_main_item_ids: Vec::new(),
        })
    }

    /// Queries `GET /_matrix/client/v1/rooms/{room}/relations/{event}/m.annotation/m.reaction`
    /// to obtain every non-redacted reaction event (all senders) on `target_id`.
    ///
    /// Required both for accurate per-sender reaction lists ("who reacted") and for toggling
    /// reactions placed from other clients, because `alkem-io/server-go` (following MSC2677)
    /// aggregates `m.annotation` chunks as `{type, key, count}` without per-sender `event_id`s.
    pub async fn fetch_reaction_events(
        &self,
        room_id: RoomId,
        target_id: MessageId,
    ) -> DomainResult<Vec<RawReactionEvent>> {
        let room = self.codec.format_room(room_id);
        let target = self.codec.format_event(target_id);
        let mut results: Vec<RawReactionEvent> = Vec::new();
        let mut from: Option<String> = None;
        let mut seen_tokens: HashSet<String> = HashSet::new();

        loop {
            let mut path = format!(
                "/_matrix/client/v1/rooms/{}/relations/{}/m.annotation/m.reaction?dir=f&limit=100",
                encode_seg(&room),
                encode_seg(&target)
            );
            if let Some(ref token) = from {
                path.push_str("&from=");
                path.push_str(&encode_seg(token));
            }
            let resp: ThreadsResp = self.http.get_json(&path).await?;
            for ev in &resp.chunk {
                if ev.get("type").and_then(Value::as_str) != Some("m.reaction")
                    || is_redacted_reaction_event(ev)
                {
                    continue;
                }
                let Some(sender_raw) = ev.get("sender").and_then(Value::as_str) else {
                    continue;
                };
                let Ok(sender_id) = self.codec.parse_user(sender_raw) else {
                    continue;
                };
                let Some(event_id_raw) = ev.get("event_id").and_then(Value::as_str) else {
                    continue;
                };
                let Ok(rxn_id) = self.codec.parse_event(event_id_raw) else {
                    continue;
                };
                let Some(key) = ev
                    .get("content")
                    .and_then(|c| c.get("m.relates_to"))
                    .and_then(|r| r.get("key"))
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|k| !k.is_empty())
                else {
                    continue;
                };
                let timestamp_ms = ev
                    .get("origin_server_ts")
                    .and_then(Value::as_i64)
                    .unwrap_or(0);
                results.push(RawReactionEvent {
                    emoji_key: key.to_string(),
                    sender_id,
                    event_id: rxn_id,
                    timestamp_ms,
                });
            }

            match resp.next_batch {
                Some(next) if !next.is_empty() && seen_tokens.insert(next.clone()) => {
                    from = Some(next);
                }
                _ => break,
            }
        }

        Ok(results)
    }

    /// Queries `GET /_matrix/client/v1/rooms/{room}/relations/{event}/m.annotation/m.reaction`
    /// to obtain the authoritative list of `(emoji_key, reaction_event_id)` reactions authored
    /// by the current user on `target_id`.
    pub async fn fetch_my_reaction_events(
        &self,
        room_id: RoomId,
        target_id: MessageId,
    ) -> DomainResult<Vec<(String, MessageId)>> {
        let all = self.fetch_reaction_events(room_id, target_id).await?;
        Ok(all
            .into_iter()
            .filter(|ev| ev.sender_id == self.my_actor_id)
            .map(|ev| (ev.emoji_key, ev.event_id))
            .collect())
    }

    pub async fn set_typing(
        &self,
        room_id: RoomId,
        typing: bool,
        timeout_ms: u64,
    ) -> DomainResult<()> {
        let room = self.codec.format_room(room_id);
        let user = self.codec.format_user(self.my_actor_id);
        let path = format!(
            "/_matrix/client/v3/rooms/{}/typing/{}",
            encode_seg(&room),
            encode_seg(&user)
        );
        let body = if typing {
            json!({ "typing": true, "timeout": timeout_ms })
        } else {
            json!({ "typing": false })
        };
        let _: Value = self.http.put_json(&path, &body).await?;
        Ok(())
    }

    pub async fn send_read_receipt(
        &self,
        room_id: RoomId,
        event_id: MessageId,
        private: bool,
        thread_root: Option<MessageId>,
    ) -> DomainResult<()> {
        let room = self.codec.format_room(room_id);
        let event = self.codec.format_event(event_id);
        let receipt_type = if private { "m.read.private" } else { "m.read" };
        let path = format!(
            "/_matrix/client/v3/rooms/{}/receipt/{}/{}",
            encode_seg(&room),
            receipt_type,
            encode_seg(&event)
        );
        let body = match thread_root {
            Some(root) => json!({ "thread_id": self.codec.format_event(root) }),
            None => json!({ "thread_id": "main" }),
        };
        let _: Value = self.http.post_json(&path, &body).await?;
        Ok(())
    }

    pub async fn set_read_markers(
        &self,
        room_id: RoomId,
        fully_read: MessageId,
        read_receipt: Option<MessageId>,
    ) -> DomainResult<()> {
        self.set_read_markers_with_privacy(room_id, fully_read, read_receipt, false)
            .await
    }

    /// Posts `/_matrix/client/v3/rooms/{roomId}/read_markers` with `m.fully_read` and either
    /// `"m.read"` (`private == false`) or `"m.read.private"` (`private == true`), matching
    /// `server-go` `send_state.go:121`'s strict-JSON request schema.
    pub async fn set_read_markers_with_privacy(
        &self,
        room_id: RoomId,
        fully_read: MessageId,
        read_receipt: Option<MessageId>,
        private: bool,
    ) -> DomainResult<()> {
        let room = self.codec.format_room(room_id);
        let path = format!(
            "/_matrix/client/v3/rooms/{}/read_markers",
            encode_seg(&room)
        );
        let mut body = json!({
            "m.fully_read": self.codec.format_event(fully_read),
        });
        if let Some(rr) = read_receipt {
            let key = if private { "m.read.private" } else { "m.read" };
            body[key] = json!(self.codec.format_event(rr));
        }
        let _: Value = self.http.post_json(&path, &body).await?;
        Ok(())
    }

    /// Reads the server's authoritative `m.fully_read` marker for `room_id` via
    /// `GET /_matrix/client/v3/user/{userId}/rooms/{roomId}/account_data/m.fully_read`.
    pub async fn fetch_fully_read(&self, room_id: RoomId) -> DomainResult<Option<MessageId>> {
        let user = self.codec.format_user(self.my_actor_id);
        let room = self.codec.format_room(room_id);
        let path = format!(
            "/_matrix/client/v3/user/{}/rooms/{}/account_data/m.fully_read",
            encode_seg(&user),
            encode_seg(&room)
        );
        match self.http.get_json::<Value>(&path).await {
            Ok(val) => {
                let event_id = val
                    .get("event_id")
                    .and_then(Value::as_str)
                    .and_then(|s| self.codec.parse_event(s).ok());
                Ok(event_id)
            }
            Err(alkemio_domain::DomainError::NotFound(_)) => Ok(None),
            Err(err) => Err(err),
        }
    }

    pub async fn get_presence(&self, actor_id: ActorId) -> DomainResult<Option<PresenceState>> {
        let user = self.codec.format_user(actor_id);
        let path = format!("/_matrix/client/v3/presence/{}/status", encode_seg(&user));
        match self.http.get_json::<Value>(&path).await {
            Ok(resp) => Ok(Some(parse_presence_wire(
                resp.get("presence").and_then(Value::as_str),
            ))),
            Err(DomainError::Forbidden(_) | DomainError::NotFound(_)) => Ok(None),
            Err(err) => Err(err),
        }
    }

    pub async fn set_presence(
        &self,
        presence: PresenceState,
        status_msg: Option<&str>,
    ) -> DomainResult<()> {
        let user = self.codec.format_user(self.my_actor_id);
        let path = format!("/_matrix/client/v3/presence/{}/status", encode_seg(&user));
        let wire = match presence {
            PresenceState::Online => "online",
            PresenceState::Unavailable => "unavailable",
            PresenceState::Offline => "offline",
        };
        let mut body = json!({ "presence": wire });
        if let Some(msg) = status_msg {
            body["status_msg"] = json!(msg);
        }
        let _: Value = self.http.put_json(&path, &body).await?;
        Ok(())
    }

    async fn send_event(
        &self,
        room_id: RoomId,
        event_type: &str,
        txn_id: Uuid,
        content: &Value,
    ) -> DomainResult<MessageId> {
        let room = self.codec.format_room(room_id);
        let path = format!(
            "/_matrix/client/v3/rooms/{}/send/{}/{}",
            encode_seg(&room),
            encode_seg(event_type),
            txn_id
        );
        let resp: EventIdResp = self.http.put_json(&path, content).await?;
        self.codec.parse_event(&resp.event_id)
    }
}

fn build_text_content(codec: &MatrixIdCodec, body: &MessageBody) -> Value {
    let mut content = json!({
        "msgtype": "m.text",
        "body": body.plain,
    });
    if let Some(ref html) = body.html {
        content["format"] = json!("org.matrix.custom.html");
        content["formatted_body"] = json!(html);
    }
    if let Some(mentions) = build_mentions_value(codec, &body.mentions) {
        content["m.mentions"] = mentions;
    }
    content
}

/// Builds a strict MSC3952 `m.mentions` payload conforming to `alkem-io/server-go#232`:
/// - Deduplicates `user_ids` preserving order (`server-go` rejects duplicates with 400).
/// - Omits `user_ids` when empty and omits `room` when `false`.
/// - Returns `None` when both are empty so `"m.mentions"` is completely omitted on the wire
///   (preserving full compatibility with older servers).
fn build_mentions_value(codec: &MatrixIdCodec, mentions: &Mentions) -> Option<Value> {
    let mut seen = HashSet::with_capacity(mentions.user_ids.len());
    let mut formatted_users = Vec::with_capacity(mentions.user_ids.len());
    for uid in &mentions.user_ids {
        if seen.insert(*uid) {
            formatted_users.push(codec.format_user(*uid));
        }
    }
    if formatted_users.is_empty() && !mentions.room {
        return None;
    }
    let mut map = serde_json::Map::new();
    if !formatted_users.is_empty() {
        map.insert("user_ids".into(), json!(formatted_users));
    }
    if mentions.room {
        map.insert("room".into(), json!(true));
    }
    Some(Value::Object(map))
}

fn attach_relations(
    codec: &MatrixIdCodec,
    content: &mut Value,
    reply_to: Option<MessageId>,
    thread_root: Option<MessageId>,
) {
    match (thread_root, reply_to) {
        (Some(root), reply) => {
            let fallback = reply.unwrap_or(root);
            content["m.relates_to"] = json!({
                "rel_type": "m.thread",
                "event_id": codec.format_event(root),
                "is_falling_back": reply.is_none(),
                "m.in_reply_to": {
                    "event_id": codec.format_event(fallback),
                }
            });
        }
        (None, Some(reply)) => {
            content["m.relates_to"] = json!({
                "m.in_reply_to": {
                    "event_id": codec.format_event(reply),
                }
            });
        }
        (None, None) => {}
    }
}

/// Maps a Matrix presence wire value (spec `online` / `unavailable` / `offline`, MSC4532
/// `org.continuwuity.presence_v2.msc4532.{active,idle,busy}`, or omitted per MSC4559) into
/// `PresenceState`.
pub fn parse_presence_wire(raw: Option<&str>) -> PresenceState {
    match raw {
        Some("online" | "org.continuwuity.presence_v2.msc4532.active") => PresenceState::Online,
        Some(
            "unavailable"
            | "org.continuwuity.presence_v2.msc4532.idle"
            | "org.continuwuity.presence_v2.msc4532.busy",
        ) => PresenceState::Unavailable,
        _ => PresenceState::Offline,
    }
}

pub(crate) fn encode_seg(raw: &str) -> String {
    url::form_urlencoded::byte_serialize(raw.as_bytes()).collect()
}
