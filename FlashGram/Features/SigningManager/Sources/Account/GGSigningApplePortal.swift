import Foundation
import Security

enum GGSigningApplePortalError: Error, Equatable {
    case unauthorized
    case noTeams
    case certificateLimitReached
    case maximumAppIDLimitReached
    case bundleIdentifierUnavailable(String)
    case invalidBundleIdentifier(String)
    case invalidDeviceIdentifier
    case rejected(code: Int, message: String)
    case badResponse
    /// Apple's server answered with an HTTP error instead of a reply.
    case unavailable(status: Int)
    case network

    /// The request was not answered, which says nothing about what it asked for.
    var isUnanswered: Bool {
        switch self {
        case .badResponse, .unavailable, .network: return true
        default: return false
        }
    }
}

struct GGSigningAppleDeveloper: Codable, Equatable, Sendable {
    let email: String
    let personID: String
    let firstName: String
    let lastName: String

    var displayName: String {
        let joined = "\(self.firstName) \(self.lastName)".trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? self.email : joined
    }
}

struct GGSigningAppleTeam: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Equatable, Sendable {
        case free, individual, organization, unknown
    }

    let id: String
    let name: String
    let kind: Kind
}

struct GGSigningAppleDevice: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let udid: String
    let name: String
    let deviceClass: String
}

struct GGSigningAppleAppID: Equatable, Identifiable, Sendable {
    enum FeatureValue: Equatable, Sendable {
        case bool(Bool)
        case string(String)

        var rawValue: Any {
            switch self {
            case let .bool(value): return value
            case let .string(value): return value
            }
        }
    }

    let id: String
    let bundleIdentifier: String
    let name: String
    let enabledFeatures: Set<String>
    let featureValues: [String: FeatureValue]
}

struct GGSigningAppleAppGroup: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let groupIdentifier: String
    let name: String
}

struct GGSigningApplePortalCertificate: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let serialNumber: String
    let machineName: String?
    let expirationDate: Date?
    let derData: Data?
}

struct GGSigningApplePortalProfile: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let uuid: String
    let rawData: Data
    let expirationDate: Date?
}

