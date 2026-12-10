import Combine
import CryptoKit
import Security
import UIKit
import UserNotifications

@MainActor
final class ReadyDraftNotifications: NSObject, ObservableObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    enum Status {
        case off, connecting, on, settingsRequired, retry
    }

    struct OpenRequest: Identifiable {
        let id = UUID()
        let link: PendingLink
    }

    private struct Registration: Codable {
        let id: UUID
        let connectionID: String
        var enabled: Bool
    }

    private struct PushTap: Sendable {
        let deviceID: UUID
        let link: PendingLink

        init?(_ payload: [AnyHashable: Any]) {
            guard let value = payload["device_id"] as? String, let deviceID = UUID(uuidString: value),
                  let address = payload["url"] as? String, let url = URL(string: address),
                  let link = PendingLink(url: url), case .draft = link else { return nil }
            self.deviceID = deviceID
            self.link = link
        }
    }

    private enum ServerState: Equatable {
        case unknown, removed, registered(Data)
    }

    @Published private(set) var status: Status = .off
    @Published private(set) var openRequest: OpenRequest?
    @Published private var registration: Registration?

    private let center = UNUserNotificationCenter.current()
    private var connection: ContentConnection?
    private var connectionID: String?
    private var pendingTap: PushTap?
    private var permission: UNAuthorizationStatus?
    private var askingPermission = false
    private var token: Data?
    private var serverState = ServerState.unknown
    private var obsoleteDevices: [(ContentConnection, UUID)] = []
    private var syncRequested = false
    private var syncing = false

    var enabled: Bool { registration?.enabled == true }
    var isAvailable: Bool {
        Bundle.main.object(forInfoDictionaryKey: "ContentManagerAPNSEnvironment") as? String == "production"
    }

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions:
                     [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        center.delegate = self
        return true
    }

    func useConnection(_ value: ContentConnection?) {
        guard isAvailable else { return }
        let next = value.flatMap { $0.expiresAt == nil ? $0 : nil }
        let nextID = next.map {
            let identity = Data(($0.base.absoluteString + "\0" + $0.bearer).utf8)
            return Data(SHA256.hash(data: identity)).base64EncodedString()
        }
        guard nextID != connectionID else { return }
        if let connection, let registration {
            obsoleteDevices.append((connection, registration.id))
            stopAPNs()
            pendingTap = nil
            openRequest = nil
        }
        connection = next
        connectionID = nextID
        permission = nil
        serverState = .unknown
        registration = try? Self.loadRegistration()
        if registration?.connectionID != nextID {
            registration = nil
            try? Self.saveRegistration(nil)
        }
        status = enabled ? .connecting : .off
        openPendingTap()
        requestSync()
        refresh()
    }

    func refresh() {
        guard registration != nil, !askingPermission else { return }
        Task { await refreshPermission() }
    }

    func enable() async {
        guard !askingPermission, let connectionID else { return }
        var next = registration ?? Registration(id: UUID(), connectionID: connectionID, enabled: true)
        next.enabled = true
        guard persist(next) else { return }
        status = .connecting
        await refreshPermission(requestAuthorization: true)
    }

    func disable() {
        guard var current = registration, current.enabled else { return }
        current.enabled = false
        guard persist(current) else { return }
        stopAPNs()
        pendingTap = nil
        openRequest = nil
        status = .off
        requestSync()
    }

    func openSettings() {
        guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    func consume(_ id: UUID) {
        if openRequest?.id == id { openRequest = nil }
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        guard enabled, permissionAllowsAlerts else { return }
        token = deviceToken
        requestSync()
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        guard enabled, permissionAllowsAlerts, token == nil else { return }
        status = .retry
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        guard let tap = PushTap(notification.request.content.userInfo), await matches(tap) else { return [] }
        return [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let tap = response.actionIdentifier == UNNotificationDefaultActionIdentifier
            ? PushTap(response.notification.request.content.userInfo) : nil
        Task { @MainActor in
            if let tap { receive(tap) }
            // iOS can restore the app's UI as part of completing a notification response.
            completionHandler()
        }
    }

    private var permissionAllowsAlerts: Bool { permission == .authorized }

    private func refreshPermission(requestAuthorization: Bool = false) async {
        guard let id = registration?.id, !askingPermission else { return }
        if requestAuthorization { askingPermission = true }
        defer { if requestAuthorization { askingPermission = false } }

        var current = await center.notificationSettings().authorizationStatus
        guard registration?.id == id else { return }
        if requestAuthorization, enabled, current == .notDetermined {
            do { _ = try await center.requestAuthorization(options: [.alert, .sound]) }
            catch {
                if registration?.id == id && enabled { status = .retry }
                return
            }
            current = await center.notificationSettings().authorizationStatus
        }
        guard registration?.id == id else { return }
        permission = current
        if enabled && permissionAllowsAlerts {
            if token == nil { status = .connecting }
            UIApplication.shared.registerForRemoteNotifications()
        } else {
            stopAPNs()
            status = enabled ? (current == .notDetermined ? .retry : .settingsRequired) : .off
        }
        requestSync()
    }

    private func stopAPNs() {
        token = nil
        UIApplication.shared.unregisterForRemoteNotifications()
        center.removeAllDeliveredNotifications()
    }

    private func matches(_ tap: PushTap) -> Bool {
        connection != nil && enabled && tap.deviceID == registration?.id
    }

    private func receive(_ tap: PushTap) {
        pendingTap = tap
        openPendingTap()
    }

    private func openPendingTap() {
        guard connection != nil, let tap = pendingTap else { return }
        pendingTap = nil
        if matches(tap) { openRequest = OpenRequest(link: tap.link) }
    }

    private func requestSync() {
        syncRequested = true
        guard !syncing else { return }
        syncing = true
        Task {
            while syncRequested {
                syncRequested = false
                let obsolete = obsoleteDevices
                obsoleteDevices.removeAll()
                for (connection, id) in obsolete {
                    try? await syncDevice(id, on: connection, token: nil)
                }
                await syncCurrentDevice()
            }
            syncing = false
        }
    }

    private func syncCurrentDevice() async {
        guard let connection, let current = registration else { return }
        let desired: ServerState
        if !current.enabled || (permission != nil && !permissionAllowsAlerts) { desired = .removed }
        else if let token { desired = .registered(token) }
        else { return }
        if desired == serverState {
            if case .registered = desired { status = .on }
            return
        }

        do {
            let updatedToken: Data?
            if case let .registered(value) = desired { updatedToken = value }
            else { updatedToken = nil }
            try await syncDevice(current.id, on: connection, token: updatedToken)
            guard registration?.id == current.id else { return }
            serverState = desired
            if desired == .removed, !enabled {
                _ = persist(nil)
            } else if enabled && permissionAllowsAlerts && updatedToken == token && updatedToken != nil {
                status = .on
            }
        } catch {
            if registration?.id == current.id {
                // An interrupted request can still have updated the server.
                serverState = .unknown
                if enabled && permissionAllowsAlerts { status = .retry }
            }
        }
    }

    private func syncDevice(_ id: UUID, on connection: ContentConnection, token: Data?) async throws {
        struct Result: Decodable { let ok: Bool }
        let path = "api/push/devices/" + id.uuidString.lowercased()
        let method = token == nil ? "DELETE" : "PUT"
        let body = token.map { ["token": $0.map { String(format: "%02x", $0) }.joined()] }
        let data = try await ContentAPI(base: connection.base).request(path, method: method, body: body, token: connection.bearer)
        guard try JSONDecoder().decode(Result.self, from: data).ok else { throw AppError.invalidResponse }
    }

    private func persist(_ value: Registration?) -> Bool {
        do {
            try Self.saveRegistration(value)
            registration = value
            if value == nil { serverState = .unknown }
            return true
        } catch {
            status = .retry
            return false
        }
    }

    private static var registrationQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "ContentManager") + ".notifications",
         kSecAttrAccount as String: "ready-drafts"]
    }

    private static func loadRegistration() throws -> Registration? {
        var query = registrationQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw AppError.keychain }
        return try JSONDecoder().decode(Registration.self, from: data)
    }

    private static func saveRegistration(_ value: Registration?) throws {
        let query = registrationQuery
        guard let value else {
            let status = SecItemDelete(query as CFDictionary)
            guard [errSecSuccess, errSecItemNotFound].contains(status) else { throw AppError.keychain }
            return
        }
        let values: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(value),
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(values) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw AppError.keychain }
    }
}
