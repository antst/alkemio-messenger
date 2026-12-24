# Alkemio Messenger — Native Spaces UX & Architecture (`WP-M7`)

> **Status:** Approved Design Specification (`ADR-0018`, 2026-12-24)
> **North Star:** **There is NO Space homepage anywhere in the native app. A Space is a lens/scope over real work — not a website you visit.**
>
> *"A person should be able to participate in eight Spaces before breakfast without visiting a single Space homepage, then spend the entire afternoon deeply engaged in one community's work without ever feeling that its structure has been flattened away."*

This document specifies the native **User Experience** (mental model, screens, flows, gestures, keyboard grammar), **Document Environments** (Whiteboards, Memos, Collabora Office WOPI WebViews), and **Zero-Bloat On-Demand Sync Contract** (`RoomInterest`) for working with Alkemio Spaces across macOS, Linux, Windows, iPadOS, iOS, and Android.

---

## 1. Five Principles of Native Spaces UX

1. **One finite Activity briefing, not two inboxes:** `Activity` is a single, actionable, finite stream across all your Spaces (`Needs you` → `Moved` → `✓ That's everything` → `Still open` / `Earlier ›`). No separate "What's moving" feed, no modal review wizard, no congratulations screen.
2. **Spaces is your personal working switcher, never a portal:** Opening `Spaces` shows *Continue working* (cross-device `activity(mine: true)` + local recents + local drafts), *Pinned Spaces*, and *All my Spaces*. Picking a Space applies it as a **Lens** over work — never opening a 4-tab mini-website.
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

