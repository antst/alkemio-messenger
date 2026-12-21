# Alkemio Messenger (`amsg`) — UI/UX Concept

## Core Design Goal

Achieve **Telegram's speed, calm visual hierarchy, and effortless daily chat** while cleanly accommodating Alkemio's broader structure:
1. **Conversations** (People & Groups — MVP)
2. **Multi-level Spaces & Forums hierarchy** (`Space -> Subspace -> Forum / Category -> Updates / Discussions`)
3. **Activity Log** (separate cross-platform feed of mentions, replies, invitations, updates)
4. **Calendar** (upcoming events, one-click LiveKit call join, linked event discussions)

---

## 1. The Anti-Clutter Principles

Why Teams/Element often feel overwhelming while Telegram feels fast:
- **Never mix deep trees and flat chats into one noisy list.** Conversations stay flat, fast, and uncluttered; Spaces get their own dedicated mode.
- **Never indent past 2 visual levels in a sidebar.** Deep trees (`Space -> Subspace -> Forum -> Category -> Room`) truncate and collapse into visual noise in a 280px pane. Solve deep hierarchies with **Scoped Drill-Down + Breadcrumbs**, not 5-level nested tree views.
- **Two main panes by default; Inspector opens only on demand.** Threads, Room Info, Shared Media, and Search Results live in a collapsible right inspector so the everyday workspace stays calm.
- **One unified timeline & composer everywhere.** Whether chatting with a Person, in a Group, a Space Updates room, or a Forum Discussion, reading/replying/reacting/calling works identically.

---

## 2. Desktop & iPadOS Layout (`macOS` / `iPadOS` / `Windows` / `Linux`)

```
┌──────┬──────────────────────────┬─────────────────────────────────────┬──────────────────────┐
│ Rail │ Contextual Sidebar       │ Active Canvas                       │ Optional Inspector   │
│ 56px │ 280–320px                │ Flexible                            │ 320px (closed def.)  │
├──────┼──────────────────────────┼─────────────────────────────────────┼──────────────────────┤
│ [💬] │ [ Search / Cmd+K      ]  │ Climate Lab › Policy › Proposals    │ Thread (6 replies) ✕ │
│ Chats│ All | Unread | People|Grp│ # Carbon Budget 2027   [📞][🔍][ⓘ] │ ──────────────────── │
│      │ ──────────────────────── │ ─────────────────────────────────── │ Root message preview │
│ [🌐] │ 📌 Alex Mercer       2m  │   [Date pill: Today]                │ ──────────────────── │
│Spaces│    Draft: Looks good…    │                                     │ Maya: Agreed, let's  │
│      │                          │   Maya                              │ update section 3.    │
│ [🔔] │ 🔵 Core Team (12)   14m  │   ┌─────────────────────────────┐   │                      │
│Activ.│    Maya: Uploaded v2  3  │   │ Here is the updated draft   │   │ Anton: +1, merging   │
│      │                          │   │ [📄 budget-v2.pdf · 1.2 MB] │   │ after lunch.         │
│ [📅] │ 🟢 Alkemio AI        1h  │   └─────────────────────────────┘   │                      │
│Calnd.│    Summary ready         │   👍 4   🔥 2   💬 6 replies ›      │                      │
│ ──── │                          │                                     │                      │
│ [CL] │                          │                     ┌─────────────┐ │                      │
│ [AK] │  (Pinned Space           │                     │ Looks great │ │                      │
│  +   │   quick-jump icons)      │                     └─────────────┘ │                      │
│      │                          ├─────────────────────────────────────┼──────────────────────┤
│ [⚙]  │                          │ [📎] Message…              [😊][🎙] │ [📎] Reply in thread │
└──────┴──────────────────────────┴─────────────────────────────────────┴──────────────────────┘
```

### Mode-by-Mode Sidebar Behavior

