import AlkemioFFI
import SwiftUI
import UniformTypeIdentifiers

/// Native Alkemio GraphQL actor profile viewer & own-profile editor (ADR-0007).
///
/// Displays Users, AI Agents / Virtual Contributors, and Organizations resolved via
/// `Query.node(id: UUID!)`, and enables own-profile editing via `Mutation.updateActor`
/// and avatar upload/removal (`WP-UI5`) whenever `profile.can.update` is granted by `server-go`.
public struct ActorProfileSheet: View {
    @Bindable var store: MessengerStore
    @Environment(\.dismiss) private var dismiss

    @State private var isEditing: Bool
    @State private var showAvatarPicker: Bool = false
    @State private var editBaseline: FfiActorProfile?
    @State private var displayName: String = ""
    @State private var tagline: String = ""
    @State private var bioDescription: String = ""
    @State private var firstName: String = ""
    @State private var lastName: String = ""
    @State private var phone: String = ""

    public init(store: MessengerStore, initialIsEditing: Bool = false) {
        self.store = store
        self._isEditing = State(initialValue: initialIsEditing)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(isEditing ? "Edit Profile" : "Profile")
                    .font(.headline)
                Spacer()
                if let profile = store.inspectedProfile, profile.isSelf, profile.can.update, !isEditing {
                    Button("Edit") {
                        editBaseline = profile
                        seedEditor(from: profile)
                        isEditing = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isLoadingProfile || store.isSavingProfile)
                }
                Button(isEditing ? "Cancel" : "Done") {
                    if isEditing {
                        editBaseline = nil
                        isEditing = false
                    } else {
                        dismiss()
                    }
                }
                .keyboardShortcut(.cancelAction)
            }

            if let error = store.profileError {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(error)
                        .font(.caption)
                        .lineLimit(3)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            if store.isLoadingProfile && store.inspectedProfile == nil {
                Spacer()
                HStack {
                    Spacer()
                    ProgressView("Loading profile…")
                    Spacer()
                }
                Spacer()
            } else if let profile = store.inspectedProfile {
                if isEditing {
                    editForm(for: profile)
                } else {
                    profileDetailView(profile)
                }
            } else {
                Spacer()
                Text("Profile unavailable.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                Spacer()
            }
        }
        .padding(20)
        #if os(iOS)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
        .frame(width: 480, height: 630)
        #endif
        .background(ClarityTokens.Colors.surfaceCanvas)
        .onAppear {
            if isEditing, editBaseline == nil, let profile = store.inspectedProfile {
                editBaseline = profile
                seedEditor(from: profile)
            }
        }
        .fileImporter(
            isPresented: $showAvatarPicker,
            allowedContentTypes: [.png, .jpeg, .webP]
        ) { result in
            switch result {
            case .success(let url):
                Task { await store.uploadMyAvatar(fromFileURL: url) }
            case .failure(let error):
                store.profileError = UserFacingError.message(for: error)
            }
        }
    }

    private func profileDetailView(_ profile: FfiActorProfile) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    AvatarView(
                        monogram: profile.avatarMonogram,
                        colorIndex: profile.avatarColorIndex,
                        avatarMxc: profile.avatarMxcUri,
                        size: 64,
                        store: store
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(profile.displayName ?? profile.handle ?? "Unknown person")
                                .font(.title3.weight(.semibold))
                            kindBadge(profile)
                        }
                        if let handle = profile.handle, !handle.isEmpty {
                            Text("@\(handle)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        if let tagline = profile.tagline, !tagline.isEmpty {
                            Text(tagline)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        if profile.isSelf && profile.can.update {
                            avatarActionButtons(for: profile)
                                .padding(.top, 4)
                        }
                    }
                }

