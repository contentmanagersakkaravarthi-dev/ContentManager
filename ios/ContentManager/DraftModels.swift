import Foundation

enum PendingLink: Sendable {
    case profiles
    case feed
    case profile(UUID)
    case draft(profile: UUID, draft: UUID)

    init?(url: URL) {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "contentmanager" else { return nil }
        guard parts.host?.lowercased() == "pending", parts.user == nil, parts.password == nil,
              parts.port == nil, parts.query == nil, parts.fragment == nil else {
            self = .profiles
            return
        }
        let path = parts.percentEncodedPath
        if path.isEmpty || path == "/" {
            self = .feed
            return
        }
        let components = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        guard path.hasPrefix("/"), (1...2).contains(components.count),
              let profile = UUID(uuidString: String(components[0])) else {
            self = .profiles
            return
        }
        if components.count == 2, let draft = UUID(uuidString: String(components[1])) {
            self = .draft(profile: profile, draft: draft)
        } else {
            self = .profile(profile)
        }
    }
}

enum DraftStatus: String, Codable, CaseIterable, Identifiable {
    case ready, shared, archived
    var id: Self { self }

    var title: String {
        switch self {
        case .ready: "Ready"
        case .shared: "Shared"
        case .archived: "Archived"
        }
    }
}

enum DraftBulkAction: Equatable {
    case archive, delete
}

enum DraftOrder: String, CaseIterable, Identifiable {
    case newestFirst = "newest"
    case oldestFirst = "oldest"

    var id: Self { self }

    var title: String {
        switch self {
        case .newestFirst: "Newest first"
        case .oldestFirst: "Oldest first"
        }
    }
}

struct ContentProfile: Codable, Identifiable, Hashable {
    let id: String
    let name: String
    let platform: String
    let handle: String?

    var isX: Bool { ["x", "twitter"].contains(platform.lowercased()) }

    var platformName: String {
        switch platform.lowercased() {
        case "x", "twitter": "X"
        case "linkedin": "LinkedIn"
        default: platform.capitalized
        }
    }

    var subtitle: String {
        guard let handle, !handle.isEmpty else { return platformName }
        return platformName + " · " + handle
    }
}

struct Draft: Codable, Identifiable, Hashable {
    let id: String
    let profileID: String
    let title: String
    let body: String
    let sourceURL: String?
    let imageURL: String?
    var status: DraftStatus
    let createdAt: String
    let updatedAt: String

    enum CodingKeys: String, CodingKey {
        case id, title, body, status
        case profileID = "profile_id", sourceURL = "source_url", imageURL = "image_url"
        case createdAt = "created_at", updatedAt = "updated_at"
    }

    var source: URL? { Self.webURL(sourceURL) }
    var image: URL? {
        #if DEBUG
        if let url = Self.webURL(imageURL), url.scheme?.lowercased() == "http",
           ["localhost", "127.0.0.1", "[::1]", "::1"].contains(url.host?.lowercased() ?? "") { return url }
        #endif
        return Self.webURL(imageURL, httpsOnly: true)
    }

    static func webURL(_ value: String?, httpsOnly: Bool = false) -> URL? {
        guard let value, let parts = URLComponents(string: value),
              let scheme = parts.scheme?.lowercased(),
              (scheme == "https" || (!httpsOnly && scheme == "http")),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil else { return nil }
        return parts.url
    }

    var shareText: String {
        guard let source, !body.contains(source.absoluteString) else { return body }
        return body + "\n\n" + source.absoluteString
    }

    var xComposer: URL? {
        let link = source?.absoluteString
        return Self.xComposer(text: body, source: link.flatMap { body.contains($0) ? nil : $0 })
    }

    static func xComposer(text: String, replyingTo postID: String? = nil, source: String? = nil) -> URL? {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "x.com"
        url.path = "/intent/tweet"
        var query = [URLQueryItem(name: "text", value: text)]
        if let source { query.append(URLQueryItem(name: "url", value: source)) }
        if let postID { query.append(URLQueryItem(name: "in_reply_to", value: postID)) }
        url.queryItems = query
        // Some form-style decoders interpret a literal plus as a space.
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return url.url
    }