| Rail Mode | Sidebar Content | Main Canvas |
|---|---|---|
| **Chats** *(MVP)* | Flat list of People & Groups + unified folder strip (`All`, `Unread`, `People`, `Groups`, plus custom user folders). Pinned chats at top, inline drafts, typing indicators, presence dots. | Conversation timeline + composer. |
| **Spaces** *(Post-MVP)* | **Scoped Drill-Down** (see §3): Breadcrumb header (`All Spaces › Climate Lab › Policy`), direct rooms (`# Updates`), clickable Subspace drill-in rows (`▸`), and Forums. | Selected Updates room, Forum discussion list, or Discussion timeline (with clickable hierarchy breadcrumb in header). |
| **Activity** *(Shipped + ADR-0016)* | Filterable feed (`All`, `Unread`, `Mentions`, `Invitations`) with unread dots, trailing open-type glyphs (pop-out / browser), and mark-all-read. | **Section-owned Activity Detail Canvas** (never stale chat timeline): calm empty state when unselected; on selection, centered `680 px` detail card (Memo/Whiteboard preview + `"Open Memo"` pop-out CTA, Space post/comment excerpt, Invitation card) with **1-second dwell** mark-as-read (`M` to toggle) and double-click/`Enter` to open. |
| **Calendar** *(Future)* | Mini month picker + agenda list of today's/upcoming events with instant **"Join Call"** buttons. | Day/Week/Month calendar grid OR selected event detail + linked event comments/call room. |

*Note on MVP cleanliness:* During MVP, the rail only renders **Chats** (plus Telegram folder shortcuts & Settings/Search) — zero placeholder/disabled clutter — while the underlying `NavigationRail` + `SidebarScope` + `Inspector` SwiftUI architecture is already in place for Spaces, Activity, and Calendar.

### Local Sync & Content Visibility Settings *(Planned — Post-MVP, ADR-0009 / `server-go#283`)*

Unlike stock Matrix clients governed by a server-side `matrix_excluded_content_room_categories` filter, Alkemio Messenger will give each user **local, granular control** over what syncs beyond Conversations once Spaces support and `server-go#283` land:
- **Default:** **Conversations only (People & Groups)** — zero space content noise out of the box. *(During MVP, `alkemio-matrix` excludes `m.space` on the wire and filters out rooms carrying `io.alkemio.room_context` client-side; strict wire-level conversations-only sync and user opt-in require `server-go#283`.)*
- **Tier 1 — Global Content Categories** (*Settings → Sync & Content*, planned): independent toggles (all off by default) for **Space Updates**, **Forums**, **Callouts**, **Posts**, and **Calendar Events**.
- **Tier 2 — Per-Space Overrides** *(planned)*: collapsible list of joined Spaces where each Space defaults to **Follow Global** (or **Off**) and can be overridden to **Off**, **Follow Global**, or **Custom** (pick exact categories for that Space, with optional include-subspaces) so members of many Spaces only sync discussions from the Spaces they care about.
- **Calm routing:** Enabling any Space content category activates the **Spaces** rail mode (and **Calendar Events** hooks into **Calendar**), while **Chats** stays strictly People & Groups unless the user explicitly adds a Space room to a custom folder. The Rust core will resolve matching Matrix `Room.id`s via GraphQL and explicitly subscribe only to those rooms on Matrix (`server-go#283`).

---

## 3. Solving Multi-Level Space & Forum Hierarchies Cleanly

Alkemio's entity tree can be 2–4+ levels deep (`Space -> Subspace -> Subspace -> Forum -> Forum Category -> Discussion`). Instead of deeply indented disclosure triangles:

1. **Level 1 (Root Space) is a Scope, not an indented row.**
   Selecting a Space from the **Spaces** picker (or clicking a pinned Space icon on the left rail) scopes the entire sidebar to that Space.
2. **Drill-down with Breadcrumb Header for Subspaces:**
   ```
   ┌────────────────────────────┐
   │ ← Climate Lab              │  ← Clickable breadcrumb dropdown to jump up any level
   │ Policy Subspace            │
   ├────────────────────────────┤
   │ ROOMS                      │
   │  # Updates              •  │
   │                            │
   │ FORUMS                     │
   │  💬 Policy Proposals    3 ›│  ← Opens Forum view (Category chips + Discussions)
   │  💬 Open Questions        ›│
   │                            │
   │ SUBSPACES                  │
   │  📁 EU Working Group    2 ›│  ← Drills sidebar into EU Working Group
   │  📁 Carbon Accounting     ›│
   └────────────────────────────┘
   ```
3. **Forums use Category Chips + Topic List (Telegram Topics pattern):**
   Clicking a Forum opens a clean filter bar of its **Forum Categories** (`All | Drafts | Voting | Archive`) above a scannable list of discussions (title, author, reply count, last activity). Clicking a discussion opens its timeline with full breadcrumb context.
4. **Shortcuts for daily speed:**
   - **Pin/Favorite any Space room** so it appears in a personal `Favorites` folder in **Chats** without navigating the hierarchy.
   - **`Cmd+K` Quick Switcher** searches across People, Groups, Spaces, Subspaces, Forums, Discussions, and Calendar events simultaneously.

