import SwiftUI

struct DraftInbox: View {
    @EnvironmentObject private var workspace: Workspace
    @Environment(\.scenePhase) private var scenePhase
    @State private var path = [Draft]()

    private var profile: ContentProfile? { workspace.profiles.first { $0.id == workspace.profileID } }
    private var visible: [Draft] {
        workspace.drafts.filter { $0.status == workspace.status && (workspace.profileID == nil || $0.profileID == workspace.profileID) }
    }
    private var filterKey: String { workspace.status.rawValue + "/" + (workspace.profileID ?? "") }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(workspace.isExample ? "EXAMPLE WORKSPACE" : "CONTENT MANAGER")
                                .font(.caption.weight(.bold)).tracking(1.6).foregroundStyle(Ink.accent)
                            Text("Draft inbox")
                                .font(.system(.largeTitle, design: .serif, weight: .medium))
                                .accessibilityAddTraits(.isHeader).accessibilityIdentifier("inbox.title")
                        }
                        Spacer()
                        workspaceMenu
                    }
                    HStack(spacing: 5) {
                        ForEach(DraftStatus.allCases) { status in
                            Button {
                                workspace.status = status
                            } label: {
                                Text(status.title)
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .foregroundStyle(workspace.status == status ? Ink.canvas : Ink.sub)
                                    .background(workspace.status == status ? Ink.accent : Color.clear,
                                                in: RoundedRectangle(cornerRadius: 9))
                            }
                            .accessibilityIdentifier("inbox.status." + status.rawValue)
                            .accessibilityAddTraits(workspace.status == status ? .isSelected : [])
                        }
                    }
                    .padding(4).background(Ink.paper, in: RoundedRectangle(cornerRadius: 12))
                    HStack {
                        Menu {
                            Button { workspace.profileID = nil } label: {
                                Label("All profiles", systemImage: workspace.profileID == nil ? "checkmark" : "person.2")
                            }
                            ForEach(workspace.profiles) { profile in
                                Button { workspace.profileID = profile.id } label: {
                                    Label(profile.name + " · " + profile.platformName,
                                          systemImage: workspace.profileID == profile.id ? "checkmark" : "person.crop.circle")
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "line.3.horizontal.decrease")
                                Text(profile?.name ?? "All profiles")
                                Image(systemName: "chevron.down").font(.caption2)
                            }
                            .font(.subheadline.weight(.medium)).foregroundStyle(Ink.text)
                            .padding(.vertical, 8)
                        }
                        Spacer()
                        if workspace.loading { ProgressView().controlSize(.small).accessibilityLabel("Loading drafts") }
                    }
                    .padding(.bottom, -12)
                    if visible.isEmpty && !workspace.loading {
                        emptyInbox.padding(.top, 30)
                    } else {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(visible) { draft in
                                Button { path.append(draft) } label: {
                                    DraftCard(draft: draft, profile: workspace.profiles.first { $0.id == draft.profileID },
                                              exampleImage: workspace.isExample && draft.id == "example-1")
                                }
                                .buttonStyle(.plain).accessibilityIdentifier("inbox.draft." + draft.id)
                            }
                            if workspace.nextCursor != nil && !workspace.loading {
                                Button("Load older drafts") { Task { await workspace.loadMore() } }
                                    .buttonStyle(ActionButtonStyle(primary: false))
                            }
                        }
                    }
                }
                .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 30)
                .frame(maxWidth: 620, alignment: .leading).frame(maxWidth: .infinity)
            }
            .refreshable { await workspace.refresh() }
            .task(id: filterKey) { await workspace.refresh() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { Task { await workspace.refresh() } }
            }
            .toolbar(.hidden, for: .navigationBar)
            .background(Ink.canvas.ignoresSafeArea()).foregroundStyle(Ink.text)
            .navigationDestination(for: Draft.self) { snapshot in
                let draft = workspace.drafts.first { $0.id == snapshot.id } ?? snapshot
                DraftDetail(draft: draft, profile: workspace.profiles.first { $0.id == draft.profileID })
            }
        }
    }

    private var workspaceMenu: some View {
        Menu {
            if workspace.isExample {
                Button { workspace.signOut() } label: { Label("Exit example inbox", systemImage: "rectangle.portrait.and.arrow.right") }
                    .accessibilityIdentifier("inbox.exitDemo")
            } else if let session = workspace.session {
                Section(session.email) {
                    Link("Privacy policy", destination: session.base.appendingPathComponent("privacy"))
                    Link("Support", destination: session.base.appendingPathComponent("support"))
                    Button("Refresh drafts") { Task { await workspace.refresh() } }
                    Button("Sign out", role: .destructive) { workspace.signOut() }
                }
            }
        } label: {
            Image(systemName: "person.crop.circle")
                .font(.title2).frame(width: 44, height: 44)
                .foregroundStyle(Ink.sub)
        }.accessibilityLabel("Workspace options").accessibilityIdentifier("inbox.workspace")
    }

    private var emptyInbox: some View {
        VStack(spacing: 14) {
            Image(systemName: "tray").font(.largeTitle).foregroundStyle(Ink.accent)
            Text("No " + workspace.status.title.lowercased() + " drafts")
                .font(.title3.weight(.semibold))
            Text(emptyHint).font(.subheadline).multilineTextAlignment(.center).foregroundStyle(Ink.sub)
        }
        .padding(22).frame(maxWidth: .infinity)
    }

    private var emptyHint: String {
        switch workspace.status {
        case .ready: return workspace.profileID == nil ? "Ask ChatGPT to save a draft to this workspace, then pull down to refresh." : "Select another profile or pull down to refresh."
        case .shared: return "Drafts you mark as shared appear here."
        case .archived: return "Drafts you archive appear here."
        }
    }
}

struct DraftCard: View {
    let draft: Draft
    let profile: ContentProfile?
    let exampleImage: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(alignment: .firstTextBaseline) {
                Label(profile?.platformName ?? "Draft", systemImage: "text.quote")
                    .font(.caption.weight(.bold)).foregroundStyle(Ink.accent)
                Spacer()
                if let date = draft.date {
                    Text(date, format: .dateTime.month(.abbreviated).day().year())
                        .font(.caption).foregroundStyle(Ink.sub)
                }
            }
            HStack(alignment: .top, spacing: 13) {
                VStack(alignment: .leading, spacing: 9) {
                    Text(draft.title).font(.system(.title3, design: .serif, weight: .semibold))
                        .foregroundStyle(Ink.text).multilineTextAlignment(.leading)
                    Text(draft.body).font(.subheadline).lineSpacing(3).lineLimit(3)
                        .foregroundStyle(Ink.sub).multilineTextAlignment(.leading)
                }.frame(maxWidth: .infinity, alignment: .leading)
                if exampleImage {
                    Image("ModelCardExample").resizable().scaledToFill()
                        .frame(width: 68, height: 76).clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 7)).accessibilityHidden(true)
                }
            }
            Divider().overlay(Ink.line)
            HStack {
                Text(profile?.name ?? "Profile").font(.caption.weight(.medium))
                if exampleImage || draft.image != nil { Image(systemName: "photo").accessibilityLabel("Image attached") }
                Spacer()
                Image(systemName: "arrow.up.right").accessibilityHidden(true)
            }.foregroundStyle(Ink.sub).font(.caption)
        }.padding(17).background(Ink.paper, in: RoundedRectangle(cornerRadius: 17))
        .contentShape(RoundedRectangle(cornerRadius: 17))
    }
}
