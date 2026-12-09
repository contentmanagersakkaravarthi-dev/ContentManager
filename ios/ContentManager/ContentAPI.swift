import Foundation
import Security
import Combine
import SwiftUI
import UIKit
import WidgetKit

struct ContentConnection {
    let base: URL
    let bearer: String
    let expiresAt: Date?

    init(base: URL, bearer: String, expiresAt: Date? = nil) throws {
        guard let origin = ServerOrigin.parse(base.absoluteString) else { throw AppError.invalidHost }
        let usable = expiresAt == nil ? Self.isApplicationKey(bearer)
            : (1...16384).contains(bearer.utf8.count) && bearer.utf8.allSatisfy { (33...126).contains($0) }
        guard usable else { throw AppError.invalidKey }
        self.base = origin
        self.bearer = bearer
        self.expiresAt = expiresAt
    }

    var isExpired: Bool {
        guard let expiresAt else { return false }
        return expiresAt <= .now
    }

    static func isApplicationKey(_ value: String) -> Bool {
        value.range(of: #"\Acm_app_[A-Za-z0-9_-]{43}\z"#, options: .regularExpression) != nil
    }
}

enum Keychain {
    private struct ApplicationKey: Codable {
        let base: URL
        let apiKey: String
    }

    private struct LegacySession: Decodable {
        let base: URL
        let accessToken: String
        let expiresAt: Date
    }

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "ContentManager") + ".session",
         kSecAttrAccount as String: "workspace"]
    }

    static func load() throws -> ContentConnection? {
        var options = query
        options[kSecReturnData as String] = true
        options[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(options as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw AppError.keychain }
        let decoder = JSONDecoder()
        if let saved = try? decoder.decode(ApplicationKey.self, from: data) {
            return try ContentConnection(base: saved.base, bearer: saved.apiKey)
        }
        let legacy = try decoder.decode(LegacySession.self, from: data)
        return try ContentConnection(base: legacy.base, bearer: legacy.accessToken, expiresAt: legacy.expiresAt)
    }

    static func save(_ connection: ContentConnection) throws {
        let data = try JSONEncoder().encode(ApplicationKey(base: connection.base, apiKey: connection.bearer))
        let values: [String: Any] = [kSecValueData as String: data,
                                   kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw AppError.keychain }
    }

    static func clear() throws {
        let result = SecItemDelete(query as CFDictionary)
        guard [errSecSuccess, errSecItemNotFound].contains(result) else { throw AppError.keychain }
    }
}

enum AppError: LocalizedError {
    case invalidHost, invalidKey, rejectedKey, invalidResponse, keychain, disconnected, expiredConnection, interrupted, attachment
    case shareSync
    case bulkDraftActionInProgress
    case bulkDraftActionUnconfirmed
    case service(Int, String?)

    var errorDescription: String? {
        switch self {
        case .invalidHost: return "Enter the HTTPS address of your Content Manager deployment."
        case .invalidKey: return "Enter your Content Manager application API key."
        case .rejectedKey: return "The API key was rejected. Check your application API key and try again."
        case .invalidResponse: return "Content Manager returned an unreadable response. Try again."
        case .keychain: return "Your iPhone could not access the saved connection. Unlock it and try again."
        case .disconnected: return "Connect with your application API key to open your profiles."
        case .expiredConnection: return "Your previous connection expired. Enter your application API key to reconnect."
        case .interrupted: return "Your connection changed while this request was running. Try again."
        case .attachment: return "This image could not be loaded. Retry, or share the text on its own."
        case .shareSync: return "Couldn’t confirm the draft status. After reconnecting, check whether the draft is still in Ready."
        case .bulkDraftActionInProgress: return "Wait for the draft action in progress to finish."
        case .bulkDraftActionUnconfirmed: return "Couldn’t confirm the result. Check the profile’s saved content before trying again."
        case let .service(code, message):
            if code == 429 { return "Too many requests. Wait a moment and try again." }
            if let message, !message.isEmpty { return message }
            switch code {
            case 401, 403: return "Access was declined. Check your connection."
            case 404: return "This item could not be found."
            default: return "Content Manager could not complete the request (HTTP \(code))."
            }
        }
    }
}

