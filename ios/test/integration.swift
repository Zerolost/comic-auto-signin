import Foundation
import Combine
import CryptoKit
import Security
import Darwin

enum Fixture {
  static func bytes(_ index: Int) -> Data {
    let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["QQ50_FIXTURES"]!, isDirectory: true)
    return try! Data(contentsOf: root.appendingPathComponent("\(index).png"))
  }
}

struct StubReply {
    let status: Int
    let headers: [String: String]
    let body: Data
}

final class StubServer: @unchecked Sendable {
    static let shared = StubServer()
    private let lock = NSLock()
    private var blobFailureAt: Int?
    private var ambiguousMessageAt: Int?
    private var blobCount = 0
    private var uploadCount = 0
    private var messageCount = 0
    private var tokenCount = 0
    private var deleteCount = 0
    private var requestCount = 0
    private var escapedRequests: [String] = []
    private var messages: [(String, Data)] = []
    private var uploadedNames: [String] = []
    private var uploadedReferences: [String] = []
    private let fixtures: [String:Data] = Dictionary(uniqueKeysWithValues: (1...51).map { let data = Fixture.bytes($0); return (GitHubClient.gitBlobSHA1(data),data) })

    func reset(blobFailureAt: Int? = nil, ambiguousMessageAt: Int? = nil) {
        lock.lock()
        self.blobFailureAt = blobFailureAt
        self.ambiguousMessageAt = ambiguousMessageAt
        blobCount = 0
        uploadCount = 0
        messageCount = 0
        tokenCount = 0
        deleteCount = 0
        requestCount = 0
        escapedRequests = []
        messages = []
        uploadedNames = []
        uploadedReferences = []
        lock.unlock()
    }

    func counts() -> (requests: Int, blobs: Int, uploads: Int, messages: Int, tokens: Int, deletes: Int, escaped: [String]) {
        lock.lock()
        defer { lock.unlock() }
        return (requestCount, blobCount, uploadCount, messageCount, tokenCount, deleteCount, escapedRequests)
    }

    func messageBodies() -> [(String, Data)] {
        lock.lock()
        defer { lock.unlock() }
        return messages
    }

    func fileNames() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return uploadedNames
    }

    func mediaReferences() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return uploadedReferences
    }

    func reply(for request: URLRequest) -> StubReply {
        lock.lock()
        defer { lock.unlock() }
        requestCount += 1
        guard let url = request.url, let host = url.host?.lowercased() else {
            escapedRequests.append("request-without-url")
            return Self.json(599, ["error": "request URL missing"])
        }
        let path = url.path
        let method = (request.httpMethod ?? "GET").uppercased()
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }; var buffer = [UInt8](repeating: 0, count: 4096)
            while true { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; body.append(contentsOf: buffer.prefix(n)) }
        }

        if host == "api.github.com", method == "GET", path.contains("/git/blobs/") {
            blobCount += 1
            if blobFailureAt == blobCount { return Self.json(404, ["message": "missing test blob"]) }
            guard let data = fixtures[url.lastPathComponent], request.value(forHTTPHeaderField: "Authorization") == "Bearer test-github-token" else { return Self.json(404, ["message":"no access"]) }; return StubReply(status: 200, headers: ["Content-Type": "image/png"], body: data)
        }
        if host == "api.bot.qq.com", path == "/app/getAppAccessToken", method == "POST" {
            tokenCount += 1
            return Self.json(200, ["access_token": "test-access-token", "expires_in": 7200])
        }
        if host == "api.bot.qq.com", path == "/v2/media-images", method == "GET" {
            return Self.json(200, ["images": [], "total": 0])
        }
        if host == "api.bot.qq.com", path == "/v2/media-images/prepare", method == "POST" {
            uploadCount += 1
            if let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any], let name = object["file_name"] as? String {
                uploadedNames.append(name)
            }
            return Self.json(200, ["upload_id": "upl\(uploadCount)", "presigned_url": "https://fixture.cos.ap-guangzhou.myqcloud.com/upload/\(uploadCount)"])
        }
        if host == "fixture.cos.ap-guangzhou.myqcloud.com", method == "PUT", path.hasPrefix("/upload/") {
            return StubReply(status: 200, headers: ["ETag": body.md5Hex], body: Data())
        }
        if host == "api.bot.qq.com", path == "/v2/media-images/complete", method == "POST" {
            let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
            let uploadID = object["upload_id"] as? String ?? "missing"
            let reference = "qqbot-media://image/\(uploadID)"
            uploadedReferences.append(reference)
            return Self.json(200, ["url": reference, "image_id": uploadID])
        }
        if host == "api.bot.qq.com", path.hasPrefix("/v2/groups/"), path.hasSuffix("/messages"), method == "POST" {
            messageCount += 1
            messages.append((path, body))
            if ambiguousMessageAt == messageCount { return Self.json(503, ["code": 500, "message": "test ambiguous response"] ) }
            return Self.json(200, ["id": "msg\(messageCount)"])
        }
        if host == "api.bot.qq.com", path.hasPrefix("/v2/media-images/"), path.hasSuffix("/delete"), method == "DELETE" {
            deleteCount += 1
            return StubReply(status: 204, headers: [:], body: Data())
        }
        escapedRequests.append("\(method) https://\(host)\(path)")
        return Self.json(599, ["error": "unmatched mocked request"])
    }

    private static func json(_ status: Int, _ object: [String: Any]) -> StubReply {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        return StubReply(status: status, headers: ["Content-Type": "application/json"], body: data)
    }
}

