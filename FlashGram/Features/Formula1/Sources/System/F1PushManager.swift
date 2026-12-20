import Foundation
import UIKit
import Security
import GGFormula1Core

@MainActor
final class F1PushManager {
    static let shared = F1PushManager()
    private struct Registration: Codable {
        let account: Int64
        let id: UUID
        let sessionID: String
        let sessionKey: Int
        let gateway: String
        let delay: Int
    }

    private var token: Data?
    private let storeKey = "FlashGram.Formula1.PushRegistrations"
    private var registrations: [String: Registration] {
        get {
            guard let data = UserDefaults.standard.data(forKey: storeKey) else { return [:] }
            return (try? JSONDecoder().decode([String: Registration].self, from: data)) ?? [:]
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: storeKey) }
        }
    }

    private func key(account: Int64, session: String) -> String { "\(account):\(session)" }
    private func query(account: Int64) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "FlashGram.Formula1.Push", kSecAttrAccount as String: String(account)]
    }

    func secret(account: Int64) -> String {
        var query = query(account: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    @discardableResult func saveSecret(_ secret: String, account: Int64) -> Bool {
        let query = query(account: account)
        if secret.isEmpty { return SecItemDelete(query as CFDictionary) == errSecSuccess }
        let data = Data(secret.utf8)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }

    func receivedToken(_ token: Data) {
        guard self.token != token else { return }
        self.token = token
        let active = Array(registrations.values)
        Task {
            for registration in active {
                _ = await send(registration, enabled: true)
            }
        }
    }

    func isRegistered(account: Int64, session: String) -> Bool { registrations[key(account: account, session: session)] != nil }

    func toggle(account: Int64, session: F1Session, gateway: String, delay: Int) async -> Bool {
        let key = key(account: account, session: session.id)
        if let existing = registrations[key] {
            guard await send(existing, enabled: false) else { return false }
            registrations.removeValue(forKey: key)
            return true
        }
        guard !secret(account: account).isEmpty, let sessionKey = session.openF1Key, F1HTTP.validURL(gateway) != nil,
              await F1Reminders.authorize() else { return false }
        if token == nil {
            UIApplication.shared.registerForRemoteNotifications()
            for _ in 0..<12 {
                if token != nil { break }
                try? await Task.sleep(nanoseconds: 500_000_000)
                if Task.isCancelled { return false }
            }
        }
        guard token != nil else { return false }
        let registration = Registration(account: account, id: UUID(), sessionID: session.id, sessionKey: sessionKey, gateway: gateway, delay: min(120,max(0,delay)))
        guard await send(registration, enabled: true) else { return false }
        registrations[key] = registration
        return true
    }

    private func send(_ registration: Registration, enabled: Bool) async -> Bool {
        let secret = secret(account: registration.account)
        guard !secret.isEmpty, let base = F1HTTP.validURL(registration.gateway) else { return false }
        let tokenString = token?.map { String(format: "%02x", $0) }.joined() ?? ""
        guard !enabled || !tokenString.isEmpty else { return false }
        let payload: [String: Any] = ["id": registration.id.uuidString, "enabled": enabled,
                                      "sessionID": registration.sessionID, "sessionKey": registration.sessionKey,
                                      "delay": registration.delay, "token": tokenString]
        guard let bytes = try? JSONSerialization.data(withJSONObject: payload) else { return false }
        do {
            _ = try await F1HTTP.post(base.appendingPathComponent("v1/f1/push/register"), body: bytes, authorization: secret)
            return true
        } catch { return false }
    }

    func remove(account: Int64) async {
        let active = registrations.filter { $0.value.account == account }
        for (key, registration) in active {
            _ = await send(registration, enabled: false)
            registrations.removeValue(forKey: key)
        }
        _ = saveSecret("", account: account)
    }
}