---

## 4. Mobile Layout (`iOS` & `Android`)

- **Bottom Tab Bar (max 4 tabs):** `Chats` | `Spaces` | `Activity` | `Calendar` *(MVP starts with `Chats` + `Calls`/`Settings`, expanding cleanly).*
- **Chats Tab:** Full-width Telegram-style list with horizontal swipeable folder tabs (`All`, `Unread`, `Direct`, `Groups`) at top.
- **Spaces Tab:** Native drill-down `NavigationStack` (iOS) / Compose NavHost (Android) matching the exact same scoped hierarchy (`Spaces -> Space Home -> Subspace / Forum -> Discussion Timeline`), with native edge-swipe back and tap-title breadcrumb sheet to jump to any ancestor.
- **Threads:** Push cleanly from any message's `💬 N replies` bar.
- **Active Call Pill:** Persistent slim green pill across the top (or Picture-in-Picture video overlay) so users can read chats, browse Spaces, or check Calendar during a LiveKit call.

---

## 5. Telegram Mechanics Adopted (`TDLib` + `Telegram-macOS` / `Telegram-iOS`)

Telegram's open-source clients set the bar for messaging feel because of concrete architectural and UX choices. `amsg` adopts these directly:

### Core Engine (`alkemio-core` as Alkemio's "TDLib in Rust")
- **Instant paint from SQLite (<16 ms):** Chat list rows, recent timeline windows, drafts, scroll/read anchors, and media metadata are persisted locally so cold launch and room switching never block on spinners.
- **Persistent optimistic outbox:** Sending appends a local echo immediately (`sending` -> `sent` single check -> `read` double check) with idempotent `txn_id` retries, offline queuing, and cancel/retry actions.
- **Progressive media & LRU disk cache:** Keyed by `mxc://` URI with blur/thumbnail preview first, byte-level upload/download progress streams, and automatic disk eviction.
- **Single source of truth for unread/badge state:** Read receipts (`m.read`), private receipts (`m.read.private`), and `m.fully_read` markers stay synchronized across devices and clear native APNs/FCM badges (`resetPushBadgeCount`).

### Chat List & Timeline Micro-Interactions
- **Muted vs. active unread pills:** Accent badge for unmuted chats/mentions; subtle gray badge for muted chats; separate `@` mention badge.
- **Rich row previews:** Red `Draft:` prefix, live typing / voice-recording status, outgoing checkmarks (`✓` / `✓✓`), media thumbnails, and right-click / swipe actions (Pin, Mute, Mark Read/Unread, Archive).
- **Clear "4 · 8 · 16" turn & burst grouping:** Left-aligned fluid timeline stream across all platforms (`4 pt` paragraph break, `8 pt` desktop / `10 pt` phone between messages in a same-sender burst, `16 pt` desktop / `20 pt` phone between sender turns); own turns sit inside one soft `surfaceOwn` teal panel (`r10`, own name in `accent`, nested cards on `surfaceCanvas`) while other senders sit on `surfaceCanvas`; `textSecondary` timestamps; sticky floating date pills; floating jump-to-bottom (`↓ N`) and jump-to-mention (`@`) pills.
- **Effortless replies & threads:** Double-click to reply on macOS, swipe-to-reply on iOS/Android; clicking a reply quote smoothly scrolls to and highlights the original message; threads open in the collapsible right inspector (desktop) or push view (mobile).
- **Voice notes & global mini-player:** Inline waveform + playback speed (`1x`/`1.5x`/`2x`), persisting into a slim top mini-player bar if the user switches chats while listening.
- **Telegram Forum/Topics model -> Alkemio Forums:** Multi-topic forums map naturally to Telegram's Topics UX (clean list with last activity + unread counts + Category filter chips) rather than heavy nested web-forum chrome.

---

## 6. How Rust (`alkemio-core`) Powers This Across All Platforms

To keep SwiftUI and Jetpack Compose shells ultra-thin, `alkemio-core` exposes **navigation-ready projections**:
- `NavSection` (`Chats(ChatFilter)`, `Spaces`, `Space { root_space_id }`, `Activity`, `Calls`, `Calendar`)
- `HierarchyScope` (breadcrumb chain + direct rooms + child subspaces + child forums for any `entity_id`)
- `RoomSummary` (with `RoomContext` breadcrumbs, unread/mention counts, local draft, typing, presence)
- `QuickSwitcherResult` (unified instant search across local rooms, spaces, forums, and server search)
