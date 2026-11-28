import Foundation
import CryptoKit

struct RepoEntry: Decodable, Hashable {
    let name: String
    let path: String
    let sha: String
    let type: String
    let size: FlexInt?
    let downloadURL: String?

    enum CodingKeys: String, CodingKey {
        case name
        case path
        case sha
        case type
        case size
        case downloadURL = "download_url"
    }
}

struct RepositoryInfo: Decodable {
    let fullName: String
    let isPrivate: Bool
    let defaultBranch: String

    enum CodingKeys: String, CodingKey {
        case fullName = "full_name"
        case isPrivate = "private"
        case defaultBranch = "default_branch"
    }
}

struct BrowsedDirectory {
    let folders: [RepoEntry]
    let images: [RepoImage]
    let truncated: Bool
}

struct RepositorySummary {
    let fullName: String
    let isPrivate: Bool
    let defaultBranch: String
    let imageCount: Int
    let folderCount: Int
}

struct GitHubClient: Sendable {
    let repository: RepoRef
    let token: String

    static let maximumFileBytes = 10 * 1024 * 1024
    static let thumbnailBytes = 6 * 1024 * 1024

    private static let pathComponentAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~!$&'()*+,;=:@")
        return set
    }()

    private static let queryValueAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    private static func escapeComponent(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: pathComponentAllowed) ?? ""
    }

    private static func escapePath(_ value: String) -> String {
        value.split(separator: "/", omittingEmptySubsequences: true).map { escapeComponent(String($0)) }.joined(separator: "/")
    }

    static func isTrustedWebURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), url.user == nil, url.password == nil else {
            return false
        }
        return host == "github.com" || host == "api.github.com" || host == "raw.githubusercontent.com" || host == "githubusercontent.com" || host.hasSuffix(".github.com") || host.hasSuffix(".githubusercontent.com")
    }

    private func authorizedRequest(_ url: URL, accept: String = "application/vnd.github+json") -> URLRequest {
        var request = URLRequest(url: url)
        if !token.isEmpty {
            request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        }
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("QQBotConsole", forHTTPHeaderField: "User-Agent")
        return request
    }

    private func contentsURL(path: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        let base = "/repos/" + Self.escapeComponent(repository.owner) + "/" + Self.escapeComponent(repository.name) + "/contents"
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        components.percentEncodedPath = trimmed.isEmpty ? base : base + "/" + Self.escapePath(trimmed)
        let branch = repository.branch.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowed) ?? ""
        components.percentEncodedQuery = "ref=" + branch
        return components.url
    }

    private func commitURL() -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        let branch = repository.branch.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowed) ?? ""
        components.percentEncodedPath = "/repos/" + Self.escapeComponent(repository.owner) + "/" + Self.escapeComponent(repository.name) + "/commits/" + branch
        return components.url
    }

    private func rawURL(commit: String, path: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "raw.githubusercontent.com"
        components.percentEncodedPath = "/" + Self.escapeComponent(repository.owner) + "/" + Self.escapeComponent(repository.name) + "/" + commit + "/" + Self.escapePath(path)
        return components.url
    }

    static func gitBlobSHA1(_ data: Data) -> String {
        var payload = Data("blob \(data.count)".utf8)
        payload.append(0)
        payload.append(data)
        return Insecure.SHA1.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    }

    func commitSHA() async -> String? {
        if let cached = await CommitCache.shared.value(slug: repository.slug, branch: repository.branch) { return cached }
        guard let url = commitURL() else { return nil }
        guard let result = try? await HTTPClient.shared.send(authorizedRequest(url), maxBytes: 1_000_000), result.isSuccess else { return nil }
        struct CommitPayload: Decodable { let sha: String }
        guard let payload = try? JSONDecoder().decode(CommitPayload.self, from: result.data), !payload.sha.isEmpty else { return nil }
        await CommitCache.shared.store(slug: repository.slug, branch: repository.branch, sha: payload.sha)
        return payload.sha
    }

    private func rawData(for image: RepoImage, maximumBytes: Int) async throws -> Data {
        guard token.isEmpty else { throw ConsoleFailure.configuration("此路径仅用于匿名访问。") }
        guard let commit = await commitSHA(), let url = rawURL(commit: commit, path: image.path) else {
            throw ConsoleFailure.transport("无法定位公开仓库的文件地址。")
        }
        var request = URLRequest(url: url)
        request.setValue("QQBotConsole", forHTTPHeaderField: "User-Agent")
        let result = try await HTTPClient.shared.send(request, maxBytes: maximumBytes + 65_536)
        try Self.check(result)
        guard result.data.count <= maximumBytes, !result.data.isEmpty else {
            throw ConsoleFailure.invalidSelection("图片内容为空或超过允许的大小：" + image.name)
        }
        if image.sha.count == 40, Self.gitBlobSHA1(result.data) != image.sha {
            throw ConsoleFailure.invalidSelection("图片内容与仓库记录不一致，已跳过：" + image.name)
        }
        return result.data
    }

    private func blobURL(sha: String) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.percentEncodedPath = "/repos/" + Self.escapeComponent(repository.owner) + "/" + Self.escapeComponent(repository.name) + "/git/blobs/" + sha
        return components.url
    }

    private func repositoryInfoURL() -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.percentEncodedPath = "/repos/" + Self.escapeComponent(repository.owner) + "/" + Self.escapeComponent(repository.name)
        return components.url
    }

    static func check(_ result: HTTPResult) throws {
        guard !result.isSuccess else { return }
        switch result.status {
        case 401:
            throw ConsoleFailure.unauthorized("GitHub 令牌无效或已过期。")
        case 403:
            throw ConsoleFailure.rateLimited("GitHub 拒绝了请求：令牌权限不足或已达到 API 限额。")
        case 404:
            throw ConsoleFailure.notFound("仓库、分支或目录不存在，或当前令牌无权访问。")
        case 409:
            throw ConsoleFailure.notFound("该仓库为空。")
        default:
            throw ConsoleFailure.server(status: result.status, detail: Payload.detail(result.data))
        }
    }

    func info() async throws -> RepositoryInfo {
        guard let url = repositoryInfoURL() else { throw ConsoleFailure.configuration("无法构建 GitHub 请求地址。") }
        let result = try await HTTPClient.shared.send(authorizedRequest(url), maxBytes: 1_000_000)
        try Self.check(result)
        return try Payload.decode(RepositoryInfo.self, from: result.data)
    }

    func entries(at path: String) async throws -> [RepoEntry] {
        guard let url = contentsURL(path: path) else { throw ConsoleFailure.configuration("无法构建 GitHub 请求地址。") }
        let result = try await HTTPClient.shared.send(authorizedRequest(url), maxBytes: 4_000_000)
        try Self.check(result)
        do {
            return try JSONDecoder().decode([RepoEntry].self, from: result.data)
        } catch {
            throw ConsoleFailure.notFound("该路径不是目录，或 GitHub 返回了无法识别的列表。")
        }
    }

    func browse(_ path: String) async throws -> BrowsedDirectory {
        let entries = try await entries(at: path)
        var folders: [RepoEntry] = []
        var images: [RepoImage] = []
        for entry in entries {
            if entry.type == "dir" {
                folders.append(entry)
                continue
            }
            guard entry.type == "file", let format = ImageFormat.matching(fileName: entry.name) else { continue }
            images.append(RepoImage(path: entry.path, name: entry.name, sha: entry.sha, size: entry.size?.value ?? 0, format: format))
        }
        folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        images.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return BrowsedDirectory(folders: folders, images: images, truncated: entries.count >= 1_000)
    }

    func verify() async throws -> RepositorySummary {
        let info = try await info()
        let browsed = try await browse(repository.normalizedDirectory)
        return RepositorySummary(fullName: info.fullName, isPrivate: info.isPrivate, defaultBranch: info.defaultBranch, imageCount: browsed.images.count, folderCount: browsed.folders.count)
    }

    func data(for image: RepoImage, maximumBytes: Int = GitHubClient.maximumFileBytes) async throws -> Data {
        guard image.sha.range(of: #"^[0-9a-f]{40,64}$"#, options: .regularExpression) != nil else {
            throw ConsoleFailure.invalidSelection("图片指纹异常，已跳过：" + image.name)
        }
        guard image.size > 0, image.size <= GitHubClient.maximumFileBytes else {
            throw ConsoleFailure.invalidSelection("图片大小必须大于 0 且不超过 10 MB：" + image.name)
        }
        if token.isEmpty {
            return try await rawData(for: image, maximumBytes: maximumBytes)
        }
        guard let url = blobURL(sha: image.sha) else { throw ConsoleFailure.configuration("无法构建 GitHub 图片地址。") }
        var request = authorizedRequest(url, accept: "application/vnd.github.raw")
        var result = try await HTTPClient.shared.send(request, maxBytes: maximumBytes + 65_536)
        if (300..<400).contains(result.status), let location = result.header("Location"), let redirect = URL(string: location), Self.isTrustedWebURL(redirect) {
            var follow = URLRequest(url: redirect)
            follow.setValue("application/vnd.github.raw", forHTTPHeaderField: "Accept")
            follow.setValue("QQBotConsole", forHTTPHeaderField: "User-Agent")
            request = follow
            result = try await HTTPClient.shared.send(request, maxBytes: maximumBytes + 65_536)
        }
        try Self.check(result)
        guard result.data.count <= maximumBytes else {
            throw ConsoleFailure.invalidSelection("图片超过允许的大小：" + image.name)
        }
        guard result.data.count == image.size, !result.data.isEmpty, image.sha.count != 40 || Self.gitBlobSHA1(result.data) == image.sha else {
            throw ConsoleFailure.invalidSelection("图片内容与所选仓库版本不一致：" + image.name)
        }
        return result.data
    }

    func download(_ image: RepoImage, to destination: URL) async throws -> Int {
        let data = try await data(for: image)
        try data.write(to: destination, options: .atomic)
        return data.count
    }
}

actor CommitCache {
    static let shared = CommitCache()
    private var entries: [String: (sha: String, at: Date)] = [:]

    func value(slug: String, branch: String) -> String? {
        guard let entry = entries[slug + "@" + branch], Date().timeIntervalSince(entry.at) < 600 else { return nil }
        return entry.sha
    }

    func store(slug: String, branch: String, sha: String) {
        entries[slug + "@" + branch] = (sha, Date())
    }
}
