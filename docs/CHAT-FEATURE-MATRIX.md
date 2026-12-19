# In-Chat Functionality Matrix (`CHAT-FEATURE-MATRIX.md`)

Systematic completeness audit of Alkemio Messenger's **People & Group Chats** against the **Telegram + Discord + Microsoft Teams + `alkem-io/client-web`** bar so every gap is tracked, prioritized, and closed methodically across **macOS, Linux/Windows (Qt 6/QML), iOS/iPadOS, and Android** rather than ad hoc.

Legend:
- **Done**: Shipped in Rust core + macOS UI with tests.
- **Core Only**: Implemented in Rust (`alkemio-core` / `alkemio-ffi`), missing native UI wiring.
- **Partial**: Basic implementation exists, missing full Telegram / `client-web` parity.
- **Missing**: Not yet implemented.
- **Blocked**: Waiting on an explicit `alkem-io/server-go` issue.

---

## 1. Composer, Input & Rich Text Formatting

| # | Capability | Priority | Rust Core | macOS UI | Notes / Target Behavior |
|---|---|---|---|---|---|
| 1.1 | Multiline input (`Shift+Enter` always newline) | P0 | N/A | **Done** | `ComposerTextInput` (`NSTextView`) in main & thread composers |
| 1.2 | Configurable send key (`Enter` vs `⌘/Ctrl+Enter`) | P0 | N/A | **Done** | Persisted via UserDefaults + Settings picker |
| 1.3 | Per-room persistent drafts (survive restart) | P0 | **Done** | **Done** | `alkemio-store` drafts table + debounced save |
| 1.4 | Per-thread drafts (isolated by room + thread root) | P0 | **Done** | **Done** | Shipped in WP-M3b (`eede248`): `alkemio-store` `thread_drafts` table with revision-fenced `clear_draft_rev` & restart survival |
| 1.5 | **Inline & fenced Markdown code** (`` `code` ``, ```` ```lang ````) | P0 | **Done** | **Done** | Pure client-side HTML generation + safe parser + copy button |
| 1.6 | **Full Markdown formatting** (`**bold**`, `*italic*`, `~~strike~~`, `[text](url)`, `> quote`, bullet/numbered lists, `\|\|spoiler\|\|`) | P0 | **Done** | **Done** | Shipped in WP-M2d (`23ba84b`), ADR-0010 CommonMark §6.1 code-before-spoiler + safe Matrix HTML parser & preview spoiler masking |
| 1.7 | **Right-click text "Transformations" context menu** (Bold, Italic, Strikethrough, Monospace, Quote, Spoiler, Create Link, Clear Formatting + `⌘B`/`⌘I`/`⌘⇧X`/`⌘⇧M`/`⌘K`) | P0 | N/A | **Done** | Shipped in WP-M2d (`23ba84b`) on `AlkemioComposerNSTextView` with Apple Intelligence Writing Tools preserved |
| 1.8 | **Emoji picker in composer** (insert emojis into messages, full Unicode set matching `client-web` `emoji-picker-react`, search, categories, recently used, plus `:shortcode:` autocomplete) | P0 | **Done** | **Done** | Shipped in WP-M2d (`23ba84b`): searchable full Unicode emoji popover + `:shortcode:` popup + recent emojis |
| 1.9 | **Undo/Redo per conversation & thread** | P1 | N/A | **Done** | Per-composer `UndoManager` isolated across switches |
| 1.10 | **Edit last sent message with `↑` arrow** in empty composer + `Esc` to cancel edit/reply | P1 | **Done** | **Done** | Shipped in WP-M2e (`3c79905`) |
| 1.11 | **`@mentions` autocomplete & pills** | P1 | **Done** | **Done** | Shipped in WP-M2f (`ea0a85e`) against `alkem-io/server-go#232` (`m.mentions.user_ids` + `room`, occurrence-bound autocomplete on macOS & iOS, incoming mention highlight) |
| 1.12 | **Draft preservation on failed send / offline queue** | P0 | **Done** | **Done** | Optimistic local echo + persistent outbox retry/cancel |

---

## 2. Media, Clipboard & Attachments

| # | Capability | Priority | Rust Core | macOS UI | Notes / Target Behavior |
|---|---|---|---|---|---|
| 2.1 | File picker & drag-and-drop upload | P0 | **Done** | **Done** | Authenticated Bearer upload + outbox |
| 2.2 | **Copy-paste images & files from clipboard (`⌘V`)** | P0 | **Done** | **Done** | Shipped in WP-M2d (`23ba84b`): `NSPasteboard` PNG/TIFF/fileURL paste -> attachment staging preview with optional caption |
| 2.3 | **Attachment staging preview + caption before send** (multi-file queue, image thumbnail, remove item, caption input) | P0 | **Done** | **Done** | Shipped in WP-M2d (`23ba84b`): unified across main composer, thread composer, drag-drop, paste, and file picker with failed-send caption & context preservation |
| 2.4 | **Full-screen image / media lightbox viewer** (fit-to-window, zoom, pan, copy image, Save As / Show in Folder, prev/next navigation) | P0 | **Partial** | **Partial** | Basic sheet shipped in WP-M2d (`23ba84b`); fit-to-window zoom/pan overlay & prev/next carousel planned in **WP-UI2** (full paged media index in **WP-UI5**) |
| 2.5 | **Upload / download progress indicator & cancel** | P1 | **Done** | **Done** | Shipped in WP-M3b (`eede248`): streaming byte progress events (`CoreEvent::MediaTransferProgress`), `cancel_media_transfer`, and progress/cancel overlays in Apple UI |
| 2.6 | **Inline video & audio playback** | P1 | **Done** | **Done** | Shipped in WP-M3b (`eede248`): inline `AVKit` video player & Telegram-style audio/voice-note scrubber with MIME-aware `AVPlayableFileResolver` |
| 2.7 | **Voice notes recording + waveform mini-player** | P2 | **Partial** | **Missing** | `org.matrix.msc3245.voice` marker blocked on `alkem-io/server-go#266`; basic `m.audio` works today |
| 2.8 | **Drag-out / Quick Look (`Space`) on media attachments** | P2 | N/A | **Missing** | Native macOS `QLPreviewPanel` integration |

---

## 3. Links, URLs & Rich Previews

| # | Capability | Priority | Rust Core | macOS UI | Notes / Target Behavior |
|---|---|---|---|---|---|
| 3.1 | **Clickable auto-detected URLs & emails in messages** | P0 | **Done** | **Done** | Shipped in WP-M2d (`23ba84b`): O(N) Markdown/HTML linkification with anti-spoofing labels |
| 3.2 | **URL / Link preview cards (OpenGraph unfurling)** — title, description, site name, thumbnail image, toggleable in Settings (privacy control) | P0 | **Done** | **Done** | Shipped in WP-M2e (`3c79905`): SSRF-safe public `http`/`https` OpenGraph fetcher, local static PNG image cache, SQLite TTL cache, spoiler/code/redacted URL exclusion, Settings toggle |
| 3.3 | **Copy Link / Open in Browser context action on URLs** | P1 | N/A | **Done** | Shipped in WP-M3b (`eede248`): right-click `"Open Link in Browser"` / `"Copy Link"` on message links & URL preview cards |

---

## 4. Emojis & Reactions

| # | Capability | Priority | Rust Core | macOS UI | Notes / Target Behavior |
|---|---|---|---|---|---|
| 4.1 | Quick reaction bar on message hover/context menu | P0 | **Done** | **Done** | Shipped in WP-M2d (`23ba84b`) with quick bar + `+` full picker |
| 4.2 | **Full Unicode emoji picker for reactions** (matching `client-web`'s `emoji-picker-react` full set: Smileys, People, Nature, Food, Travel, Activities, Objects, Symbols, Flags + search + skin tones + recently used) | P0 | **Done** | **Done** | Shipped in WP-M2d (`23ba84b`), shared with composer emoji picker |
| 4.3 | **Toggle own reaction on click (add / un-react via redaction)** | P0 | **Done** | **Done** | Shipped in WP-M2d (`23ba84b`): authoritative `toggle_reaction` with server `/relations` pagination + fenced SQLite reconciliation |
| 4.4 | **Reaction hover tooltip with reactor names & anchored tabbed "Reactions" popover** | P1 | **Partial** | **Partial** | On-demand `list_message_reactions` shipped in WP-M2f (`ea0a85e`); instant tooltip previews + pill-anchored 300 px tabbed popover (removing separate people button) planned in **WP-UI2** |
| 4.5 | **Jumbo emojis** (1–3 emoji-only messages rendered larger like Telegram) | P2 | N/A | **Missing** | Pure presentation polish in `RichMessageView` |

---

## 5. Messages, Replies, Threads & Actions

| # | Capability | Priority | Rust Core | macOS UI | Notes / Target Behavior |
|---|---|---|---|---|---|
| 5.1 | Optimistic send + outbox retry/cancel + send-state icons | P0 | **Done** | **Done** | Local echo -> sent check -> error retry/cancel |
| 5.2 | Reply with quote preview & jump-to-quoted-message | P0 | **Done** | **Done** | Shipped in WP-M2e (`3c79905`): clickable quote bar scrolls to & briefly highlights target message |
| 5.3 | Double-click message to reply (Telegram macOS) | P1 | N/A | **Done** | Shipped in WP-M3b (`eede248`): double-click reply on macOS & iOS |
| 5.4 | Inline edit own message + `(edited)` marker | P0 | **Done** | **Done** | Works end-to-end |
| 5.5 | Delete / redact own message (with confirmation) | P0 | **Done** | **Done** | Shipped in WP-M2e (`3c79905`): explicit delete confirmation dialog |
| 5.6 | **Copy message text & selectable partial text inside bubbles** | P0 | N/A | **Done** | Shipped in WP-M3b (`eede248`): explicit `"Copy Message"` action + selectable text inside native timeline cells |
| 5.7 | **Forward message to another chat** | P1 | **Done** | **Done** | Shipped in WP-M3b (`eede248`): `forward_message` (mention stripping, source redaction fence, open-FD/bytes staging immune to LRU cache eviction) + Apple forward room picker |
| 5.8 | **Multi-select messages** (copy / forward / delete batch) | P2 | N/A | **Missing** | Telegram-style bulk selection mode |
| 5.9 | Threads inspector (open thread, reply, reply count badge, per-thread drafts) | P0 | **Done** | **Done** | Full thread support; add thread unread indicators |
| 5.10 | **Scroll-to-bottom floating pill (`↓ N new`) + unread divider ("New Messages")** | P0 | **Done** | **Done** | Shipped in WP-M2e (`3c79905`): Telegram-exact upper-third (`y: 0.25`) `"Unread Messages"` divider, instant snap (zero scroll-through), non-eager `markRead`, floating `↓ N` button, causally sound `m.fully_read` / `m.read` tracking |
| 5.11 | **Infinite scroll-up pagination with scroll-position preservation** | P0 | **Done** | **Done** | Shipped in WP-M3b (`eede248`, ADR-0012): native `NSTableView` (macOS) + `UICollectionView` (iOS) timeline container with exact `0.0pt` synchronous top-edge anchor restoration & automatic infinite scroll-up pagination |
| 5.12 | **Sender avatar & name click -> rich GraphQL Actor Profile sheet** | P0 | **Done** | **Done** | ADR-0007 User / Organization / VC Agent profiles + own-profile editing |
| 5.13 | **Virtual Contributor (AI Agent) badge & reset conversation** | P1 | **Done** | **Done** | Shipped in WP-M3 (`1a98657`): `actor_profiles.actor_kind` VC detection (`is_virtual_contributor`, `can_reset_conversation`), server-observed provenance reset cutoff & generation-fenced local cache clear + Apple AI badge & reset dialog |

---

## 6. Chat List, Search, Navigation & Sync

| # | Capability | Priority | Rust Core | macOS UI | Notes / Target Behavior |
|---|---|---|---|---|---|
| 6.1 | Fast first sync (priority DM + group lists, incremental projection, decoupled background reconciler) | P0 | **Done** | **Done** | Shipped in `0c515ed` with timing instrumentation |
| 6.2 | Instant last-message previews, timestamps, unread pills, draft badge | P0 | **Done** | **Done** | Populated directly from Sliding Sync `timeline_limit: 1` |
| 6.3 | Filter & folder strip (`All`, `Unread`, `People`, `Groups`, + Custom Folders) + Pin / Archive / Leave | P0 | **Partial** | **Partial** | Built-in filters + Pin/Archive/Leave done; `People` terminology in **WP-UI1**; user-defined Custom Chat Folders (`alkem-io/server-go#348` + `u.*` tags) in **WP-UI3** |
| 6.4 | **Mute / unmute room & notification level** | P0 | **Done** | **Done** | Shipped in WP-M2e (`3c79905`): local per-room mute persisted in `alkemio-store`, chat list context menu + Room Info toggle, muted badge styling & notification/Dock-badge exclusion |
| 6.5 | **Mark chat as unread / read from context menu** | P1 | **Done** | **Done** | Shipped in WP-M3b (`eede248`): persistent `is_marked_unread` + monotonic `marked_unread_rev` fence, right-click Mark as Unread/Read, and viewport-verified receipt clearing |
| 6.6 | **Live typing indicator in chat list row & timeline header** | P0 | **Done** | **Done** | Shipped in WP-M2e (`3c79905`): live `"typing…"` indicator in chat row & timeline header |
| 6.7 | **Read receipts (`✓` sent / `✓✓` read) & presence dots** | P0 | **Partial** | **Partial** | Outgoing `✓` / `✓✓` peer read checkmarks done in WP-M2e (`3c79905`); `peer_presence` FFI projection & online presence dots in chat list/header planned in **WP-UI3** |
| 6.8 | In-room search + global Quick Switcher (`⌘K`) | P0 | **Done** | **Done** | Jump-to-message with highlight |
| 6.9 | **Start chat with Person (idempotent open-or-create) / Group chat + Group moderation (rename, avatar, invite, kick, ban/unban, Admin/Member roles)** | P1 | **Done** | **Done** | Moderation shipped in WP-M3 (`1a98657`); idempotent `open_or_create_direct` (transparently opening existing/archived 1-on-1 chats) lands in **WP-UI1** |
| 6.10 | **Desktop notifications (macOS `UNUserNotificationCenter`) + Dock unread badge** | P0 | **Done** | **Done** | Shipped in WP-M2e (`3c79905`): `MacNotificationCoordinator` with per-account isolation, click-to-room routing, and unmuted Dock badge sync |
| 6.11 | **Standard macOS app/window lifecycle** (close window keeps app alive, Dock reopen & deminiaturize) | P0 | N/A | **Done** | Shipped in `53f63a2` |
| 6.12 | **2-Messenger Live E2E Verification Suite** | P0 | **Done** | N/A | `alkemio e2e-two-party` + `live_two_party_messenger_e2e` verified 13/13 steps PASS (1.84s, 77ms first sync) against live `alkem-io/server-go` `develop` (`1b8768b`), catching & fixing unbundled `/messages` `m.replace` edits |

---

## 7. Calls & Push (WP-M3 / WP-M4)

| # | Capability | Priority | Rust Core | macOS UI | Notes / Target Behavior |
|---|---|---|---|---|---|
| 7.1 | LiveKit audio/video calls + Teams-style screen sharing (`prepare_call_join`, heartbeat, hangup, active-call sync, ring/decline) | P1 | **Done** | **Done** | Shipped in WP-M3 (`1a98657`): Sliding Sync `ActiveCallMembership` tracking, `MSC4075`/`MSC4310` ring/decline signaling, LiveKit Swift SDK `2.21.0` `CallTransport` with Teams-style `ScreenCaptureKit` display/window/system-audio picker, Sharp Text / Smooth Video presets, live source switching, and `CallStageView` |
| 7.2 | Native APNs / FCM push registration & deep links | P1 | **Core Only** | **Missing** | Release gated on `server-go#264`, `#265`, `#270` |

---

## Recommended Execution Order (Zero Randomness)

1. **Now — Sync Speedup Verification (`0c515ed`) + 2-Messenger E2E Test Suite** (verify fast first sync + real-time two-party DM/group messaging end-to-end).
2. **WP-M2d — Core In-Chat Parity Pack 1 (Composer, Clipboard & Emoji)** — **DONE (`23ba84b`)**:
   - Full Unicode emoji dataset + searchable picker (shared between composer insertion & reaction `+` picker, with recent emojis & `:shortcode:` autocomplete).
   - Authoritative reaction toggle (un-react via redaction) + hover "who reacted" tooltip.
   - Clipboard image/file paste (`⌘V`) + multi-file attachment staging preview with caption preservation + full-screen image lightbox (zoom, copy, atomic Save As).
   - Full Markdown formatting & rendering (ADR-0010 CommonMark §6.1, bold, italic, underline, strikethrough, quotes, lists, spoiler, clickable auto-linked URLs) + Telegram-style right-click **Transformations** menu & `⌘B`/`⌘I`/`⌘⇧X`/`⌘⇧M` shortcuts.
3. **WP-M2e — Core In-Chat Parity Pack 2 (Telegram Positioning, Link Previews, Receipts & Notifications)** — **DONE (`3c79905`)**:
   - Client-side SSRF-safe OpenGraph URL link preview fetcher, local static PNG cache & SQLite TTL cache + toggleable preview cards.
   - macOS native `UNUserNotificationCenter` notifications + unmuted Dock unread badge count (pairs with background window-closed mode!).
   - Telegram-exact upper-third (`y: 0.25`) `"Unread Messages"` divider + instant open positioning + floating `↓ N` button, causally sound `m.fully_read` / `m.read` separation, quote-click jump, `↑` edit-last-message, `Esc` cancel, message delete confirmation, live typing indicator in chat row/header, `✓✓` read checkmarks, local per-room mute toggle.
4. **2-Messenger Live E2E Verification** — **DONE**: verified 13/13 two-party steps (1.84s, 77ms first sync) + 8/8 single-party OIDC/refresh steps against live `alkem-io/server-go` `develop` (`1b8768b`), catching & fixing unbundled `/messages` `m.replace` edit folding.
5. **WP-M2f — Prod Polish, Avatars, Mentions & Reliability** — **DONE (`ea0a85e`)**: Rust-owned DM avatars & monograms, `actor_profiles` sender/reply hydration, ADR-0011 cancellable non-blocking outbox retries + HTML error summarization, `list_message_reactions` reactor popover, `@` mentions (`server-go#232`), unnamed dynamic groups.
6. **WP-M3 — LiveKit Calls, Teams-Style Screen Sharing, Room Moderation UI & Virtual Contributor Badge/Reset** — **DONE (`1a98657`)**: MatrixRTC `ActiveCallMembership` sync & `MSC4075`/`MSC4310` ring/decline signaling, LiveKit Swift SDK `2.21.0` calls + Teams-style `ScreenCaptureKit` display/window/system-audio screen sharing, capability-gated Room Info moderation (rename, avatar, invite, kick, ban/unban, Admin/Member roles), VC badge & generation-fenced conversation reset.
7. **WP-M3b — In-Chat P0/P1 Polish Pack & Native Timeline Container (ADR-0012)** — **DONE (`eede248`)**: persistent per-thread drafts (`1.4`), upload/download progress & cancel (`2.5`), inline video/audio playback (`2.6`), URL Copy/Open context menu (`3.3`), double-click to reply (`5.3`), Copy Message + smooth rich-block selection (`5.6`), forward message with eviction-safe open-FD/bytes staging (`5.7`), native `NSTableView`/`UICollectionView` timeline container with `0.0pt` exact infinite scroll-up pagination & viewport-verified read receipts (`5.11`), and local mark-as-unread/read (`6.5`).
8. **Next — Live-Prod Polish Pack & WP-M4 (iOS / iPadOS Shell)**: human-readable call event copy, Matrix HTML `formatted_body` mention pills (`<a href="https://matrix.to/#/@<uuid>:<server>">`) + Apple `@user` keyboard completion, hide Call buttons for Virtual Contributors, `SPRoundedWindow` search auto-focus, followed by `AlkemioIOS` shell (PushKit/CallKit, NSE, iPadOS split-view).
