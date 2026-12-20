use std::collections::HashMap;

use alkemio_domain::{
    ActorId, DomainError, DomainResult, MatrixIdCodec, PresenceState, RoomId, RoomMember,
    RoomMemberRole, UserDirectoryEntry, compute_avatar_color_index, compute_avatar_monogram,
};
use serde::Deserialize;
use serde_json::{Value, json};

use crate::http::MatrixHttp;
use crate::messaging::encode_seg;

#[derive(Deserialize)]
struct CreateRoomResp {
    room_id: String,
}

#[derive(Deserialize)]
struct UserDirectoryResp {
    #[serde(default)]
    results: Vec<UserDirectoryRow>,
}

#[derive(Deserialize)]
struct UserDirectoryRow {
    user_id: String,
    display_name: Option<String>,
    avatar_url: Option<String>,
}

#[derive(Deserialize)]
struct JoinedMembersResp {
    #[serde(default)]
    joined: HashMap<String, JoinedMemberProfile>,
}

#[derive(Deserialize)]
struct JoinedMemberProfile {
    display_name: Option<String>,
    avatar_url: Option<String>,
}

/// Complete DM & Group conversation management matching `alkem-io/server-go`'s strict
/// Matrix endpoints (names 3–128 chars, 1..=99 invitees, strict JSON decoding).
pub struct RoomOps<'a> {
    pub http: &'a MatrixHttp,
    pub codec: &'a MatrixIdCodec,
    pub my_actor_id: ActorId,
}

impl<'a> RoomOps<'a> {
    pub async fn search_user_directory(
        &self,
        search_term: &str,
        limit: u32,
    ) -> DomainResult<Vec<UserDirectoryEntry>> {
        let body = json!({
            "search_term": search_term,
            "limit": limit.clamp(1, 50),
        });
        let resp: UserDirectoryResp = self
            .http
            .post_json("/_matrix/client/v3/user_directory/search", &body)
            .await?;

        Ok(resp
            .results
            .into_iter()
            .filter_map(|row| {
                let actor_id = self.codec.parse_user(&row.user_id).ok()?;
                let label = row
                    .display_name
                    .as_deref()
                    .filter(|s| !s.trim().is_empty())
                    .unwrap_or(&row.user_id);
                let avatar_monogram = compute_avatar_monogram(label);
                let avatar_color_index = compute_avatar_color_index(&actor_id.0.to_string());
                Some(UserDirectoryEntry {
                    actor_id,
                    matrix_user_id: row.user_id,
                    display_name: row.display_name,
                    avatar_mxc: row.avatar_url.as_deref().and_then(crate::sanitize_mxc_uri),
                    avatar_monogram,
                    avatar_color_index,
                })
            })
            .collect())
    }

    pub async fn create_direct(&self, peer_actor_id: ActorId) -> DomainResult<RoomId> {
        let body = json!({
            "is_direct": true,
            "preset": "trusted_private_chat",
            "invite": [self.codec.format_user(peer_actor_id)],
        });
        let resp: CreateRoomResp = self
            .http
            .post_json("/_matrix/client/v3/createRoom", &body)
            .await?;
        self.codec.parse_room(&resp.room_id)
    }

    /// Reads the current user's `m.direct` global account-data map from
    /// `GET /_matrix/client/v3/user/{userId}/account_data/m.direct`, returning an empty
    /// map when the server reports `404 M_NOT_FOUND`.
    pub async fn get_direct_rooms(&self) -> DomainResult<HashMap<ActorId, Vec<RoomId>>> {
        let my_mxid = self.codec.format_user(self.my_actor_id);
        let path = format!(
            "/_matrix/client/v3/user/{}/account_data/m.direct",
            encode_seg(&my_mxid)
        );
        let raw: HashMap<String, Vec<String>> = match self.http.get_json(&path).await {
            Ok(map) => map,
            Err(DomainError::NotFound(_)) => return Ok(HashMap::new()),
            Err(err) => return Err(err),
        };
        let mut out: HashMap<ActorId, Vec<RoomId>> = HashMap::new();
        for (mxid, room_ids) in raw {
            let Ok(actor_id) = self.codec.parse_user(&mxid) else {
                continue;
            };
            let parsed_rooms: Vec<RoomId> = room_ids
                .iter()
                .filter_map(|rid| self.codec.parse_room(rid).ok())
                .collect();
            if !parsed_rooms.is_empty() {
                out.entry(actor_id).or_default().extend(parsed_rooms);
            }
        }
        Ok(out)
    }

