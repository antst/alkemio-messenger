pub mod error;
pub mod hierarchy;
pub mod ids;
pub mod message;
pub mod room;
pub mod session;

pub use error::{DomainError, DomainResult};
pub use hierarchy::{BreadcrumbItem, ChatFilter, ContainerKind, HierarchyNode, NavSection, RoomContext};
pub use ids::{ActorId, DeviceId, MatrixIdCodec, MediaId, MessageId, RoomId};
pub use message::{
    CallSummary, MediaAttachment, Mentions, MessageBody, MessageContent, ReactionGroup,
    ReplyPreview, SearchHit, SendState, ThreadSummary, TimelineItem,
};
pub use room::{PresenceState, RoomCapabilities, RoomKind, RoomSummary};
pub use session::{AuthSession, PushSubscriptionInfo, PushTransport, ViewerProfile};
