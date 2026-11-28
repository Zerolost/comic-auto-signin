import Foundation
import CryptoKit
import Combine

@MainActor
final class SettingsStore: ObservableObject {
    @Published private(set) var repo: RepoRef
    @Published private(set) var appID: String
    @Published private(set) var hasGitHubToken = false
    @Published private(set) var hasAppSecret = false
    @Published private(set) var groupFingerprint: String?

    private let defaults: UserDefaults

    private enum Keys {
        static let repo = "qqbotconsole.repo"
        static let appID = "qqbotconsole.appID"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Keys.repo), let decoded = try? JSONDecoder().decode(RepoRef.self, from: data) {
            repo = decoded
        } else {
            repo = .empty
        }
        appID = defaults.string(forKey: Keys.appID) ?? ""
        refreshSecrets()
    }

    func refreshSecrets() {
        let token = try? Secrets.githubToken()
        let secret = try? Secrets.appSecret(appID: appID)
        hasGitHubToken = (token ?? nil)?.isEmpty == false
        hasAppSecret = (secret ?? nil)?.isEmpty == false
        if let token = token ?? nil { LogRedactor.shared.register(token) }
        if let secret = secret ?? nil { LogRedactor.shared.register(secret) }
        let group = try? Secrets.groupOpenID(appID: appID)
        if let group = group ?? nil, !group.isEmpty {
            groupFingerprint = Secrets.fingerprint(group)
            LogRedactor.shared.register(group)
        } else {
            groupFingerprint = nil
        }
    }

    func saveRepository(owner: String, name: String, branch: String, directory: String) throws {
        let validated = try RepositoryValidator.validate(owner: owner, name: name, branch: branch, directory: directory)
        repo = validated
        if let data = try? JSONEncoder().encode(validated) {
            defaults.set(data, forKey: Keys.repo)
        }
    }

    func saveGitHubToken(_ raw: String) throws {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.count >= 20, token.count <= 255, token.unicodeScalars.allSatisfy({ !CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            throw ConsoleFailure.configuration("GitHub 令牌格式不正确。")
        }
        try Secrets.saveGitHubToken(token)
        LogRedactor.shared.register(token)
        hasGitHubToken = true
    }

    func clearGitHubToken() throws {
        try Secrets.clearGitHubToken()
        hasGitHubToken = false
    }

    func saveAppID(_ raw: String) throws {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count >= 5, value.count <= 32, value.allSatisfy({ $0.isNumber }) else {
            throw ConsoleFailure.configuration("AppID 应该是一串数字。")
        }
        appID = value
        defaults.set(value, forKey: Keys.appID)
        refreshSecrets()
    }

    func saveAppSecret(_ raw: String) throws {
        guard !appID.isEmpty else { throw ConsoleFailure.configuration("请先保存 AppID。") }
        let secret = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard secret.count >= 16, secret.count <= 200, secret.unicodeScalars.allSatisfy({ !CharacterSet.whitespacesAndNewlines.contains($0) }) else {
            throw ConsoleFailure.configuration("AppSecret 格式不正确。")
        }
        try Secrets.saveAppSecret(secret, appID: appID)
        LogRedactor.shared.register(secret)
        hasAppSecret = true
    }

    func clearAppSecret() throws {
        try Secrets.clearAppSecret(appID: appID)
        hasAppSecret = false
    }

    var groupTag: String {
        let group = ((try? Secrets.groupOpenID(appID: appID)) ?? nil) ?? ""
        guard !group.isEmpty else { return "unbound" }
        return SHA256.hash(data: Data((appID + ":" + group).utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    func storeGroupOpenID(_ value: String) throws {
        guard !appID.isEmpty else { throw ConsoleFailure.configuration("请先保存 AppID。") }
        guard Self.isValidOpenID(value) else { throw ConsoleFailure.configuration("QQ 返回的群标识无法识别，请重新配对。") }
        try Secrets.saveGroupOpenID(value, appID: appID)
        LogRedactor.shared.register(value)
        groupFingerprint = Secrets.fingerprint(value)
    }

    func unbindGroup() throws {
        try Secrets.clearGroupOpenID(appID: appID)
        groupFingerprint = nil
    }

    func githubTokenValue() throws -> String {
        (try Secrets.githubToken()) ?? ""
    }

    func appSecretValue() throws -> String {
        guard !appID.isEmpty else { throw ConsoleFailure.configuration("请先在设置中保存 AppID。") }
        guard let secret = try Secrets.appSecret(appID: appID), !secret.isEmpty else {
            throw ConsoleFailure.configuration("请先在设置中保存 AppSecret。")
        }
        return secret
    }

    func qqCredentials() throws -> QQCredentials {
        QQCredentials(appID: appID, secret: try appSecretValue())
    }

    func groupOpenIDValue() throws -> String {
        guard let group = try Secrets.groupOpenID(appID: appID), !group.isEmpty else {
            throw ConsoleFailure.configuration("请先在设置中完成目标群配对。")
        }
        return group
    }

    nonisolated static func isValidOpenID(_ value: String) -> Bool {
        QQIdentifier.isValidOpenID(value)
    }
}

@MainActor
final class DeliveryLedger: ObservableObject {
    @Published private(set) var records: [String: DeliveryRecord] = [:]

    private let fileURL: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let directory = base.appendingPathComponent("QQBotConsole", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("ledger.json")
        load()
    }

    var sentCount: Int { records.values.filter { $0.state == .sent }.count }
    var unconfirmedCount: Int { records.values.filter { $0.state == .unconfirmed }.count }

    func state(for key: String) -> DeliveryState? {
        records[key]?.state
    }

    func setState(_ state: DeliveryState?, image: RepoImage, repository: RepoRef, groupTag: String) {
        let key = LedgerKey.make(repository: repository, groupTag: groupTag, image: image)
        if let state {
            records[key] = DeliveryRecord(key: key, path: image.path, state: state, at: Date())
        } else {
            records[key] = nil
        }
        trim()
        persist()
    }

    func mark(_ image: RepoImage, repository: RepoRef, groupTag: String, state: DeliveryState) {
        let key = LedgerKey.make(repository: repository, groupTag: groupTag, image: image)
        records[key] = DeliveryRecord(key: key, path: image.path, state: state, at: Date())
        trim()
        persist()
    }

    func clear() {
        records = [:]
        persist()
    }

    private func trim() {
        guard records.count > 1_000 else { return }
        let kept = records.values.sorted { $0.at > $1.at }.prefix(800)
        var trimmed: [String: DeliveryRecord] = [:]
        for record in kept { trimmed[record.key] = record }
        records = trimmed
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([String: DeliveryRecord].self, from: data) {
            records = decoded
        }
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(records) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

@MainActor
final class MediaRegistry: ObservableObject {
    struct Entry: Codable, Hashable {
        let id: String
        let createdAt: Date
        var used: Bool
    }

    @Published private(set) var entries: [String: Entry] = [:]

    private let fileURL: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let directory = base.appendingPathComponent("QQBotConsole", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("media.json")
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([String: Entry].self, from: data) {
            entries = decoded
        }
    }

    func record(id: String) {
        guard !id.isEmpty else { return }
        entries[id] = Entry(id: id, createdAt: Date(), used: false)
        persist()
    }

    func markUsed(_ id: String) {
        guard var entry = entries[id] else { return }
        entry.used = true
        entries[id] = entry
        persist()
    }

    func forget(_ id: String) {
        entries[id] = nil
        persist()
    }

    func reclaimable() -> [String] {
        return entries.values
            .filter { $0.used }
            .sorted { $0.createdAt < $1.createdAt }
            .map { $0.id }
    }

    var count: Int { entries.count }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
