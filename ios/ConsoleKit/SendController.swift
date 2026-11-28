import Foundation
import Combine
#if canImport(UIKit)
import UIKit
#endif

struct SendJob: Sendable {
    let repository: RepoRef
    let githubToken: String
    let credentials: QQCredentials
    let groupOpenID: String
    let groupTag: String
    let images: [RepoImage]
}

private struct BatchCache {
    let root: URL

    init() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("qqbot-batch-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        root = directory
    }

    func file(for image: RepoImage) -> URL {
        root.appendingPathComponent(image.sha + "." + image.format.fileExtension)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

@MainActor
final class SendController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case preparing
        case sending
        case finished
        case cancelled
        case halted(String)
        case failed(String)

        var isActive: Bool { self == .preparing || self == .sending }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var logs: [LogEntry] = []
    @Published private(set) var total = 0
    @Published private(set) var prepared = 0
    @Published private(set) var completed = 0
    @Published private(set) var skipped = 0
    @Published private(set) var currentName: String?

    private var runner: Task<Void, Never>?
    private var stopRequested = false
    private var previousIdleTimer = false
    private let pacing: UInt64 = 4_000_000_000

    var progress: Double {
        guard total > 0 else { return 0 }
        return min(1, Double(skipped + completed) / Double(total))
    }

    var preparationProgress: Double {
        guard total > 0 else { return 0 }
        return min(1, Double(prepared) / Double(max(1, total - skipped)))
    }

    func start(job: SendJob, ledger: DeliveryLedger, registry: MediaRegistry) {
        guard !phase.isActive else { return }
        do {
            try Self.validate(job.images)
        } catch let failure as ConsoleFailure {
            reset()
            phase = .failed(failure.errorDescription ?? "队列无效。")
            append(.failure, failure.errorDescription ?? "队列无效。")
            return
        } catch {
            reset()
            phase = .failed("队列无效。")
            append(.failure, "队列无效。")
            return
        }
        stopRequested = false
        logs = []
        total = job.images.count
        prepared = 0
        completed = 0
        skipped = 0
        currentName = nil
        #if canImport(UIKit)
        previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        #endif
        phase = .preparing
        append(.info, "准备发送 \(job.images.count) 张图片，单张 = 一条 Markdown 消息")
        runner = Task { [weak self] in
            await self?.execute(job, ledger: ledger, registry: registry)
        }
    }

    func cancel() {
        guard phase.isActive else { return }
        stopRequested = true
        append(.warning, "已请求停止：当前步骤结束后停下，已确认的消息不会重发")
    }

    func reset() {
        guard !phase.isActive else { return }
        phase = .idle
        logs = []
        total = 0
        prepared = 0
        completed = 0
        skipped = 0
        currentName = nil
    }

    private func execute(_ job: SendJob, ledger: DeliveryLedger, registry: MediaRegistry) async {
        var cache: BatchCache?
        defer {
            cache?.remove()
            runner = nil
            currentName = nil
            #if canImport(UIKit)
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
            #endif
        }
        do {
            let pending = job.images.filter { ledger.state(for: LedgerKey.make(repository: job.repository, groupTag: job.groupTag, image: $0)) == nil }
            skipped = job.images.count - pending.count
            if skipped > 0 {
                append(.info, "跳过 \(skipped) 张已确认发送的图片")
            }
            let ambiguous = job.images.filter { ledger.state(for: LedgerKey.make(repository: job.repository, groupTag: job.groupTag, image: $0)) == .unconfirmed }
            if !ambiguous.isEmpty {
                throw ConsoleFailure.ambiguousMessage("这批有 \(ambiguous.count) 张未确认，请先在群内核对，再从已选队列逐张标记已送达或待发。")
            }
            guard !pending.isEmpty else {
                phase = .finished
                append(.success, "所选图片都已确认发送，无需重复发送。")
                return
            }
            try Task.checkCancellation()
            let batch = try BatchCache()
            cache = batch
            let github = GitHubClient(repository: job.repository, token: job.githubToken)
            var verified: [RepoImage] = []
            for (index, image) in pending.enumerated() {
                if stopRequested { throw CancellationError() }
                try Task.checkCancellation()
                guard image.format == ImageFormat.matching(fileName: image.name) else {
                    throw ConsoleFailure.invalidSelection("不支持的图片格式：" + image.name)
                }
                guard image.size > 0, image.size <= GitHubClient.maximumFileBytes else {
                    throw ConsoleFailure.invalidSelection("图片大小必须大于 0 且不超过 10 MB：" + image.name)
                }
                let destination = batch.file(for: image)
                let bytes = try await github.download(image, to: destination)
                guard bytes > 0, bytes <= GitHubClient.maximumFileBytes else {
                    throw ConsoleFailure.invalidSelection("图片大小超出限制：" + image.name)
                }
                let head = (try? Data(contentsOf: destination, options: [.mappedIfSafe]))?.prefix(32) ?? Data()
                guard ImageFormat.sniff(Data(head)) == image.format else {
                    throw ConsoleFailure.invalidSelection("图片内容与扩展名不符：" + image.name)
                }
                verified.append(image)
                prepared = index + 1
                append(.info, "预检 \(prepared)/\(pending.count) · \(image.name) · \(image.displaySize)")
            }
            guard verified.count == pending.count else {
                throw ConsoleFailure.invalidSelection("预检没有全部通过，已停止，未发送任何消息。")
            }

            let qq = QQClient(credentials: job.credentials)
            _ = try await Retry.safe(attempts: 2) { try await qq.token() }
            let removed = try await Retry.safe(attempts: 2) { try await reclaim(client: qq, registry: registry, needed: verified.count) }
            if removed > 0 {
                append(.info, "回收了 \(removed) 张本 App 已用过的素材，为本次上传腾出名额")
            }

            phase = .sending
            append(.info, "开始发送：每张一条消息，间隔 4 秒")
            for (index, image) in verified.enumerated() {
                if stopRequested { throw CancellationError() }
                currentName = image.name
                let data = try Data(contentsOf: batch.file(for: image), options: [.mappedIfSafe])
                let media = try await upload(qq, image: image, data: data)
                if let identifier = media.identifier { registry.record(id: identifier) }
                if stopRequested { throw CancellationError() }
                let content = MessageComposer.imageMessage(stem: image.stem, mediaReference: media.reference)
                ledger.mark(image, repository: job.repository, groupTag: job.groupTag, state: .unconfirmed)
                do {
                    try await qq.sendMarkdown(groupOpenID: job.groupOpenID, content: content)
                } catch let failure as ConsoleFailure {
                    switch failure {
                    case .invalidSelection, .unauthorized:
                        ledger.setState(nil, image: image, repository: job.repository, groupTag: job.groupTag)
                    default:
                        break
                    }
                    throw failure
                }
                ledger.mark(image, repository: job.repository, groupTag: job.groupTag, state: .sent)
                if let identifier = media.identifier {
                    registry.markUsed(identifier)
                    do {
                        try await qq.deleteMedia(id: identifier)
                        registry.forget(identifier)
                    } catch {
                        append(.warning, "消息已确认，但暂时无法回收刚才上传的素材")
                    }
                }
                completed += 1
                append(.success, "已发送 \(completed)/\(verified.count) · \(image.name)（批次第 \(skipped + completed)/\(total) 张）")
                if index < verified.count - 1 {
                    try await Task.sleep(nanoseconds: pacing)
                }
            }
            currentName = nil
            phase = .finished
            append(.success, "完成：本次确认发送 \(completed) 张，跳过 \(skipped) 张。")
        } catch is CancellationError {
            phase = .cancelled
            append(.warning, "已停止：本次确认发送 \(completed) 张，未发送的图片不会自动重试。")
        } catch let failure as ConsoleFailure {
            if case .ambiguousMessage(let message) = failure {
                phase = .halted(message)
                append(.failure, message + " 请先到群里人工确认这条消息，程序不会自动重发。")
            } else {
                let text = failure.errorDescription ?? "发送失败。"
                phase = .failed(text)
                append(.failure, text)
            }
        } catch {
            let text = LogRedactor.shared.clean(error.localizedDescription, limit: 140)
            phase = .failed(text)
            append(.failure, text)
        }
    }

    private static func validate(_ images: [RepoImage]) throws {
        guard images.count == 50 else {
            throw ConsoleFailure.invalidSelection("每批必须正好 50 张，当前是 \(images.count) 张。")
        }
        let identities = Set(images.map { $0.path + "@" + $0.sha })
        guard identities.count == images.count else {
            throw ConsoleFailure.invalidSelection("队列中存在重复图片，请重新选择。")
        }
        for image in images {
            guard image.format == ImageFormat.matching(fileName: image.name) else {
                throw ConsoleFailure.invalidSelection("不支持的图片格式：" + image.name)
            }
            guard image.size > 0, image.size <= GitHubClient.maximumFileBytes else {
                throw ConsoleFailure.invalidSelection("图片大小必须大于 0 且不超过 10 MB：" + image.name)
            }
        }
    }

    private func upload(_ client: QQClient, image: RepoImage, data: Data) async throws -> UploadedMedia {
        var result: UploadedMedia?
        for attempt in 1...3 {
            do {
                result = try await client.uploadImage(fileName: image.name, data: data, format: image.format)
                break
            } catch let failure as ConsoleFailure where failure.isRetryable && attempt < 3 {
                append(.warning, "上传第 \(attempt) 次失败，稍后重试：\(failure.errorDescription ?? "网络异常")")
                try await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000)
            }
        }
        guard let result else {
            throw ConsoleFailure.server(status: 0, detail: "图片上传失败。")
        }
        append(.info, "已上传素材 · \(image.name)")
        return result
    }

    private func reclaim(client: QQClient, registry: MediaRegistry, needed: Int) async throws -> Int {
        var removed = 0
        for id in registry.reclaimable().prefix(60) {
            do {
                try await client.deleteMedia(id: id)
                registry.forget(id)
                removed += 1
            } catch {
                append(.warning, "有一张本 App 上传的旧素材暂时无法回收，已跳过")
            }
        }
        let total = try await client.mediaTotal()
        guard total + needed <= QQClient.mediaCapacity else {
            throw ConsoleFailure.configuration("QQ 素材库只剩 \(max(0, QQClient.mediaCapacity - total)) 个名额，本次需要 \(needed) 个；只会清理本 App 上传的素材，请稍后再试。")
        }
        return removed
    }
    private func append(_ level: LogEntry.Level, _ text: String) {
        logs.append(LogEntry(level: level, text: LogRedactor.shared.clean(text, limit: 220)))
        if logs.count > 400 {
            logs.removeFirst(logs.count - 400)
        }
    }
}
