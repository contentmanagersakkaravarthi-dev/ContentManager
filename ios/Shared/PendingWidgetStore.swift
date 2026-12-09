import Foundation
import Security
import Darwin

struct PendingSummary: Codable, Sendable {
    struct Profile: Codable, Identifiable, Sendable {
        let id: String
        let name: String
        let platform: String
        let pendingCount: Int
        let drafts: [Draft]

        enum CodingKeys: String, CodingKey {
            case id, name, platform, drafts
            case pendingCount = "pending_count"
        }

        var platformName: String {
            switch platform.lowercased() {
            case "x", "twitter": "X"
            case "linkedin": "LinkedIn"
            default: platform.capitalized
            }
        }
    }

    struct Draft: Codable, Identifiable, Sendable {
        let id: String
        let title: String
    }

    let profiles: [Profile]

    var total: Int {
        profiles.reduce(0) { count, profile in
            let (next, overflow) = count.addingReportingOverflow(max(0, profile.pendingCount))
            return overflow ? Int.max : next
        }
    }
}

enum PendingWidgetStore {
    static let widgetKind = "PendingDraftsWidget"
    static let refreshInterval: TimeInterval = 30 * 60
    static let maxCacheAge: TimeInterval = 24 * 60 * 60

    struct Snapshot: Codable, Sendable {
        let summary: PendingSummary
        let requestedAt: Date
        let fetchedAt: Date

        var expiresAt: Date { fetchedAt.addingTimeInterval(PendingWidgetStore.maxCacheAge) }
    }

    enum CachedState {
        case disconnected, unavailable, snapshot(Snapshot)
    }

    private enum Failure: Error {
        case missingConfiguration, storage, disconnected, invalidConnection, staleConnection, invalidResponse, unauthorized
    }

    private struct Connection: Codable {
        let origin: URL
        let key: String
        let generation: UUID
    }

    private struct DiskState: Codable {
        let generation: UUID?
        let snapshot: Snapshot?
    }

    private struct Location {
        let directory: URL
        let keychainGroup: String

        var stateURL: URL { directory.appendingPathComponent("pending-widget-state.json") }
        var lockURL: URL { directory.appendingPathComponent("pending-widget.lock") }

        var keychainQuery: [String: Any] {
            [kSecClass as String: kSecClassGenericPassword,
             kSecAttrAccessGroup as String: keychainGroup,
             kSecAttrService as String: "ContentManager.PendingWidget",
             kSecAttrAccount as String: "connection"]
        }
    }

    static func publishConnection(origin: URL, key: String) throws {
        guard let origin = validatedOrigin(origin),
              key.range(of: #"\Acm_app_[A-Za-z0-9_-]{43}\z"#, options: .regularExpression) != nil else {
            throw Failure.invalidConnection
        }
        try withLock { location in
            if let current = try? readConnection(at: location),
               current.origin == origin, current.key == key,
               (try? readState(at: location))?.generation == current.generation { return }
            let next = Connection(origin: origin, key: key, generation: UUID())
            try saveConnection(next, at: location)
            try saveState(DiskState(generation: next.generation, snapshot: nil), at: location)
        }
    }

    static func clear() throws {
        try withLock { try clear(at: $0) }
    }

    static func refresh() async throws -> PendingSummary {
        try await refreshSnapshot().summary
    }

    static func cachedState(at now: Date = .now) -> CachedState {
        do {
            return try withLock { location in
                guard let state = try readState(at: location), let generation = state.generation,
                      try readConnection(at: location)?.generation == generation else { return .disconnected }
                guard let snapshot = state.snapshot, snapshot.fetchedAt <= now, now < snapshot.expiresAt else {
                    return .unavailable
                }
                return .snapshot(snapshot)
            }
        } catch {
            return .unavailable
        }
    }