private final class RedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct ContentAPI {
    let base: URL
    static let session: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpCookieStorage = nil
        settings.urlCache = nil
        settings.timeoutIntervalForRequest = 30
        return URLSession(configuration: settings, delegate: RedirectPolicy(), delegateQueue: nil)
    }()

    static func isTemporaryConnectionError(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.networkConnectionLost, .notConnectedToInternet, .timedOut, .cannotConnectToHost].contains(error.code)
    }

    static func retryRead<T>(_ load: () async throws -> T) async throws -> T {
        do { return try await load() }
        catch where isTemporaryConnectionError(error) {
            try await Task.sleep(for: .milliseconds(400))
            return try await load()
        }
    }

    func request(_ path: String, method: String = "GET", body: [String: String]? = nil,
                 token: String? = nil, query: [URLQueryItem] = []) async throws -> Data {
        var components = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query }
        guard let url = components?.url else { throw AppError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (data, response) = if method == "GET" {
            try await Self.retryRead { try await Self.session.data(for: request) }
        } else {
            try await Self.session.data(for: request)
        }
        guard let http = response as? HTTPURLResponse else { throw AppError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let error = json?["error"] as? [String: Any]
            let detail = (error?["message"] as? String) ?? (json?["message"] as? String)
            throw AppError.service(http.statusCode, detail.map { String($0.prefix(260)) })
        }
        return data
    }

    struct ProfileList: Decodable { let profiles: [ContentProfile] }
    struct ProfileResult: Decodable { let profile: ContentProfile }
    struct DraftResult: Decodable { let draft: Draft }
    struct BulkDraftResult: Decodable { let count: Int }
    struct DraftList: Decodable {
        let drafts: [Draft]
        let nextCursor: String?
        enum CodingKeys: String, CodingKey { case drafts, nextCursor = "next_cursor" }
    }

    func draftPage(token: String, profileID: String, status: DraftStatus?, order: DraftOrder, cursor: String?) async throws -> DraftList {
        var query = [URLQueryItem(name: "profile_id", value: profileID)]
        if let status { query.append(URLQueryItem(name: "status", value: status.rawValue)) }
        query.append(URLQueryItem(name: "order", value: order.rawValue))
        if let cursor { query.append(URLQueryItem(name: "before", value: cursor)) }
        let data = try await request("api/drafts", token: token, query: query)
        return try JSONDecoder().decode(DraftList.self, from: data)
    }

    func draft(token: String, id: UUID) async throws -> Draft {
        let data = try await request("api/drafts/" + id.uuidString.lowercased(), token: token)
        return try JSONDecoder().decode(DraftResult.self, from: data).draft
    }

    func manageDrafts(token: String, profileID: UUID, action: DraftBulkAction) async throws -> Int {
        let path = "api/profiles/" + profileID.uuidString.lowercased() + "/drafts"
        let data: Data
        switch action {
        case .archive:
            data = try await request(path + "/archive", method: "POST", token: token)
        case .delete:
            data = try await request(path, method: "DELETE", token: token)
        }
        let result = try JSONDecoder().decode(BulkDraftResult.self, from: data)
        guard result.count >= 0 else { throw AppError.invalidResponse }
        return result.count
    }

    func pendingSummary(token: String) async throws -> PendingSummary {
        let data = try await request("api/widget/pending", token: token)
        return try JSONDecoder().decode(PendingSummary.self, from: data)
    }

    func profiles(token: String) async throws -> [ContentProfile] {
        let data = try await request("api/profiles", token: token)
        return try JSONDecoder().decode(ProfileList.self, from: data).profiles
    }

    func createProfile(name: String, platform: String, handle: String, token: String) async throws -> ContentProfile {
        let data = try await request("api/profiles", method: "POST",
                                     body: ["name": name, "platform": platform, "handle": handle], token: token)
        return try JSONDecoder().decode(ProfileResult.self, from: data).profile
    }
}