    static func xPostID(from link: String) -> String? {
        guard let url = webURL(link.trimmingCharacters(in: .whitespacesAndNewlines), httpsOnly: true),
              let host = url.host?.lowercased(), url.port == nil,
              ["x.com", "www.x.com", "mobile.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com"].contains(host)
        else { return nil }
        let path = url.pathComponents
        guard path.count == 4, path[2] == "status",
              path[1].range(of: #"^[a-zA-Z0-9_]{1,15}$"#, options: .regularExpression) != nil,
              let id = UInt64(path[3]), id > 0, String(id) == path[3] else { return nil }
        return path[3]
    }

    var date: Date? {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: createdAt) { return date }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: createdAt)
    }
}

enum ServerOrigin {
    static var bundled: URL? {
        guard let address = Bundle.main.object(forInfoDictionaryKey: "ContentManagerServerURL") as? String,
              let origin = parse(address), origin.scheme?.lowercased() == "https",
              address.hasPrefix("https://") else { return nil }
        return origin
    }

    static func parse(_ input: String) -> URL? {
        let clean = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var url = URLComponents(string: clean.contains("://") ? clean : "https://" + clean),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, ["", "/"].contains(url.path) else { return nil }
        let scheme = url.scheme?.lowercased()
        #if DEBUG
        let localHTTP = scheme == "http" && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host.lowercased())
        #else
        let localHTTP = false
        #endif
        guard scheme == "https" || localHTTP else { return nil }
        url.path = ""
        return url.url
    }
}

enum ContentImage {
    static func isPrivate(_ url: URL, at base: URL) -> Bool {
        guard let image = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let origin = URLComponents(url: base, resolvingAgainstBaseURL: false),
              let scheme = image.scheme?.lowercased(), let host = image.host?.lowercased(),
              scheme == origin.scheme?.lowercased(), host == origin.host?.lowercased(),
              image.user == nil, image.password == nil, image.query == nil, image.fragment == nil
        else { return false }
        let standardPort = scheme == "https" ? 443 : 80
        guard (image.port ?? standardPort) == (origin.port ?? standardPort) else { return false }
        let path = image.percentEncodedPath
        let prefix = "/api/images/"
        let digest = path.dropFirst(prefix.count).utf8
        return path.hasPrefix(prefix) && digest.count == 64 &&
            digest.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

enum ExampleContent {
    static let profiles = [
        ContentProfile(id: "example-x", name: "X AI", platform: "x", handle: "@aifieldnotes"),
        ContentProfile(id: "example-linkedin", name: "Studio Journal", platform: "linkedin", handle: nil)
    ]
    static let drafts = [
        Draft(id: "example-1", profileID: "example-x", title: "What a model card can tell you",
              body: "Before you try a new AI model, open its model card. Three things worth checking: what it was trained for, where it struggles, and what its license allows. Those details can change whether it fits your project.",
              sourceURL: "https://huggingface.co/docs/hub/model-cards", imageURL: nil, status: .ready,
              createdAt: "2026-01-15T09:30:00Z", updatedAt: "2026-01-15T09:30:00Z"),
        Draft(id: "example-2", profileID: "example-linkedin", title: "A better question for an AI pilot",
              body: "When planning an AI pilot, start with one repeatable task. Write down how long it takes today and what a good result looks like. That gives your team something concrete to compare after the trial.",
              sourceURL: nil, imageURL: nil, status: .ready,
              createdAt: "2026-01-14T13:00:00Z", updatedAt: "2026-01-14T13:00:00Z"),
        Draft(id: "example-3", profileID: "example-x", title: "Test AI with familiar examples",
              body: "When evaluating a new AI tool, start with a few inputs you already know well. Check where the answers are helpful, where they need a second look, and how often you have to revise the instructions.",
              sourceURL: nil, imageURL: nil, status: .shared,
              createdAt: "2026-01-13T09:30:00Z", updatedAt: "2026-01-13T10:00:00Z"),
        Draft(id: "example-4", profileID: "example-x", title: "Track the edits you repeat",
              body: """
              If you make the same edits to AI drafts every week, write them down. Repeated corrections are a good starting point for clearer instructions and better examples. Start with your last five drafts and look for a pattern.

              Say you cut the opening paragraph every time. Compare an original opening with your final version. What changed? Maybe you replaced a general statement about the industry with one specific problem a reader faces at work.

              Save that pair as an example. Ask for a new opening using the same approach, then see whether you still need to rewrite it. Keep the examples that save you time.
              """,
              sourceURL: nil, imageURL: nil, status: .archived,
              createdAt: "2026-01-12T09:30:00Z", updatedAt: "2026-01-12T10:00:00Z")
    ]
}
