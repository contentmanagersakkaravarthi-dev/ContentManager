import Foundation
import Security
import Combine
import UIKit

struct TokenPair: Decodable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: TimeInterval

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token", refreshToken = "refresh_token", expiresIn = "expires_in"
    }
}

struct WorkspaceSession: Codable {
    let base: URL
    let email: String
    let accessToken: String
    let refreshToken: String
    let expiresAt: Date

    init(base: URL, email: String, tokens: TokenPair) {
        self.base = base
        self.email = email
        self.accessToken = tokens.accessToken
        self.refreshToken = tokens.refreshToken
        self.expiresAt = Date().addingTimeInterval(tokens.expiresIn)
    }
}

enum Keychain {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "ContentManager") + ".session",
         kSecAttrAccount as String: "workspace"]
    }

    static func load() throws -> WorkspaceSession? {
        var options = query
        options[kSecReturnData as String] = true
        options[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(options as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw AppError.keychain }
        return try JSONDecoder().decode(WorkspaceSession.self, from: data)
    }

    static func save(_ session: WorkspaceSession) throws {
        let data = try JSONEncoder().encode(session)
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
    case invalidHost, invalidResponse, keychain, signedOut, interrupted, attachment
    case service(Int, String?)

    var errorDescription: String? {
        switch self {
        case .invalidHost: return "Enter the HTTPS address of your Content Manager deployment."
        case .invalidResponse: return "The workspace returned an unreadable response. Check its address and try again."
        case .keychain: return "Your iPhone could not access the saved sign-in. Unlock it and try again."
        case .signedOut: return "Your session has expired. Sign in again to open your drafts."
        case .interrupted: return "The workspace changed while this request was running. Try again."
        case .attachment: return "This image could not be loaded. Retry, or share the text on its own."
        case let .service(code, message):
            if code == 429 { return "Too many requests. Wait a moment and try again." }
            if let message, !message.isEmpty { return message }
            switch code {
            case 401, 403: return "Access was declined. Check your sign-in details."
            case 404: return "The requested item could not be found in this workspace."
            default: return "The workspace could not complete the request (HTTP \(code))."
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
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AppError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let error = json?["error"] as? [String: Any]
            let detail = (error?["message"] as? String) ?? (json?["message"] as? String)
            throw AppError.service(http.statusCode, detail.map { String($0.prefix(260)) })
        }
        return data
    }

    func start(email: String) async throws {
        _ = try await request("api/auth/start", method: "POST", body: ["email": email])
    }

    func authenticate(path: String, body: [String: String]) async throws -> TokenPair {
        let data = try await request(path, method: "POST", body: body)
        let tokens = try JSONDecoder().decode(TokenPair.self, from: data)
        guard !tokens.accessToken.isEmpty, !tokens.refreshToken.isEmpty else { throw AppError.invalidResponse }
        return tokens
    }

    struct ProfileList: Decodable { let profiles: [ContentProfile] }
    struct DraftList: Decodable {
        let drafts: [Draft]
        let nextCursor: String?
        enum CodingKeys: String, CodingKey { case drafts, nextCursor = "next_cursor" }
    }

    func draftPage(token: String, status: DraftStatus, profile: String?, before: String? = nil) async throws -> DraftList {
        var query = [URLQueryItem(name: "status", value: status.rawValue)]
        if let profile { query.append(URLQueryItem(name: "profile_id", value: profile)) }
        if let before { query.append(URLQueryItem(name: "before", value: before)) }
        let data = try await request("api/drafts", token: token, query: query)
        return try JSONDecoder().decode(DraftList.self, from: data)
    }

    func inbox(token: String, status: DraftStatus, profile: String?) async throws -> (profiles: [ContentProfile], page: DraftList) {
        async let profileData = request("api/profiles", token: token)
        async let page = draftPage(token: token, status: status, profile: profile)
        let response = try await (profileData, page)
        let profiles = try JSONDecoder().decode(ProfileList.self, from: response.0)
        return (profiles.profiles, response.1)
    }
}

@MainActor
final class Workspace: ObservableObject {
    @Published private(set) var session: WorkspaceSession?
    @Published private(set) var isExample = false
    @Published private(set) var profiles: [ContentProfile] = []
    @Published private(set) var drafts: [Draft] = []
    @Published var status: DraftStatus = .ready {
        didSet { if status != oldValue { invalidateFilter() } }
    }
    @Published var profileID: String? {
        didSet { if profileID != oldValue { invalidateFilter() } }
    }
    @Published private(set) var nextCursor: String?
    @Published private(set) var loading = false
    @Published var errorMessage: String?
    private var epoch = UUID()
    private var queryID = UUID()
    private var renewal: Task<WorkspaceSession, Error>?

    init() {
        do { session = try Keychain.load() }
        catch { errorMessage = error.localizedDescription }
    }

    func signIn(base: URL, email: String, code: String) async throws {
        let tokens = try await ContentAPI(base: base).authenticate(path: "api/auth/verify", body: ["email": email, "code": code])
        let newSession = WorkspaceSession(base: base, email: email, tokens: tokens)
        try Keychain.save(newSession)
        clearInbox()
        session = newSession
        UserDefaults.standard.set(base.absoluteString, forKey: "workspaceURL")
    }

    private func clearInbox() {
        epoch = UUID()
        queryID = UUID()
        renewal?.cancel()
        renewal = nil
        profiles = []
        drafts = []
        loading = false
        isExample = false
        status = .ready
        profileID = nil
        nextCursor = nil
        errorMessage = nil
    }

    private func invalidateFilter() {
        guard !isExample else { return }
        queryID = UUID()
        drafts = []
        nextCursor = nil
        loading = false
    }

    func signOut() {
        do {
            if !isExample { try Keychain.clear() }
            clearInbox()
            session = nil
        } catch { errorMessage = error.localizedDescription }
    }

    func openExample() {
        guard session == nil else { return }
        clearInbox()
        isExample = true
        profiles = ExampleWorkspace.profiles
        drafts = ExampleWorkspace.drafts
    }

    private func renewed(_ original: WorkspaceSession) async throws -> WorkspaceSession {
        if let renewal { return try await renewal.value }
        let context = epoch
        let task = Task { @MainActor in
            defer { if context == epoch { renewal = nil } }
            do {
                let pair = try await ContentAPI(base: original.base).authenticate(
                    path: "api/auth/refresh", body: ["refresh_token": original.refreshToken])
                guard context == epoch else { throw AppError.interrupted }
                let replacement = WorkspaceSession(base: original.base, email: original.email, tokens: pair)
                try Keychain.save(replacement)
                session = replacement
                return replacement
            } catch AppError.service(let status, _) where [400, 401, 403].contains(status) {
                if context == epoch {
                    try Keychain.clear()
                    clearInbox()
                    session = nil
                    errorMessage = AppError.signedOut.localizedDescription
                }
                throw AppError.signedOut
            }
        }
        renewal = task
        return try await task.value
    }

    private func authorized<T>(_ operation: (ContentAPI, String) async throws -> T) async throws -> T {
        guard let original = session else { throw AppError.signedOut }
        let context = epoch
        let active = original.expiresAt.timeIntervalSinceNow < 60 ? try await renewed(original) : original
        let api = ContentAPI(base: active.base)
        do { return try await operation(api, active.accessToken) }
        catch AppError.service(401, _) {
            guard context == epoch, let current = session else { throw AppError.interrupted }
            let renewedSession = current.accessToken == active.accessToken ? try await renewed(current) : current
            return try await operation(api, renewedSession.accessToken)
        }
    }

    func refresh() async {
        guard !isExample, session != nil else { return }
        let id = UUID()
        queryID = id
        loading = true
        defer { if id == queryID { loading = false } }
        do {
            let status = status, profile = profileID
            let result = try await authorized { api, token in try await api.inbox(token: token, status: status, profile: profile) }
            guard id == queryID, status == self.status, profile == profileID else { return }
            profiles = result.profiles
            drafts = result.page.drafts
            nextCursor = result.page.nextCursor
            errorMessage = nil
        } catch {
            if id == queryID && !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    func loadMore() async {
        guard !loading, let cursor = nextCursor else { return }
        let id = UUID(), status = status, profile = profileID
        queryID = id
        loading = true
        defer { if queryID == id { loading = false } }
        do {
            let page = try await authorized { api, token in
                try await api.draftPage(token: token, status: status, profile: profile, before: cursor)
            }
            guard queryID == id, status == self.status, profile == profileID else { return }
            let existing = Set(drafts.map(\.id))
            drafts += page.drafts.filter { !existing.contains($0.id) }
            nextCursor = page.nextCursor
        } catch {
            if id == queryID && !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }

    func loadImage(_ url: URL) async throws -> UIImage {
        if let session, WorkspaceImage.isPrivate(url, at: session.base) {
            return try await authorized { api, token in
                guard WorkspaceImage.isPrivate(url, at: api.base) else { throw AppError.interrupted }
                return try await ImageAttachment.load(url, token: token)
            }
        }
        return try await ImageAttachment.load(url)
    }

    func setStatus(_ status: DraftStatus, for id: String) async throws {
        let context = epoch
        if !isExample {
            guard UUID(uuidString: id) != nil else { throw AppError.invalidResponse }
            _ = try await authorized { api, token in
                try await api.request("api/drafts/" + id, method: "PATCH", body: ["status": status.rawValue], token: token)
            }
        }
        guard context == epoch else { throw AppError.interrupted }
        queryID = UUID()
        loading = false
        if let index = drafts.firstIndex(where: { $0.id == id }) { drafts[index].status = status }
    }
}
