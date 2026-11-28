import Foundation
import Combine

@MainActor
final class LibraryModel: ObservableObject {
    static let maximumSelection = 50

    @Published private(set) var path = ""
    @Published private(set) var images: [RepoImage] = []
    @Published private(set) var folders: [RepoEntry] = []
    @Published private(set) var selection: [RepoImage] = []
    @Published private(set) var isLoading = false
    @Published private(set) var status: String?
    @Published private(set) var failure: String?
    @Published private(set) var truncated = false
    @Published var hidesConfirmed = false

    private var loadedSignature = ""
    private var context: (slug: String, branch: String, groupTag: String)?
    private let manifestURL: URL

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
        let directory = base.appendingPathComponent("QQBotConsole", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        manifestURL = directory.appendingPathComponent("selection.json")
    }

    func restore(repository: RepoRef, groupTag: String) {
        context = (repository.slug, repository.branch, groupTag)
        guard let data = try? Data(contentsOf: manifestURL), let manifest = try? JSONDecoder().decode(SelectionManifest.self, from: data) else {
            selection = []
            return
        }
        guard manifest.slug == repository.slug, manifest.branch == repository.branch, manifest.groupTag == groupTag, manifest.images.allSatisfy({ repository.normalizedDirectory.isEmpty || $0.path.hasPrefix(repository.normalizedDirectory + "/") }) else {
            selection = []
            saveSelection()
            return
        }
        selection = manifest.images
    }

    private func saveSelection() {
        guard let context else { return }
        let manifest = SelectionManifest(slug: context.slug, branch: context.branch, groupTag: context.groupTag, images: selection)
        guard let data = try? JSONEncoder().encode(manifest) else { return }
        try? data.write(to: manifestURL, options: .atomic)
    }

    var remaining: Int { Self.maximumSelection - selection.count }
    var isFull: Bool { selection.count >= Self.maximumSelection }

    func isSelected(_ image: RepoImage) -> Bool {
        selection.contains { $0.id == image.id }
    }

    func order(of image: RepoImage) -> Int? {
        selection.firstIndex(where: { $0.id == image.id }).map { $0 + 1 }
    }

    func toggle(_ image: RepoImage) {
        if let index = selection.firstIndex(where: { $0.id == image.id }) {
            selection.remove(at: index)
            saveSelection()
            return
        }
        guard !isFull else {
            status = "一批最多 50 张，请先取消一张再选。"
            return
        }
        selection.append(image)
        saveSelection()
        status = nil
    }

    func remove(_ image: RepoImage) {
        selection.removeAll { $0.id == image.id }
        saveSelection()
    }

    func clearSelection() {
        selection.removeAll()
        saveSelection()
    }

    func selectNextBatch(from images: [RepoImage], isConfirmed: (RepoImage) -> Bool) {
        let eligible = images.filter { !isSelected($0) && !isConfirmed($0) }
        guard !eligible.isEmpty else {
            status = "当前目录没有更多未发送的图片。"
            return
        }
        let capacity = Self.maximumSelection - selection.count
        guard capacity > 0 else {
            status = "已选满 50 张，请先清空或取消部分图片。"
            return
        }
        let picked = Array(eligible.prefix(capacity))
        selection.append(contentsOf: picked)
        saveSelection()
        if picked.count < capacity {
            status = "当前目录只有 \(picked.count) 张未发送图片，还需要从子目录补充。"
        } else {
            status = nil
        }
    }

    func present(_ message: String) {
        failure = message
    }

    func reset(for repository: RepoRef) {
        path = repository.normalizedDirectory
        images = []
        folders = []
        loadedSignature = ""
        failure = nil
        status = nil
        truncated = false
    }

    func load(repository: RepoRef, token: String, force: Bool = false) async {
        guard repository.isConfigured else {
            images = []
            folders = []
            failure = nil
            status = "请先在设置中填写 GitHub 仓库、分支和图片目录。"
            return
        }
        let target = path.isEmpty ? repository.normalizedDirectory : path
        let signature = repository.slug + "@" + repository.branch + ":" + target
        if !force, signature == loadedSignature, !images.isEmpty || !folders.isEmpty { return }
        isLoading = true
        failure = nil
        status = "正在读取 " + repository.slug + " …"
        defer { isLoading = false }
        do {
            let browsed = try await GitHubClient(repository: repository, token: token).browse(target)
            if Task.isCancelled { return }
            path = target
            images = browsed.images
            folders = browsed.folders
            truncated = browsed.truncated
            loadedSignature = signature
            status = browsed.images.isEmpty && browsed.folders.isEmpty ? "这个目录里没有图片或子目录。" : nil
        } catch let failure as ConsoleFailure {
            images = []
            folders = []
            status = nil
            self.failure = failure.errorDescription ?? "读取失败。"
        } catch {
            images = []
            folders = []
            status = nil
            failure = "读取失败。"
        }
    }

    func open(_ folder: RepoEntry, repository: RepoRef, token: String) async {
        path = folder.path
        images = []
        folders = []
        loadedSignature = ""
        await load(repository: repository, token: token, force: true)
    }

    func goUp(repository: RepoRef, token: String) async {
        let base = repository.normalizedDirectory
        guard path != base, !path.isEmpty else { return }
        let parent = path.split(separator: "/").dropLast().joined(separator: "/")
        path = parent.isEmpty ? base : parent
        images = []
        folders = []
        loadedSignature = ""
        await load(repository: repository, token: token, force: true)
    }
}

struct SelectionManifest: Codable {
    let slug: String
    let branch: String
    let groupTag: String
    let images: [RepoImage]
}

