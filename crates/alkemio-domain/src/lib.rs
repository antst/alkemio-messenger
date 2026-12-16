pub mod error;
pub mod hierarchy;
pub mod ids;
pub mod message;
pub mod ops;
pub mod room;
pub mod session;

pub use error::{DomainError, DomainResult};
pub use hierarchy::{
    BreadcrumbItem, ChatFilter, ContainerKind, HierarchyNode, NavSection, RoomContext,
};
pub use ids::{ActorId, DeviceId, MatrixIdCodec, MediaId, MessageId, RoomId};
pub use message::{
    CallSummary, MediaAttachment, Mentions, MessageBody, MessageContent, ReactionGroup,
    ReplyPreview, SearchHit, SearchResults, SendState, ThreadSummary, TimelineItem, TimelinePage,
};
pub use ops::{
    CallParticipant, Draft, HierarchyScope, LiveKitJoinCredentials, MediaVariant, OutboxItem,
    OutboxPayload, OutboxState, RoomMember, RoomMemberRole, SyncStatus, UserDirectoryEntry,
};
pub use room::{PresenceState, RoomCapabilities, RoomKind, RoomSummary};
pub use session::{AuthSession, PushSubscriptionInfo, PushTransport, ViewerProfile};
