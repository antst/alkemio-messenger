# AGENTS.md — Alkemio Engineering & Agentic Rules

Read this file before making any code, architecture, or documentation change in `/home/antst/amsg`.

## 1. Mission & Architectural Invariants

1. **Alkemio-first Rust core ("TDLib in Rust"), NOT "Element X with a Telegram skin".**
   - Reuse `matrix-sdk` selectively (Simplified Sliding Sync `MSC3575`, Ruma primitives, SQLite sync store, E2EE **disabled** to match `alkem-io/server-go`).
   - Own and complete the platform-independent logic in our own crates (`alkemio-domain`, `alkemio-store`, `alkemio-auth`, `alkemio-matrix`, `alkemio-graphql`, `alkemio-core`, `alkemio-ffi`, `alkemio-cli`).
   - **Never leak raw `matrix-sdk`, Ruma, or GraphQL wire types across `alkemio-core` or `alkemio-ffi`.** All public contracts use `alkemio-domain` / `alkemio-ffi` DTOs.
2. **Fully native UI shells over UniFFI.**
   - Order: **macOS** -> **iOS/iPadOS** -> **Android** -> **Windows/Linux**.
   - UI shells stay thin: reactive state, layout, animations, OS shims (`FfiSecureStore`, `ASWebAuthenticationSession`/Custom Tabs, APNs/FCM/PushKit, CallKit/TelecomManager, native LiveKit SDK).
   - **Rust-First DRY:** Whenever logic, state transitions, grouping/classification, formatting, or lifecycle policy is common across ports, implement it once in the Rust core (`alkemio-domain` / `alkemio-core` exposed via `alkemio-ffi` & `alkemio-cpp-bridge`) rather than duplicating it across Swift, Kotlin, and C++/QML.
   - **Cross-Port Finding Trace:** Whenever a bug, performance issue, or UX finding is discovered on any port (Apple, Android, or Qt Desktop), ALWAYS audit all other ports for the same defect before closing it.
3. **Telegram-grade UX & Day-1 Hierarchy Readiness.**
   - MVP ships complete **DMs & Group chats** (threads, replies, reactions, edits, redactions, typing, receipts, presence, media, search, LiveKit calls, push).
   - Domain models (`HierarchyNode`, `HierarchyScope`, `NavSection`, `RoomContext`) and UI navigation shells MUST remain ready for **multi-level Alkemio Spaces & Forums**, **Activity log**, and **Calendar** without refactoring. See [`docs/UI-CONCEPT.md`](docs/UI-CONCEPT.md).
4. **Backend discipline (`alkem-io/server-go`).**
   - Verify every Matrix/GraphQL/OIDC/Push assumption against actual `alkem-io/server-go` code.
   - Respect `server-go` strictness: `DecodeStrictJSON` (no unknown fields), `Authorization: Bearer` header on media routes (never `?access_token=`), `m.fully_read` via `/read_markers` (never `/receipt/m.fully_read`), canonical lowercase dashed UUID Matrix IDs.
   - Any required backend change is tracked as an explicit GitHub issue on `alkem-io/server-go` and linked in [`docs/backend-coordination.md`](docs/backend-coordination.md). Never silently work around a missing backend capability without documenting it.
   - Mentions wait on `alkem-io/server-go#232`.

## 2. Crate Dependency Rules

```text
alkemio-domain   (pure types, zero I/O, zero network, zero Matrix/GQL/FFI deps)
    ▲
    ├── alkemio-store    (SQLite local state, outbox, drafts, hierarchy cache, LRU media cache)
    ├── alkemio-auth     (OIDC PKCE, SecureStore trait, single-flight TokenManager)
    ├── alkemio-matrix   (matrix-sdk + MatrixHttp strict-JSON ops, Sliding Sync, Calls)
    └── alkemio-graphql  (typed Alkemio GraphQL client over TokenProvider)
            ▲
        alkemio-core     (unified TDLib-style engine orchestrating all above)
            ▲
        alkemio-ffi      (thin UniFFI proc-macro boundary -> Swift / Kotlin)
```

- `alkemio-domain` MUST NOT depend on `tokio`, `reqwest`, `rusqlite`, `matrix-sdk`, or `uniffi`.
- `alkemio-matrix` and `alkemio-graphql` MUST NOT depend on each other; they share auth only through `alkemio_auth::TokenProvider`.
- Every public `alkemio-ffi` change MUST verify both Swift and Kotlin `uniffi-bindgen` generation.

## 3. Verification & Quality Gates

Before requesting review or committing a milestone slice, run:

```bash
make ci
```

Which executes:
1. `cargo fmt --all -- --check`
2. `cargo clippy --workspace --all-targets -- -D warnings`
3. `cargo test --workspace`
4. `uniffi-bindgen` generation check for both Swift and Kotlin.

Every protocol adapter (`alkemio-matrix`, `alkemio-graphql`, `alkemio-auth`) MUST have automated contract tests asserting exact HTTP paths, auth headers, and strict JSON bodies.

## 4. Code Review & Sessionbus Workflow

- Request dedicated cross-review for every completed work package via Sessionbus: ask peer `seed` to recommend/assign a dedicated reviewer peer or lane, provide the exact commit SHA / diff range, changed files, test evidence, and open questions.
- Address all `GATE FAIL` / blocking findings with tests before marking a work package done in [`docs/WORKPACKS.md`](docs/WORKPACKS.md).
- Record durable architectural decisions in [`docs/DECISIONS.md`](docs/DECISIONS.md).
- Never invent silent flow-stopping limits, caps, or timeouts without documenting their rationale and confirming with the user.
