use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::{DomainError, DomainResult};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct ActorId(pub Uuid);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct RoomId(pub Uuid);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct MessageId(pub Uuid);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct MediaId(pub Uuid);

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct DeviceId(pub String);

impl DeviceId {
    pub fn generate() -> Self {
        Self(Uuid::new_v4().to_string())
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

/// Canonical Alkemio Matrix identifier codec matching `alkem-io/server-go`:
/// - User ID:  `@<uuid>:<server>`
/// - Room ID:  `!<uuid>:<server>`
/// - Event ID: `$<uuid>`
/// - Media URI: `mxc://<server>/<uuid>`
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MatrixIdCodec {
    server_name: String,
}

impl MatrixIdCodec {
    pub fn new(server_name: impl Into<String>) -> DomainResult<Self> {
        let server_name = server_name.into();
        if server_name.trim().is_empty() {
            return Err(DomainError::InvalidConfig(
                "matrix server_name must not be empty".into(),
            ));
        }
        Ok(Self { server_name })
    }

    pub fn server_name(&self) -> &str {
        &self.server_name
    }

    pub fn format_user(&self, id: ActorId) -> String {
        format!("@{}:{}", id.0.hyphenated(), self.server_name)
    }

    pub fn parse_user(&self, raw: &str) -> DomainResult<ActorId> {
        let rest = raw
            .strip_prefix('@')
            .ok_or_else(|| DomainError::InvalidId(format!("expected @user:server, got {raw}")))?;
        let uuid = self.parse_scoped_uuid(rest, raw)?;
        Ok(ActorId(uuid))
    }

    pub fn format_room(&self, id: RoomId) -> String {
        format!("!{}:{}", id.0.hyphenated(), self.server_name)
    }

    pub fn parse_room(&self, raw: &str) -> DomainResult<RoomId> {
        let rest = raw
            .strip_prefix('!')
            .ok_or_else(|| DomainError::InvalidId(format!("expected !room:server, got {raw}")))?;
        let uuid = self.parse_scoped_uuid(rest, raw)?;
        Ok(RoomId(uuid))
    }

    pub fn format_event(&self, id: MessageId) -> String {
        format!("${}", id.0.hyphenated())
    }

    pub fn parse_event(&self, raw: &str) -> DomainResult<MessageId> {
        let rest = raw
            .strip_prefix('$')
            .ok_or_else(|| DomainError::InvalidId(format!("expected $event, got {raw}")))?;
        let uuid = parse_canonical_uuid(rest, raw)?;
        Ok(MessageId(uuid))
    }

    pub fn format_mxc(&self, id: MediaId) -> String {
        format!("mxc://{}/{}", self.server_name, id.0.hyphenated())
    }

    pub fn parse_mxc(&self, raw: &str) -> DomainResult<MediaId> {
        let rest = raw
            .strip_prefix("mxc://")
            .ok_or_else(|| DomainError::InvalidId(format!("expected mxc:// URI, got {raw}")))?;
        let (server, id_part) = rest
            .split_once('/')
            .ok_or_else(|| DomainError::InvalidId(format!("malformed mxc:// URI: {raw}")))?;
        if server != self.server_name {
            return Err(DomainError::InvalidId(format!(
                "foreign media server {server}, expected {}",
                self.server_name
            )));
        }
        let uuid = parse_canonical_uuid(id_part, raw)?;
        Ok(MediaId(uuid))
    }

    fn parse_scoped_uuid(&self, rest: &str, raw: &str) -> DomainResult<Uuid> {
        let (localpart, server) = rest
            .split_once(':')
            .ok_or_else(|| DomainError::InvalidId(format!("missing server suffix in {raw}")))?;
        if server != self.server_name {
            return Err(DomainError::InvalidId(format!(
                "server mismatch in {raw}: expected {}",
                self.server_name
            )));
        }
        parse_canonical_uuid(localpart, raw)
    }
}

fn parse_canonical_uuid(text: &str, raw: &str) -> DomainResult<Uuid> {
    let uuid = Uuid::parse_str(text)
        .map_err(|_| DomainError::InvalidId(format!("non-UUID identifier: {raw}")))?;
    if uuid.hyphenated().to_string() != text {
        return Err(DomainError::InvalidId(format!(
            "identifier must use canonical lowercase hyphenated UUID: {raw}"
        )));
    }
    Ok(uuid)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roundtrip_alkemio_matrix_ids() {
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        let u = Uuid::parse_str("01960f0c-6c2d-7a2b-8f1e-123456789abc").unwrap();

        let user_str = codec.format_user(ActorId(u));
        assert_eq!(user_str, "@01960f0c-6c2d-7a2b-8f1e-123456789abc:alkem.io");
        assert_eq!(codec.parse_user(&user_str).unwrap(), ActorId(u));

        let room_str = codec.format_room(RoomId(u));
        assert_eq!(room_str, "!01960f0c-6c2d-7a2b-8f1e-123456789abc:alkem.io");
        assert_eq!(codec.parse_room(&room_str).unwrap(), RoomId(u));

        let event_str = codec.format_event(MessageId(u));
        assert_eq!(event_str, "$01960f0c-6c2d-7a2b-8f1e-123456789abc");
        assert_eq!(codec.parse_event(&event_str).unwrap(), MessageId(u));

        let mxc = codec.format_mxc(MediaId(u));
        assert_eq!(mxc, "mxc://alkem.io/01960f0c-6c2d-7a2b-8f1e-123456789abc");
        assert_eq!(codec.parse_mxc(&mxc).unwrap(), MediaId(u));
    }

    #[test]
    fn rejects_foreign_or_non_canonical_ids() {
        let codec = MatrixIdCodec::new("alkem.io").unwrap();
        assert!(
            codec
                .parse_user("@01960f0c-6c2d-7a2b-8f1e-123456789abc:other.org")
                .is_err()
        );
        assert!(
            codec
                .parse_user("@01960F0C-6C2D-7A2B-8F1E-123456789ABC:alkem.io")
                .is_err()
        );
        assert!(
            codec
                .parse_mxc("mxc://other.org/01960f0c-6c2d-7a2b-8f1e-123456789abc")
                .is_err()
        );
    }
}