    static func refreshSnapshot() async throws -> Snapshot {
        let requestedAt = Date.now
        let connection = try withLock { location in
            guard let generation = try readState(at: location)?.generation,
                  let connection = try readConnection(at: location), connection.generation == generation else {
                throw Failure.disconnected
            }
            return connection
        }
        let summary: PendingSummary
        do {
            summary = try await fetch(connection)
        } catch Failure.unauthorized {
            try withLock { location in
                guard let state = try readState(at: location), state.generation == connection.generation,
                      (state.snapshot?.requestedAt ?? .distantPast) <= requestedAt else { return }
                try clear(at: location)
            }
            throw Failure.unauthorized
        }
        try Task.checkCancellation()
        return try withLock { location in
            guard let state = try readState(at: location), state.generation == connection.generation,
                  try readConnection(at: location)?.generation == connection.generation else {
                throw Failure.staleConnection
            }
            if let cached = state.snapshot, cached.requestedAt > requestedAt { return cached }
            let snapshot = Snapshot(summary: summary, requestedAt: requestedAt, fetchedAt: .now)
            try saveState(DiskState(generation: connection.generation, snapshot: snapshot), at: location)
            return snapshot
        }
    }

    private static func validatedOrigin(_ url: URL) -> URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host, !host.isEmpty, let scheme = parts.scheme?.lowercased(),
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              ["", "/"].contains(parts.path) else { return nil }
        #if DEBUG
        let localHTTP = scheme == "http" && ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host.lowercased())
        #else
        let localHTTP = false
        #endif
        guard scheme == "https" || localHTTP else { return nil }
        parts.path = ""
        return parts.url
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 8
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private static func fetch(_ connection: Connection) async throws -> PendingSummary {
        guard let origin = validatedOrigin(connection.origin) else { throw Failure.invalidConnection }
        var request = URLRequest(url: origin.appendingPathComponent("api/widget/pending"))
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer " + connection.key, forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Failure.invalidResponse }
        if http.statusCode == 401 || http.statusCode == 403 { throw Failure.unauthorized }
        guard http.statusCode == 200, data.count <= 256 * 1024 else { throw Failure.invalidResponse }
        return try JSONDecoder().decode(PendingSummary.self, from: data)
    }

    private static func withLock<T>(_ readOrWrite: (Location) throws -> T) throws -> T {
        guard let appGroup = Bundle.main.object(forInfoDictionaryKey: "ContentManagerWidgetAppGroup") as? String,
              let keychainGroup = Bundle.main.object(forInfoDictionaryKey: "ContentManagerWidgetKeychainGroup") as? String,
              !keychainGroup.isEmpty, let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup) else {
            throw Failure.missingConfiguration
        }
        let location = Location(directory: directory, keychainGroup: keychainGroup)
        // This lock covers both processes and is never held across a network request.
        let fd = open(location.lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw Failure.storage }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw Failure.storage }
        }
        defer { flock(fd, LOCK_UN) }
        return try readOrWrite(location)
    }

    private static func readState(at location: Location) throws -> DiskState? {
        do {
            return try JSONDecoder().decode(DiskState.self, from: Data(contentsOf: location.stateURL))
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
    }

    private static func saveState(_ state: DiskState, at location: Location) throws {
        try JSONEncoder().encode(state).write(to: location.stateURL,
                                             options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private static func readConnection(at location: Location) throws -> Connection? {
        var query = location.keychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure.storage }
        return try JSONDecoder().decode(Connection.self, from: data)
    }

    private static func saveConnection(_ connection: Connection, at location: Location) throws {
        let query = location.keychainQuery
        let attributes: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(connection),
                                        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure.storage }
    }

    private static func clear(at location: Location) throws {
        // Invalidate the generation first so a retained or in-flight credential cannot restore old data.
        let removal = Result<Void, Error> {
            do { try FileManager.default.removeItem(at: location.stateURL) }
            catch CocoaError.fileNoSuchFile { }
        }
        let status = SecItemDelete(location.keychainQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.storage }
        try removal.get()
    }
}
