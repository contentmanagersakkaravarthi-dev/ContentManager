import SwiftUI
import WidgetKit

private enum PendingWidgetContent {
    case disconnected
    case unavailable
    case ready(PendingWidgetStore.Snapshot, cached: Bool)

    static func cached() -> Self {
        switch PendingWidgetStore.cachedState() {
        case .disconnected: .disconnected
        case .unavailable: .unavailable
        case .snapshot(let snapshot): .ready(snapshot, cached: true)
        }
    }
}

private struct PendingWidgetEntry: TimelineEntry {
    let date: Date
    let content: PendingWidgetContent
}

private struct PendingWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> PendingWidgetEntry { example }

    func getSnapshot(in context: Context, completion: @escaping (PendingWidgetEntry) -> Void) {
        completion(context.isPreview ? example : PendingWidgetEntry(date: .now, content: .cached()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<PendingWidgetEntry>) -> Void) {
        Task {
            let content: PendingWidgetContent
            do { content = .ready(try await PendingWidgetStore.refreshSnapshot(), cached: false) }
            catch { content = .cached() }

            let now = Date.now
            var entries = [PendingWidgetEntry(date: now, content: content)]
            if case .ready(let snapshot, _) = content, snapshot.expiresAt > now {
                entries.append(PendingWidgetEntry(date: snapshot.expiresAt, content: .unavailable))
            }
            completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(PendingWidgetStore.refreshInterval))))
        }
    }

    private var example: PendingWidgetEntry {
        let now = Date.now
        let first = PendingSummary.Profile(id: "1c7290b3-cf3d-41f8-b0f0-7e9e952a2a1c", name: "X AI", platform: "x", pendingCount: 2, drafts: [
            .init(id: "54903a0d-41eb-4ab2-abe3-be16e4d1cc04", title: "What a model card can tell you"),
            .init(id: "d9b5fcd3-161d-4ce1-ba35-645d6bde0fd8", title: "Test AI with familiar examples")
        ])
        let second = PendingSummary.Profile(id: "4ea6fddd-0338-4b12-af62-d122c644a22a", name: "Studio Journal", platform: "linkedin", pendingCount: 1, drafts: [
            .init(id: "52854ece-ea2e-4af6-94f6-3612b43ef900", title: "A better question for an AI pilot")
        ])
        let snapshot = PendingWidgetStore.Snapshot(summary: .init(profiles: [first, second]), requestedAt: now, fetchedAt: now)
        return PendingWidgetEntry(date: now, content: .ready(snapshot, cached: false))
    }
}

private struct PendingWidgetView: View {
    let entry: PendingWidgetEntry
    @Environment(\.widgetFamily) private var family

    private let accent = Color(red: 1, green: 0.65, blue: 0.40)
    private let background = Color(red: 0.06, green: 0.062, blue: 0.106)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Pending to Share", systemImage: "tray")
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent)
                .widgetAccentable()

            switch entry.content {
            case .disconnected:
                message("Connect Content Manager", hint: "Open the app to get started.")
            case .unavailable:
                message("Updates unavailable", hint: "Open the app to refresh.")
            case .ready(let snapshot, let cached):
                ready(snapshot, cached: cached).privacySensitive()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(.white)
        .containerBackground(background, for: .widget)
        .widgetURL(destination())
    }

    private func message(_ title: String, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Spacer(minLength: 0)
            Text(title).font(.headline)
            Text(hint).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func ready(_ snapshot: PendingWidgetStore.Snapshot, cached: Bool) -> some View {
        let summary = snapshot.summary
        let profiles = summary.profiles.filter { $0.pendingCount > 0 }
        if summary.total == 0 {
            message("All caught up", hint: "No pending drafts.")
        } else if family == .systemSmall {
            Spacer(minLength: 0)
            total(summary.total, font: .system(size: 40, weight: .medium, design: .serif))
            Text(profiles.count == 1 ? "1 profile" : "\(profiles.count) profiles")
                .font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        } else if family == .systemMedium {
            HStack(spacing: 18) {
                total(summary.total, font: .system(size: 38, weight: .medium, design: .serif))
                Divider().overlay(.white.opacity(0.16))
                VStack(spacing: 7) {
                    ForEach(profiles.prefix(2)) { profile in
                        profileGroup(profile, draftLimit: 1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: .infinity)
        } else {
            total(summary.total, font: .system(size: 34, weight: .medium, design: .serif))
            ForEach(profiles.prefix(3)) { profile in
                profileGroup(profile, draftLimit: 2)
            }
            Spacer(minLength: 0)
        }
        if cached {
            Text("Updated \(snapshot.fetchedAt, style: .relative) ago")
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func total(_ count: Int, font: Font) -> some View {
        Text(count, format: .number)
            .font(font).lineLimit(1).minimumScaleFactor(0.5)
            .accessibilityLabel(count == 1 ? "1 pending draft" : "\(count) pending drafts")
            .widgetAccentable()
    }

    private func profileGroup(_ profile: PendingSummary.Profile, draftLimit: Int) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Link(destination: destination(profile: profile.id)) { profileRow(profile) }
            ForEach(profile.drafts.prefix(draftLimit)) { draft in
                Link(destination: destination(profile: profile.id, draft: draft.id)) {
                    Text(draft.title)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func profileRow(_ profile: PendingSummary.Profile) -> some View {
        HStack(spacing: 8) {
            Text(profile.name).font(.subheadline.weight(.semibold)).lineLimit(1)
            Spacer(minLength: 4)
            Text(profile.pendingCount, format: .number)
                .font(.caption.weight(.semibold)).foregroundStyle(accent).monospacedDigit()
                .widgetAccentable()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(profile.name), \(profile.platformName), \(profile.pendingCount) pending drafts")
    }

    private func destination(profile: String? = nil, draft: String? = nil) -> URL {
        var components = URLComponents()
        components.scheme = "contentmanager"
        components.host = "pending"
        if let profile, UUID(uuidString: profile) != nil {
            components.path = "/" + profile
            if let draft, UUID(uuidString: draft) != nil { components.path += "/" + draft }
        }
        return components.url!
    }
}

@main
struct PendingDraftsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: PendingWidgetStore.widgetKind, provider: PendingWidgetProvider()) { entry in
            PendingWidgetView(entry: entry)
        }
        .configurationDisplayName("Pending to Share")
        .description("See which profiles have drafts ready to share.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}
