# WP-WEB — Alkemio Web / PWA Client (Rust-to-WASM Web Worker + Thin Clarity Web UI)

**Status:** Defined (scheduled after `v0.0.1`)  
**Decision Record:** `ADR-0015` in [`docs/DECISIONS.md`](DECISIONS.md)

## 1. Goal & Architectural Invariant

Ship an installable **Alkemio Messenger Web / PWA client** (`clients/web/`) powered by the **same Rust core (`alkemio-core`) compiled to `wasm32-unknown-unknown` inside a Dedicated Web Worker**, paired with a thin, accessible HTML/CSS/TypeScript UI shell styled directly from `design/tokens.json`, `design/strings.json`, `design/commands.json`, and our 69 Lucide SVGs.

- **Never** compile a canvas/Qt-WASM shell for messaging (preserves native browser text selection, IME, spellcheck, screen readers, keyboard navigation, and mobile Safari/Chrome ergonomics).
- **Never** leak raw `matrix-sdk`, Ruma, GraphQL, or `yrs` wire types across the JS/WASM boundary (`crates/alkemio-wasm` exposes only `alkemio-domain` DTOs and the TDLib-style command/event contract).
- Runs standalone (e.g., `chat.alkem.io` PWA with Service Worker caching) and remains cleanly embeddable inside `alkem-io/client-web`.

## 2. Crate & Runtime Adaptation Plan

| Layer | Native Today | `wasm32-unknown-unknown` Strategy |
|---|---|---|
| `alkemio-domain` | Pure Rust, zero I/O | **Unchanged** (100% WASM-compatible today) |
| `alkemio-store` | `rusqlite` (bundled C SQLite + WAL) + `std::fs` media cache | Introduce storage backend trait; implement **SQLite-WASM over OPFS** (inside Web Worker, reusing exact SQL schema & queries) or IndexedDB fallback + Cache Storage / OPFS LRU media cache |
| `alkemio-matrix` & `alkemio-graphql` | `reqwest 0.12`, `matrix-sdk 0.18`, `tokio` | `reqwest` uses browser `fetch()`; `matrix-sdk` uses `js` + `indexeddb` features; thin `#[cfg(target_arch = "wasm32")]` runtime adapter (`wasm_bindgen_futures::spawn_local`, `gloo-timers`, `?Send` futures) |
| `alkemio-auth` | `LoopbackCallbackServer` + OS keychain | Browser OIDC PKCE redirect/popup (`/callback`) + memory / IndexedDB token store (or BFF/HttpOnly cookie when deployed same-origin) |
| `crates/alkemio-wasm` | — | New thin `wasm-bindgen` crate wrapping `alkemio-core` inside a Dedicated Web Worker (`postMessage` RPC + event push stream) |
| LiveKit Calls | Native Swift / Kotlin / `alkemio-calls` | Official `livekit-client` JS SDK + browser WebRTC directly in `clients/web/`, driven by Rust MatrixRTC signaling (`join_call`, `leave_call_attempt`, `send_call_notify`) |
| Design System | Swift / QML / Kotlin generators | Extend `scripts/gen-design-assets.py` to emit `tokens.css` (Light/Dark/High-Contrast custom properties), `strings.ts`, and `commands.ts` |

## 3. Phased Breakdown

### `WP-WEB-1` — Rust Core `wasm32` Portability & `crates/alkemio-wasm`
1. Add `wasm32-unknown-unknown` feature/cfg gating to `alkemio-store`, `alkemio-auth`, `alkemio-matrix`, `alkemio-graphql`, and `alkemio-core` without breaking native builds or weakening native `Send` bounds.
2. Implement OPFS-backed SQLite-WASM (or IndexedDB) storage backend behind `alkemio-store`'s store trait + Cache Storage/OPFS media cache.
3. Build `crates/alkemio-wasm` (`wasm-bindgen` + TypeScript `.d.ts` generation) executing `alkemio-core` inside a Dedicated Web Worker with typed command RPC and event streaming.
4. Add `cargo check --target wasm32-unknown-unknown -p alkemio-wasm` + headless `wasm-pack test` / Playwright contract tests to `make ci` and `.github/workflows/ci.yml`.
5. Verify CORS & OIDC redirect URI requirements with `alkem-io/server-go` (documented in [`docs/backend-coordination.md`](backend-coordination.md)), plus graceful URL link-preview handling when browser CORS blocks direct third-party fetches.

### `WP-WEB-2` — Thin Clarity Web / PWA Shell (`clients/web/`)
1. Extend `scripts/gen-design-assets.py` to emit `tokens.css`, `strings.ts`, `commands.ts`, and SVG icon sprite/components.
2. Build thin TypeScript/React (or Solid) Clarity shell matching macOS/Qt/Android 1:1:
   - Adaptive 3-column desktop + responsive mobile/tablet layout, `4 · 8 · 16` timeline rhythm + `surfaceOwn` turn panels, virtualized timeline with exact top-edge anchoring, `⌘K`/`Ctrl+K` Quick Switcher, custom & reorderable chat folders (with mouse-wheel horizontal scroll + persisted width & last folder).
   - Full Markdown, mentions, reactions, emoji picker, media lightbox, voice notes (MediaRecorder/WebAudio), threads, search, Group "Read by", Inspector, Profile & Privacy settings, Alkemio Notifications feed.
   - LiveKit WebRTC calls (`livekit-client`) with `getDisplayMedia` screen share and single Clarity Call Stage / Minimized Bar.
   - PWA manifest, Service Worker asset caching (~2–4 MB gzipped WASM cached locally), Web Notifications API, and Visual QA Playwright screenshot suite (Light/Dark/High-Contrast, Desktop + Mobile).

## 4. Verification Gates
- `make ci` (including `wasm32-unknown-unknown` build & contract tests)
- `amsg-reviewer-opus` `GATE PASS` on `WP-WEB-1` and `WP-WEB-2`
- `ui-qa` `VISUAL QA PASS` on Light/Dark/High-Contrast Desktop & Mobile Playwright captures
- Live E2E check against `alkem.io` (OIDC PKCE redirect, Sliding Sync, DMs/groups, media, LiveKit call)