    pub async fn create_group(
        &self,
        name: Option<&str>,
        topic: Option<&str>,
        invitees: &[ActorId],
        avatar_mxc: Option<&str>,
    ) -> DomainResult<RoomId> {
        if invitees.is_empty() || invitees.len() > 99 {
            return Err(DomainError::InvalidConfig(
                "group conversation requires 1 to 99 invitees".into(),
            ));
        }
        let trimmed_name = name.map(str::trim).filter(|s| !s.is_empty());
        if let Some(n) = trimmed_name {
            let trimmed_len = n.chars().count();
            if !(3..=128).contains(&trimmed_len) {
                return Err(DomainError::InvalidConfig(
                    "group name must be 3 to 128 characters when provided".into(),
                ));
            }
        }

        let invite: Vec<String> = invitees
            .iter()
            .map(|id| self.codec.format_user(*id))
            .collect();

        let mut body = json!({
            "is_direct": false,
            "preset": "private_chat",
            "invite": invite,
        });
        if let Some(n) = trimmed_name {
            body["name"] = json!(n);
        }
        if let Some(t) = topic {
            body["topic"] = json!(t);
        }
        if let Some(mxc) = avatar_mxc {
            body["initial_state"] = json!([{
                "type": "m.room.avatar",
                "state_key": "",
                "content": { "url": mxc }
            }]);
        }

        let resp: CreateRoomResp = self
            .http
            .post_json("/_matrix/client/v3/createRoom", &body)
            .await?;
        self.codec.parse_room(&resp.room_id)
    }

    pub async fn list_members(&self, room_id: RoomId) -> DomainResult<Vec<RoomMember>> {
        let room = self.codec.format_room(room_id);
        let joined_path = format!(
            "/_matrix/client/v3/rooms/{}/joined_members",
            encode_seg(&room)
        );
        let pl_path = format!(
            "/_matrix/client/v3/rooms/{}/state/m.room.power_levels",
            encode_seg(&room)
        );

        let joined: JoinedMembersResp = self.http.get_json(&joined_path).await?;
        let power_levels: Value = self.http.get_json(&pl_path).await.unwrap_or(Value::Null);
        let users_pl = power_levels.get("users").and_then(Value::as_object);
        let default_pl = power_levels
            .get("users_default")
            .and_then(Value::as_i64)
            .unwrap_or(0);

        let mut members: Vec<RoomMember> = joined
            .joined
            .into_iter()
            .filter_map(|(user_id, profile)| {
                let actor_id = self.codec.parse_user(&user_id).ok()?;
                let level = users_pl
                    .and_then(|m| m.get(&user_id))
                    .and_then(Value::as_i64)
                    .unwrap_or(default_pl);
                let label = profile
                    .display_name
                    .as_deref()
                    .filter(|s| !s.trim().is_empty())
                    .unwrap_or(&user_id);
                let avatar_monogram = compute_avatar_monogram(label);
                let avatar_color_index = compute_avatar_color_index(&actor_id.0.to_string());
                Some(RoomMember {
                    actor_id,
                    matrix_user_id: user_id,
                    display_name: profile.display_name,
                    avatar_mxc: profile
                        .avatar_url
                        .as_deref()
                        .and_then(crate::sanitize_mxc_uri),
                    avatar_monogram,
                    avatar_color_index,
                    role: RoomMemberRole::from_power_level(level),
                    presence: PresenceState::Offline,
                })
            })
            .collect();

        members.sort_by(|a, b| {
            b.role
                .to_power_level()
                .cmp(&a.role.to_power_level())
                .then_with(|| a.display_name.cmp(&b.display_name))
        });
        Ok(members)
    }

    pub async fn invite(&self, room_id: RoomId, actor_id: ActorId) -> DomainResult<()> {
        let room = self.codec.format_room(room_id);
        let path = format!("/_matrix/client/v3/rooms/{}/invite", encode_seg(&room));
        let _: Value = self
            .http
            .post_json(
                &path,
                &json!({ "user_id": self.codec.format_user(actor_id) }),
            )
            .await?;
        Ok(())
    }

    pub async fn kick(
        &self,
        room_id: RoomId,
        actor_id: ActorId,
        reason: Option<&str>,
    ) -> DomainResult<()> {
        self.moderate(room_id, "kick", actor_id, reason).await
    }

