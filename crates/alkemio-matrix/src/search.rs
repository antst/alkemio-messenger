use std::collections::HashMap;

use alkemio_domain::{ActorId, DomainResult, MatrixIdCodec, RoomId, SearchHit, SearchResults};
use serde::Deserialize;
use serde_json::{Value, json};

use crate::events::decode_timeline_event;
use crate::http::MatrixHttp;

#[derive(Deserialize)]
struct SearchResp {
    search_categories: SearchCategoriesResp,
}

#[derive(Deserialize)]
struct SearchCategoriesResp {
    room_events: Option<RoomEventsSearchResp>,
}

#[derive(Deserialize)]
struct RoomEventsSearchResp {
    #[serde(default)]
    count: u64,
    next_batch: Option<String>,
    #[serde(default)]
    results: Vec<SearchResultEntry>,
}

#[derive(Deserialize)]
struct SearchResultEntry {
    #[serde(default)]
    rank: f32,
    result: Value,
    context: Option<SearchEventContext>,
}

#[derive(Deserialize)]
struct SearchEventContext {
    #[serde(default)]
    events_before: Vec<Value>,
    #[serde(default)]
    events_after: Vec<Value>,
    #[serde(default)]
    profile_info: HashMap<String, SearchProfileInfo>,
}

#[derive(Deserialize)]
struct SearchProfileInfo {
    displayname: Option<String>,
    avatar_url: Option<String>,
}

/// Message search over `POST /_matrix/client/v3/search` adhering strictly to
/// `alkem-io/server-go`'s validated request schema (`room_events`, `keys: ["content.body"]`,
/// `order_by: "recent"`), while preserving returned surrounding context and sender profiles.
pub struct SearchOps<'a> {
    pub http: &'a MatrixHttp,
    pub codec: &'a MatrixIdCodec,
    pub my_actor_id: ActorId,
}

impl<'a> SearchOps<'a> {
    pub async fn search_messages(
        &self,
        search_term: &str,
        room_filter: Option<&[RoomId]>,
        limit: u32,
        next_batch: Option<&str>,
    ) -> DomainResult<SearchResults> {
        let mut filter = json!({
            "limit": limit.clamp(1, 100),
        });
        if let Some(rooms) = room_filter {
            let formatted: Vec<String> = rooms.iter().map(|r| self.codec.format_room(*r)).collect();
            filter["rooms"] = json!(formatted);
        }

        let body = json!({
            "search_categories": {
                "room_events": {
                    "search_term": search_term,
                    "keys": ["content.body"],
                    "order_by": "recent",
                    "filter": filter,
                    "event_context": {
                        "before_limit": 2,
                        "after_limit": 2,
                        "include_profile": true
                    }
                }
            }
        });

        let mut path = "/_matrix/client/v3/search".to_string();
        if let Some(batch) = next_batch {
            path.push_str("?next_batch=");
            path.push_str(&crate::messaging::encode_seg(batch));
        }

        let resp: SearchResp = self.http.post_json(&path, &body).await?;
        let Some(room_events) = resp.search_categories.room_events else {
            return Ok(SearchResults {
                hits: Vec::new(),
                approximate_count: 0,
                next_batch: None,
            });
        };

        let hits = room_events
            .results
            .into_iter()
            .filter_map(|entry| {
                let raw_room = entry.result.get("room_id")?.as_str()?;
                let room_id = self.codec.parse_room(raw_room).ok()?;
                let profiles = entry.context.as_ref().map(|c| &c.profile_info);

                let mut message =
                    decode_timeline_event(self.codec, room_id, self.my_actor_id, &entry.result)?;
                apply_profile(self.codec, &mut message, profiles);

                let (events_before, events_after) = match entry.context {
                    Some(ctx) => {
                        let before = ctx
                            .events_before
                            .iter()
                            .filter_map(|ev| {
                                let mut item = decode_timeline_event(
                                    self.codec,
                                    room_id,
                                    self.my_actor_id,
                                    ev,
                                )?;
                                apply_profile(self.codec, &mut item, Some(&ctx.profile_info));
                                Some(item)
                            })
                            .collect();
                        let after = ctx
                            .events_after
                            .iter()
                            .filter_map(|ev| {
                                let mut item = decode_timeline_event(
                                    self.codec,
                                    room_id,
                                    self.my_actor_id,
                                    ev,
                                )?;
                                apply_profile(self.codec, &mut item, Some(&ctx.profile_info));
                                Some(item)
                            })
                            .collect();
                        (before, after)
                    }
                    None => (Vec::new(), Vec::new()),
                };

                Some(SearchHit {
                    room_id,
                    message,
                    rank: entry.rank,
                    events_before,
                    events_after,
                })
            })
            .collect();

        Ok(SearchResults {
            hits,
            approximate_count: room_events.count,
            next_batch: room_events.next_batch,
        })
    }
}

fn apply_profile(
    codec: &MatrixIdCodec,
    item: &mut alkemio_domain::TimelineItem,
    profiles: Option<&HashMap<String, SearchProfileInfo>>,
) {
    let Some(profiles) = profiles else {
        return;
    };
    let key = codec.format_user(item.sender_id);
    if let Some(p) = profiles.get(&key) {
        item.sender_name = p.displayname.clone();
        item.sender_avatar_mxc = p.avatar_url.as_deref().and_then(crate::sanitize_mxc_uri);
    }
}
