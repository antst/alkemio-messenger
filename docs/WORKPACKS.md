# Work Packages (`WORKPACKS.md`)

| ID | Milestone | Scope | Status | Verification |
|---|---|---|---|---|
| **WP-M0** | Foundation | Architecture, UI Concept, RFC-0001, Backend Audit, Rust/UniFFI scaffold, Agentic CI/AGENTS scaffolding | Done | `make ci` |
| **WP-M1** | Rust Core MVP | `alkemio-store` (SQLite cache, drafts, persistent outbox, hierarchy cache, LRU media), `alkemio-matrix` (Sliding Sync loop, full DM/group/threads/reactions/edits/redactions/typing/receipts/presence/media/search/calls + contract tests), `alkemio-core` (TDLib orchestrator + outbox worker + call heartbeat), `alkemio-ffi` (full UniFFI surface + `FfiEventListener`) | Done (`20922a1`) | `make ci` + `amsg-reviewer` GATE PASS |
| **WP-M1b** | Live `server-go` Harness | Interactive CLI + integration test suite verified against local `alkem-io/server-go` dev stack (including `alkemio-messenger` OIDC client) | Done (`d5b860e`) | `make ci` + live `#263` e2e PASS + `amsg-reviewer` GATE PASS |
| **WP-M2** | macOS Native Shell | `clients/apple` `AlkemioAppleKit` + `AlkemioMac` SwiftUI app over XCFramework: Telegram 3-column layout, Keychain, `ASWebAuthenticationSession`, media cache/upload, threads inspector, search | Pending | macOS build + UI tests |
| **WP-M3** | Calls + Push + Polish | LiveKit Swift SDK integration, APNs push registration & deep links, room moderation UI, virtual contributor reset | Pending | End-to-end call & push test (native push release gated on `server-go#264`, `#265`, `#270`) |
| **WP-M4** | iOS / iPadOS Shell | `AmsgIOS` sharing `AlkemioAppleKit`, PushKit/CallKit, Notification Service Extension, iPadOS split-view | Pending | iOS/iPadOS build + `#263` real-device Provider × Platform OAuth matrix (MS/LinkedIn/GitHub/Cleverbase) |
| **WP-M5** | Android Shell | Jetpack Compose over UniFFI Kotlin bindings, Custom Tabs OAuth, FCM push, LiveKit Android + TelecomManager | Pending | Android build + tests + `#263` real-device Provider × Platform OAuth matrix (MS/LinkedIn/GitHub/Cleverbase) |
| **WP-M6** | Post-MVP Evolution | Mentions (post `server-go#232`), Spaces & Forums drill-down UI, Activity log view, Calendar module, Windows/Linux native shells | Pending | Per-module gates |