    pub async fn ban(
        &self,
        room_id: RoomId,
        actor_id: ActorId,
        reason: Option<&str>,
    ) -> DomainResult<()> {
        self.moderate(room_id, "ban", actor_id, reason).await
    }

    pub async fn unban(&self, room_id: RoomId, actor_id: ActorId) -> DomainResult<()> {
        self.moderate(room_id, "unban", actor_id, None).await
    }

    pub async fn leave(&self, room_id: RoomId) -> DomainResult<()> {
        let room = self.codec.format_room(room_id);
        let path = format!("/_matrix/client/v3/rooms/{}/leave", encode_seg(&room));
        let _: Value = self.http.post_json(&path, &json!({})).await?;
        Ok(())
    }

    pub async fn set_room_name(&self, room_id: RoomId, name: &str) -> DomainResult<()> {
        let trimmed = name.trim();
        let len = trimmed.chars().count();
        if !(3..=128).contains(&len) {
            return Err(DomainError::InvalidConfig(
                "room name must be 3 to 128 characters".into(),
            ));
        }
        let room = self.codec.format_room(room_id);
        let path = format!(
            "/_matrix/client/v3/rooms/{}/state/m.room.name",
            encode_seg(&room)
        );
        let _: Value = self
            .http
            .put_json(&path, &json!({ "name": trimmed }))
            .await?;
        Ok(())
    }

    pub async fn set_room_avatar(
        &self,
        room_id: RoomId,
        mxc_uri: Option<&str>,
    ) -> DomainResult<()> {
        let url_value = match mxc_uri.map(str::trim).filter(|s| !s.is_empty()) {
            Some(mxc) => {
                if !mxc.starts_with("mxc://") {
                    return Err(DomainError::InvalidConfig(
                        "room avatar URL must be an mxc:// URI".into(),
                    ));
                }
                mxc
            }
            None => "",
        };
        let room = self.codec.format_room(room_id);
        let path = format!(
            "/_matrix/client/v3/rooms/{}/state/m.room.avatar",
            encode_seg(&room)
        );
        let _: Value = self
            .http
            .put_json(&path, &json!({ "url": url_value }))
            .await?;
        Ok(())
    }

    /// Lists banned members of a room (`GET /_matrix/client/v3/rooms/{roomId}/members?membership=ban`).
    pub async fn list_banned_members(
        &self,
        room_id: RoomId,
    ) -> DomainResult<Vec<UserDirectoryEntry>> {
        let room = self.codec.format_room(room_id);
        let path = format!(
            "/_matrix/client/v3/rooms/{}/members?membership=ban",
            encode_seg(&room)
        );
        #[derive(Deserialize)]
        struct Resp {
            #[serde(default)]
            chunk: Vec<Value>,
        }
        let resp: Resp = self.http.get_json(&path).await?;
        let mut out: Vec<UserDirectoryEntry> = resp
            .chunk
            .into_iter()
            .filter_map(|ev| {
                let state_key = ev.get("state_key").and_then(Value::as_str)?;
                let actor_id = self.codec.parse_user(state_key).ok()?;
                let content = ev.get("content");
                let display_name = content
                    .and_then(|c| c.get("displayname"))
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(ToOwned::to_owned);
                let avatar_mxc = content
                    .and_then(|c| c.get("avatar_url"))
                    .and_then(Value::as_str)
                    .and_then(crate::sanitize_mxc_uri);
                let label = display_name.as_deref().unwrap_or(state_key);
                let avatar_monogram = compute_avatar_monogram(label);
                let avatar_color_index = compute_avatar_color_index(&actor_id.0.to_string());
                Some(UserDirectoryEntry {
                    actor_id,
                    matrix_user_id: state_key.to_string(),
                    display_name,
                    avatar_mxc,
                    avatar_monogram,
                    avatar_color_index,
                })
            })
            .collect();
        out.sort_by(|a, b| {
            a.display_name
                .cmp(&b.display_name)
                .then_with(|| a.actor_id.0.cmp(&b.actor_id.0))
        });
        Ok(out)
    }

    pub async fn set_member_role(
        &self,
        room_id: RoomId,
        actor_id: ActorId,
        role: RoomMemberRole,
    ) -> DomainResult<()> {
        let room = self.codec.format_room(room_id);
        let path = format!(
            "/_matrix/client/v3/rooms/{}/state/m.room.power_levels",
            encode_seg(&room)
        );
        let mut current: Value = self.http.get_json(&path).await?;
        let user_id = self.codec.format_user(actor_id);
        if let Some(users) = current.get_mut("users").and_then(Value::as_object_mut) {
            users.insert(user_id, json!(role.to_power_level()));
        } else {
            current["users"] = json!({ user_id: role.to_power_level() });
        }
        let _: Value = self.http.put_json(&path, &current).await?;
        Ok(())
    }

