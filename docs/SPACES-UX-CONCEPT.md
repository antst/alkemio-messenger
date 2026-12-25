# Alkemio Messenger — Native Spaces UX & Architecture (`WP-M7`)

> **Status:** Approved Design Specification (`ADR-0018`, 2026-12-24), with the co-signed Fable + Astra UX Alignment amendment (`WP-M7-1e`).
> **North Star:** **There is NO Space homepage anywhere in the native app. A Space is a lens/scope over real work — not a website you visit.**
>
> *"A person should be able to participate in eight Spaces before breakfast without visiting a single Space homepage, then spend the entire afternoon deeply engaged in one community's work without ever feeling that its structure has been flattened away."*

This document specifies the native **User Experience** (mental model, screens, flows, gestures, keyboard grammar), **Document Environments** (Whiteboards, Memos, Collabora Office WOPI WebViews), and **Zero-Bloat On-Demand Sync Contract** (`RoomInterest`) for working with Alkemio Spaces across macOS, Linux, Windows, iPadOS, iOS, and Android.

---

## 1. Five Principles of Native Spaces UX

1. **One finite Activity briefing, not two inboxes:** `Activity` is a single, actionable, finite stream across all your Spaces (`Needs you` → `Moved` → `✓ That's everything` → `Still open` / `Earlier ›`). No separate "What's moving" feed, no modal review wizard, no congratulations screen.
2. **Spaces is your personal working switcher.** The Switcher shows `Continue working` (cross-device `activity(mine: true)` + local recents and drafts), `Pinned`, and `Other Spaces` (`All my Spaces` when there are no pins). Picking a Space applies it as a **Lens** over work.
3. **Authored structure disappears during routine triage and reappears when needed:** Stages preserve their `name`, `description`, manual order, visibility, and `Current` marker inside the working list and single Outline sheet — never flattened into dumb tags, never inflated into a multi-page web sitemap.
4. **Three unmistakable verbs — never conflated:**
   - **Discuss** — Comments in a consistent 3-height bottom sheet on Phone / attached right panel on Desktop (**a discussion never floats alone**).
   - **Contribute** — Structured Response (`Post.responses`) via explicit `Add response` (never styled as a chat bubble or crammed into a `Responses | Comments` tab toggle).
   - **Work in the Document** — Native Clarity Memo, native Clarity Whiteboard, or Collabora Office WOPI WebView, with **`Quote in discussion`** from text selections and a live **Return strip** back to the conversation.
5. **Device-specific excellence:**
   - **Phone:** One-handed briefing & fast capture — answer cards in place, thumb-zone `Next` / search / `+`, 3-height Comments sheet, strictly view-only Whiteboards (`ADR-0014`).
   - **Desktop:** Keyboard-first Workbench (`⌘K`, `J`/`K`, `Space` peek, `⌘[`, `⌃Tab`) with per-lens saved state, Review Mode for contribution queues, and simultaneous doc + discussion context.
   - **Tablet:** Direct manipulation & review — portrait reader (`Previous / Next`) + landscape canvas where Apple Pencil / Stylus draws and fingers navigate, with reference pane and collapsible Discussion drawer.

---

## 2. Document Environments (User-Locked Policy)

Every document opens in the environment that best matches its interaction model, while enforcing the golden rule: **a discussion never floats alone** — every popped-out document window carries its own attached Discussion drawer.