### Collabora Office (`WOPI`) Security & Lifecycle Contract
- Uses the exact same GraphQL `openDocument(id: UUID!): DocumentSession!` mutation (`DocumentSessionKind::WOPI`), receiving `editorUrl`, `token`, `expiresAt` (`expires_at_ms`), and `editDeniedReason`.
- Runs in a dedicated ephemeral/isolated WebView data store (`WKWebsiteDataStore.nonPersistent()` / isolated `QWebEngineProfile` / isolated Android `WebView`) strictly allowlisted to the Collabora origin derived from `editorUrl` (external links open in the OS browser, never navigating the WOPI WebView away).
- Loads the server-minted `editorUrl` directly (matching `client-web`'s `CollaboraDocumentEditor.tsx`), handles Collabora `PostMessage` events (`App_LoadingStatus`, `UI_Close`, `Action_Save_Resp`), and re-mints a fresh session via `openDocument(id)` before `expires_at_ms`.
- Clearly reflects `editDeniedReason` (view-only vs. editable) in the native window header before/alongside the WebView.

---

## 3. Screen Topology & Layouts

### 3.1 Phone (`Chats · Spaces · Activity · Me`)

Zero Space homepage, zero nested tree, zero 4-tab hub. Capture `+` lives on `Spaces` and `Activity` plus OS app-icon quick actions.

```text
  ACTIVITY (Actionable Briefing)           SCOPED WORKING LIST (Lens: Coastal)
┌─────────────────────────────────┐     ┌─────────────────────────────────┐
│ Activity                     ⌕  │     │ ‹ Spaces    Coastal ⌄           │
│ Since yesterday · 8 Spaces      │     │ Evaluate submissions · current  │
│                                 │     │                                 │
│ NEEDS YOU                       │     │ NEEDS YOU                       │
│ ┌─────────────────────────────┐ │     │ ◇ Pilot locations · 3 new       │
│ │ ◷ Choose a pilot location   │ │     │ ─────────────────────────────── │
│ │ Coastal · closes 16:00      │ │     │ THIS STAGE                      │
│ │ ○ Rotterdam  ○ Zeeland      │ │     │ ▤ Evaluation criteria           │
│ │ ○ North Pier   [Submit]     │ │     │ ◇ Pilot locations (4 responses) │
│ └─────────────────────────────┘ │     │ ◉ Community vote · Fri          │
│ ┌─────────────────────────────┐ │     │                                 │
│ │ ↩ 2 replies · your proposal │ │     │                                 │
│ │ Maya: "Could we include…"   │ │     │                                 │
│ └─────────────────────────────┘ │     │                                 │
│                                 │     │                                 │
│ MOVED                           │     │                                 │
│ ◉ Workshop moved to Friday      │     │                                 │
│ ─── ✓ That's everything ───     │     │                                 │
│ Still open (1) · Earlier ›      │     │ [ Search Coastal… ]       [ ＋ ] │
└─────────────────────────────────┘     └─────────────────────────────────┘
```

**Ten flat Phone screens:**
1. **Activity:** Actionable briefing (`Needs you`, `Moved`, `✓ That's everything`, `Still open`, `Earlier ›`). Inline poll select + explicit `Submit` (never accidental 1-tap vote).
2. **Queue Reader:** Any card opened from Activity shows `2 of 3` + thumb-zone `Next` (horizontal gestures belong strictly to content under the finger, never hijacking Back or swipe-to-reply).
3. **Spaces:** `Continue working`, `Drafts`, `Pinned`, `All my Spaces` (flat, no feed).
4. **Scoped Working List (Lens):** Scope chips (`All | Needs you | Posts | Docs | Updates`) + Stage selector, live `Needs you` items on top, current Stage in authored order below, thumb-zone `Search <Space>…` (replaces separate inventory tabs) + `+` capture.
5. **Outline Sheet** *(1 tap on `Coastal ⌄` title)*: Single bottom sheet holding Space description, Subspaces (`Space.depth <= 2`), Stages (name + description + current marker), Leads & Members, and Space Info (`ⓘ` + `Join video meeting ↗` external Jitsi link + `Open in browser`). *(The Space `Updates` channel is accessed directly via the lens `Updates` scope chip.)*
6. **Welcome Sheet** *(first visit ONLY)*: Overlaid once over the live working list showing purpose, current stage sentence, capabilities ("what you can do"), Space Lead (`Message`), and subspaces — dismissing leaves you directly in the work.
7. **Post Reader:** Full body, supporting docs (Memos, Whiteboards, Collabora Office, PDFs, links, galleries, curated `contributors`/`spaces` lists), vertical **Responses** list. Persistent bottom bar: `[ Add response ]  ·  Comments (8)`.
8. **Response Reader:** Full contribution with thumb-zone `Previous` / `Next` and Comments sheet trigger (never styled as a chat bubble).
9. **Comments Sheet:** Consistent 3-height drawer (`peek / half / full`) attached to every object.
10. **Capture Sheet:** Primary `Save draft` (destination optional for 3-second idea capture) + destination rows naming the exact verb (`Add text response`, `Write a comment`, `Post update`, `New Memo`).

### 3.2 Desktop (`macOS` / `Qt 6.8`) — Lens-Scoped Workbench

```text
┌────┬───────────────────────────┬──────────────────────────────────┬──────────────────────┐
│Rail│ Lens Sidebar              │ Active Canvas                    │ Attached Discussion  │
│    │                           │                                  │ (always bound to     │
│ 💬 │ Coastal ⌄             ⌘K  │ Rotterdam South            1 / 3 │  object on its left) │
│ 🧭 │ Evaluate · current   (▾)  │ ──────────────────────────────── │                      │
│ 🔔 │                           │ [Post / Contribution / docked    │ Maya  14:20          │
│ ── │ NEEDS YOU                 │  Memo + "Quote in discussion"    │ > "€40k pilot cap"   │
│ CL │ ◇ Pilot locations · 3 new │  or "Open Whiteboard / Office ↗"]│ Is this final?       │
│ CA │                           │                                  │                      │
│    │ THIS STAGE                │                                  │                      │
│    │ ▤ Evaluation criteria     │                                  │                      │
│    │ ◇ Pilot locations         │                                  │                      │
│    │ ◉ Community vote · Fri    │                                  │                      │
│    │                           │                                  │                      │
│    │ OPEN                      │                                  │                      │
│    │ ▤ Rotterdam  ◇ Zeeland    │ ↩ Return to Maya's DM (⌃Tab)     │ [ Comment…         ] │
└────┴───────────────────────────┴──────────────────────────────────┴──────────────────────┘
```

- **Rail:** `Chats`, `Spaces`, `Activity`, divider, then **user-pinned Space lens badges** (`⌃1–9`) restoring per-lens working state.
- **Review Mode:** Opening a Callout's responses swaps the sidebar's middle list into the **Response Queue** (`1/3`, `2/3`, `3/3`); `J`/`K` steps contributions, `Esc` exits cleanly.
- **Return Strip (`⌃Tab`):** Visible banner whenever you jump to a DM or open a Memo from a comment notification — one click or `⌃Tab` returns to the exact object & scroll position.
- **Keyboard Grammar:** `⌘K` (jump anywhere; `Tab` scopes to active lens), `J`/`K` (step list/queue), `Space` (quick peek), `⌘[` (journey back — never overloaded with hierarchy), `⌃Tab` (Return strip), `⌘\` (split docked Memo beside reference).

### 3.3 Tablet (`iPadOS` / `Android Tablet`)
- **Portrait:** Focused contribution reader with `Previous / Next` stepping and slide-over Comments drawer.
- **Landscape:** Native editable Whiteboard / Memo / Collabora WebView canvas with Pencil-draws / fingers-navigate ergonomics, toggleable reference pane (brief or supporting Memo), and collapsible Discussion drawer.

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
| **Phase 1 — Read, Land, Converse & Native/WOPI Docs** | `alkemio-core` notification fixes (`messages`/`requests` refs + narrowed dedup), `RoomInterest` on-demand sync, actionable Activity briefing (inline poll voting with `Submit`, grouped replies, Updates, terminator), Spaces switcher (`Continue working` + `Pinned` + `All my Spaces`), Scoped Working List + single Outline sheet + one-time Welcome sheet, readers for all Post kinds (text, document, link, gallery, poll, event, curated `contributors`/`spaces`, summary + browser link for forms/task boards), read-only Responses + Review Mode, full Comments & Updates messaging, exact comment deep-links (incl. Forum posts via `/context/{eventId}`), Pre-join Space view (`membership.wouldJoin`) + open join + accept/decline invitations, external `Join video meeting ↗`, Whiteboards in dedicated native windows + attached Discussion, Memos docked or popped out + `Quote in discussion`, **Collabora Office (`WOPI`) isolated WebView window/sheet**, `⌘K` over cached Spaces. |
| **Phase 2 — Contribute** | Creating Posts & structured Responses (text, link, Memo, Whiteboard, Collabora doc) with durable drafts + confirmed publish, quick-capture `+` & app-icon shortcut, Post reactions, individual room `Watch`, server-backed scoped search, targeted visible-context GraphQL subscriptions, simple membership applications, native PDF preview, platform Forum browsing. |
| **Phase 3 — Selective Depth** | Task boards, form participation, cross-Space Calendar, share extension, offline reading packs, cross-device pins/history, native Space calls if backend migrates from Jitsi to LiveKit. |
| **Stays Web-Owned (`Open in Browser`)** | Space creation & settings, Stage authoring/reordering, member/role/application governance, templates, billing/licensing, signing, public marketplace explorer. |
