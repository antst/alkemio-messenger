# In-Chat Functionality Matrix (`CHAT-FEATURE-MATRIX.md`)

Systematic completeness audit of Alkemio Messenger's **DMs & Group Chats** against the **Telegram + `alkem-io/client-web`** bar so every gap is tracked, prioritized, and closed methodically rather than ad hoc.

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
| 1.4 | Per-thread drafts (isolated by room + thread root) | P0 | Partial (in-mem) | **Done** | Move persistence to `alkemio-store` for restart survival |
| 1.5 | **Inline & fenced Markdown code** (`` `code` ``, ```` ```lang ````) | P0 | **Done** | **Done** | Pure client-side HTML generation + safe parser + copy button |
| 1.6 | **Full Markdown formatting** (`**bold**`, `*italic*`, `~~strike~~`, `[text](url)`, `> quote`, bullet/numbered lists, `\|\|spoiler\|\|`) | P0 | **Missing** | **Missing** | Currently only inline/fenced code is formatted & rendered; must match `client-web` `MarkdownContent` + Telegram |
| 1.7 | **Right-click text "Transformations" context menu** (Bold, Italic, Strikethrough, Monospace, Quote, Spoiler, Create Link, Clear Formatting + `⌘B`/`⌘I`/`⌘⇧X`/`⌘⇧M`/`⌘K`) | P0 | N/A | **Missing** | Telegram macOS `NSTextView` selection context menu & formatting shortcuts wrapping selected Markdown |
| 1.8 | **Emoji picker in composer** (insert emojis into messages, full Unicode set matching `client-web` `emoji-picker-react`, search, categories, recently used, plus `:shortcode:` autocomplete) | P0 | Partial (recent emoji sync) | **Missing** | Dedicated emoji popover button in composer + `:shortcode:` popup + native `⌃⌘Space` support |
| 1.9 | **Undo/Redo per conversation & thread** | P1 | N/A | **Done** | Per-composer `UndoManager` isolated across switches |
| 1.10 | **Edit last sent message with `↑` arrow** in empty composer + `Esc` to cancel edit/reply | P1 | **Done** | **Missing** | Classic Telegram speed shortcut |
| 1.11 | **`@mentions` autocomplete & pills** | P1 | **Blocked** | **Blocked** | Waiting on `alkem-io/server-go#232` (`m.mentions.user_ids` + `matrix.to`) |
| 1.12 | **Draft preservation on failed send / offline queue** | P0 | **Done** | **Done** | Optimistic local echo + persistent outbox retry/cancel |

---

## 2. Media, Clipboard & Attachments

| # | Capability | Priority | Rust Core | macOS UI | Notes / Target Behavior |
|---|---|---|---|---|---|
| 2.1 | File picker & drag-and-drop upload | P0 | **Done** | **Done** | Authenticated Bearer upload + outbox |
| 2.2 | **Copy-paste images & files from clipboard (`⌘V`)** | P0 | **Done** | **Missing** | Intercept image/file paste on `AlkemioComposerNSTextView` (`NSPasteboard` PNG/TIFF/fileURL) -> staging preview modal with optional caption before sending |
| 2.3 | **Attachment staging preview + caption before send** (multi-file queue, image thumbnail, remove item, caption input) | P0 | **Done** | **Missing** | Currently drops/picks upload immediately with no preview or caption |
| 2.4 | **Full-screen image / media lightbox viewer** (zoom, pan, copy image, Save As / Reveal in Finder, prev/next navigation) | P0 | **Done** | **Missing** | Currently images render inline only with no click-to-zoom or Save/Copy |
| 2.5 | **Upload / download progress indicator & cancel** | P1 | **Partial** | **Missing** | Show byte progress ring on outgoing/incoming media |
| 2.6 | **Inline video & audio playback** | P1 | **Done** | **Missing** | Currently non-image media shows a generic file row; add `AVKit` inline video & audio player |
| 2.7 | **Voice notes recording + waveform mini-player** | P2 | **Partial** | **Missing** | `org.matrix.msc3245.voice` marker blocked on `alkem-io/server-go#266`; basic `m.audio` works today |
| 2.8 | **Drag-out / Quick Look (`Space`) on media attachments** | P2 | N/A | **Missing** | Native macOS `QLPreviewPanel` integration |

---

## 3. Links, URLs & Rich Previews

| # | Capability | Priority | Rust Core | macOS UI | Notes / Target Behavior |
|---|---|---|---|---|---|
| 3.1 | **Clickable auto-detected URLs & emails in messages** | P0 | **Missing** | **Missing** | Currently plain text URLs are not linkified/clickable in `RichMessageView` (only `<a href>` text fallback exists) |
| 3.2 | **URL / Link preview cards (OpenGraph unfurling)** — title, description, site name, thumbnail image, toggleable in Settings (privacy control) | P0 | **Missing** | **Missing** | Pure client-side safe OpenGraph/HTML `<meta>` fetcher in Rust (`alkemio-core`, SSRF-safe public `http`/`https` only, size/timeout bounded, cached in `alkemio-store` SQLite) — requires zero `server-go` changes |
| 3.3 | **Copy Link / Open in Browser context action on URLs** | P1 | N/A | **Missing** | Right-click URL action |

---

## 4. Emojis & Reactions

| # | Capability | Priority | Rust Core | macOS UI | Notes / Target Behavior |
|---|---|---|---|---|---|
| 4.1 | Quick reaction bar on message hover/context menu | P0 | **Done** | **Partial** | Only 6 hardcoded emojis (`👍 ❤️ 🔥 😂 🎉 👀`) |
| 4.2 | **Full Unicode emoji picker for reactions** (matching `client-web`'s `emoji-picker-react` full set: Smileys, People, Nature, Food, Travel, Activities, Objects, Symbols, Flags + search + skin tones + recently used) | P0 | **Done** | **Missing** | Add `+` button on reaction bar opening searchable full emoji popover (shared with composer emoji picker!) |
| 4.3 | **Toggle own reaction on click (add / un-react via redaction)** | P0 | **Partial** | **Partial** | Clicking a reacted pill currently re-sends instead of redacting own reaction event; track `my_reaction_event_id` in `ReactionGroup` to toggle cleanly (matching `client-web` `ReactionPill`) |
| 4.4 | **Reaction hover tooltip ("Who reacted")** | P1 | **Missing** | **Missing** | Show sender display names on hover over each reaction pill |
| 4.5 | **Jumbo emojis** (1–3 emoji-only messages rendered larger like Telegram) | P2 | N/A | **Missing** | Pure presentation polish in `RichMessageView` |

---

## 5. Messages, Replies, Threads & Actions

| # | Capability | Priority | Rust Core | macOS UI | Notes / Target Behavior |
|---|---|---|---|---|---|
| 5.1 | Optimistic send + outbox retry/cancel + send-state icons | P0 | **Done** | **Done** | Local echo -> sent check -> error retry/cancel |
| 5.2 | Reply with quote preview & jump-to-quoted-message | P0 | **Done** | **Partial** | Reply works; clicking quote bar does not yet scroll/highlight target message |
| 5.3 | Double-click message to reply (Telegram macOS) | P1 | N/A | **Missing** | Fast keyboard/mouse reply trigger |
| 5.4 | Inline edit own message + `(edited)` marker | P0 | **Done** | **Done** | Works end-to-end |
| 5.5 | Delete / redact own message (with confirmation) | P0 | **Done** | **Partial** | Works, but needs confirmation dialog (unlike reversible reaction toggles) |
| 5.6 | **Copy message text & selectable partial text inside bubbles** | P0 | N/A | **Partial** | Add explicit "Copy Message" context menu + ensure smooth text selection across `RichMessageView` blocks |
| 5.7 | **Forward message to another chat** | P1 | **Missing** | **Missing** | Picker sheet -> re-send text/media into chosen room |
| 5.8 | **Multi-select messages** (copy / forward / delete batch) | P2 | N/A | **Missing** | Telegram-style bulk selection mode |
| 5.9 | Threads inspector (open thread, reply, reply count badge, per-thread drafts) | P0 | **Done** | **Done** | Full thread support; add thread unread indicators |
| 5.10 | **Scroll-to-bottom floating pill (`↓ N new`) + unread divider ("New Messages")** | P0 | **Partial** | **Missing** | Currently auto-scrolls or loses reading position when scrolled up |
| 5.11 | **Infinite scroll-up pagination with scroll-position preservation** | P0 | **Done** | **Partial** | Manual "Load older" button exists; upgrade to seamless automatic pagination without jump |
| 5.12 | **Sender avatar & name click -> rich GraphQL Actor Profile sheet** | P0 | **Done** | **Done** | ADR-0007 User / Organization / VC Agent profiles + own-profile editing |
| 5.13 | **Virtual Contributor (AI Agent) badge & reset conversation** | P1 | **Done** | **Missing** | Core `reset_virtual_contributor_conversation` exists; wire VC badge + reset UI |

---

## 6. Chat List, Search, Navigation & Sync

| # | Capability | Priority | Rust Core | macOS UI | Notes / Target Behavior |
|---|---|---|---|---|---|
| 6.1 | Fast first sync (priority DM + group lists, incremental projection, decoupled background reconciler) | P0 | **Done** | **Done** | Shipped in `0c515ed` with timing instrumentation |
| 6.2 | Instant last-message previews, timestamps, unread pills, draft badge | P0 | **Done** | **Done** | Populated directly from Sliding Sync `timeline_limit: 1` |
| 6.3 | Filter tabs (`All`, `Unread`, `DM`, `Groups`) + Pin / Archive / Leave | P0 | **Done** | **Done** | Works end-to-end |
| 6.4 | **Mute / unmute room & notification level** | P0 | **Missing** | **Missing** | `m.push_rules` / per-room mute toggle + muted gray badge styling |
| 6.5 | **Mark chat as unread / read from context menu** | P1 | **Partial** | **Missing** | Right-click room -> Mark as Read / Unread |
| 6.6 | **Live typing indicator in chat list row & timeline header** | P0 | **Done** | **Partial** | Core emits `typing_actors`; show animated "typing…" in chat row & header |
| 6.7 | **Read receipts (`✓` sent / `✓✓` read) & presence dots** | P0 | **Done** | **Partial** | Wire outgoing `✓✓` read checkmarks + peer online/last-seen in chat header |
| 6.8 | In-room search + global Quick Switcher (`⌘K`) | P0 | **Done** | **Done** | Jump-to-message with highlight |
| 6.9 | **Create DM / Group chat + Room moderation (rename, invite, kick, ban, roles)** | P1 | **Core Only** | **Partial** | Create DM/Group exists; rename/invite/kick/ban/roles need UI in Room Info inspector |
| 6.10 | **Desktop notifications (macOS `UNUserNotificationCenter`) + Dock unread badge** | P0 | **Done** | **Missing** | Show native macOS notifications & Dock badge count when window is closed/backgrounded! |
| 6.11 | **Standard macOS app/window lifecycle** (close window keeps app alive, Dock reopen & deminiaturize) | P0 | N/A | **Done** | Shipped in `53f63a2` |
| 6.12 | **2-Messenger Live E2E Verification Suite** | P0 | **In Progress** | N/A | Next immediate step |

---

## 7. Calls & Push (WP-M3 / WP-M4)

| # | Capability | Priority | Rust Core | macOS UI | Notes / Target Behavior |
|---|---|---|---|---|---|
| 7.1 | LiveKit audio/video calls (`prepare_call_join`, heartbeat, hangup) | P1 | **Core Only** | **Missing** | WP-M3: Native LiveKit Swift SDK + active call bar + PiP |
| 7.2 | Native APNs / FCM push registration & deep links | P1 | **Core Only** | **Missing** | Release gated on `server-go#264`, `#265`, `#270` |

---

## Recommended Execution Order (Zero Randomness)

1. **Now — Sync Speedup Verification (`0c515ed`) + 2-Messenger E2E Test Suite** (verify fast first sync + real-time two-party DM/group messaging end-to-end).
2. **WP-M2d — Core In-Chat Parity Pack 1 (Composer, Clipboard & Emoji)**:
   - Full Unicode emoji dataset + searchable picker (shared between composer insertion & reaction `+` picker, with recent emojis & `:shortcode:` autocomplete).
   - Reaction toggle (un-react via redaction) + hover "who reacted" tooltip.
   - Clipboard image/file paste (`⌘V`) + attachment staging preview with caption + full-screen image lightbox (zoom, copy, Save As).
   - Full Markdown formatting & rendering (bold, italic, strikethrough, quotes, lists, spoiler, clickable auto-linked URLs) + Telegram-style right-click **Transformations** menu & `⌘B`/`⌘I`/`⌘⇧X`/`⌘⇧M` shortcuts.
3. **WP-M2e — Core In-Chat Parity Pack 2 (Link Previews, Navigation & Notifications)**:
   - Client-side SSRF-safe OpenGraph URL link preview fetcher & SQLite cache + toggleable preview cards.
   - macOS native `UNUserNotificationCenter` notifications + Dock unread badge count (pairs with background window-closed mode!).
   - Scroll-to-bottom (`↓ N`) pill, unread divider, quote-click jump, `↑` edit-last-message, `Esc` cancel, message delete confirmation, typing indicator in chat row/header, `✓✓` read checkmarks, mute toggle.
4. **WP-M3 — LiveKit Calls, Moderation UI, VC Badge/Reset & APNs Push**.