@MainActor
final class ContentStore: ObservableObject {
    @Published private(set) var connection: ContentConnection?
    @Published private(set) var isExample = false
    @Published private(set) var profiles: [ContentProfile] = []
    @Published private(set) var drafts: [Draft] = []
    @Published private(set) var draftProfileID: String?
    @Published private(set) var draftStatusFilter: DraftStatus?
    @Published private(set) var draftOrder: DraftOrder = .newestFirst
    @Published private(set) var nextCursor: String?
    @Published private(set) var loadingProfiles = false
    @Published private(set) var loadingDrafts = false
    @Published private(set) var bulkDraftProfileID: String?
    @Published private(set) var pendingSummary: PendingSummary?
    @Published private(set) var loadingPending = false
    @Published private(set) var pendingUnavailable = false
    @Published var errorMessage: String?
    private var epoch = UUID()
    private var profilesQueryID = UUID()
    private var draftsQueryID = UUID()
    private var loadedDraftPages = 0
    private var pendingQueryID = UUID()
    private var pendingWidgetTask: Task<Void, Never>?
    private var recentAttachments: [(url: URL, image: UIImage)] = []

    init() {
        do {
            if let saved = try Keychain.load() {
                if saved.isExpired { try Keychain.clear() }
                else { connection = saved }
            }
            if let connection, connection.expiresAt == nil { refreshPendingWidget() }
            else { clearWidgetConnection() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func connect(base: URL, apiKey: String) async throws {
        let context = epoch
        let next = try ContentConnection(base: base, bearer: apiKey)
        let verifiedProfiles: [ContentProfile]
        do {
            verifiedProfiles = try await ContentAPI(base: next.base).profiles(token: next.bearer)
        } catch AppError.service(let status, _) where status == 401 || status == 403 {
            throw AppError.rejectedKey
        }
        try Task.checkCancellation()
        guard context == epoch else { throw AppError.interrupted }
        try Keychain.save(next)
        resetContent()
        profiles = verifiedProfiles
        connection = next
        refreshPendingWidget()
    }

    private func resetContent() {
        epoch = UUID()
        recentAttachments.removeAll()
        profilesQueryID = UUID()
        draftsQueryID = UUID()
        loadedDraftPages = 0
        pendingQueryID = UUID()
        profiles = []
        drafts = []
        loadingProfiles = false
        loadingDrafts = false
        bulkDraftProfileID = nil
        isExample = false
        draftProfileID = nil
        draftStatusFilter = nil
        draftOrder = .newestFirst
        nextCursor = nil
        pendingSummary = nil
        loadingPending = false
        pendingUnavailable = false
        errorMessage = nil
    }

    func disconnect() {
        do {
            if !isExample { try Keychain.clear() }
            resetContent()
            connection = nil
            clearWidgetConnection()
        } catch { errorMessage = error.localizedDescription }
    }

    func openExample() {
        guard connection == nil else { return }
        resetContent()
        isExample = true
        profiles = ExampleContent.profiles
        drafts = ExampleContent.drafts
    }

    private func invalidateConnection(_ error: AppError) {
        resetContent()
        connection = nil
        clearWidgetConnection()
        do {
            try Keychain.clear()
            errorMessage = error.localizedDescription
        } catch { errorMessage = error.localizedDescription }
    }

    private func authorized<T>(_ operation: (ContentAPI, String) async throws -> T) async throws -> T {
        guard let connection else { throw AppError.disconnected }
        let context = epoch
        if connection.isExpired {
            invalidateConnection(.expiredConnection)
            throw AppError.expiredConnection
        }
        do { return try await operation(ContentAPI(base: connection.base), connection.bearer) }
        catch AppError.service(let status, _) where status == 401 || (status == 403 && connection.expiresAt == nil) {
            guard context == epoch else { throw AppError.interrupted }
            let error: AppError = connection.expiresAt == nil ? .rejectedKey : .expiredConnection
            invalidateConnection(error)
            throw error
        }
    }

    private func refreshPendingWidget() {
        guard let connection, connection.expiresAt == nil, !isExample else { return }
        pendingWidgetTask?.cancel()
        let context = epoch
        pendingWidgetTask = Task { [weak self] in
            guard !Task.isCancelled, self?.epoch == context else { return }
            do {
                try PendingWidgetStore.publishConnection(origin: connection.base, key: connection.bearer)
                _ = try await PendingWidgetStore.refresh()
            } catch {
                // The widget can use its protected snapshot or display its disconnected state.
            }
            guard !Task.isCancelled, let self, self.epoch == context else { return }
            self.pendingWidgetTask = nil
            WidgetCenter.shared.reloadTimelines(ofKind: PendingWidgetStore.widgetKind)
        }
    }

    private func clearWidgetConnection() {
        pendingWidgetTask?.cancel()
        pendingWidgetTask = nil
        try? PendingWidgetStore.clear()
        WidgetCenter.shared.reloadTimelines(ofKind: PendingWidgetStore.widgetKind)
    }

    func refreshPending(replacingInFlight: Bool = false) async {
        guard let connection, connection.expiresAt == nil, !isExample,
              replacingInFlight || !loadingPending else { return }
        let id = UUID()
        pendingQueryID = id
        loadingPending = true
        defer { if id == pendingQueryID { loadingPending = false } }
        do {
            let summary = try await authorized { api, token in try await api.pendingSummary(token: token) }
            guard id == pendingQueryID, !Task.isCancelled else { return }
            pendingSummary = summary
            pendingUnavailable = false
        } catch {
            if id == pendingQueryID && !Task.isCancelled { pendingUnavailable = true }
        }
    }

    func refreshPendingAndWidget() async {
        refreshPendingWidget()
        await refreshPending(replacingInFlight: true)
    }

    func updatePendingAfterAppChange() async {
        refreshPendingWidget()
        if pendingSummary != nil || loadingPending || pendingUnavailable {
            await refreshPending(replacingInFlight: true)
        }
    }

    func profileForPendingLink(_ id: UUID) async -> ContentProfile? {
        if let profile = profiles.first(where: { UUID(uuidString: $0.id) == id }) { return profile }
        let context = epoch
        let available = try? await authorized { api, token in try await api.profiles(token: token) }
        guard context == epoch, !Task.isCancelled,
              let profile = available?.first(where: { UUID(uuidString: $0.id) == id }) else { return nil }
        if !profiles.contains(where: { $0.id == profile.id }) { profiles.append(profile) }
        return profile
    }

    func readyDraftForPendingLink(_ id: UUID, profileID: UUID) async throws -> Draft? {
        let context = epoch
        let draft = try await authorized { api, token in try await api.draft(token: token, id: id) }
        guard context == epoch, !Task.isCancelled else { throw AppError.interrupted }
        guard UUID(uuidString: draft.id) == id, UUID(uuidString: draft.profileID) == profileID,
              draft.status == .ready else { return nil }
        return draft
    }

    func refreshProfiles(automatically: Bool = false) async {
        guard !isExample, connection != nil, !automatically || !loadingProfiles else { return }
        let id = UUID()
        let initialIDs = Set(profiles.map(\.id))
        profilesQueryID = id
        loadingProfiles = true
        defer { if id == profilesQueryID { loadingProfiles = false } }
        do {
            let result = try await authorized { api, token in try await api.profiles(token: token) }
            guard id == profilesQueryID, !Task.isCancelled else { return }
            let refreshedIDs = Set(result.map(\.id))
            profiles = result + profiles.filter { !initialIDs.contains($0.id) && !refreshedIDs.contains($0.id) }
        } catch {
            guard id == profilesQueryID, !Task.isCancelled else { return }
            if automatically && !profiles.isEmpty && ContentAPI.isTemporaryConnectionError(error) { return }
            errorMessage = error.localizedDescription
        }
    }

    func createProfile(name: String, platform: String, handle: String) async throws -> ContentProfile {
        let context = epoch
        let profile: ContentProfile
        if isExample {
            if let existing = profiles.first(where: { $0.platform == platform && ($0.handle ?? "") == handle }) {
                guard existing.name == name else {
                    throw AppError.service(409, "This platform and handle already belong to a different profile.")
                }
                return existing
            }
            profile = ContentProfile(id: UUID().uuidString, name: name, platform: platform, handle: handle)
        } else {
            profile = try await authorized { api, token in
                try await api.createProfile(name: name, platform: platform, handle: handle, token: token)
            }
        }
        guard context == epoch else { throw AppError.interrupted }
        if !profiles.contains(where: { $0.id == profile.id }) { profiles.append(profile) }
        return profile
    }

    func loadDraftsIfNeeded(for profileID: String, status: DraftStatus, order: DraftOrder) async {
        if draftProfileID == profileID && draftStatusFilter == status && draftOrder == order,
           loadedDraftPages > 0 || loadingDrafts { return }
        await refreshDrafts(for: profileID, status: status, order: order)
    }

    func refreshDrafts(for profileID: String, status: DraftStatus? = nil, order: DraftOrder = .newestFirst,
                       automatically: Bool = false) async {
        guard !Task.isCancelled, !isExample, connection != nil else { return }
        let sameList = draftProfileID == profileID && draftStatusFilter == status && draftOrder == order
        if automatically && (!sameList || loadingDrafts || loadedDraftPages > 1) { return }
        if !sameList {
            draftProfileID = profileID
            draftStatusFilter = status
            draftOrder = order
            drafts = []
            nextCursor = nil
            loadedDraftPages = 0
        }
        await fetchDrafts(for: profileID, status: status, order: order, cursor: nil, automatically: automatically)
    }

    func loadMoreDrafts(for profileID: String, status: DraftStatus? = nil, order: DraftOrder = .newestFirst) async {
        guard draftProfileID == profileID, draftStatusFilter == status, draftOrder == order,
              !loadingDrafts, let cursor = nextCursor else { return }
        await fetchDrafts(for: profileID, status: status, order: order, cursor: cursor)
    }

    private func fetchDrafts(for profileID: String, status: DraftStatus?, order: DraftOrder, cursor: String?,
                             automatically: Bool = false, reportFailure: Bool = true) async {
        let id = UUID()
        draftsQueryID = id
        loadingDrafts = true
        defer { if draftsQueryID == id { loadingDrafts = false } }
        do {
            let page = try await authorized { api, token in
                try await api.draftPage(token: token, profileID: profileID, status: status, order: order, cursor: cursor)
            }
            guard draftsQueryID == id, !Task.isCancelled else { return }
            if cursor == nil {
                drafts = page.drafts
                loadedDraftPages = 1
            } else {
                let existing = Set(drafts.map(\.id))
                drafts += page.drafts.filter { !existing.contains($0.id) }
                loadedDraftPages += 1
            }
            nextCursor = page.nextCursor
        } catch {
            guard id == draftsQueryID, !Task.isCancelled, reportFailure else { return }
            if automatically && loadedDraftPages > 0 && ContentAPI.isTemporaryConnectionError(error) { return }
            errorMessage = error.localizedDescription
        }
    }

    func loadImage(_ url: URL) async throws -> UIImage {
        if let index = recentAttachments.firstIndex(where: { $0.url == url }) {
            let attachment = recentAttachments.remove(at: index)
            recentAttachments.append(attachment)
            return attachment.image
        }
        let context = epoch
        let image: UIImage
        if let connection, ContentImage.isPrivate(url, at: connection.base) {
            image = try await authorized { api, token in
                guard ContentImage.isPrivate(url, at: api.base) else { throw AppError.interrupted }
                return try await ContentAPI.retryRead { try await ImageAttachment.load(url, token: token) }
            }
        } else {
            image = try await ContentAPI.retryRead { try await ImageAttachment.load(url) }
        }
        try Task.checkCancellation()
        guard context == epoch else { throw AppError.interrupted }
        recentAttachments.removeAll { $0.url == url }
        recentAttachments.append((url, image))
        if recentAttachments.count > 2 { recentAttachments.removeFirst() }
        return image
    }

    private func waitUntilActive() async throws {
        let activations = NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification)
        if UIApplication.shared.applicationState != .active {
            for await _ in activations { break }
        }
        try Task.checkCancellation()
    }

    func setStatus(_ status: DraftStatus, for draft: Draft, animation: Animation? = nil,
                   afterSharing: Bool = false) async throws {
        guard bulkDraftProfileID != draft.profileID else { throw AppError.bulkDraftActionInProgress }
        let context = epoch
        if !isExample {
            guard let id = UUID(uuidString: draft.id) else { throw AppError.invalidResponse }
            if afterSharing { try await waitUntilActive() }
            guard context == epoch else { throw AppError.interrupted }
            guard bulkDraftProfileID != draft.profileID else { throw AppError.bulkDraftActionInProgress }
            do {
                try await writeStatus(status, draftID: draft.id)
            } catch where afterSharing && ContentAPI.isTemporaryConnectionError(error) {
                try await Task.sleep(for: .milliseconds(400))
                try await waitUntilActive()
                guard context == epoch else { throw AppError.interrupted }
                // The server may have saved the first update before the connection dropped.
                do {
                    let current = try await authorized { api, token in try await api.draft(token: token, id: id) }
                    guard context == epoch else { throw AppError.interrupted }
                    if current.status != status {
                        guard current.status == draft.status else { throw AppError.shareSync }
                        guard bulkDraftProfileID != draft.profileID else { throw AppError.bulkDraftActionInProgress }
                        try await writeStatus(status, draftID: draft.id)
                    }
                } catch where ContentAPI.isTemporaryConnectionError(error) {
                    throw AppError.shareSync
                }
            }
        }
        guard context == epoch else { throw AppError.interrupted }
        guard bulkDraftProfileID != draft.profileID else { return }
        if !isExample { Task { await updatePendingAfterAppChange() } }
        guard isExample || draft.profileID == draftProfileID else { return }
        let selectedStatus = draftStatusFilter
        let selectedOrder = draftOrder
        let shouldRefresh = !isExample && (loadingDrafts || (selectedStatus == status && draft.status != status))
        let listRevision = UUID()
        draftsQueryID = listRevision
        loadingDrafts = false
        if let index = drafts.firstIndex(where: { $0.id == draft.id }) {
            withAnimation(animation) {
                if let selectedStatus, status != selectedStatus { drafts.remove(at: index) }
                else { drafts[index].status = status }
            }
        }
        if shouldRefresh {
            Task { [weak self] in
                guard let self, self.draftsQueryID == listRevision else { return }
                await self.refreshDrafts(for: draft.profileID, status: selectedStatus, order: selectedOrder)
            }
        }
    }

    func manageAllDrafts(_ action: DraftBulkAction, for profileID: String) async throws -> Int {
        guard bulkDraftProfileID == nil else { throw AppError.bulkDraftActionInProgress }
        let context = epoch
        bulkDraftProfileID = profileID
        defer { if context == epoch { bulkDraftProfileID = nil } }

        if isExample {
            return applyBulkAction(action, for: profileID, statusFilter: nil)
        }

        guard let id = UUID(uuidString: profileID) else { throw AppError.invalidResponse }
        let count: Int
        do {
            count = try await authorized { api, token in
                try await api.manageDrafts(token: token, profileID: id, action: action)
            }
        } catch where ContentAPI.isTemporaryConnectionError(error) {
            if context == epoch { await refreshAfterBulkAction(for: profileID) }
            throw AppError.bulkDraftActionUnconfirmed
        }
        guard context == epoch else { throw AppError.interrupted }
        if draftProfileID == profileID {
            _ = applyBulkAction(action, for: profileID, statusFilter: draftStatusFilter)
        }
        await refreshAfterBulkAction(for: profileID)
        return count
    }

    private func applyBulkAction(_ action: DraftBulkAction, for profileID: String,
                                 statusFilter: DraftStatus?) -> Int {
        let affected = drafts.indices.filter { index in
            let draft = drafts[index]
            return draft.profileID == profileID && (action == .delete || draft.status != .archived)
        }
        if !affected.isEmpty {
            var updated = drafts
            if action == .delete || statusFilter == .ready || statusFilter == .shared {
                for index in affected.reversed() { updated.remove(at: index) }
            } else {
                for index in affected { updated[index].status = .archived }
            }
            drafts = updated
        }
        return affected.count
    }

    private func refreshAfterBulkAction(for profileID: String) async {
        Task { await updatePendingAfterAppChange() }
        guard draftProfileID == profileID else { return }
        nextCursor = nil
        loadedDraftPages = 0
        await fetchDrafts(for: profileID, status: draftStatusFilter, order: draftOrder, cursor: nil,
                          reportFailure: false)
    }

    private func writeStatus(_ status: DraftStatus, draftID: String) async throws {
        _ = try await authorized { api, token in
            try await api.request("api/drafts/" + draftID, method: "PATCH", body: ["status": status.rawValue], token: token)
        }
    }
}
