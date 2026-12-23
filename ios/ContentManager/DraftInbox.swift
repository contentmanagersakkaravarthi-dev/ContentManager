import SwiftUI

struct DraftInbox: View {
    @EnvironmentObject private var store: ContentStore
    @EnvironmentObject private var notifications: ReadyDraftNotifications
    @Environment(\.scenePhase) private var scenePhase
    @State private var path = NavigationPath()
    @State private var creatingProfile = false
    @State private var pendingRequest: PendingRequest?
    @State private var returningFromBackground = false

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            if store.isExample {
                                Text("Examples").font(.caption.weight(.semibold)).foregroundStyle(Ink.accent)
                            }
                            Text("Profiles")
                                .font(.system(.largeTitle, design: .serif, weight: .medium))
                                .accessibilityAddTraits(.isHeader)
                        }
                        Spacer()
                        optionsMenu
                    }
                    Button { creatingProfile = true } label: {
                        Label("New profile", systemImage: "plus")
                    }
                    .buttonStyle(ActionButtonStyle())
                    .accessibilityIdentifier("profiles.create")

                    if store.loadingProfiles && store.profiles.isEmpty {
                        ProgressView("Loading profiles")
                            .frame(maxWidth: .infinity).padding(.top, 30)
                    } else if store.profiles.isEmpty {
                        ContentUnavailableView("No profiles", systemImage: "person.2",
                                               description: Text("Create a profile to organize content for a social account."))
                    } else {
                        LazyVStack(spacing: 12) {
                            ForEach(store.profiles) { profile in
                                NavigationLink(value: profile) {
                                    profileRow(profile)
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("profiles.item." + profile.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 30)
                .frame(maxWidth: 620, alignment: .leading).frame(maxWidth: .infinity)
            }
            .refreshable {
                await store.refreshProfiles()
                await store.updatePendingAfterAppChange()
            }
            .task { await store.refreshProfiles() }
            .navigationTitle("Profiles")
            .toolbar(.hidden, for: .navigationBar)
            .background(Ink.canvas.ignoresSafeArea()).foregroundStyle(Ink.text)
            .navigationDestination(for: ContentProfile.self) { profile in
                ProfileContent(profile: profile) { path.append($0) }
            }
            .navigationDestination(for: Draft.self) { snapshot in
                let draft = store.drafts.first { $0.id == snapshot.id && $0.profileID == snapshot.profileID } ?? snapshot
                DraftDetail(draft: draft, profile: store.profiles.first { $0.id == draft.profileID })
            }
            .navigationDestination(for: PendingPage.self) { page in
                switch page {
                case .feed:
                    PendingFeed { pendingRequest = PendingRequest(link: $0, fromFeed: true) }
                case .profile(let profile):
                    ProfileContent(profile: profile) { path.append(PendingPage.draft($0, profile)) }
                case .draft(let draft, let profile):
                    DraftDetail(draft: draft, profile: profile)
                }
            }
            .sheet(isPresented: $creatingProfile) {
                NewProfile { profile in
                    creatingProfile = false
                    path.append(profile)
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { returningFromBackground = true }
            guard phase == .active, returningFromBackground else { return }
            returningFromBackground = false
            Task {
                if path.isEmpty { await store.refreshProfiles(automatically: true) }
                await store.updatePendingAfterAppChange()
            }
        }
        .onOpenURL { url in
            guard !store.isExample, let link = PendingLink(url: url) else { return }
            creatingProfile = false
            pendingRequest = PendingRequest(link: link, fromFeed: false)
        }
        .onChange(of: notifications.openRequest?.id, initial: true) {
            guard !store.isExample, let request = notifications.openRequest else { return }
            creatingProfile = false
            pendingRequest = PendingRequest(link: request.link, fromFeed: false)
            notifications.consume(request.id)
        }
        .task(id: pendingRequest?.id) {
            guard let pendingRequest else { return }
            await openPendingLink(pendingRequest)
        }
    }

    private func openPendingLink(_ request: PendingRequest) async {
        var destination = NavigationPath()
        switch (request.link, store.connection?.expiresAt != nil) {
        case (.profiles, _):
            break
        case (.feed, _), (_, true):
            destination.append(PendingPage.feed)
        case (.profile(let profileID), false):
            if let profile = await store.profileForPendingLink(profileID) {
                if request.fromFeed { destination.append(PendingPage.feed) }
                destination.append(PendingPage.profile(profile))
            }
        case (.draft(let profileID, let draftID), false):
            if let profile = await store.profileForPendingLink(profileID) {
                if request.fromFeed { destination.append(PendingPage.feed) }
                destination.append(PendingPage.profile(profile))
                if let draft = try? await store.readyDraftForPendingLink(draftID, profileID: profileID) {
                    destination.append(PendingPage.draft(draft, profile))
                }
            }
        }
        guard !Task.isCancelled, store.connection != nil else { return }
        path = destination
    }

    private func profileRow(_ profile: ContentProfile) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "person.crop.circle")
                .font(.title2).foregroundStyle(Ink.accent)
                .frame(width: 40, height: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(profile.name).font(.headline).foregroundStyle(Ink.text)
                Text(profile.subtitle).font(.subheadline).foregroundStyle(Ink.sub)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.subheadline.weight(.semibold))
                .foregroundStyle(Ink.sub).accessibilityHidden(true)
        }
        .padding(15).background(Ink.paper, in: RoundedRectangle(cornerRadius: 16))
        .contentShape(RoundedRectangle(cornerRadius: 16))
    }

    private var optionsMenu: some View {
        Menu {
            if store.isExample {
                Button { store.disconnect() } label: { Label("Exit examples", systemImage: "rectangle.portrait.and.arrow.right") }
                    .accessibilityIdentifier("inbox.exitDemo")
            } else if let connection = store.connection {
                if connection.expiresAt == nil && notifications.isAvailable {
                    alertsMenu
                }
                Section("Connection") {
                    Link("Privacy policy", destination: connection.base.appendingPathComponent("privacy"))
                    Link("Support", destination: connection.base.appendingPathComponent("support"))
                    Button("Refresh profiles") {
                        Task {
                            await store.refreshProfiles()
                            await store.updatePendingAfterAppChange()
                        }
                    }
                    Button("Disconnect this iPhone", role: .destructive) { store.disconnect() }
                }
            }
        } label: {
            Image(systemName: "person.crop.circle")
                .font(.title2).frame(width: 44, height: 44)
                .foregroundStyle(Ink.sub)
        }
        .accessibilityLabel(store.isExample ? "Example options" : "Connection and help")
        .accessibilityIdentifier("profiles.connection")
    }

    private var alertsMenu: some View {
        Section("Ready draft alerts") {
            if notifications.enabled {
                switch notifications.status {
                case .off, .connecting:
                    Text("Turning on alerts…")
                case .on:
                    Text("Alerts are on")
                case .settingsRequired:
                    Button("Open Notification Settings", systemImage: "gear") { notifications.openSettings() }
                case .retry:
                    Button("Retry turning on alerts", systemImage: "arrow.clockwise") {
                        Task { await notifications.enable() }
                    }
                }
                Button("Turn off Ready draft alerts", systemImage: "bell.slash") { notifications.disable() }
            } else {
                Button("Turn on Ready draft alerts", systemImage: "bell") {
                    Task { await notifications.enable() }
                }
            }
        }
    }
}