/// Client for Apple's Xcode Developer Services endpoints (`QH65B2` XML-plist and
/// `v1` JSON:API). Requests fresh one-time anisette headers before every call.
actor GGSigningApplePortal {
    static let featureAppGroups = "APG3427HIY"
    static let featureInterAppAudio = "IAD53UNK2F"

    private static let clientID = "XABBG36SBA"
    private static let protocolVersion = "QH65B2"
    private static let xcodeVersion = "27.0 (27A5218g)"
    private static let qhBaseURL = URL(string: "https://developerservices2.apple.com/services/QH65B2/")!
    private static let v1BaseURL = URL(string: "https://developerservices2.apple.com/services/v1/")!

    private let anisette: GGSigningAnisette
    private let session: URLSession

    init(anisette: GGSigningAnisette, timeout: TimeInterval = 60) {
        self.anisette = anisette
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = max(15, timeout)
        configuration.timeoutIntervalForResource = max(30, timeout * 2)
        self.session = URLSession(configuration: configuration)
    }

    // MARK: - Developer & Teams

    func fetchDeveloper(account: GGSigningAppleAccount,
                        cancellation: GGSigningCancellation) async throws -> GGSigningAppleDeveloper {
        let response = try await self.sendQH(action: "viewDeveloper.action", parameters: [:],
                                             teamID: nil, account: account, cancellation: cancellation)
        guard let dict = response["developer"] as? [String: Any] else {
            throw try Self.portalFailure(from: response)
        }
        let email = (dict["email"] as? String) ?? account.username
        let personID: String
        if let number = dict["personId"] as? NSNumber {
            personID = number.stringValue
        } else if let text = dict["personId"] as? String {
            personID = text
        } else {
            personID = account.dsid
        }
        let first = (dict["dsFirstName"] as? String) ?? (dict["firstName"] as? String) ?? ""
        let last = (dict["dsLastName"] as? String) ?? (dict["lastName"] as? String) ?? ""
        return GGSigningAppleDeveloper(email: email, personID: personID, firstName: first, lastName: last)
    }

    func fetchTeams(account: GGSigningAppleAccount,
                    cancellation: GGSigningCancellation) async throws -> [GGSigningAppleTeam] {
        let response = try await self.sendQH(action: "listTeams.action", parameters: [:],
                                             teamID: nil, account: account, cancellation: cancellation)
        guard let rawTeams = response["teams"] as? [[String: Any]] else {
            throw try Self.portalFailure(from: response)
        }
        let teams = rawTeams.compactMap(Self.parseTeam)
        guard !teams.isEmpty else { throw GGSigningApplePortalError.noTeams }
        return teams
    }

    // MARK: - Devices

    func fetchDevices(teamID: String, account: GGSigningAppleAccount,
                      cancellation: GGSigningCancellation) async throws -> [GGSigningAppleDevice] {
        let response = try await self.sendQH(action: "ios/listDevices.action", parameters: [:],
                                             teamID: teamID, account: account, cancellation: cancellation)
        guard let rawDevices = response["devices"] as? [[String: Any]] else {
            throw try Self.portalFailure(from: response)
        }
        return rawDevices.compactMap(Self.parseDevice)
    }

    func registerDevice(udid: String, name: String, isIPad: Bool = false,
                        teamID: String, account: GGSigningAppleAccount,
                        cancellation: GGSigningCancellation) async throws -> GGSigningAppleDevice {
        var parameters: [String: Any] = [
            "deviceNumber": udid,
            "name": Self.sanitizeName(name, fallback: "iPhone")
        ]
        if isIPad {
            parameters["DTDK_Platform"] = "ios"
        }
        let response = try await self.sendQH(action: "ios/addDevice.action", parameters: parameters,
                                             teamID: teamID, account: account, cancellation: cancellation)
        if let rawDevice = response["device"] as? [String: Any], let parsed = Self.parseDevice(rawDevice) {
            return parsed
        }
        if let code = Self.integer(response["resultCode"]), code == 35 {
            let message = ((response["userString"] as? String) ?? (response["resultString"] as? String) ?? "").lowercased()
            if message.contains("already exists") {
                let existing = try await self.fetchDevices(teamID: teamID, account: account, cancellation: cancellation)
                if let match = existing.first(where: { $0.udid.caseInsensitiveCompare(udid) == .orderedSame }) {
                    return match
                }
            }
            throw GGSigningApplePortalError.invalidDeviceIdentifier
        }
        throw try Self.portalFailure(from: response)
    }

    // MARK: - Certificates

    func fetchDevelopmentCertificates(teamID: String, account: GGSigningAppleAccount,
                                      cancellation: GGSigningCancellation) async throws -> [GGSigningApplePortalCertificate] {
        let response = try await self.sendServices(path: "certificates", method: "GET",
                                                   queryParameters: ["filter[certificateType]": "IOS_DEVELOPMENT"],
                                                   teamID: teamID, account: account, cancellation: cancellation)
        guard let array = response["data"] as? [[String: Any]] else {
            throw try Self.portalFailure(from: response)
        }
        return array.compactMap(Self.parseCertificate)
    }

    func submitDevelopmentCSR(_ csrPEM: String, machineName: String,
                              teamID: String, account: GGSigningAppleAccount,
                              cancellation: GGSigningCancellation) async throws -> GGSigningApplePortalCertificate {
        let parameters: [String: Any] = [
            "csrContent": csrPEM,
            "machineId": UUID().uuidString.uppercased(),
            "machineName": Self.sanitizeName(machineName, fallback: "FlashGram")
        ]
        let response = try await self.sendQH(action: "ios/submitDevelopmentCSR.action", parameters: parameters,
                                             teamID: teamID, account: account, cancellation: cancellation)
        guard let certRequest = response["certRequest"] as? [String: Any] else {
            if let code = Self.integer(response["resultCode"]), code == 7460 || code == 7461 {
                throw GGSigningApplePortalError.certificateLimitReached
            }
            throw try Self.portalFailure(from: response)
        }
        if let parsed = Self.parseCertificate(certRequest) {
            return parsed
        }
        return GGSigningApplePortalCertificate(
            id: (certRequest["certRequestId"] as? String) ?? "",
            name: (certRequest["name"] as? String) ?? machineName,
            serialNumber: (certRequest["serialNum"] as? String) ?? "",
            machineName: certRequest["machineName"] as? String,
            expirationDate: Self.parseDate(certRequest["expirationDate"] ?? certRequest["dateExpire"]),
            derData: nil
        )
    }

    func revokeCertificate(id certificateID: String, teamID: String, account: GGSigningAppleAccount,
                           cancellation: GGSigningCancellation) async throws {
        guard !certificateID.isEmpty else { return }
        do {
            _ = try await self.sendServices(path: "certificates/\(certificateID)", method: "DELETE",
                                            queryParameters: [:], teamID: teamID, account: account,
                                            cancellation: cancellation)
        } catch let GGSigningApplePortalError.rejected(code, _) where code == 404 || code == 7252 {
            return
        }
    }

    // MARK: - App IDs & Capabilities

    func fetchAppIDs(teamID: String, account: GGSigningAppleAccount,
                     cancellation: GGSigningCancellation) async throws -> [GGSigningAppleAppID] {
        let response = try await self.sendQH(action: "ios/listAppIds.action", parameters: [:],
                                             teamID: teamID, account: account, cancellation: cancellation)
        guard let rawAppIDs = response["appIds"] as? [[String: Any]] else {
            throw try Self.portalFailure(from: response)
        }
        return rawAppIDs.compactMap(Self.parseAppID)
    }

    func addAppID(bundleIdentifier: String, name: String,
                  teamID: String, account: GGSigningAppleAccount,
                  cancellation: GGSigningCancellation) async throws -> GGSigningAppleAppID {
        let parameters: [String: Any] = [
            "identifier": bundleIdentifier,
            "name": Self.sanitizeName(name, fallback: "App")
        ]
        let response = try await self.sendQH(action: "ios/addAppId.action", parameters: parameters,
                                             teamID: teamID, account: account, cancellation: cancellation)
        guard let raw = response["appId"] as? [String: Any], let parsed = Self.parseAppID(raw) else {
            if let code = Self.integer(response["resultCode"]) {
                switch code {
                case 9120: throw GGSigningApplePortalError.maximumAppIDLimitReached
                case 9400, 9401: throw GGSigningApplePortalError.bundleIdentifierUnavailable(bundleIdentifier)
                case 9412: throw GGSigningApplePortalError.invalidBundleIdentifier(bundleIdentifier)
                default: break
                }
            }
            throw try Self.portalFailure(from: response)
        }
        return parsed
    }

    func updateAppIDFeatures(appID: GGSigningAppleAppID, features: [String: Bool],
                             teamID: String, account: GGSigningAppleAccount,
                             cancellation: GGSigningCancellation) async throws -> GGSigningAppleAppID {
        var parameters: [String: Any] = ["appIdId": appID.id]
        for (key, value) in appID.featureValues {
            parameters[key] = value.rawValue
        }
        for (key, value) in features {
            parameters[key] = value
        }
        let response = try await self.sendQH(action: "ios/updateAppId.action", parameters: parameters,
                                             teamID: teamID, account: account, cancellation: cancellation)
        guard let raw = response["appId"] as? [String: Any], let parsed = Self.parseAppID(raw) else {
            throw try Self.portalFailure(from: response)
        }
        return parsed
    }

    // MARK: - App Groups

    func fetchAppGroups(teamID: String, account: GGSigningAppleAccount,
                        cancellation: GGSigningCancellation) async throws -> [GGSigningAppleAppGroup] {
        let response = try await self.sendQH(action: "ios/listApplicationGroups.action", parameters: [:],
                                             teamID: teamID, account: account, cancellation: cancellation)
        guard let rawGroups = response["applicationGroupList"] as? [[String: Any]] else {
            throw try Self.portalFailure(from: response)
        }
        return rawGroups.compactMap(Self.parseAppGroup)
    }

    func addAppGroup(groupIdentifier: String, name: String,
                     teamID: String, account: GGSigningAppleAccount,
                     cancellation: GGSigningCancellation) async throws -> GGSigningAppleAppGroup {
        let parameters: [String: Any] = [
            "identifier": groupIdentifier,
            "name": Self.sanitizeName(name, fallback: "FlashGram Group")
        ]
        let response = try await self.sendQH(action: "ios/addApplicationGroup.action", parameters: parameters,
                                             teamID: teamID, account: account, cancellation: cancellation)
        guard let raw = response["applicationGroup"] as? [String: Any], let parsed = Self.parseAppGroup(raw) else {
            throw try Self.portalFailure(from: response)
        }
        return parsed
    }

    func assignAppGroups(_ groupPortalIDs: [String], toAppID appID: String,
                         teamID: String, account: GGSigningAppleAccount,
                         cancellation: GGSigningCancellation) async throws {
        guard !groupPortalIDs.isEmpty else { return }
        let parameters: [String: Any] = [
            "appIdId": appID,
            "applicationGroups": groupPortalIDs
        ]
        let response = try await self.sendQH(action: "ios/assignApplicationGroupToAppId.action", parameters: parameters,
                                             teamID: teamID, account: account, cancellation: cancellation)
        if let code = Self.integer(response["resultCode"]), code == 0 {
            return
        }
        throw try Self.portalFailure(from: response)
    }

    // MARK: - Provisioning Profiles

    func downloadTeamProvisioningProfile(appID: String, teamID: String, account: GGSigningAppleAccount,
                                         cancellation: GGSigningCancellation) async throws -> GGSigningApplePortalProfile {
        let parameters: [String: Any] = [
            "appIdId": appID,
            "DTDK_Platform": "ios"
        ]
        let response = try await self.sendQH(action: "ios/downloadTeamProvisioningProfile.action", parameters: parameters,
                                             teamID: teamID, account: account, cancellation: cancellation)
        guard let raw = response["provisioningProfile"] as? [String: Any],
              let encoded = raw["encodedProfile"] as? Data, !encoded.isEmpty else {
            throw try Self.portalFailure(from: response)
        }
        return GGSigningApplePortalProfile(
            id: (raw["provisioningProfileId"] as? String) ?? "",
            name: (raw["name"] as? String) ?? (raw["Name"] as? String) ?? "",
            uuid: (raw["UUID"] as? String) ?? "",
            rawData: encoded,
            expirationDate: raw["dateExpire"] as? Date
        )
    }

    func deleteProvisioningProfile(id profileID: String, teamID: String, account: GGSigningAppleAccount,
                                   cancellation: GGSigningCancellation) async throws {
        guard !profileID.isEmpty else { return }
        let parameters: [String: Any] = [
            "provisioningProfileId": profileID,
            "teamId": teamID
        ]
        let response = try await self.sendQH(action: "ios/deleteProvisioningProfile.action", parameters: parameters,
                                             teamID: teamID, account: account, cancellation: cancellation)
        if let code = Self.integer(response["resultCode"]), code == 0 || code == 8101 {
            return
        }
        throw try Self.portalFailure(from: response)
    }

    // MARK: - Transport

    private func sendQH(action: String, parameters additional: [String: Any],
                        teamID: String?, account: GGSigningAppleAccount,
                        cancellation: GGSigningCancellation) async throws -> [String: Any] {
        try cancellation.check()
        let anisetteData = try await self.anisette.headers(cancellation: cancellation)
        var payload: [String: Any] = [
            "clientId": Self.clientID,
            "protocolVersion": Self.protocolVersion,
            "requestId": UUID().uuidString.uppercased()
        ]
        if let teamID, !teamID.isEmpty {
            payload["teamId"] = teamID
        }
        for (key, value) in additional {
            payload[key] = value
        }
        guard let bodyData = try? PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0),
              let url = URL(string: "\(Self.qhBaseURL.absoluteString)\(action)?clientId=\(Self.clientID)") else {
            throw GGSigningApplePortalError.badResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
        request.setValue("text/x-xml-plist", forHTTPHeaderField: "Accept")
        Self.applyPortalHeaders(to: &request, account: account, anisetteData: anisetteData)

        let safeToRetry = action == "viewDeveloper.action" || action == "listTeams.action" || action.hasPrefix("ios/list")
            || action == "ios/downloadTeamProvisioningProfile.action"
        let (data, http) = try await self.perform(request, account: account, cancellation: cancellation, safeToRetry: safeToRetry)
        if http.statusCode == 401 || http.statusCode == 403 {
            throw GGSigningApplePortalError.unauthorized
        }
        guard (200..<300).contains(http.statusCode) else {
            throw GGSigningApplePortalError.unavailable(status: http.statusCode)
        }
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw GGSigningApplePortalError.badResponse
        }
        if let code = Self.integer(plist["resultCode"]), code == 1100 {
            throw GGSigningApplePortalError.unauthorized
        }
        return plist
    }

    private func sendServices(path: String, method: String, queryParameters: [String: String],
                              teamID: String, account: GGSigningAppleAccount,
                              cancellation: GGSigningCancellation) async throws -> [String: Any] {
        try cancellation.check()
        let anisetteData = try await self.anisette.headers(cancellation: cancellation)
        guard let url = URL(string: path, relativeTo: Self.v1BaseURL)?.absoluteURL else {
            throw GGSigningApplePortalError.badResponse
        }

        var components = URLComponents()
        var items = [URLQueryItem(name: "teamId", value: teamID)]
        for key in queryParameters.keys.sorted() {
            items.append(URLQueryItem(name: key, value: queryParameters[key]))
        }
        components.queryItems = items
        let bodyDict = ["urlEncodedQueryParams": components.query ?? ""]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyDict, options: []) else {
            throw GGSigningApplePortalError.badResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue("application/vnd.api+json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/vnd.api+json", forHTTPHeaderField: "Accept")
        request.setValue(method, forHTTPHeaderField: "X-HTTP-Method-Override")
        Self.applyPortalHeaders(to: &request, account: account, anisetteData: anisetteData)

        let (data, http) = try await self.perform(request, account: account, cancellation: cancellation, safeToRetry: method == "GET")
        if http.statusCode == 401 || http.statusCode == 403 {
            throw GGSigningApplePortalError.unauthorized
        }
        guard (200..<300).contains(http.statusCode) else {
            if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let errors = json["errors"] as? [[String: Any]],
               let first = errors.first {
                let status = Self.integer(first["status"]) ?? http.statusCode
                if status == 401 || status == 403 { throw GGSigningApplePortalError.unauthorized }
                let detail = Self.sanitize((first["detail"] as? String) ?? (first["title"] as? String) ?? "")
                throw GGSigningApplePortalError.rejected(code: status, message: detail)
            }
            throw GGSigningApplePortalError.unavailable(status: http.statusCode)
        }
        if data.isEmpty { return [:] }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw GGSigningApplePortalError.badResponse
        }
        return json
    }

    private func perform(_ initialRequest: URLRequest, account: GGSigningAppleAccount,
                         cancellation: GGSigningCancellation, safeToRetry: Bool) async throws -> (Data, HTTPURLResponse) {
        var request = initialRequest
        for attempt in 0..<3 {
            try cancellation.check()
            let mayRetry = safeToRetry && attempt < 2
            do {
                let (data, response) = try await self.session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw GGSigningApplePortalError.network }
                if !mayRetry || (http.statusCode != 429 && !(500...599).contains(http.statusCode)) {
                    return (data, http)
                }
            } catch let error as URLError where error.code == .cancelled {
                throw GGSigningError.cancelled
            } catch {
                try cancellation.check()
                guard mayRetry else { throw GGSigningApplePortalError.network }
            }
            try await Task.sleep(nanoseconds: UInt64(attempt + 1) * 1_000_000_000)
            let headers = try await self.anisette.headers(cancellation: cancellation)
            Self.applyPortalHeaders(to: &request, account: account, anisetteData: headers)
        }
        throw GGSigningApplePortalError.network
    }

    private static func applyPortalHeaders(to request: inout URLRequest,
                                           account: GGSigningAppleAccount,
                                           anisetteData: GGSigningAnisetteData) {
        request.setValue("Xcode", forHTTPHeaderField: "User-Agent")
        request.setValue("en-us", forHTTPHeaderField: "Accept-Language")
        request.setValue(GGSigningAppleGSAClient.appTokenApp, forHTTPHeaderField: "X-Apple-App-Info")
        request.setValue(Self.xcodeVersion, forHTTPHeaderField: "X-Xcode-Version")
        request.setValue(account.dsid, forHTTPHeaderField: "X-Apple-I-Identity-Id")
        request.setValue(account.authToken, forHTTPHeaderField: "X-Apple-GS-Token")
        for (key, value) in anisetteData.headerFields {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.setValue(GGSigningAnisetteData.currentLocale, forHTTPHeaderField: "X-Apple-I-Locale")
    }

    // MARK: - Parsers

    private static func parseTeam(_ dict: [String: Any]) -> GGSigningAppleTeam? {
        guard let id = dict["teamId"] as? String, !id.isEmpty,
              let name = dict["name"] as? String else { return nil }
        let rawType = dict["type"] as? String ?? ""
        let kind: GGSigningAppleTeam.Kind
        if rawType == "Company/Organization" {
            kind = .organization
        } else if rawType == "Individual" {
            if let memberships = dict["memberships"] as? [[String: Any]],
               memberships.count == 1,
               let membershipName = memberships.first?["name"] as? String,
               membershipName.lowercased().contains("free") {
                kind = .free
            } else {
                kind = .individual
            }
        } else {
            kind = .unknown
        }
        return GGSigningAppleTeam(id: id, name: name, kind: kind)
    }

    private static func parseDevice(_ dict: [String: Any]) -> GGSigningAppleDevice? {
        guard let udid = dict["deviceNumber"] as? String, !udid.isEmpty else { return nil }
        let id = (dict["deviceId"] as? String) ?? udid
        let name = (dict["name"] as? String) ?? "iPhone"
        let deviceClass = (dict["deviceClass"] as? String) ?? "iphone"
        return GGSigningAppleDevice(id: id, udid: udid, name: name, deviceClass: deviceClass)
    }

    private static func parseAppID(_ dict: [String: Any]) -> GGSigningAppleAppID? {
        guard let id = dict["appIdId"] as? String, !id.isEmpty,
              let bundleIdentifier = dict["identifier"] as? String, !bundleIdentifier.isEmpty else { return nil }
        let name = (dict["name"] as? String) ?? bundleIdentifier
        let enabled = Set((dict["enabledFeatures"] as? [String]) ?? [])
        let rawFeatures = (dict["features"] as? [String: Any]) ?? [:]
        var featureValues: [String: GGSigningAppleAppID.FeatureValue] = [:]
        for key in enabled {
            if let bool = rawFeatures[key] as? Bool {
                featureValues[key] = .bool(bool)
            } else if let number = rawFeatures[key] as? NSNumber {
                featureValues[key] = .bool(number.boolValue)
            } else if let string = rawFeatures[key] as? String {
                featureValues[key] = .string(string)
            }
        }
        return GGSigningAppleAppID(id: id, bundleIdentifier: bundleIdentifier, name: name,
                                   enabledFeatures: enabled, featureValues: featureValues)
    }

    private static func parseAppGroup(_ dict: [String: Any]) -> GGSigningAppleAppGroup? {
        guard let id = dict["applicationGroup"] as? String, !id.isEmpty,
              let groupIdentifier = dict["identifier"] as? String, !groupIdentifier.isEmpty else { return nil }
        let name = (dict["name"] as? String) ?? groupIdentifier
        return GGSigningAppleAppGroup(id: id, groupIdentifier: groupIdentifier, name: name)
    }

    private static func parseCertificate(_ dict: [String: Any]) -> GGSigningApplePortalCertificate? {
        let attributes = (dict["attributes"] as? [String: Any]) ?? dict
        let id = (dict["id"] as? String)
            ?? (attributes["certificateId"] as? String)
            ?? (attributes["certRequestId"] as? String)
            ?? ""
        let name = (attributes["name"] as? String) ?? (attributes["displayName"] as? String) ?? ""
        let serial = (attributes["serialNumber"] as? String) ?? (attributes["serialNum"] as? String) ?? ""
        let machineName = attributes["machineName"] as? String
        let expirationDate = Self.parseDate(attributes["expirationDate"] ?? attributes["dateExpire"])
        let derData = Self.extractDERCertificate(from: attributes)
        if id.isEmpty && serial.isEmpty && derData == nil {
            return nil
        }
        return GGSigningApplePortalCertificate(id: id, name: name, serialNumber: serial,
                                               machineName: machineName, expirationDate: expirationDate,
                                               derData: derData)
    }

    private static func parseDate(_ raw: Any?) -> Date? {
        if let date = raw as? Date { return date }
        guard let text = raw as? String, !text.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let parsed = fractional.date(from: text) { return parsed }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }

    private static func extractDERCertificate(from attributes: [String: Any]) -> Data? {
        let candidates: [Data?] = [
            attributes["certContent"] as? Data,
            (attributes["certContent"] as? String).flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) },
            (attributes["certificateContent"] as? String).flatMap { Data(base64Encoded: $0, options: .ignoreUnknownCharacters) }
        ]
        for candidate in candidates {
            guard let raw = candidate, !raw.isEmpty else { continue }
            if let text = String(data: raw, encoding: .utf8), text.contains("-----BEGIN CERTIFICATE-----") {
                let body = text
                    .components(separatedBy: .newlines)
                    .filter { !$0.hasPrefix("-----") }
                    .joined()
                if let der = Data(base64Encoded: body, options: .ignoreUnknownCharacters),
                   SecCertificateCreateWithData(nil, der as CFData) != nil {
                    return der
                }
            }
            if SecCertificateCreateWithData(nil, raw as CFData) != nil {
                return raw
            }
        }
        return nil
    }

    private static func portalFailure(from response: [String: Any]) throws -> GGSigningApplePortalError {
        if let code = Self.integer(response["resultCode"]) {
            if code == 1100 { return .unauthorized }
            let rawMessage = (response["userString"] as? String) ?? (response["resultString"] as? String) ?? ""
            return .rejected(code: code, message: Self.sanitize(rawMessage))
        }
        if let message = response["error"] as? String {
            return .rejected(code: 0, message: Self.sanitize(message))
        }
        return .badResponse
    }

    private static func integer(_ value: Any?) -> Int? {
        if let int = value as? Int { return int }
        if let number = value as? NSNumber { return number.intValue }
        if let text = value as? String { return Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }

    static func sanitizeName(_ raw: String, fallback: String) -> String {
        let folded = raw.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        let allowed = CharacterSet.alphanumerics.union(.whitespaces)
        let filtered = String(folded.unicodeScalars.filter { allowed.contains($0) })
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let result = String(filtered.prefix(64))
        return result.isEmpty ? fallback : result
    }

    private static func sanitize(_ message: String) -> String {
        let cleaned = message.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return String(cleaned.prefix(180))
    }
}
