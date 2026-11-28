import Foundation
import Combine
import Security

struct QQCredentials: Sendable, Equatable {
    let appID: String
    let secret: String
}

struct QQTokenResponse: Decodable {
    let accessToken: String
    let expiresIn: FlexInt?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case expiresIn = "expires_in"
    }
}

struct MediaUploadTicket: Decodable {
    let uploadID: String
    let presignedURL: String
    let expiresIn: FlexInt?

    enum CodingKeys: String, CodingKey {
        case uploadID = "upload_id"
        case presignedURL = "presigned_url"
        case expiresIn = "expires_in"
    }
}

struct MediaCompletion: Decodable {
    let url: String
    let imageID: String?

    enum CodingKeys: String, CodingKey {
        case url
        case imageID = "image_id"
    }
}

struct UploadedMedia: Sendable {
    let reference: String
    let identifier: String?
    let etag: String?
}

struct MediaLibraryItem: Decodable {
    let imageID: String

    enum CodingKeys: String, CodingKey {
        case imageID = "image_id"
    }
}

struct MediaLibraryPage: Decodable {
    let images: [MediaLibraryItem]
    let nextCursor: String?
    let total: FlexInt?

    enum CodingKeys: String, CodingKey {
        case images
        case total
        case nextCursor = "next_cursor"
    }
}

struct MessageAcknowledgement: Decodable {
    let id: String?
    let timestamp: String?
    let code: FlexInt?
    let errCode: FlexInt?
    let message: String?
    let msg: String?

    enum CodingKeys: String, CodingKey {
        case id
        case timestamp
        case code
        case message
        case msg
        case errCode = "err_code"
    }

    var errorCode: Int { errCode?.value ?? code?.value ?? 0 }
    var accepted: Bool { !(id ?? "").isEmpty && errorCode == 0 }
}

private struct TokenRequest: Encodable {
    let appID: String
    let clientSecret: String

    enum CodingKeys: String, CodingKey {
        case appID = "appId"
        case clientSecret = "clientSecret"
    }
}

private struct PrepareRequest: Encodable {
    let fileName: String
    let fileSize: Int
    let contentType: String
    let md5: String
    let sha1: String

    enum CodingKeys: String, CodingKey {
        case md5
        case sha1
        case fileName = "file_name"
        case fileSize = "file_size"
        case contentType = "content_type"
    }
}

private struct CompleteRequest: Encodable {
    let uploadID: String
    let md5: String

    enum CodingKeys: String, CodingKey {
        case md5
        case uploadID = "upload_id"
    }
}

private struct MarkdownMessage: Encodable {
    struct Body: Encodable {
        let content: String
        let forceVerifyImageResource: Bool

        enum CodingKeys: String, CodingKey {
            case content
            case forceVerifyImageResource = "force_verify_image_resource"
        }
    }

    let msgType: Int
    let markdown: Body

    enum CodingKeys: String, CodingKey {
        case markdown
        case msgType = "msg_type"
    }
}

private struct GatewayResponse: Decodable {
    let url: String
}

struct GatewayFrame: Decodable {
    let op: Int
    let s: Int?
    let t: String?
    let d: GatewayPayload?
}

struct GatewayPayload: Decodable {
    let heartbeatInterval: Int?
    let groupOpenID: String?
    let content: String?

    enum CodingKeys: String, CodingKey {
        case content
        case heartbeatInterval = "heartbeat_interval"
        case groupOpenID = "group_openid"
    }
}

struct IdentifyEnvelope: Encodable {
    struct Payload: Encodable {
        struct Properties: Encodable {
            let os: String
            let browser: String
            let device: String

            enum CodingKeys: String, CodingKey {
                case os = "$os"
                case browser = "$browser"
                case device = "$device"
            }
        }

        let token: String
        let intents: Int
        let shard: [Int]
        let properties: Properties
    }

    let op: Int
    let d: Payload
}

struct HeartbeatEnvelope: Encodable {
    let op: Int
    let d: Int?

    enum CodingKeys: String, CodingKey {
        case op
        case d
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(op, forKey: .op)
        if let d {
            try container.encode(d, forKey: .d)
        } else {
            try container.encodeNil(forKey: .d)
        }
    }
}

actor QQTokenCache {
    static let shared = QQTokenCache()

    private var entries: [String: (token: String, expiry: Date)] = [:]

    func token(for credentials: QQCredentials) async throws -> String {
        if let entry = entries[credentials.appID], entry.expiry > Date() {
            return entry.token
        }
        let response = try await QQClient.requestToken(credentials)
        let lifetime = TimeInterval(max(120, (response.expiresIn?.value ?? 7_200) - 60))
        entries[credentials.appID] = (response.accessToken, Date().addingTimeInterval(lifetime))
        LogRedactor.shared.register(response.accessToken)
        return response.accessToken
    }

    func invalidate(appID: String) {
        entries[appID] = nil
    }
}

