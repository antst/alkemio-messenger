import AlkemioFFI
import SwiftUI
import UniformTypeIdentifiers

/// Unified Telegram-grade Conversation Timeline & Composer canvas.
public struct TimelineView: View {
    @Bindable var store: MessengerStore
    @State private var showFileImporter: Bool = false
    @State private var pendingPickerTarget: (roomId: String, sessionEpoch: UInt64)?
    @State private var isDropTargeted: Bool = false

    public init(store: MessengerStore) {
        self.store = store
    }

    public var body: some View {
        if let room = store.selectedRoom {
            VStack(spacing: 0) {
                roomHeader(room)
                Divider()

                ZStack {
                    messageList(room: room)

                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                            .background(Color.accentColor.opacity(0.08))
                            .overlay {
                                Label("Drop file to send", systemImage: "paperclip")
                                    .font(.headline)
                                    .foregroundStyle(Color.accentColor)
                            }
                            .padding(12)
                    }
                }
                .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                    handleDroppedFiles(providers, targetRoomId: room.id)
                }

                Divider()
                composerBar
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.item],
                allowsMultipleSelection: false
            ) { result in
                let target = pendingPickerTarget
                pendingPickerTarget = nil
                guard let target,
                      case .success(let urls) = result,
                      let url = urls.first
                else { return }
                Task {
                    await store.sendAttachment(
                        fileURL: url,
                        targetRoomId: target.roomId,
                        expectedSessionEpoch: target.sessionEpoch
                    )
                }
            }
        } else {
            emptyState
        }
    }

    private func roomHeader(_ room: FfiRoomSummary) -> some View {
        HStack(spacing: 12) {
            AvatarView(
                title: room.title,
                seed: room.id,
                avatarMxc: room.avatarMxc,
                size: 34,
                store: store
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(room.title)
                    .font(.system(size: 14.5, weight: .semibold))
                    .lineLimit(1)
                if let topic = room.topic, !topic.isEmpty {
                    Text(topic)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text(room.kind == .direct ? "Direct Message" : "Group Chat")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            HStack(spacing: 6) {
                Button {
                    store.toggleInspector(.search)
                } label: {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("Search in conversation (⌘F)")

                Button {
                    store.toggleInspector(.sharedMedia)
                } label: {
                    Image(systemName: "photo.on.rectangle")
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("Shared Media")

                Button {
                    store.toggleInspector(.roomInfo)
                } label: {
                    Image(systemName: "info.circle")
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("Room Info & Members (⌘⇧I)")
            }
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private func messageList(room: FfiRoomSummary) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if store.historyNextBatch != nil {
                        HStack {
                            Spacer()
                            Button {
                                Task {
                                    await store.hydrateRoomHistory(
                                        roomId: room.id,
                                        paginateOlder: true
                                    )
                                }
                            } label: {
                                if store.isLoadingHistory {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("Load earlier messages")
                                        .font(.caption)
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            Spacer()
                        }
                        .padding(.vertical, 8)
                    }

                    ForEach(Array(store.timeline.enumerated()), id: \.element.id) { index, item in
                        let previous = index > 0 ? store.timeline[index - 1] : nil
                        let showSenderHeader = shouldShowSenderHeader(item: item, previous: previous)
                        let showDateDivider = shouldShowDateDivider(item: item, previous: previous)

                        if showDateDivider {
                            datePill(timestampMs: item.timestampMs)
                        }

                        MessageRowView(
                            item: item,
                            showSenderHeader: showSenderHeader,
                            isHighlighted: store.scrollToMessageId == item.id,
                            replyTarget: item.replyToId.flatMap { targetId in
                                store.timeline.first(where: { $0.id == targetId })
                            },
                            store: store
                        )
                        .id(item.id)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .onChange(of: store.scrollToMessageId) { _, targetId in
                if let targetId {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        proxy.scrollTo(targetId, anchor: .center)
                    }
                }
            }
            .onChange(of: store.timeline.last?.id) { _, lastId in
                if store.scrollToMessageId == nil, let lastId {
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo(lastId, anchor: .bottom)
                    }
                }
            }
        }
    }

    private var composerBar: some View {
        VStack(spacing: 0) {
            // Reply or Edit context strip
            switch store.composerMode {
            case .normal:
                EmptyView()
            case .reply(let target):
                composerContextStrip(
                    icon: "arrowshape.turn.up.left.fill",
                    title: "Replying to \(target.senderName ?? "Message")",
                    snippet: target.bodyPlain
                )
            case .edit(let target):
                composerContextStrip(
                    icon: "pencil",
                    title: "Editing message",
                    snippet: target.bodyPlain
                )
            }

            HStack(alignment: .bottom, spacing: 10) {
                Button {
                    if let roomId = store.selectedRoomId {
                        pendingPickerTarget = (roomId: roomId, sessionEpoch: store.sessionEpoch)
                        showFileImporter = true
                    }
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .help("Attach file or image")

                ComposerTextInput(
                    placeholder: "Write a message…",
                    text: Binding(
                        get: { store.composerText },
                        set: { store.onComposerTextChanged($0) }
                    ),
                    contextID: store.selectedRoomId ?? "",
                    sendKeyBehavior: store.sendKeyBehavior,
                    maxLines: 6,
                    fontSize: 14
                ) {
                    Task { await store.submitComposerMessage() }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16))

                Button {
                    Task { await store.submitComposerMessage() }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(
                            store.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? Color.secondary.opacity(0.4)
                                : Color.accentColor
                        )
                }
                .buttonStyle(.plain)
                .disabled(store.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help(store.sendKeyBehavior.sendButtonTooltip)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(.bar)
    }

    private func composerContextStrip(icon: String, title: String, snippet: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(Color.accentColor)
                .font(.caption.weight(.semibold))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Text(snippet)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button {
                store.cancelComposerMode()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .background(Color.accentColor.opacity(0.08))
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 40))
                .foregroundStyle(.tertiary)
            Text("Select a conversation to start messaging")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("Press ⌘K to jump to any chat or ⌘N to start a new one.")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func datePill(timestampMs: Int64) -> some View {
        let date = Date(timeIntervalSince1970: TimeInterval(timestampMs) / 1000.0)
        let label: String = {
            let cal = Calendar.current
            if cal.isDateInToday(date) { return "Today" }
            if cal.isDateInYesterday(date) { return "Yesterday" }
            return date.formatted(date: .abbreviated, time: .omitted)
        }()
        return HStack {
            Spacer()
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(.ultraThinMaterial, in: Capsule())
            Spacer()
        }
        .padding(.vertical, 6)
    }

    private func shouldShowSenderHeader(
        item: FfiTimelineItem,
        previous: FfiTimelineItem?
    ) -> Bool {
        guard let previous else { return true }
        if previous.senderId != item.senderId { return true }
        return (item.timestampMs - previous.timestampMs) > 5 * 60 * 1000
    }

    private func shouldShowDateDivider(
        item: FfiTimelineItem,
        previous: FfiTimelineItem?
    ) -> Bool {
        let d1 = Date(timeIntervalSince1970: TimeInterval(item.timestampMs) / 1000.0)
        guard let previous else { return true }
        let d0 = Date(timeIntervalSince1970: TimeInterval(previous.timestampMs) / 1000.0)
        return !Calendar.current.isDate(d0, inSameDayAs: d1)
    }

    private func handleDroppedFiles(
        _ providers: [NSItemProvider],
        targetRoomId: String
    ) -> Bool {
        guard let provider = providers.first else { return false }
        let capturedEpoch = store.sessionEpoch
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil)
            else { return }
            Task { @MainActor in
                await store.sendAttachment(
                    fileURL: url,
                    targetRoomId: targetRoomId,
                    expectedSessionEpoch: capturedEpoch
                )
            }
        }
        return true
    }
}

/// Telegram-style message row with avatar grouping, reply preview, media rendering,
/// emoji reactions, thread launcher (`💬 N replies ›`), and optimistic send-state feedback.
struct MessageRowView: View {
    let item: FfiTimelineItem
    let showSenderHeader: Bool
    let isHighlighted: Bool
    let replyTarget: FfiTimelineItem?
    let store: MessengerStore

    private let quickEmojis = ["👍", "❤️", "🔥", "😂", "🎉", "👀"]

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            if showSenderHeader {
                Button {
                    Task { await store.openActorProfile(actorId: item.senderId) }
                } label: {
                    AvatarView(
                        title: item.senderName ?? item.senderId,
                        seed: item.senderId,
                        size: 32,
                        store: store
                    )
                }
                .buttonStyle(.plain)
            } else {
                Spacer().frame(width: 32)
            }

            VStack(alignment: .leading, spacing: 4) {
                if showSenderHeader {
                    HStack(spacing: 6) {
                        Button {
                            Task { await store.openActorProfile(actorId: item.senderId) }
                        } label: {
                            Text(item.senderName ?? String(item.senderId.prefix(8)))
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        Text(formatMessageTime(item.timestampMs))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if item.isEdited {
                            Text("(edited)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        sendStateIcon
                    }
                }

                if let replyTarget {
                    HStack(spacing: 6) {
                        Rectangle()
                            .fill(Color.accentColor)
                            .frame(width: 2.5)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(replyTarget.senderName ?? "Reply")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                            Text(replyTarget.bodyPlain)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.vertical, 3)
                    .padding(.horizontal, 6)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }

                if item.isRedacted {
                    Text("Message deleted")
                        .font(.system(size: 13.5))
                        .italic()
                        .foregroundStyle(.secondary)
                } else {
                    mediaAttachmentView
                    if !item.bodyPlain.isEmpty || !item.richBlocks.isEmpty {
                        RichMessageView(
                            blocks: item.richBlocks,
                            fallbackPlain: item.bodyPlain,
                            fontSize: 13.5
                        )
                    }
                }

                if item.sendState == .failed {
                    HStack(spacing: 8) {
                        Text("Failed to send")
                            .font(.caption)
                            .foregroundStyle(.red)
                        Button("Retry") {
                            Task { await store.retryFailedMessage(itemId: item.id) }
                        }
                        .font(.caption.weight(.medium))
                        Button("Cancel") {
                            Task { await store.cancelFailedMessage(itemId: item.id) }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                // Reactions & Thread Summary footer
                if !item.reactions.isEmpty || item.threadReplyCount > 0 {
                    HStack(spacing: 6) {
                        ForEach(item.reactions, id: \.key) { reaction in
                            Button {
                                Task { await store.toggleReaction(on: item, emoji: reaction.key) }
                            } label: {
                                HStack(spacing: 3) {
                                    Text(reaction.key)
                                    Text("\(reaction.count)")
                                        .font(.caption2.weight(.semibold))
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(
                                    reaction.reactedByMe
                                        ? Color.accentColor.opacity(0.22)
                                        : Color.primary.opacity(0.06),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().stroke(
                                        reaction.reactedByMe ? Color.accentColor : Color.clear,
                                        lineWidth: 1
                                    )
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        if item.threadReplyCount > 0 {
                            Button {
                                store.openThread(rootMessageId: item.id)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "bubble.left.and.bubble.right")
                                        .font(.caption2)
                                    Text(
                                        item.threadReplyCount == 1
                                            ? "1 reply"
                                            : "\(item.threadReplyCount) replies"
                                    )
                                    .font(.caption.weight(.medium))
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 9))
                                }
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.10), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 2)
                }
            }

            Spacer(minLength: 24)
        }
        .padding(.vertical, showSenderHeader ? 4 : 1)
        .padding(.horizontal, 4)
        .background(
            isHighlighted ? Color.accentColor.opacity(0.14) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if !item.isRedacted {
                store.beginReply(to: item)
            }
        }
        .contextMenu {
            if !item.isRedacted {
                Menu("React") {
                    ForEach(quickEmojis, id: \.self) { emoji in
                        Button(emoji) {
                            Task { await store.toggleReaction(on: item, emoji: emoji) }
                        }
                    }
                }
                Button("Reply") {
                    store.beginReply(to: item)
                }
                Button("Open Thread") {
                    store.openThread(rootMessageId: item.id)
                }
                Button("Edit") {
                    store.beginEdit(item: item)
                }
                Divider()
                Button("Delete Message", role: .destructive) {
                    Task { await store.redact(item: item) }
                }
            }
        }
    }

    @ViewBuilder
    private var mediaAttachmentView: some View {
        if let mxcUri = item.mediaMxcUri {
            let mime = item.mediaMimeType ?? ""
            if mime.hasPrefix("image/") {
                CachedMediaImageView(mxcUri: mxcUri, store: store)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: item.isVoiceNote ? "waveform" : "doc.fill")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.mediaFilename ?? (item.isVoiceNote ? "Voice Note" : "Attachment"))
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        if !mime.isEmpty {
                            Text(mime)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(10)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }

    @ViewBuilder
    private var sendStateIcon: some View {
        switch item.sendState {
        case .localEcho:
            Image(systemName: "clock")
                .font(.caption2)
                .foregroundStyle(.secondary)
        case .sent:
            Image(systemName: "checkmark")
                .font(.caption2)
                .foregroundStyle(.secondary)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.caption2)
                .foregroundStyle(.red)
        }
    }
}