                if let desc = profile.description, !desc.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("ABOUT")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(desc)
                            .font(.system(size: 13.5))
                            .textSelection(.enabled)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    if let location = profile.locationDisplay, !location.isEmpty {
                        detailRow(icon: "mappin.and.ellipse", label: "Location", value: location)
                    }
                    if let first = profile.firstName, !first.isEmpty {
                        let full = [first, profile.lastName].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                        detailRow(icon: "person", label: "Name", value: full)
                    }
                    if let email = profile.email, !email.isEmpty {
                        detailRow(icon: "envelope", label: "Email", value: email)
                    }
                    if let phone = profile.phone, !phone.isEmpty {
                        detailRow(icon: "phone", label: "Phone", value: phone)
                    }
                    if let knowledge = profile.knowledgeDescription, !knowledge.isEmpty {
                        detailRow(icon: "sparkles", label: "Knowledge", value: knowledge)
                    }
                    if let legal = profile.legalName, !legal.isEmpty {
                        detailRow(icon: "building.2", label: "Legal Name", value: legal)
                    }
                    if let domain = profile.domain, !domain.isEmpty {
                        detailRow(icon: "globe", label: "Domain", value: domain)
                    }
                    if let website = profile.website, !website.isEmpty {
                        detailRow(icon: "link", label: "Website", value: website)
                    }
                    if let contact = profile.contactEmail, !contact.isEmpty {
                        detailRow(icon: "envelope", label: "Contact", value: contact)
                    }
                }

                if !profile.skills.isEmpty {
                    tagSection(title: "SKILLS", tags: profile.skills)
                }
                if !profile.keywords.isEmpty {
                    tagSection(title: "KEYWORDS", tags: profile.keywords)
                }

                if !profile.links.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("LINKS")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(profile.links, id: \.id) { link in
                            if let url = safeExternalURL(link.uri) {
                                Link(destination: url) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "arrow.up.right.square")
                                            .font(.caption)
                                        Text(link.title?.isEmpty == false ? link.title! : link.uri)
                                            .font(.subheadline)
                                            .lineLimit(1)
                                    }
                                }
                            } else {
                                Text(link.title?.isEmpty == false ? link.title! : link.uri)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func editForm(for profile: FfiActorProfile) -> some View {
        let baseline = editBaseline ?? profile
        return VStack(spacing: ClarityTokens.Space.s12) {
            ScrollView {
                VStack(alignment: .leading, spacing: ClarityTokens.Space.s16) {
                    if profile.isSelf && profile.can.update {
                        HStack(spacing: ClarityTokens.Space.s16) {
                            Button {
                                showAvatarPicker = true
                            } label: {
                                ZStack(alignment: .bottomTrailing) {
                                    AvatarView(
                                        monogram: profile.avatarMonogram,
                                        colorIndex: profile.avatarColorIndex,
                                        avatarMxc: profile.avatarMxcUri,
                                        size: 80,
                                        store: store
                                    )
                                    Circle()
                                        .fill(ClarityTokens.Colors.accent)
                                        .frame(width: 26, height: 26)
                                        .overlay(
                                            Image(systemName: "camera.fill")
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(ClarityTokens.Colors.textOnAccent)
                                        )
                                        .overlay(
                                            Circle()
                                                .strokeBorder(ClarityTokens.Colors.surfaceRaised, lineWidth: 2)
                                        )
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(store.isSavingProfile || store.isUploadingMyAvatar)
                            .help(ClarityStrings.profileChoosePhoto)

                            VStack(alignment: .leading, spacing: 8) {
                                Text("Profile Photo")
                                    .font(ClarityTokens.Typography.rowTitle.font)
                                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                avatarActionButtons(for: profile)
                            }
                            Spacer()
                        }
                        .padding(ClarityTokens.Space.s16)
                        .background(
                            ClarityTokens.Colors.surfaceRaised,
                            in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                                .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                        )
                    }

                    clarityEditCard(title: "About") {
                        clarityFieldRow(label: "Display Name") {
                            TextField("Display Name", text: $displayName)
                                .textFieldStyle(.plain)
                        }
                        editCardDivider
                        clarityFieldRow(label: "Tagline") {
                            TextField("Tagline", text: $tagline)
                                .textFieldStyle(.plain)
                        }
                        editCardDivider
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Bio / Description")
                                .font(ClarityTokens.Typography.caption.font.weight(.medium))
                                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                            TextField("Tell people about yourself…", text: $bioDescription, axis: .vertical)
                                .textFieldStyle(.plain)
                                .font(ClarityTokens.Typography.bodySmall.font)
                                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                                .lineLimit(2...4)
                        }
                    }

                    if baseline.kind == .user {
                        clarityEditCard(title: "Personal Details") {
                            clarityFieldRow(label: "First Name") {
                                TextField("First Name", text: $firstName)
                                    .textFieldStyle(.plain)
                            }
                            editCardDivider
                            clarityFieldRow(label: "Last Name") {
                                TextField("Last Name", text: $lastName)
                                    .textFieldStyle(.plain)
                            }
                            editCardDivider
                            clarityFieldRow(label: "Phone") {
                                TextField("Phone", text: $phone)
                                    .textFieldStyle(.plain)
                            }
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            HStack {
                Spacer()
                Button {
                    Task {
                        let input = buildPatch(from: baseline)
                        let saved = await store.updateMyProfile(input, expectedActorId: baseline.id)
                        if saved {
                            editBaseline = nil
                            isEditing = false
                        }
                    }
                } label: {
                    if store.isSavingProfile {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Save Changes")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    store.isSavingProfile
                        || store.isUploadingMyAvatar
                        || !baseline.isSelf
                        || !baseline.can.update
                        || !hasChanges(comparedTo: baseline)
                )
            }
        }
    }

    private func clarityEditCard<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(ClarityTokens.Typography.caption.font.weight(.semibold))
                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                .padding(.horizontal, 2)

            VStack(alignment: .leading, spacing: 10) {
                content()
            }
            .padding(ClarityTokens.Space.s16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ClarityTokens.Colors.surfaceRaised,
                in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ClarityTokens.Radius.r10, style: .continuous)
                    .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
            )
        }
    }

    private func clarityFieldRow<Field: View>(
        label: String,
        @ViewBuilder field: () -> Field
    ) -> some View {
        HStack(spacing: ClarityTokens.Space.s12) {
            Text(label)
                .font(ClarityTokens.Typography.bodySmall.font)
                .foregroundStyle(ClarityTokens.Colors.textSecondary)
                .frame(width: 104, alignment: .leading)
            field()
                .font(ClarityTokens.Typography.bodySmall.font)
                .foregroundStyle(ClarityTokens.Colors.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var editCardDivider: some View {
        Rectangle()
            .fill(ClarityTokens.Colors.separator)
            .frame(height: 1)
    }

    @ViewBuilder
    private func avatarActionButtons(for profile: FfiActorProfile) -> some View {
        let hasPhoto = profile.avatarMxcUri != nil || profile.avatarFileId != nil
        if store.isUploadingMyAvatar {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text(ClarityStrings.profileUploadingPhoto)
                    .font(ClarityTokens.Typography.caption.font)
                    .foregroundStyle(ClarityTokens.Colors.textSecondary)
            }
        } else {
            HStack(spacing: 14) {
                Button {
                    showAvatarPicker = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "camera")
                            .font(.system(size: 11.5, weight: .medium))
                        Text(ClarityStrings.profileChoosePhoto)
                            .font(ClarityTokens.Typography.caption.font.weight(.medium))
                    }
                    .foregroundStyle(ClarityTokens.Colors.textPrimary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        ClarityTokens.Colors.surfaceCanvas,
                        in: RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ClarityTokens.Radius.r6, style: .continuous)
                            .strokeBorder(ClarityTokens.Colors.separator, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(store.isSavingProfile)

                if hasPhoto {
                    Button(role: .destructive) {
                        Task { await store.removeMyAvatar() }
                    } label: {
                        Text(ClarityStrings.profileRemovePhoto)
                            .font(ClarityTokens.Typography.caption.font.weight(.medium))
                            .foregroundStyle(ClarityTokens.Colors.danger)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isSavingProfile)
                }
            }
        }
    }

    private func seedEditor(from profile: FfiActorProfile) {
        displayName = profile.displayName ?? ""
        tagline = profile.tagline ?? ""
        bioDescription = profile.description ?? ""
        firstName = profile.firstName ?? ""
        lastName = profile.lastName ?? ""
        phone = profile.phone ?? ""
    }

    private func buildPatch(from profile: FfiActorProfile) -> FfiUpdateActorProfileInput {
        let newDisplay = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTagline = tagline.trimmingCharacters(in: .whitespacesAndNewlines)
        let newDesc = bioDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let newFirst = firstName.trimmingCharacters(in: .whitespacesAndNewlines)
        let newLast = lastName.trimmingCharacters(in: .whitespacesAndNewlines)
        let newPhone = phone.trimmingCharacters(in: .whitespacesAndNewlines)

        return FfiUpdateActorProfileInput(
            displayName: newDisplay != (profile.displayName ?? "") ? newDisplay : nil,
            tagline: newTagline != (profile.tagline ?? "") ? newTagline : nil,
            description: newDesc != (profile.description ?? "") ? newDesc : nil,
            handle: nil,
            firstName: profile.kind == .user && newFirst != (profile.firstName ?? "") ? newFirst : nil,
            lastName: profile.kind == .user && newLast != (profile.lastName ?? "") ? newLast : nil,
            phone: profile.kind == .user && newPhone != (profile.phone ?? "") ? newPhone : nil
        )
    }

    private func hasChanges(comparedTo profile: FfiActorProfile) -> Bool {
        let p = buildPatch(from: profile)
        return p.displayName != nil || p.tagline != nil || p.description != nil
            || p.handle != nil || p.firstName != nil || p.lastName != nil || p.phone != nil
    }

    @ViewBuilder
    private func kindBadge(_ profile: FfiActorProfile) -> some View {
        let label: String = switch profile.kind {
        case .user: "Member"
        case .agent:
            switch profile.agentKind {
            case .vc: "AI assistant"
            case .assistant: "AI assistant"
            case .service: "Service"
            case .bot: "Bot"
            case nil: "Agent"
            }
        case .organization: "Organization"
        case .generic(let t): t.capitalized
        }
        Text(label)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.accentColor.opacity(0.14), in: Capsule())
            .foregroundStyle(Color.accentColor)
    }

    private func detailRow(icon: String, label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 16)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
            Text(value)
                .font(.subheadline)
                .textSelection(.enabled)
        }
    }

    private func tagSection(title: String, tags: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(tags.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.primary)
        }
    }

    private func safeExternalURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http"
        else {
            return nil
        }
        return url
    }
}