private struct PendingRequest {
    let id = UUID()
    let link: PendingLink
    let fromFeed: Bool
}

private enum PendingPage: Hashable {
    case feed
    case profile(ContentProfile)
    case draft(Draft, ContentProfile)
}

private struct PendingFeed: View {
    let open: (PendingLink) -> Void
    @EnvironmentObject private var store: ContentStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Pending content")
                    .font(.system(.largeTitle, design: .serif, weight: .medium))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("pending.title")
                if store.connection?.expiresAt != nil {
                    ContentUnavailableView {
                        Label("Connect with an app key", systemImage: "key")
                    } description: {
                        Text("Use your Content Manager app key to view pending drafts in the widget.")
                    } actions: {
                        Button("Connect with app key") { store.disconnect() }
                            .buttonStyle(ActionButtonStyle())
                    }
                } else if store.pendingUnavailable && store.pendingSummary == nil {
                    ContentUnavailableView("Pending content unavailable", systemImage: "arrow.clockwise",
                                           description: Text("Pull down to try again."))
                } else if let summary = store.pendingSummary {
                    if store.pendingUnavailable {
                        Text("Couldn’t refresh. Showing the last loaded drafts.")
                            .font(.subheadline).foregroundStyle(Ink.sub)
                    }
                    if summary.profiles.isEmpty {
                        ContentUnavailableView("No pending content", systemImage: "tray")
                    } else {
                        ForEach(summary.profiles) { profile in
                            if let profileID = UUID(uuidString: profile.id) {
                                profileGroup(profile, profileID: profileID)
                            }
                        }
                    }
                } else {
                    ProgressView("Loading pending content")
                        .frame(maxWidth: .infinity).padding(.top, 30)
                }
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 30)
            .frame(maxWidth: 620, alignment: .leading).frame(maxWidth: .infinity)
        }
        .refreshable { await store.refreshPendingAndWidget() }
        .task { await store.refreshPending() }
        .navigationTitle("Pending")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .background(Ink.canvas.ignoresSafeArea()).foregroundStyle(Ink.text)
    }

    private func profileGroup(_ profile: PendingSummary.Profile, profileID: UUID) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { open(.profile(profileID)) } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(profile.name).font(.headline).foregroundStyle(Ink.text)
                        Text(profile.platformName).font(.subheadline).foregroundStyle(Ink.sub)
                    }
                    Spacer()
                    Text("\(profile.pendingCount) ready").font(.subheadline).foregroundStyle(Ink.accent)
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Ink.sub)
                        .accessibilityHidden(true)
                }
                .padding(15).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pending.profile." + profile.id)
            ForEach(profile.drafts) { draft in
                if let draftID = UUID(uuidString: draft.id) {
                    Divider().overlay(Ink.line)
                    Button { open(.draft(profile: profileID, draft: draftID)) } label: {
                        Text(draft.title).font(.subheadline).foregroundStyle(Ink.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(15).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("pending.draft." + draft.id)
                }
            }
        }
        .background(Ink.paper, in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct ProfileContent: View {
    private struct Filters: Hashable {
        let status: DraftStatus
        let order: DraftOrder
    }

    let profile: ContentProfile
    let openDraft: (Draft) -> Void
    @EnvironmentObject private var store: ContentStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("savedContentDraftOrder") private var order: DraftOrder = .newestFirst
    @State private var status: DraftStatus = .ready
    @State private var draftToShare: Draft?
    @State private var changingDraftIDs: Set<String> = []
    @State private var returningFromBackground = false
    @State private var bulkConfirmation: DraftBulkAction?
    @State private var bulkInProgress: DraftBulkAction?
    @State private var bulkFeedback: String?

    private var drafts: [Draft] {
        guard current || store.isExample else { return [] }
        let filtered = store.drafts.filter { $0.profileID == profile.id && $0.status == status }
        guard store.isExample else { return filtered }
        return filtered.sorted { first, second in
            let firstDate = first.date ?? .distantPast
            let secondDate = second.date ?? .distantPast
            if firstDate == secondDate {
                return order == .newestFirst ? first.id > second.id : first.id < second.id
            }
            return order == .newestFirst ? firstDate > secondDate : firstDate < secondDate
        }
    }
    private var current: Bool {
        store.draftProfileID == profile.id && store.draftStatusFilter == status && store.draftOrder == order
    }
    private var loading: Bool { !store.isExample && (!current || store.loadingDrafts) }
    private var managingDrafts: Bool { bulkInProgress != nil || store.bulkDraftProfileID == profile.id }

    var body: some View {
        let filters = Filters(status: status, order: order)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(profile.subtitle).font(.subheadline.weight(.medium)).foregroundStyle(Ink.accent)
                    Text("Saved content")
                        .font(.system(.largeTitle, design: .serif, weight: .medium))
                        .accessibilityAddTraits(.isHeader).accessibilityIdentifier("profile.content.title")
                }
                Picker("Content status", selection: $status) {
                    ForEach(DraftStatus.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("profile.content.filter")
                .disabled(managingDrafts)
                sortMenu
                    .disabled(managingDrafts)
                if status == .ready && !drafts.isEmpty {
                    Text("Swipe right to share. Swipe left to archive.")
                        .font(.footnote).foregroundStyle(Ink.sub)
                }
                if managingDrafts {
                    ProgressView(bulkProgressTitle).font(.footnote)
                } else if let bulkFeedback {
                    Text(bulkFeedback).font(.footnote).foregroundStyle(Ink.sub)
                        .accessibilityIdentifier("profile.content.manageFeedback")
                }
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 8)

            List {
                if drafts.isEmpty {
                    emptyState
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                ForEach(drafts) { draft in
                    let action = draft.status == .archived ? "Restoring draft" : "Archiving draft"
                    let progress = changingDraftIDs.contains(draft.id) ? action : nil
                    NavigationLink(value: draft) {
                        DraftTitleRow(draft: draft, progress: progress)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(draft.title)
                    .accessibilityValue(progress ?? draft.status.title)
                    .accessibilityIdentifier("profile.draft." + draft.id)
                    .accessibilityActions {
                        shareActions(for: draft)
                        managementActions(for: draft)
                    }
                    .swipeActions(edge: .leading) { shareActions(for: draft) }
                    .swipeActions(edge: .trailing, allowsFullSwipe: draft.status != .archived) {
                        managementActions(for: draft)
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 20, bottom: 4, trailing: 20))
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                if current && store.nextCursor != nil {
                    Button {
                        Task { await store.loadMoreDrafts(for: profile.id, status: filters.status, order: filters.order) }
                    } label: {
                        if loading { ProgressView().accessibilityLabel("Loading more drafts") }
                        else { Text(order == .newestFirst ? "Load older drafts" : "Load newer drafts") }
                    }
                    .buttonStyle(ActionButtonStyle(primary: false))
                    .disabled(loading)
                    .listRowInsets(EdgeInsets(top: 7, leading: 20, bottom: 7, trailing: 20))
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .id(filters)
            .disabled(managingDrafts)
            .scrollContentBackground(.hidden)
            .refreshable {
                await store.refreshDrafts(for: profile.id, status: filters.status, order: filters.order)
                await store.updatePendingAfterAppChange()
            }
        }
        .task(id: filters) { await store.loadDraftsIfNeeded(for: profile.id, status: filters.status, order: filters.order) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { returningFromBackground = true }
            guard phase == .active, returningFromBackground else { return }
            returningFromBackground = false
            Task {
                await store.refreshDrafts(for: profile.id, status: filters.status, order: filters.order, automatically: true)
            }
        }
        .draftShareFlow(draft: $draftToShare, profile: profile)
        .navigationTitle(profile.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { draftManagementMenu }
        }
        .alert(bulkConfirmation == .archive ? "Archive all drafts?" : "Delete all drafts permanently?",
               isPresented: Binding(get: { bulkConfirmation != nil }, set: { if !$0 { bulkConfirmation = nil } }),
               presenting: bulkConfirmation) { action in
            Button(action == .archive ? "Archive all drafts" : "Delete all drafts",
                   role: action == .delete ? .destructive : nil) { manageAllDrafts(action) }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            if action == .archive {
                Text("Move all Ready and Shared drafts in \(profile.name) to Archived. You can restore them later.")
            } else {
                Text("Permanently delete all Ready, Shared, and Archived drafts in \(profile.name). This cannot be undone.")
            }
        }
        .background(Ink.canvas.ignoresSafeArea()).foregroundStyle(Ink.text)
    }

    private var bulkProgressTitle: String {
        switch bulkInProgress {
        case .archive: "Archiving drafts…"
        case .delete: "Deleting drafts…"
        case nil: "Updating drafts…"
        }
    }

    private var draftManagementMenu: some View {
        Menu {
            Button { bulkConfirmation = .archive } label: {
                Label("Archive all drafts", systemImage: "archivebox")
            }
            Divider()
            Button(role: .destructive) { bulkConfirmation = .delete } label: {
                Label("Delete all drafts", systemImage: "trash")
            }
        } label: {
            Label("Manage drafts", systemImage: "ellipsis.circle")
        }
        .accessibilityIdentifier("profile.content.manage")
        .disabled(bulkInProgress != nil || store.bulkDraftProfileID != nil || !changingDraftIDs.isEmpty)
    }

    private func manageAllDrafts(_ action: DraftBulkAction) {
        guard bulkInProgress == nil, changingDraftIDs.isEmpty else { return }
        bulkInProgress = action
        bulkFeedback = nil
        Task {
            defer { bulkInProgress = nil }
            do {
                let count = try await store.manageAllDrafts(action, for: profile.id)
                let verb = action == .archive ? "Archived" : "Deleted"
                bulkFeedback = count == 1 ? "\(verb) 1 draft." : "\(verb) \(count) drafts."
            } catch {
                store.errorMessage = error.localizedDescription
            }
        }
    }

    private var sortMenu: some View {
        HStack {
            Text("Date created")
                .foregroundStyle(Ink.sub)
                .accessibilityHidden(true)
            Spacer()
            Menu {
                Picker("Sort by date created", selection: $order) {
                    ForEach(DraftOrder.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
            } label: {
                Label(order.title, systemImage: "arrow.up.arrow.down")
                    .fontWeight(.medium).foregroundStyle(Ink.accent)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Sort by date created")
            .accessibilityValue(order.title)
            .accessibilityIdentifier("profile.content.sort")
        }
        .font(.subheadline)
    }

    @ViewBuilder private var emptyState: some View {
        if loading {
            ProgressView("Loading saved content")
                .frame(maxWidth: .infinity).padding(.top, 30)
        } else {
            switch status {
            case .ready:
                ContentUnavailableView("No ready content", systemImage: "tray",
                                       description: Text("Ask ChatGPT to save a draft to " + profile.name + "."))
            case .shared:
                ContentUnavailableView("No shared content", systemImage: "checkmark.circle")
            case .archived:
                ContentUnavailableView("No archived content", systemImage: "archivebox")
            }
        }
    }

    @ViewBuilder private func shareActions(for draft: Draft) -> some View {
        if draft.status == .ready {
            let hasImage = DraftSharing.includesImage(draft, example: store.isExample)
            Button {
                if !profile.isX {
                    draftToShare = draft
                } else if hasImage || XThread.weight(of: draft.shareText) > 280 {
                    openDraft(draft)
                } else {
                    DraftSharing.openX(draft.xComposer) { opened in
                        if !opened { store.errorMessage = "The X composer could not open." }
                    }
                }
            } label: {
                Label(profile.isX ? (hasImage ? "Share image to X" : "Share to X") : "Share",
                      systemImage: "square.and.arrow.up")
            }
            .tint(profile.isX ? .blue : Ink.accent)
            .disabled(changingDraftIDs.contains(draft.id))
            .accessibilityIdentifier((profile.isX ? "profile.share-x." : "profile.share.") + draft.id)
        }
    }

    @ViewBuilder private func managementActions(for draft: Draft) -> some View {
        if draft.status == .archived {
            Button { changeStatus(.ready, for: draft) } label: {
                Label("Restore to Ready", systemImage: "arrow.uturn.backward")
            }
            .tint(Ink.accent)
            .disabled(changingDraftIDs.contains(draft.id))
            .accessibilityIdentifier("profile.restore." + draft.id)
        } else {
            // Keep the row visible until the archive request succeeds.
            Button { changeStatus(.archived, for: draft) } label: {
                Label("Archive", systemImage: "archivebox")
            }
            .tint(Ink.accent)
            .disabled(changingDraftIDs.contains(draft.id))
            .accessibilityIdentifier("profile.archive." + draft.id)
        }
    }

    private func changeStatus(_ next: DraftStatus, for draft: Draft) {
        guard changingDraftIDs.insert(draft.id).inserted else { return }
        let animation: Animation? = reduceMotion ? nil : .easeOut(duration: 0.22)
        Task {
            defer { changingDraftIDs.remove(draft.id) }
            do { try await store.setStatus(next, for: draft, animation: animation) }
            catch { store.errorMessage = error.localizedDescription }
        }
    }
}

private struct NewProfile: View {
    enum Platform: String, CaseIterable {
        case x, linkedin, other

        var title: String {
            switch self {
            case .x: "X"
            case .linkedin: "LinkedIn"
            case .other: "Other"
            }
        }
    }

    let onCreate: (ContentProfile) -> Void
    @EnvironmentObject private var store: ContentStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var platform = Platform.x
    @State private var otherPlatform = ""
    @State private var handle = ""
    @State private var saving = false
    @State private var error: String?

    private var cleanName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var cleanHandle: String { handle.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var platformID: String {
        platform == .other ? otherPlatform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : platform.rawValue
    }
    private var valid: Bool {
        (1...100).contains(cleanName.unicodeScalars.count) && cleanHandle.unicodeScalars.count <= 150 &&
            platformID.range(of: "^[a-z0-9][a-z0-9_-]{0,31}$", options: .regularExpression) != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Profile name", text: $name)
                    .textInputAutocapitalization(.words).accessibilityIdentifier("newProfile.name")
                Picker("Platform", selection: $platform) {
                    ForEach(Platform.allCases, id: \.self) { option in Text(option.title).tag(option) }
                }
                if platform == .other {
                    TextField("Platform ID", text: $otherPlatform)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("Use letters, numbers, hyphens or underscores.").font(.footnote).foregroundStyle(Ink.sub)
                }
                TextField("Handle (optional)", text: $handle)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("newProfile.handle")
                if let error {
                    Text(error).font(.footnote).foregroundStyle(.orange)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Ink.canvas.ignoresSafeArea())
            .navigationTitle("New profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView().accessibilityLabel("Creating profile") }
                    else {
                        Button("Create") { Task { await submit() } }
                            .disabled(!valid).accessibilityIdentifier("newProfile.save")
                    }
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    @MainActor private func submit() async {
        guard valid, !saving else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            let profile = try await store.createProfile(name: cleanName, platform: platformID, handle: cleanHandle)
            onCreate(profile)
        } catch { self.error = error.localizedDescription }
    }
}

private struct DraftTitleRow: View {
    let draft: Draft
    let progress: String?

    var body: some View {
        HStack(spacing: 10) {
            Text(draft.title)
                .font(.system(.body, design: .serif, weight: .semibold))
                .foregroundStyle(Ink.text)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let progress {
                ProgressView()
                    .controlSize(.small)
                    .tint(Ink.accent)
                    .accessibilityLabel(progress)
                    .accessibilityIdentifier("profile.draft.progress." + draft.id)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .frame(minHeight: 44)
        .background(Ink.paper, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(RoundedRectangle(cornerRadius: 12))
    }
}
