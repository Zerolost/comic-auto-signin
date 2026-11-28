import Foundation

enum ConsoleFailure: Error, LocalizedError, Equatable {
    case configuration(String)
    case invalidSelection(String)
    case insecureEndpoint
    case unauthorized(String)
    case notFound(String)
    case rateLimited(String)
    case server(status: Int, detail: String)
    case transport(String)
    case ambiguousMessage(String)

    var errorDescription: String? {
        switch self {
        case .configuration(let message): return message
        case .invalidSelection(let message): return message
        case .insecureEndpoint: return "接口返回了不安全的地址，已拒绝连接。"
        case .unauthorized(let message): return message
        case .notFound(let message): return message
        case .rateLimited(let message): return message
        case .server(let status, let detail):
            return detail.isEmpty ? "服务暂时不可用（HTTP \(status)）。" : "服务暂时不可用（HTTP \(status)）：\(detail)"
        case .transport(let message): return message
        case .ambiguousMessage(let message): return message
        }
    }

    var isRetryable: Bool {
        switch self {
        case .transport: return true
        case .server(let status, _): return status == 429 || status >= 500
        default: return false
        }
    }
}

struct FlexInt: Decodable, Hashable {
    let value: Int

    init(_ value: Int) {
        self.value = value
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let integer = try? container.decode(Int.self) {
            value = integer
            return
        }
        if let string = try? container.decode(String.self) {
            value = Int(string.trimmingCharacters(in: .whitespaces)) ?? 0
            return
        }
        if let double = try? container.decode(Double.self) {
            value = Int(double)
            return
        }
        value = 0
    }
}

struct RepoRef: Codable, Hashable {
    var owner: String
    var name: String
    var branch: String
    var directory: String

    static let empty = RepoRef(owner: "", name: "", branch: "main", directory: "")

    var slug: String { owner + "/" + name }
    var isConfigured: Bool { !owner.isEmpty && !name.isEmpty && !branch.isEmpty }
    var normalizedDirectory: String { RepositoryValidator.normalizeDirectory(directory) }
}

enum RepositoryValidator {
    private static let ownerAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_. ")
    private static let branchRejected = CharacterSet(charactersIn: " ~^:?*[\\\u{7F}")

    static func normalizeDirectory(_ raw: String) -> String {
        raw.split(separator: "/", omittingEmptySubsequences: true).map(String.init).filter { $0 != "." }.joined(separator: "/")
    }

    static func validate(owner: String, name: String, branch: String, directory: String) throws -> RepoRef {
        let cleanOwner = owner.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanBranch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDirectory = directory.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanOwner.isEmpty, cleanOwner.count <= 100, cleanOwner.unicodeScalars.allSatisfy({ ownerAllowed.contains($0) }), !cleanOwner.hasPrefix("-"), !cleanOwner.hasPrefix(".") else {
            throw ConsoleFailure.configuration("仓库所有者只能包含字母、数字、点、下划线或连字符。")
        }
        guard !cleanName.isEmpty, cleanName.count <= 100, cleanName.unicodeScalars.allSatisfy({ ownerAllowed.contains($0) }), !cleanName.hasPrefix("-"), !cleanName.hasPrefix("."), cleanName != "." , cleanName != ".." else {
            throw ConsoleFailure.configuration("仓库名称格式不正确。")
        }
        guard !cleanBranch.isEmpty, cleanBranch.count <= 200, cleanBranch.rangeOfCharacter(from: branchRejected) == nil, !cleanBranch.contains(".."), !cleanBranch.hasPrefix("/"), !cleanBranch.hasSuffix("/") else {
            throw ConsoleFailure.configuration("分支名称格式不正确。")
        }
        let components = cleanDirectory.split(separator: "/", omittingEmptySubsequences: true).map(String.init).filter { $0 != "." }
        guard !components.contains("..") else {
            throw ConsoleFailure.configuration("图片目录不能包含上级目录标记。")
        }
        guard components.allSatisfy({ !$0.isEmpty && $0.count <= 100 && !$0.contains("\\") && !$0.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) }) else {
            throw ConsoleFailure.configuration("图片目录格式不正确。")
        }
        let normalized = components.joined(separator: "/")
        guard normalized.utf8.count <= 400 else {
            throw ConsoleFailure.configuration("图片目录过长。")
        }
        return RepoRef(owner: cleanOwner, name: cleanName, branch: cleanBranch, directory: normalized)
    }
}

enum ImageFormat: String, Codable, CaseIterable, Hashable {
    case jpeg
    case png
    case gif
    case webp