| Document Kind | Engine (`DocumentSessionKind`) | Desktop (macOS / Qt 6.8) | Tablet (iPadOS / Android) | Phone (iOS / Android) |
|---|---|---|---|---|
| **Whiteboard** | Native `alkemio-collab` (`COLLAB` / Yjs, zero WebView) | **Always dedicated new native window** + attached Discussion drawer | Full-screen native editable canvas (Pencil draws, fingers navigate) + Discussion drawer | Full-screen native **view-only** pan/zoom (`ADR-0014`) + Return strip |
| **Memo** | Native `alkemio-collab` (`COLLAB` / Yjs, zero WebView) | **Flexible:** docks inside the main workbench (`⌘\` split + Discussion column) **or** pops out into dedicated native `MemoEditorWindow` + Discussion drawer | Full-screen / split native editor + Discussion drawer | Full-screen native editor + Return strip |
| **Collabora Office** (`OFFICE_TEXT`, `OFFICE_SHEET`, `OFFICE_SLIDES`, `OFFICE_DRAWING`) | **Isolated native WebView** (`WOPI` via `openDocument(id)` → `editorUrl` + `token` + `expiresAt`) | **Dedicated new pop-out window** (`WKWebView` / `QtWebEngineView`) + attached Discussion drawer | Full-screen `WKWebView` / Android `WebView` + Return strip & Discussion drawer | Full-screen `WKWebView` / Android `WebView` + Return strip |
| **PDF** | Native preview (`PDFKit` / `QtPdf` / `PdfRenderer`) | Docked preview or pop-out + download | Native preview + share | Native preview + share |

### Docked Memo and Discussion

Measure logical window content width before subtracting the rail and sidebar. Docking and resizing keep an open Discussion visible in the column or drawer that the width allows. `Discussion (n)` stays in the Memo header at every width. The Discussion belongs to the object that owns the Memo, and its header names that object.

| Width | Docked layout |
|---|---|
| `≥1640` | Rail, working-list sidebar, full reference, Memo, and side-by-side Discussion |
| `1340–1639` | Rail, full reference, Memo, and side-by-side Discussion. Auto-hide the working-list sidebar. |
| `1000–1339` | Rail, one-line reference strip, Memo, and side-by-side Discussion. The working-list sidebar stays hidden. |
| `<1000` | Rail, one-line reference strip, and Memo with an attached Discussion overlay drawer |

Preserve the active thread, its open or closed state, and any draft across docking and resize. Give the full Memo title first claim on width in the single header row. The row also shows up to three collaborator avatars, the save status (labels per `ADR-0014`), `Discussion (n)`, `Open in window ↗`, and `×`. Put secondary and text-size controls in `⋯`. The formatting toolbar stays visible on desktop and appears on tablet only while the editor has focus.

The Memo attachment card offers `Open beside` as the default action and `Open in window`. `Open beside` docks the Memo, and `⌘\` toggles docking. While docked, `Showing beside ✓` replaces `Open beside`. Keep the docking action on the attachment card.

### Collabora Office (`WOPI`) Security & Lifecycle Contract
- Uses the exact same GraphQL `openDocument(id: UUID!): DocumentSession!` mutation (`DocumentSessionKind::WOPI`), receiving `editorUrl`, `token`, `expiresAt` (`expires_at_ms`), and `editDeniedReason`.
- Runs in a dedicated ephemeral/isolated WebView data store (`WKWebsiteDataStore.nonPersistent()` / isolated `QWebEngineProfile` / isolated Android `WebView`) strictly allowlisted to the Collabora origin derived from `editorUrl` (external links open in the OS browser, never navigating the WOPI WebView away).
- Loads the server-minted `editorUrl` directly (matching `client-web`'s `CollaboraDocumentEditor.tsx`), handles Collabora `PostMessage` events (`App_LoadingStatus`, `UI_Close`, `Action_Save_Resp`), and re-mints a fresh session via `openDocument(id)` before `expires_at_ms`.
- Reflects `editDeniedReason` with a single `View only` badge in the native header when applicable. Release builds include the embedded viewer. If it fails to load, show `Open in browser to view; the discussion stays here.`

---

## 3. Screen Topology & Layouts

**Shared working list.** A fresh lens opens on `All`, with scope chips `All · Posts · Docs · Updates`. Show `Needs you (n)` above `This stage` when action is needed. Preview up to three items, then show `+N more` to reveal the rest. List each item once. Use the stage selector as the `This stage` header and preserve authored order below it. Rows omit their stage label unless the selector shows `All stages`, which groups rows under each stage name in authored stage order. All working-list polls open in a reader.

### 3.1 Phone (`Chats · Spaces · Activity · Me`)

Zero Space homepage, zero nested tree, zero 4-tab hub. Capture `+` lives on `Spaces` and `Activity` plus OS app-icon quick actions.

```text
  ACTIVITY (Actionable Briefing)           SCOPED WORKING LIST (Lens: Coastal)
┌─────────────────────────────────┐     ┌─────────────────────────────────┐
│ Activity                   ⌕ ⋯  │     │ ‹ Spaces    Coastal ⌄           │
│ Since yesterday · 8 Spaces      │     │ All · Posts · Docs · Updates    │
│                                 │     │                                 │
│ NEEDS YOU                       │     │ NEEDS YOU (1)                   │
│ ┌─────────────────────────────┐ │     │ ◇ Pilot locations · 3 new       │
│ │ ◷ Choose a pilot location   │ │     │ ─────────────────────────────── │
│ │ Coastal · closes 16:00      │ │     │ THIS STAGE · Evaluate        ⌄  │
│ │ ○ Rotterdam  ○ Zeeland      │ │     │ ▤ Evaluation criteria           │
│ │ ○ North Pier   [Submit]     │ │     │ ◉ Community vote · Fri          │
│ └─────────────────────────────┘ │     │                                 │
│ ┌─────────────────────────────┐ │     │                                 │
│ │ Pilot sites · 2 new    14:20 │ │     │                                 │
│ │ Coastal · Maya: "Could we…" │ │     │                                 │
│ └─────────────────────────────┘ │     │                                 │
│                                 │     │                                 │
│ MOVED                           │     │                                 │
│ ◉ Workshop moved to Friday      │     │                                 │
│ ─── ✓ That's everything ───     │     │                                 │
│ Still open (1) · Earlier ›      │     │                                 │
│                      [Next (3)] │     │ [ Search Coastal… ]       [ ＋ ] │
└─────────────────────────────────┘     └─────────────────────────────────┘
```

**Ten flat Phone screens:**
1. **Activity** uses compact inline voting with explicit `Submit` and places `Next (n)` at the bottom right for one-handed use. See [the briefing rules](#34-activity-briefing-and-cards).
2. **Queue Reader.** Any card opened from Activity uses the [queue reader controls](#34-activity-briefing-and-cards), with the button in the thumb zone. Horizontal gestures apply to the content under the finger and preserve Back and swipe-to-reply.
3. **Spaces** shows the personal Switcher (`Continue working` including drafts, `Pinned`, and `Other Spaces` or `All my Spaces`) on first use. Afterwards the tab keeps its back stack. Selecting it returns to the last lens, and selecting it again while active shows the Switcher.
4. **Scoped Working List (Lens)** uses the shared layout with `Search <Space>…` and `+` in the thumb zone. On Android phone, use 64–72 dp rows with a type icon, a one-line title, one line of type-specific detail, and an unread dot. Show at least six above the fold on a 412 dp-wide phone at default text size when six items are available. Tap a row to open its reader. Row actions live in the reader, including poll voting.
5. **Outline Sheet** opens from the Space title. Show the description, Subspaces (`Space.depth <= 2`), Stages (name, description, and current marker), and Leads & Members before Space actions, including `Unpin`, `Join video meeting ↗` (external Jitsi), and `Open in browser ↗`. Open the Space's Updates channel through the `Updates` scope chip.
6. **Welcome Sheet** *(first visit ONLY)*: Overlaid once over the live working list showing purpose, current stage sentence, capabilities ("what you can do"), Space Lead (`Message`), and subspaces — dismissing leaves you directly in the work.
7. **Post Reader:** Full body, supporting docs (Memos, Whiteboards, Collabora Office, PDFs, links, galleries, curated `contributors`/`spaces` lists), vertical **Responses** list. Persistent bottom bar: `[ Add response ]  ·  Comments (8)`.
8. **Response Reader** shows the full contribution with a bottom thumb bar `‹ Previous · 2 / 3 · Next ›` and a Comments trigger. Phone and portrait tablet start with the one-line parent reference `Responding to: … ⌄` collapsed. It expands inline up to 40% of the available height and remembers its state per callout. `Previous` and `Next` are the sole stepping controls, with no author chips, mode toggle, or horizontal paging gesture.
9. **Comments Sheet** stays attached to its object at `peek / half / full`. On phone and portrait tablet, the 72–96 dp peek shows discussion context without a composer. At half or full height, the composer grows from one to five lines and shows a quote as a removable one-line chip.
10. **Capture Sheet:** Primary `Save draft` (destination optional for 3-second idea capture) + destination rows naming the exact verb (`Add text response`, `Write a comment`, `Post update`, `New Memo`).

### 3.2 Desktop (`macOS` / `Qt 6.8`) — Lens-Scoped Workbench

```text
┌────┬───────────────────────────┬──────────────────────────────────┬──────────────────────┐
│Rail│ Lens Sidebar              │ Active Canvas                    │ Attached Discussion  │
│    │                           │                                  │ (always bound to     │
│ 💬 │ Coastal ⌄             ⌘K  │ Rotterdam South            1 / 3 │  object on its left) │
│ 🧭 │ All·Posts·Docs·Updates     │ ──────────────────────────────── │                      │
│ 🔔 │                           │ [Post / Contribution / docked    │ Maya  14:20          │
│ ── │ NEEDS YOU (1)             │  Memo + "Quote in discussion"    │ > "€40k pilot cap"   │
│ CL │ ◇ Pilot locations · 3 new │  or "Open Whiteboard / Office ↗"]│ Is this final?       │
│ CA │                           │                                  │                      │
│    │ THIS STAGE · Evaluate  ⌄  │                                  │                      │
│    │ ▤ Evaluation criteria     │                                  │                      │
│    │ ◉ Community vote · Fri    │                                  │                      │
│    │                           │                                  │                      │
│    │ OPEN                      │                                  │                      │
│    │ ▤ Rotterdam  ◇ Zeeland    │ ↩ Return to Maya's DM (⌃Tab)     │ [ Comment…         ] │
└────┴───────────────────────────┴──────────────────────────────────┴──────────────────────┘
```

- **Spaces rail and Switcher.** On desktop and tablet, a cold launch with no active Space opens the Switcher. Show one quiet empty state in the canvas and keep Switcher rows in the sidebar. Once a Space has been active, clicking `Spaces` from Chats or Activity restores that Space and its saved working state. Clicking `Spaces` while a Space is visible toggles the sidebar-only Switcher and leaves the current item open. Pinned rail chips jump directly to their Space and restore its working state (`⌃1–9` on desktop). The lens header's `‹` exits the active Space back to the Switcher (matching phone, so returning from Chats or Activity stays on the Switcher). The Space title opens Outline.
- **Review Mode on desktop and landscape tablet.** Replace the working list with the response queue and show `Review · <callout> · 2 / 3 ×`. `J` steps to the next response and `K` to the previous one. `Esc` restores the working list at its previous scroll position. Discussion follows the selected response. The canvas shows the phone Response Reader's collapsed parent strip above the response. In Phase 2 the strip carries `Add response` at its trailing edge.
- **Return Strip (`⌃Tab`):** Visible banner whenever you jump to a DM or open a Memo from a comment notification — one click or `⌃Tab` returns to the exact object & scroll position.
- **Keyboard Grammar:** `⌘K` (jump anywhere; `Tab` scopes to active lens), `J`/`K` (step list/queue), `Space` (quick peek), `⌘[` (journey back — never overloaded with hierarchy), `⌃Tab` (Return strip), `⌘\` (split docked Memo beside reference).

### 3.3 Tablet (`iPadOS` / `Android Tablet`)

- **Portrait** uses the phone Response Reader's bottom stepping bar, parent reference strip, and Comments sheet.
- **Landscape** uses `Rail + 360 dp Working List + Reader`, with the response queue replacing the Working List in Review. Whiteboard, Memo, and Collabora keep their own document canvas, with a toggleable reference and attached Discussion. The native Whiteboard supports Pencil or stylus drawing and finger navigation.

### 3.4 Activity briefing and cards

- **Header.** Show `Activity`, search, and `⋯`, with a quiet `Since yesterday · N Spaces` subtitle. The menu groups `Everything`, `Mentions`, `Invitations`, and `Unread only` under `Show`, and includes `Mark all as read`. Default to `Everything`. Show an active filter as a removable chip. Refresh with pull-to-refresh on mobile and automatically or via `⌘R` / `Ctrl+R` on desktop. `Since …` uses the last time the user reached `✓ That's everything`, expressed in relative words (`this morning`, `yesterday`, `Mon`). `N` counts the distinct Spaces above the finish line.
- **Attention.** The Activity badge counts each `Needs you` item once, including items inside collapsed groups. `Mark all as read` clears unread dots only. Acting on or dismissing an item clears its attention requirement. Opening a mention clears its attention requirement. Opening another item that still needs action moves it to `Still open`.
- **Finish line.** After `Needs you` and `Moved`, end the briefing with `✓ That's everything`. Below it, show one quiet row, `Still open (n) · Earlier ›`. Start `Still open` collapsed when either briefing section has items and expanded when both are empty. `Earlier ›` opens a separate list. On phone, push it onto the navigation stack. On tablet and desktop, replace the briefing list with Earlier and show Back.
- **Queue reader.** On every device, show `Needs you · 2 / 3` and one button that reads `Next` and becomes `Done` on the last item. Back or `Esc` closes the reader. These are the only controls for stepping through and closing the queue reader.
- **Voting.** Phone Activity renders a compact inline ballot with explicit `Submit`. Tablet and desktop render the ballot only in the detail pane. In Qt, the poll's list row belongs inside `Needs you` and counts toward that section. Every Space working list opens polls in the reader.
- **Collapsed groups.** Line 1 is `<Work title> · N new` plus time. Truncate the title before the count. Line 2 is `<Real Space name> · <reason or excerpt>`. Give the Space name at most 40% of the line and truncate it as needed. For an item outside a Space, show only the reason or excerpt. Pick the reason in this order: `<Name> mentioned you: "…"`, `<Name> replied to you: "…"`, `N comments on your response`, then `<Name>: "<latest excerpt>"`. Show up to three avatars, then `+N`. Tapping the card opens the reader at the mention when present, otherwise at the newest child. A trailing chevron expands the group. Mark-read lives in swipe actions or the context menu. Single items use the same two-line layout. Invitation `Accept` / `Decline` and the phone ballot are the only inline actions.
- **Expanded groups.** Keep the group heading and show up to five compact child rows, each one or two lines with `Author · time · excerpt`. The heading supplies the Space and work title. If there are more children, show `+N more in Discussion ›`. Tapping a child opens that exact comment.
- **Detail actions.** Place the item action first when applicable (`Accept`, `Submit`, or `Reply`). Use `Open in <Space>` as the primary navigation action, landing on the exact item. It is filled when no item action applies and tonal otherwise. Use `Open in Space` only when the Space name is unknown. Put `Open in browser ↗` in `⋯` as a menu action.

### 3.5 Shared chrome

- Pin icons show current state. Put pinned Spaces in `Pinned` and list the rest in `Other Spaces`. Use `All my Spaces` when there are no pins.
- Put manual document `Reload` in `⋯` or reload automatically on error or expiry. Office uses the single `View only` badge and plain fallback copy from the [WOPI contract](#collabora-office-wopi-security--lifecycle-contract).
- Follow the server's poll `results_visibility` setting (`visible` by default, `total-only`, or `hidden`), matching `server-go` `PollResults`, and never fabricate counts when the server omits them.
- Place `Unpin` and browser actions below the Space structure in Outline. Use `1 response` for the singular response count.

---

## 4. Verified Backend Facts & Zero-Bloat Sync Contract

1. **Hierarchy cap:** `Space.depth` ∈ `{0, 1, 2}` (`Space → Subspace → Sub-subspace`). Forums are platform-level (independent routing; never synthesize a Space ancestor).
2. **Space meeting links:** `Space.videoCallUrl` is an external Jitsi URL (not LiveKit) — always labeled `Join video meeting ↗`.
3. **Zero automatic Space-room Matrix sync:**
   - Single Sliding Sync connection using `server-go#283` / `PR #349` chats-only default baseline.
   - **Ref-counted `RoomInterest(room_id)`:** Acquired ONLY while a Space Updates or Post Comments room is visibly on screen (paint SQLite cache → fetch `/messages` or `/rooms/{roomId}/context/{eventId}` for exact notification deep-links → attach temporary `room_subscriptions`; release when closed).
   - **Strict isolation gate:** Temporary Space rooms take their kind from GraphQL `Room.kind` and NEVER appear in People or Group Chats lists.
   - **No Spaces rail badge & no fake per-Space unread numbers** until the backend provides a per-Space aggregate.
4. **Two required `alkemio-core` prerequisites before Phase 1:**
   - Retain `messages` and `requests` refs in `crates/alkemio-core/src/lib.rs` notification parsing so push/Activity taps jump directly to the exact comment via `/context/{eventId}`.
   - Narrow `list_alkemio_notifications` deduplication from all `synced_room_ids()` to **Chats-list rooms only** so opening a Space comment thread never erases its Activity entries.
5. **Offline honesty:** Comments & Updates use the persistent Matrix outbox; Memo & Whiteboard edits use the Yjs collab journal; structured Posts/Responses use **durable local drafts + confirmed publish** (no blind automatic `createPost` retry).

---

## 5. Phased Rollout & Web Boundary

| Phase | Scope |
|---|---|
| **Phase 1 — Read, Land, Converse & Native/WOPI Docs** | `alkemio-core` notification fixes (`messages`/`requests` refs + narrowed dedup), `RoomInterest` on-demand sync, actionable Activity briefing (phone inline polls, tablet/desktop detail ballots, grouped replies, Updates, terminator), Spaces Switcher and Scoped Working List + single Outline sheet + one-time Welcome sheet, readers for all Post kinds (text, document, link, gallery, poll, event, curated `contributors`/`spaces`, summary + browser link for forms/task boards), read-only Responses + Review Mode, full Comments & Updates messaging, exact comment deep-links (incl. Forum posts via `/context/{eventId}`), Pre-join Space view (`membership.wouldJoin`) + open join + accept/decline invitations, external `Join video meeting ↗`, Whiteboards in dedicated native windows + attached Discussion, Memos docked or popped out + `Quote in discussion`, **Collabora Office (`WOPI`) isolated WebView window/sheet**, `⌘K` over cached Spaces. |
| **Phase 2 — Contribute** | Creating Posts & structured Responses (text, link, Memo, Whiteboard, Collabora doc) with durable drafts + confirmed publish, quick-capture `+` & app-icon shortcut, Post reactions, individual room `Watch`, server-backed scoped search, targeted visible-context GraphQL subscriptions, simple membership applications, native PDF preview, platform Forum browsing. |
| **Phase 3 — Selective Depth** | Task boards, form participation, cross-Space Calendar, share extension, offline reading packs, cross-device pins/history, native Space calls if backend migrates from Jitsi to LiveKit. |
| **Stays Web-Owned (`Open in Browser`)** | Space creation & settings, Stage authoring/reordering, member/role/application governance, templates, billing/licensing, signing, public marketplace explorer. |
