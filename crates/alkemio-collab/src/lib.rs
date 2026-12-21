// SPDX-License-Identifier: EUPL-1.2

pub mod board;
#[cfg(feature = "net")]
mod board_session;
pub mod memo;
#[cfg(feature = "net")]
pub use board_session::{BoardSession, BoardViewer};

#[cfg(feature = "net")]
mod net;
#[cfg(feature = "net")]
mod presence;
#[cfg(feature = "net")]
mod session;
#[cfg(feature = "net")]
pub use session::{DocumentSession, JournalStore, StoredDocument};

mod wire;

use alkemio_domain::{DomainError, DomainResult};
use yrs::updates::decoder::Decode;
use yrs::{Doc, OffsetKind, Options, ReadTxn, Transact, Update};

const LOCAL: &str = "local";
const REMOTE: &str = "remote";

fn new_doc() -> Doc {
    // Yjs writes UTF-16 offsets. Use the yrs generator (53 bits in sync-enabled yrs).
    Doc::with_options(Options {
        offset_kind: OffsetKind::Utf16,
        ..Options::default()
    })
}

fn full_update(doc: &Doc) -> Vec<u8> {
    doc.transact()
        .encode_state_as_update_v1(&Default::default())
}

fn apply_update(doc: &Doc, bytes: &[u8]) -> DomainResult<()> {
    let update = Update::decode_v1(bytes).map_err(protocol)?;
    doc.transact_mut_with(REMOTE)
        .apply_update(update)
        .map_err(protocol)
}

fn protocol(error: impl std::fmt::Display) -> DomainError {
    DomainError::Protocol(error.to_string())
}