    var mimeType: String {
        switch self {
        case .jpeg: return "image/jpeg"
        case .png: return "image/png"
        case .gif: return "image/gif"
        case .webp: return "image/webp"
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .png: return "png"
        case .gif: return "gif"
        case .webp: return "webp"
        }
    }

    var displayName: String {
        switch self {
        case .jpeg: return "JPEG"
        case .png: return "PNG"
        case .gif: return "GIF"
        case .webp: return "WebP"
        }
    }

    static func matching(fileName: String) -> ImageFormat? {
        switch (fileName as NSString).pathExtension.lowercased() {
        case "jpg", "jpeg": return .jpeg
        case "png": return .png
        case "gif": return .gif
        case "webp": return .webp
        default: return nil
        }
    }

    static func sniff(_ data: Data) -> ImageFormat? {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return .png }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { return .jpeg }
        if data.starts(with: Array("GIF8".utf8)) { return .gif }
        if data.count >= 12, data.starts(with: Array("RIFF".utf8)), Array(data[8..<12]) == Array("WEBP".utf8) { return .webp }
        return nil
    }
}

struct RepoImage: Identifiable, Codable, Hashable {
    let path: String
    let name: String
    let sha: String
    let size: Int
    let format: ImageFormat

    var id: String { path + "@" + sha }
    var stem: String { (name as NSString).deletingPathExtension }
    var displaySize: String { ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file) }
}

enum LedgerKey {
    static func make(repository: RepoRef, groupTag: String, image: RepoImage) -> String {
        repository.slug + "@" + repository.branch + "#" + groupTag + ":" + image.path + "@" + image.sha
    }
}

enum DeliveryState: String, Codable, Hashable {
    case sent
    case unconfirmed
}

struct DeliveryRecord: Codable, Hashable {
    let key: String
    let path: String
    let state: DeliveryState
    let at: Date
}

struct LogEntry: Identifiable, Hashable {
    enum Level: String, Hashable {
        case info
        case success
        case warning
        case failure
    }

    let id: UUID
    let at: Date
    let level: Level
    let text: String

    init(level: Level, text: String, at: Date = Date()) {
        self.id = UUID()
        self.at = at
        self.level = level
        self.text = text
    }
}

final class LogRedactor: @unchecked Sendable {
    static let shared = LogRedactor()

    private let lock = NSLock()
    private var secrets: [String] = []

    func register(_ value: String?) {
        guard let value, value.count >= 6 else { return }
        lock.lock()
        if !secrets.contains(value) { secrets.append(value) }
        lock.unlock()
    }

    func clean(_ text: String, limit: Int = 200) -> String {
        lock.lock()
        let known = secrets
        lock.unlock()
        var output = text
        for secret in known {
            output = output.replacingOccurrences(of: secret, with: "••••••")
        }
        output = output.replacingOccurrences(of: #"https?://[^\s，。；）)]+"#, with: "（链接已隐藏）", options: .regularExpression)
        output = output.replacingOccurrences(of: #"qqbot-media://[^\s，。；）)]+"#, with: "（素材引用）", options: .regularExpression)
        output = output.replacingOccurrences(of: "\n", with: " ")
        output = output.replacingOccurrences(of: "\r", with: " ")
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit)) + "…"
    }
}

enum MessageComposer {
    private static let escapable: Set<Character> = ["\\", "`", "*", "_", "{", "}", "[", "]", "(", ")", "#", "+", "-", ".", "!", "|", ">", "~", "<", "&"]

    static func caption(from stem: String) -> String {
        let text = stem.components(separatedBy: .newlines).joined(separator: " ")
        return text.isEmpty ? "图片" : text
    }

    static func escapedLabel(from stem: String) -> String {
        caption(from: stem).map { escapable.contains($0) ? "\\" + String($0) : String($0) }.joined()
    }

    static func imageMessage(stem: String, mediaReference: String) -> String {
        let label = escapedLabel(from: stem)
        return "**" + label + "**\n\n![" + label + "](" + mediaReference + ")"
    }

    static func validate(mediaReference: String) throws -> String {
        guard mediaReference.hasPrefix("qqbot-media://image/"), mediaReference.count <= 512, !mediaReference.contains(" "), !mediaReference.contains("\n") else {
            throw ConsoleFailure.invalidSelection("QQ 未返回可用的素材引用，已停止以免发出空图。")
        }
        return mediaReference
    }
}

enum QQIdentifier {
    static func isValidOpenID(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 128 && value.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-")
        }
    }
}