struct QQClient: Sendable {
    let credentials: QQCredentials

    static let mediaCapacity = 100

    static func endpoint(_ path: String) -> URL {
        URL(string: "https://api.bot.qq.com/" + path)!
    }

    private func authorized(_ url: URL, token: String, method: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("QQBot " + token, forHTTPHeaderField: "Authorization")
        request.setValue(credentials.appID, forHTTPHeaderField: "X-Union-Appid")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("QQBotConsole", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func requestToken(_ credentials: QQCredentials) async throws -> QQTokenResponse {
        var request = URLRequest(url: endpoint("app/getAppAccessToken"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("QQBotConsole", forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONEncoder().encode(TokenRequest(appID: credentials.appID, clientSecret: credentials.secret))
        let result = try await HTTPClient.shared.send(request, maxBytes: 64 * 1024)
        guard result.isSuccess else {
            throw ConsoleFailure.unauthorized("无法获取 QQ 访问令牌（HTTP \(result.status)）。请检查 AppID 与 AppSecret。")
        }
        let payload = try Payload.decode(QQTokenResponse.self, from: result.data)
        guard !payload.accessToken.isEmpty else {
            throw ConsoleFailure.unauthorized("QQ 未返回访问令牌，请检查机器人凭证。")
        }
        return payload
    }

    static func validate(_ result: HTTPResult, context: String) throws {
        guard result.isSuccess else {
            if result.status == 401 {
                throw ConsoleFailure.unauthorized("QQ 访问令牌已失效（" + context + "），请重新运行。")
            }
            throw ConsoleFailure.server(status: result.status, detail: Payload.detail(result.data))
        }
        if let body = try? JSONDecoder().decode(APIErrorBody.self, from: result.data), body.errorCode != 0 {
            throw ConsoleFailure.invalidSelection("QQ 拒绝" + context + "：" + LogRedactor.shared.clean(body.text, limit: 100))
        }
    }

    static func isTrustedUploadURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil else {
            return false
        }
        if host == "localhost" || host.hasSuffix(".local") || host == "127.0.0.1" || host == "0.0.0.0" || host == "::1" {
            return false
        }
        return host.hasSuffix(".myqcloud.com") || host.hasSuffix(".tencentcos.cn") || host.hasSuffix(".tencentcos.com") || host.hasSuffix(".qq.com")
    }

    static func isValidMediaID(_ value: String) -> Bool {
        !value.isEmpty && value.count <= 80 && value.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "-")
        }
    }

    func token() async throws -> String {
        try await QQTokenCache.shared.token(for: credentials)
    }

    static func normalizeETag(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        if value.hasPrefix("W/") { value.removeFirst(2) }
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return value.isEmpty ? nil : value
    }

    func uploadImage(fileName: String, data: Data, format: ImageFormat) async throws -> UploadedMedia {
        let accessToken = try await token()
        let md5 = data.md5Hex
        let request = PrepareRequest(fileName: fileName, fileSize: data.count, contentType: format.mimeType, md5: md5, sha1: data.sha1Hex)
        var prepare = authorized(Self.endpoint("v2/media-images/prepare"), token: accessToken, method: "POST")
        prepare.httpBody = try JSONEncoder().encode(request)
        let prepareResult = try await HTTPClient.shared.send(prepare, maxBytes: 64 * 1024)
        try Self.validate(prepareResult, context: "上传准备")
        let ticket = try Payload.decode(MediaUploadTicket.self, from: prepareResult.data)
        guard let uploadURL = URL(string: ticket.presignedURL), Self.isTrustedUploadURL(uploadURL) else {
            throw ConsoleFailure.insecureEndpoint
        }
        var put = URLRequest(url: uploadURL)
        put.httpMethod = "PUT"
        put.setValue(format.mimeType, forHTTPHeaderField: "Content-Type")
        put.setValue("QQBotConsole", forHTTPHeaderField: "User-Agent")
        put.httpBody = data
        let putResult = try await HTTPClient.shared.send(put, maxBytes: 64 * 1024)
        guard putResult.isSuccess else {
            throw ConsoleFailure.server(status: putResult.status, detail: "图片直传失败。")
        }
        let etag = Self.normalizeETag(putResult.header("ETag"))
        guard let etag, etag.lowercased() == md5.lowercased() else {
            throw ConsoleFailure.invalidSelection("图片直传校验失败（ETag 与 MD5 不一致）。")
        }
        var complete = authorized(Self.endpoint("v2/media-images/complete"), token: accessToken, method: "POST")
        complete.httpBody = try JSONEncoder().encode(CompleteRequest(uploadID: ticket.uploadID, md5: etag.lowercased()))
        let completeResult = try await HTTPClient.shared.send(complete, maxBytes: 64 * 1024)
        try Self.validate(completeResult, context: "完成上传")
        let completion = try Payload.decode(MediaCompletion.self, from: completeResult.data)
        let reference = try MessageComposer.validate(mediaReference: completion.url)
        let identifier = completion.imageID.flatMap { Self.isValidMediaID($0) ? $0 : nil }
        return UploadedMedia(reference: reference, identifier: identifier, etag: etag)
    }

    func sendMarkdown(groupOpenID: String, content: String) async throws {
        guard QQIdentifier.isValidOpenID(groupOpenID) else {
            throw ConsoleFailure.configuration("群标识无效，请重新配对。")
        }
        let accessToken = try await token()
        var request = authorized(Self.endpoint("v2/groups/\(groupOpenID)/messages"), token: accessToken, method: "POST")
        request.httpBody = try JSONEncoder().encode(MarkdownMessage(msgType: 2, markdown: .init(content: content, forceVerifyImageResource: true)))
        let result: HTTPResult
        do {
            result = try await HTTPClient.shared.send(request, maxBytes: 64 * 1024)
        } catch let failure as ConsoleFailure {
            throw ConsoleFailure.ambiguousMessage("消息可能已经发出，但未收到 QQ 确认（" + (failure.errorDescription ?? "网络异常") + "）。")
        }
        guard result.isSuccess else {
            if result.status == 401 {
                throw ConsoleFailure.unauthorized("QQ 访问令牌已失效，请重新运行。")
            }
            if (400..<500).contains(result.status) {
                throw ConsoleFailure.invalidSelection("QQ 拒绝了这条消息：" + Payload.detail(result.data))
            }
            throw ConsoleFailure.ambiguousMessage("QQ 返回 HTTP \(result.status)，无法确定消息是否送达。")
        }
        let ack = try? JSONDecoder().decode(MessageAcknowledgement.self, from: result.data)
        if let ack, ack.accepted { return }
        if let ack, ack.errorCode != 0 {
            throw ConsoleFailure.invalidSelection("QQ 拒绝了这条消息：" + LogRedactor.shared.clean(ack.message ?? ack.msg ?? "错误码 \(ack.errorCode)", limit: 100))
        }
        throw ConsoleFailure.ambiguousMessage("QQ 未返回消息编号，无法确认是否送达。")
    }

    func mediaUsage() async throws -> (total: Int, ids: [String]) {
        let accessToken = try await token()
        var ids: [String] = []
        var cursor: String?
        var reported = 0
        for _ in 0..<10 {
            var path = "v2/media-images"
            if let cursor, !cursor.isEmpty {
                path += "?cursor=" + (cursor.addingPercentEncoding(withAllowedCharacters: Self.urlQueryAllowed) ?? "")
            }
            let request = authorized(Self.endpoint(path), token: accessToken, method: "GET")
            let result = try await HTTPClient.shared.send(request, maxBytes: 512 * 1024)
            try Self.validate(result, context: "读取素材库")
            let page = try Payload.decode(MediaLibraryPage.self, from: result.data)
            ids.append(contentsOf: page.images.map { $0.imageID })
            reported = max(reported, page.total?.value ?? 0)
            guard let next = page.nextCursor, !next.isEmpty, next != cursor else { break }
            cursor = next
        }
        return (max(reported, ids.count), ids)
    }

    func deleteMedia(id: String) async throws {
        guard Self.isValidMediaID(id) else { return }
        let accessToken = try await token()
        let request = authorized(Self.endpoint("v2/media-images/\(id)/delete"), token: accessToken, method: "DELETE")
        let result = try await HTTPClient.shared.send(request, maxBytes: 64 * 1024)
        try Self.validate(result, context: "清理素材")
    }

    func mediaTotal() async throws -> Int {
        try await mediaUsage().total
    }

    static let urlQueryAllowed: CharacterSet = {
        var set = CharacterSet.alphanumerics
        set.insert(charactersIn: "-._~")
        return set
    }()

    func gatewayURL() async throws -> URL {
        let accessToken = try await token()
        let request = authorized(Self.endpoint("gateway"), token: accessToken, method: "GET")
        let result = try await HTTPClient.shared.send(request, maxBytes: 64 * 1024)
        try Self.validate(result, context: "获取事件地址")
        let payload = try Payload.decode(GatewayResponse.self, from: result.data)
        guard let url = URL(string: payload.url), url.scheme?.lowercased() == "wss", let host = url.host?.lowercased(), host == "qq.com" || host.hasSuffix(".qq.com"), url.user == nil, url.password == nil else {
            throw ConsoleFailure.insecureEndpoint
        }
        return url
    }
}

@MainActor
final class PairingController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case connecting
        case waiting
        case linked
        case failed(String)
        case expired
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var code = ""
    @Published private(set) var remaining = 0

    private var runner: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var heartbeat: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private let lifetime = 300
    private var sequence: Int?

    func begin(credentials: QQCredentials, onLinked: @escaping @MainActor (String) -> Void) {
        stop()
        sequence = nil
        let pairingCode = Self.randomPairingCode()
        code = pairingCode
        remaining = lifetime
        phase = .connecting
        startTicker()
        runner = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.connect(credentials: credentials, pairingCode: pairingCode, onLinked: onLinked)
            } catch is CancellationError {
                return
            } catch let failure as ConsoleFailure {
                self.fail(failure.errorDescription ?? "配对失败。")
            } catch {
                self.fail(LogRedactor.shared.clean(error.localizedDescription, limit: 120))
            }
        }
    }

    func cancel() {
        stop()
        if phase != .linked { phase = .idle }
        remaining = 0
        code = ""
    }

    func extend(by seconds: Int = 120) {
        guard phase == .waiting || phase == .connecting else { return }
        remaining = min(lifetime + 600, remaining + seconds)
    }

    private static func randomPairingCode() -> String {
        var bytes = [UInt8](repeating: 0, count: 4)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { return "" }
        let value = UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
        return String(format: "%06d", value % 1_000_000)
    }

    private func connect(credentials: QQCredentials, pairingCode: String, onLinked: @escaping @MainActor (String) -> Void) async throws {
        let client = QQClient(credentials: credentials)
        let accessToken = try await client.token()
        let url = try await client.gatewayURL()
        let task = URLSession.shared.webSocketTask(with: url)
        socket = task
        task.resume()
        defer { task.cancel(with: .goingAway, reason: nil) }
        while true {
            try Task.checkCancellation()
            let message = try await task.receive()
            let data: Data
            switch message {
            case .string(let text):
                data = Data(text.utf8)
            case .data(let raw):
                data = raw
            @unknown default:
                continue
            }
            guard let frame = try? JSONDecoder().decode(GatewayFrame.self, from: data) else { continue }
            if let current = frame.s { sequence = current }
            switch frame.op {
            case 10:
                let interval = min(max(frame.d?.heartbeatInterval ?? 41_250, 1_000), 120_000)
                let identify = IdentifyEnvelope(op: 2, d: .init(token: "QQBot " + accessToken, intents: 1 << 25, shard: [0, 1], properties: .init(os: "iOS", browser: "QQBotConsole", device: "iPhone")))
                try await send(task, identify)
                startHeartbeat(task: task, interval: interval)
            case 0:
                if frame.t == "READY" { phase = .waiting; continue }
                guard frame.t == "GROUP_AT_MESSAGE_CREATE", phase == .waiting else { continue }
                guard let group = frame.d?.groupOpenID, QQIdentifier.isValidOpenID(group) else { continue }
                guard let content = frame.d?.content, Self.contains(code: pairingCode, in: content) else { continue }
                onLinked(group)
                phase = .linked
                stop()
                return
            case 7:
                throw ConsoleFailure.transport("QQ 要求重新连接，请重新生成配对码。")
            case 9:
                throw ConsoleFailure.transport("QQ 事件会话已失效，请重新生成配对码。")
            default:
                continue
            }
        }
    }

    private func send<T: Encodable>(_ task: URLSessionWebSocketTask, _ envelope: T) async throws {
        let data = try JSONEncoder().encode(envelope)
        guard let text = String(data: data, encoding: .utf8) else { return }
        try await task.send(.string(text))
    }

    private func startHeartbeat(task: URLSessionWebSocketTask, interval: Int) {
        heartbeat?.cancel()
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000)
                if Task.isCancelled { return }
                try? await self?.send(task, HeartbeatEnvelope(op: 1, d: self?.sequence))
            }
        }
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self else { return }
                if self.remaining > 0 {
                    self.remaining -= 1
                } else {
                    self.expire()
                    return
                }
            }
        }
    }

    private func expire() {
        stop()
        if phase != .linked { phase = .expired }
    }

    private func fail(_ message: String) {
        stop()
        guard phase == .connecting || phase == .waiting else { return }
        phase = .failed(LogRedactor.shared.clean(message, limit: 140))
    }

    private func stop() {
        runner?.cancel()
        runner = nil
        heartbeat?.cancel()
        heartbeat = nil
        ticker?.cancel()
        ticker = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        remaining = 0
    }

    static func contains(code: String, in content: String) -> Bool {
        let cleaned = content
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "<@!", with: " ")
            .replacingOccurrences(of: ">", with: " ")
        return cleaned.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }).contains { $0 == Substring(code) }
    }
}