final class StubURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        guard let scheme = request.url?.scheme?.lowercased() else { return false }
        return scheme == "https" || scheme == "http"
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 599, httpVersion: "HTTP/1.1", headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let reply: StubReply = StubServer.shared.reply(for: request)
        guard let http = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        if !reply.body.isEmpty { client?.urlProtocol(self, didLoad: reply.body) }
        client?.urlProtocolDidFinishLoading(self)
        _ = response
    }

    override func stopLoading() {}
}

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

@MainActor
@main
struct OfflineIntegration {
    static var failures: [String] = []
    static var assertions: Int = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        assertions += 1
        if !condition() { failures.append(message) }
    }

    static func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
        assertions += 1
        if actual != expected { failures.append("\(message); expected=\(expected), actual=\(actual)") }
    }

    static func main() async {
        do {
            try await testSelectionBoundaries()
            try await testPreflightFailureSendsNothing()
            try await testAmbiguousStopsWithoutRetry()
            try await testFiftyMessagesAndConfirmedDuplicate()
        } catch {
            failures.append("uncaught: \(error)")
        }
        print("offline integration: assertions=\(assertions) failures=\(failures.count)")
        for failure in failures { print("FAIL: \(failure)") }
        if failures.isEmpty { print("PASS: all mocked end-to-end checks") }
        exit(failures.isEmpty ? 0 : 1)
    }

    static func testSelectionBoundaries() async throws {
        let repo: RepoRef = RepoRef(owner: "owner", name: "repo", branch: "main", directory: "images")
        let model: LibraryModel = LibraryModel()
        let images: [RepoImage] = testImages(count: 51)
        for image in images.prefix(49) { model.toggle(image) }
        expectEqual(model.selection.count, 49, "49 个选择应原样保留")
        expect(!model.isFull, "49 个选择不能达到可发送满批状态")
        model.toggle(images[49])
        expectEqual(model.selection.count, 50, "第 50 张应可选择")
        expect(model.isFull, "恰好 50 张应达到满批状态")
        model.toggle(images[50])
        expectEqual(model.selection.count, 50, "第 51 张必须被选择模型拒绝")
        expectEqual(LibraryModel.maximumSelection, 50, "真实 LibraryModel 批次上限")
        expect(repo.isConfigured, "测试仓库配置有效")
    }

    static func testPreflightFailureSendsNothing() async throws {
        let scenario: String = "preflight-fail"
        try setSandbox(scenario)
        StubServer.shared.reset(blobFailureAt: 17)
        let job: SendJob = makeJob(count: 50, suffix: scenario)
        let controller: SendController = SendController()
        let ledger: DeliveryLedger = DeliveryLedger()
        let registry: MediaRegistry = MediaRegistry()
        controller.start(job: job, ledger: ledger, registry: registry)
        await wait(controller)
        let counts = StubServer.shared.counts()
        expectEqual(counts.blobs, 17, "第 17 张 GitHub blob 应失败")
        expectEqual(counts.messages, 0, "任意预检失败都必须零群消息")
        expect(controller.phase.isActive == false, "预检失败后队列应停止")
        expect(counts.escaped.isEmpty, "所有请求必须命中 URLProtocol 假服务")
    }

    static func testAmbiguousStopsWithoutRetry() async throws {
        let scenario: String = "ambiguous"
        try setSandbox(scenario)
        StubServer.shared.reset(ambiguousMessageAt: 7)
        let job: SendJob = makeJob(count: 50, suffix: scenario)
        let controller: SendController = SendController()
        let ledger: DeliveryLedger = DeliveryLedger()
        let registry: MediaRegistry = MediaRegistry()
        controller.start(job: job, ledger: ledger, registry: registry)
        await wait(controller)
        let counts = StubServer.shared.counts()
        expectEqual(counts.messages, 7, "模糊响应第 7 条后应立即停止；第 7 条仅一次 POST")
        expectEqual(controller.completed, 6, "模糊第 7 条不得计为已确认")
        expectEqual(ledger.unconfirmedCount, 1, "模糊结果必须落到账本 unconfirmed")
        if case .halted(let message) = controller.phase {
            expect(message.contains("无法确定"), "停止状态需明确无法确定是否送达")
        } else {
            failures.append("模糊消息响应必须进入 halted，实际=\(controller.phase)")
        }
        expect(counts.escaped.isEmpty, "模糊场景也不能发出真实请求")
    }

    static func testFiftyMessagesAndConfirmedDuplicate() async throws {
        let scenario: String = "success"
        try setSandbox(scenario)
        StubServer.shared.reset()
        let job: SendJob = makeJob(count: 50, suffix: scenario)
        let controller: SendController = SendController()
        let ledger: DeliveryLedger = DeliveryLedger()
        let registry: MediaRegistry = MediaRegistry()
        controller.start(job: job, ledger: ledger, registry: registry)
        await wait(controller)

        var counts = StubServer.shared.counts()
        expectEqual(counts.blobs, 50, "50 张必须全部实际从 GitHub blob 下载")
        expectEqual(counts.uploads, 50, "50 张必须分别 prepare 上传")
        expectEqual(counts.messages, 50, "正好 50 次群消息 POST")
        expectEqual(controller.completed, 50, "真实队列进度完成 50")
        expectEqual(ledger.sentCount, 50, "50 条确认结果写入账本")
        expectEqual(StubServer.shared.fileNames().count, 50, "上传请求必须各自带文件名")
        expect(counts.tokens == 1, "AppID/AppSecret 获取 token 走假网络且复用")
        expect(counts.escaped.isEmpty, "无未匹配网络请求；外网请求被 URLProtocol 拦截")

        let messageRecords: [(String, Data)] = StubServer.shared.messageBodies()
        let refs: [String] = StubServer.shared.mediaReferences()
        expectEqual(messageRecords.count, 50, "群请求记录数")
        expectEqual(Set(refs).count, 50, "每条消息使用独立上传引用")
        for index in 0..<min(50, messageRecords.count) {
            let bodyData: Data = messageRecords[index].1
            let object = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any] ?? [:]
            expectEqual(object["msg_type"] as? Int, 2, "第 \(index + 1) 条 msg_type 必须是 2")
            let markdown = object["markdown"] as? [String: Any] ?? [:]
            expect(markdown["force_verify_image_resource"] as? Bool == true && object["content"] == nil, "图片必须转存；不应另发文本")
            let content = markdown["content"] as? String ?? ""
            let expectedStem = job.images[index].stem
            expectEqual(markdownCaption(content), expectedStem, "第 \(index + 1) 条可见 caption 必须等于原 basename 去后缀")
            expectEqual(content.components(separatedBy: "![").count - 1, 1, "第 \(index + 1) 条恰有一个图片标记")
            expectEqual(content.components(separatedBy: "qqbot-media://image/").count - 1, 1, "第 \(index + 1) 条恰有一个图引用")
            expect(refs.indices.contains(index) && content.contains(refs[index]), "第 \(index + 1) 条图片引用须属于本图上传")
        }

        StubServer.shared.reset()
        let duplicateController: SendController = SendController()
        duplicateController.start(job: job, ledger: ledger, registry: registry)
        await wait(duplicateController)
        counts = StubServer.shared.counts()
        expectEqual(counts.messages, 0, "重跑已确认的同一批不得重复发消息")
        expectEqual(duplicateController.completed, 0, "已确认批次无新增发送")
        expect(counts.escaped.isEmpty, "重复确认检查不访问真实网络")
    }

    static func wait(_ controller: SendController) async {
        let deadline: Date = Date().addingTimeInterval(30)
        while controller.phase.isActive && Date() < deadline {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        if controller.phase.isActive { failures.append("发送队列 30 秒内未结束") }
    }

    static func setSandbox(_ name: String) throws {
        let url: URL = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("qq50-integration-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        setenv("QQ50_TEST_SANDBOX", url.path, 1)
    }

    static func makeJob(count: Int, suffix: String) -> SendJob {
        let repo: RepoRef = RepoRef(owner: "test-owner", name: "test-repo", branch: "main", directory: "images")
        let images: [RepoImage] = testImages(count: count)
        return SendJob(repository: repo, githubToken: "test-github-token", credentials: QQCredentials(appID: "offline-" + suffix, secret: "test-qq-app-secret-\(suffix)"), groupOpenID: "group_test_openid", groupTag: "test-group-\(suffix)", images: images)
    }

    static func testImages(count: Int) -> [RepoImage] {
        (1...count).map { index in
            let name: String = String(format: "中文.多点.%02d.png", index)
            let data = Fixture.bytes(index)
            let sha = GitHubClient.gitBlobSHA1(data)
            return RepoImage(path: "images/\(name)", name: name, sha: sha, size: data.count, format: .png)
        }
    }

    static func markdownCaption(_ content: String) -> String {
        guard content.hasPrefix("**"), let end = content.dropFirst(2).range(of: "**") else { return "<missing-caption>" }
        let raw: String = String(content[content.index(content.startIndex, offsetBy: 2)..<end.lowerBound])
        var output: String = ""
        var escaping: Bool = false
        for character in raw {
            if escaping {
                output.append(character)
                escaping = false
            } else if character == "\\" {
                escaping = true
            } else {
                output.append(character)
            }
        }
        return output
    }
}