    /// Sets or removes a Matrix room tag (e.g., `m.favourite` for pinned chats,
    /// `m.lowpriority` for archived chats, or custom `u.<folder>` tags).
    pub async fn set_room_tag(
        &self,
        room_id: RoomId,
        tag: &str,
        order: Option<f64>,
    ) -> DomainResult<()> {
        let user = self.codec.format_user(self.my_actor_id);
        let room = self.codec.format_room(room_id);
        let path = format!(
            "/_matrix/client/v3/user/{}/rooms/{}/tags/{}",
            encode_seg(&user),
            encode_seg(&room),
            encode_seg(tag)
        );
        let body = match order {
            Some(o) => json!({ "order": o }),
            None => json!({}),
        };
        let _: Value = self.http.put_json(&path, &body).await?;
        Ok(())
    }

    pub async fn delete_room_tag(&self, room_id: RoomId, tag: &str) -> DomainResult<()> {
        let user = self.codec.format_user(self.my_actor_id);
        let room = self.codec.format_room(room_id);
        let path = format!(
            "/_matrix/client/v3/user/{}/rooms/{}/tags/{}",
            encode_seg(&user),
            encode_seg(&room),
            encode_seg(tag)
        );
        let _: Value = self.http.delete_json(&path).await?;
        Ok(())
    }

    /// Reads a user-level Matrix account data document (`GET /_matrix/client/v3/user/{userId}/account_data/{eventType}`).
    /// Returns `Ok(None)` cleanly on HTTP 404 (not set or not yet supported by server).
    pub async fn get_user_account_data(&self, event_type: &str) -> DomainResult<Option<Value>> {
        let user = self.codec.format_user(self.my_actor_id);
        let path = format!(
            "/_matrix/client/v3/user/{}/account_data/{}",
            encode_seg(&user),
            encode_seg(event_type)
        );
        match self.http.get_json::<Value>(&path).await {
            Ok(v) => Ok(Some(v)),
            Err(DomainError::NotFound(_)) => Ok(None),
            Err(err) => Err(err),
        }
    }

    /// Writes a user-level Matrix account data document (`PUT /_matrix/client/v3/user/{userId}/account_data/{eventType}`).
    pub async fn put_user_account_data(
        &self,
        event_type: &str,
        content: &Value,
    ) -> DomainResult<()> {
        let user = self.codec.format_user(self.my_actor_id);
        let path = format!(
            "/_matrix/client/v3/user/{}/account_data/{}",
            encode_seg(&user),
            encode_seg(event_type)
        );
        let _: Value = self.http.put_json(&path, content).await?;
        Ok(())
    }

    /// Reads the server-issued Matrix profile (`GET /_matrix/client/v3/profile/{userId}`),
    /// returning `(displayname, avatar_url)` where `avatar_url` carries `server-go`'s exact
    /// Matrix media locator ID (`mxc://<server_name>/<avatar_locator_id>`).
    pub async fn get_profile(
        &self,
        actor_id: ActorId,
    ) -> DomainResult<(Option<String>, Option<String>)> {
        let user = self.codec.format_user(actor_id);
        let path = format!("/_matrix/client/v3/profile/{}", encode_seg(&user));
        #[derive(Deserialize)]
        struct Resp {
            displayname: Option<String>,
            avatar_url: Option<String>,
        }
        let resp: Resp = self.http.get_json(&path).await?;
        Ok((
            resp.displayname,
            resp.avatar_url.as_deref().and_then(crate::sanitize_mxc_uri),
        ))
    }

    async fn moderate(
        &self,
        room_id: RoomId,
        action: &str,
        actor_id: ActorId,
        reason: Option<&str>,
    ) -> DomainResult<()> {
        let room = self.codec.format_room(room_id);
        let path = format!("/_matrix/client/v3/rooms/{}/{action}", encode_seg(&room));
        let mut body = json!({ "user_id": self.codec.format_user(actor_id) });
        if let Some(r) = reason {
            body["reason"] = json!(r);
        }
        let _: Value = self.http.post_json(&path, &body).await?;
        Ok(())
    }
}
