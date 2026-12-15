use amsg_domain::{
    ActorId, DomainResult, MatrixIdCodec, MediaAttachment, MessageBody, MessageId, PresenceState,
    RoomId, TimelineItem, TimelinePage,
};
use serde::Deserialize;
use serde_json::{Value, json};
use uuid::Uuid;

use crate::events::{
    decode_timeline_event, extract_mutated_target_event, extract_relation_parent_event,
};
use crate::http::MatrixHttp;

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
struct ThreadsResp {
    #[serde(default)]
    chunk: Vec<Value>,
    next_batch: Option<String>,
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
        let mut content = build_text_content(body);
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
        // Note: `alkem-io/server-go`'s strict media decoder (`send_content.go`) currently rejects
        // `format`, `formatted_body`, and `org.matrix.msc3245.voice` (tracked in server-go#266).
        // Omit them so media sends always conform to the pinned backend allowlist.
        let _ = req.is_voice_note;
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
        let new_content = build_text_content(new_body);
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
        let (item, _) = self.fetch_event_with_parent(room_id, event_id).await?;
        Ok(item)
    }

    /// Fetches a single room event via `/event/{event_id}` and also returns any parent
    /// relation target (`m.relates_to.event_id`) so redactions/updates of relation events
    /// (such as `m.reaction`) can cascade a refresh to the parent message.
    pub async fn fetch_event_with_parent(
        &self,
        room_id: RoomId,
        event_id: MessageId,
    ) -> DomainResult<(Option<TimelineItem>, Option<MessageId>)> {
        let room = self.codec.format_room(room_id);
        let event = self.codec.format_event(event_id);
        let path = format!(
            "/_matrix/client/v3/rooms/{}/event/{}",
            encode_seg(&room),
            encode_seg(&event)
        );
        let raw: Value = self.http.get_json(&path).await?;
        let item = decode_timeline_event(self.codec, room_id, self.my_actor_id, &raw);
        let parent_target =
            extract_relation_parent_event(self.codec, &raw).filter(|&p| p != event_id);
        Ok((item, parent_target))
    }

    pub async fn fetch_messages(
        &self,
        room_id: RoomId,
        from_token: Option<&str>,
        limit: u32,
    ) -> DomainResult<TimelinePage> {
        let (page, _) = self
            .fetch_messages_with_targets(room_id, from_token, limit)
            .await?;
        Ok(page)
    }

    /// Fetches a backward `/messages` page AND extracts every target `MessageId` mutated
    /// by edits, reactions, threads, or redactions within the raw chunk so multi-event
    /// catch-up never misses mutations that fell outside Sliding Sync's 1-event window.
    pub async fn fetch_messages_with_targets(
        &self,
        room_id: RoomId,
        from_token: Option<&str>,
        limit: u32,
    ) -> DomainResult<(TimelinePage, Vec<MessageId>)> {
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
        let mut items: Vec<TimelineItem> = Vec::with_capacity(resp.chunk.len());
        for ev in &resp.chunk {
            if let Some(target_id) = extract_mutated_target_event(self.codec, ev) {
                mutated_targets.push(target_id);
            }
            if let Some(item) = decode_timeline_event(self.codec, room_id, self.my_actor_id, ev) {
                items.push(item);
            }
        }
        items.reverse();

        Ok((
            TimelinePage {
                items,
                next_batch: resp.end,
            },
            mutated_targets,
        ))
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
        let items = resp
            .chunk
            .iter()
            .filter_map(|ev| decode_timeline_event(self.codec, room_id, self.my_actor_id, ev))
            .collect();

        Ok(TimelinePage {
            items,
            next_batch: resp.next_batch,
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
        let items = resp
            .chunk
            .iter()
            .filter_map(|ev| decode_timeline_event(self.codec, room_id, self.my_actor_id, ev))
            .collect();

        Ok(TimelinePage {
            items,
            next_batch: resp.next_batch,
        })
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
        let room = self.codec.format_room(room_id);
        let path = format!(
            "/_matrix/client/v3/rooms/{}/read_markers",
            encode_seg(&room)
        );
        let mut body = json!({
            "m.fully_read": self.codec.format_event(fully_read),
        });
        if let Some(rr) = read_receipt {
            body["m.read"] = json!(self.codec.format_event(rr));
        }
        let _: Value = self.http.post_json(&path, &body).await?;
        Ok(())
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

fn build_text_content(body: &MessageBody) -> Value {
    let mut content = json!({
        "msgtype": "m.text",
        "body": body.plain,
    });
    if let Some(ref html) = body.html {
        content["format"] = json!("org.matrix.custom.html");
        content["formatted_body"] = json!(html);
    }
    content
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

pub(crate) fn encode_seg(raw: &str) -> String {
    url::form_urlencoded::byte_serialize(raw.as_bytes()).collect()
}
