import AlkemioFFI
import SwiftUI

/// Native Alkemio GraphQL actor profile viewer & own-profile editor (ADR-0007).
///
/// Displays Users, AI Agents / Virtual Contributors, and Organizations resolved via
/// `Query.node(id: UUID!)`, and enables own-profile editing via `Mutation.updateActor`
/// whenever `profile.can.update` is granted by `server-go`.
public struct ActorProfileSheet: View {
    @Bindable var store: MessengerStore
    @Environment(\.dismiss) private var dismiss

    @State private var isEditing: Bool = false
    @State private var displayName: String = ""
    @State private var tagline: String = ""
    @State private var bioDescription: String = ""
    @State private var firstName: String = ""
    @State private var lastName: String = ""
    @State private var phone: String = ""
    @State private var city: String = ""
    @State private var country: String = ""

    public init(store: MessengerStore) {
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(isEditing ? "Edit Profile" : "Profile")
                    .font(.headline)
                Spacer()
                if let profile = store.inspectedProfile, profile.can.update, !isEditing {
                    Button("Edit") {
                        seedEditor(from: profile)
                        isEditing = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Button(isEditing ? "Cancel" : "Done") {
                    if isEditing {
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
        .frame(width: 460, height: 520)
    }

    private func profileDetailView(_ profile: FfiActorProfile) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    AvatarView(
                        title: profile.displayName ?? profile.handle ?? profile.id,
                        seed: profile.id,
                        avatarMxc: profile.avatarMxcUri,
                        size: 64,
                        store: store
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(profile.displayName ?? profile.handle ?? String(profile.id.prefix(8)))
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
        VStack(spacing: 12) {
            Form {
                Section("About") {
                    TextField("Display Name", text: $displayName)
                    TextField("Tagline", text: $tagline)
                    TextField("Bio / Description", text: $bioDescription, axis: .vertical)
                        .lineLimit(2...5)
                }

                if profile.kind == .user {
                    Section("Personal Details") {
                        TextField("First Name", text: $firstName)
                        TextField("Last Name", text: $lastName)
                        TextField("Phone", text: $phone)
                    }
                }

                Section("Location") {
                    TextField("City", text: $city)
                    TextField("Country", text: $country)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button {
                    Task {
                        let input = buildPatch(from: profile)
                        let saved = await store.updateMyProfile(input)
                        if saved {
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
                .disabled(store.isSavingProfile || !hasChanges(comparedTo: profile))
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
        city = profile.locationCity ?? ""
        country = profile.locationCountry ?? ""
    }

    private func buildPatch(from profile: FfiActorProfile) -> FfiUpdateActorProfileInput {
        let newDisplay = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTagline = tagline.trimmingCharacters(in: .whitespacesAndNewlines)
        let newDesc = bioDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let newFirst = firstName.trimmingCharacters(in: .whitespacesAndNewlines)
        let newLast = lastName.trimmingCharacters(in: .whitespacesAndNewlines)
        let newPhone = phone.trimmingCharacters(in: .whitespacesAndNewlines)
        let newCity = city.trimmingCharacters(in: .whitespacesAndNewlines)
        let newCountry = country.trimmingCharacters(in: .whitespacesAndNewlines)

        let locationChanged =
            newCity != (profile.locationCity ?? "")
            || newCountry != (profile.locationCountry ?? "")

        return FfiUpdateActorProfileInput(
            displayName: newDisplay != (profile.displayName ?? "") ? newDisplay : nil,
            tagline: newTagline != (profile.tagline ?? "") ? newTagline : nil,
            description: newDesc != (profile.description ?? "") ? newDesc : nil,
            city: locationChanged ? newCity : nil,
            country: locationChanged ? newCountry : nil,
            handle: nil,
            firstName: profile.kind == .user && newFirst != (profile.firstName ?? "") ? newFirst : nil,
            lastName: profile.kind == .user && newLast != (profile.lastName ?? "") ? newLast : nil,
            phone: profile.kind == .user && newPhone != (profile.phone ?? "") ? newPhone : nil
        )
    }

    private func hasChanges(comparedTo profile: FfiActorProfile) -> Bool {
        let p = buildPatch(from: profile)
        return p.displayName != nil || p.tagline != nil || p.description != nil
            || p.city != nil || p.country != nil || p.handle != nil
            || p.firstName != nil || p.lastName != nil || p.phone != nil
    }

    @ViewBuilder
    private func kindBadge(_ profile: FfiActorProfile) -> some View {
        let label: String = switch profile.kind {
        case .user: "Member"
        case .agent:
            switch profile.agentKind {
            case .vc: "Virtual Contributor"
            case .assistant: "AI Assistant"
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
