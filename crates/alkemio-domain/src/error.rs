use thiserror::Error;

pub type DomainResult<T> = Result<T, DomainError>;

#[derive(Debug, Clone, Error)]
pub enum DomainError {
    #[error("invalid identifier: {0}")]
    InvalidId(String),

    #[error("invalid configuration: {0}")]
    InvalidConfig(String),

    #[error("authentication required: {0}")]
    Unauthenticated(String),

    #[error("second factor required before continuing")]
    SecondFactorRequired,

    #[error("permission denied: {0}")]
    Forbidden(String),

    #[error("not found: {0}")]
    NotFound(String),

    #[error("network error: {0}")]
    Network(String),

    #[error("protocol error: {0}")]
    Protocol(String),

    #[error("storage error: {0}")]
    Storage(String),

    #[error("rate limited (retry after {retry_after_ms} ms)")]
    RateLimited { retry_after_ms: u64 },

    #[error("memo is too large to export as PDF")]
    MemoPdfTooLarge,

    #[error("service temporarily unavailable: {0}")]
    Unavailable(String),
}
