use amsg_domain::{ActorId, DomainResult, MatrixIdCodec, RoomId, SearchHit};
use serde::Deserialize;
use serde_json::{Value, json};

use crate::events::decode_timeline_event;
use crate::http::MatrixHttp;

#[derive(Debug, Clone)]
pub struct SearchResults {
    pub hits: Vec<SearchHit>,
    pub approximate_count: u64,
    pub next_batch: Option<String>,
}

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
}

/// Message search over `POST /_matrix/client/v3/search` adhering strictly to
/// `alkem-io/server-go`'s validated request schema (`room_events`, `keys: ["content.body"]`,
/// `order_by: "recent"`).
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
                let message =
                    decode_timeline_event(self.codec, room_id, self.my_actor_id, &entry.result)?;
                Some(SearchHit {
                    room_id,
                    message,
                    rank: entry.rank,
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
