import SwiftUI
import UIKit
import ImageIO
import Combine

@MainActor
final class ThumbnailStore: ObservableObject {
    static let shared = ThumbnailStore()

    private let cache = NSCache<NSString, UIImage>()
    private var running: [String: Task<UIImage?, Never>] = [:]

    private init() {
        cache.countLimit = 120
        cache.totalCostLimit = 48 * 1024 * 1024
    }

    func cached(_ image: RepoImage) -> UIImage? {
        cache.object(forKey: image.id as NSString)
    }

    func load(_ image: RepoImage, repository: RepoRef, token: String) async -> UIImage? {
        if let hit = cached(image) { return hit }
        if let active = running[image.id] { return await active.value }
        let task = Task<UIImage?, Never> { [repository, token] in
            do {
                let client = GitHubClient(repository: repository, token: token)
                let data = try await client.data(for: image, maximumBytes: GitHubClient.thumbnailBytes)
                return ThumbnailStore.thumbnail(from: data)
            } catch {
                return nil
            }
        }
        running[image.id] = task
        let result = await task.value
        running[image.id] = nil
        if let result {
            let cost = result.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
            cache.setObject(result, forKey: image.id as NSString, cost: cost)
        }
        return result
    }

    nonisolated static func thumbnail(from data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 480,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: decoded)
    }
}

struct LibraryScreen: View {
    let start: () -> Void

    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var ledger: DeliveryLedger
    @EnvironmentObject private var sender: SendController
    @EnvironmentObject private var browser: LibraryModel

    @State private var confirmSend = false
    @State private var showQueue = false
    @State private var preview: RepoImage?
    @State private var accessToken = ""

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 104, maximum: 160), spacing: 12, alignment: .top)]
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Backdrop()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if settings.repo.isConfigured { repositoryHeader } else { setupPrompt }
                        if let failure = browser.failure {
                            NoticeBanner(style: .failure, title: "读取失败", message: failure)
                        }
                        content
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 140)
                }
                .refreshable { await reload(force: true) }
            }
            .navigationTitle("素材")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showQueue = true } label: {
                        Label("已选 \(browser.selection.count)", systemImage: "checklist")
                    }
                    .disabled(browser.selection.isEmpty)
                }
            }
            .safeAreaInset(edge: .bottom) { selectionBar }
            .task(id: settings.repo.slug + "@" + settings.repo.branch + ":" + settings.repo.normalizedDirectory + "#" + settings.groupTag) {
                browser.restore(repository: settings.repo, groupTag: settings.groupTag)
                browser.reset(for: settings.repo)
                await reload(force: true)
            }
            .confirmationDialog("向已绑定的群发送这批图片？", isPresented: $confirmSend, titleVisibility: .visible) {
                Button("确认发送") { start() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("来源：\(settings.repo.slug) @ \(settings.repo.branch)\n目标群指纹：\(settings.groupFingerprint ?? "未绑定")\n共 50 张，每张的文件名和图片在同一条消息内。续发时跳过已确认的图片。")
            }
            .onChange(of: sender.phase) { _, phase in
                if phase == .finished && browser.isFull && browser.selection.allSatisfy({ deliveryState(for: $0) == .sent }) { browser.clearSelection() }
            }
            .sheet(isPresented: $showQueue) { queueSheet }
            .sheet(item: $preview) { image in
                ImagePreview(image: image, repository: settings.repo, token: accessToken)
            }
        }
    }

    private var setupPrompt: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("先配置 GitHub 仓库", systemImage: "gearshape")
                .font(.headline)
            Text("在“设置”里填写仓库 owner/name、分支、图片目录和只读令牌，之后这里会按目录列出图片。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface()
    }

    private var repositoryHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "shippingbox")
                Text(settings.repo.slug)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer()
                if browser.isLoading { ProgressView().controlSize(.small) }
            }
            HStack(spacing: 8) {
                Label(settings.repo.branch, systemImage: "arrow.triangle.branch")
                    .font(.caption)
                Text("/" + (browser.path.isEmpty ? settings.repo.normalizedDirectory : browser.path))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            HStack(spacing: 10) {
                Button { Task { await reload(force: true) } } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                }
                .secondaryAction()
                .controlSize(.small)
                if browser.path != settings.repo.normalizedDirectory {
                    Button { Task { await goUp() } } label: {
                        Label("上一层", systemImage: "arrow.up.left")
                    }
                    .secondaryAction()
                    .controlSize(.small)
                }
                Spacer()
                Toggle("仅未发送", isOn: $browser.hidesConfirmed)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .labelsHidden()
                Text("仅未发送")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface()
    }

    @ViewBuilder
    private var content: some View {
        if browser.folders.isEmpty && browser.images.isEmpty && !browser.isLoading {
            EmptyStateView(title: "没有可用的图片", message: browser.status ?? "这个目录为空。", systemImage: "photo.on.rectangle")
        } else {
            if !browser.folders.isEmpty {
                SectionTitle("子目录")
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(browser.folders, id: \.path) { folder in
                        Button { Task { await open(folder) } } label: {
                            FolderTile(entry: folder)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            HStack {
                SectionTitle("图片 · \(visibleImages.count)")
                Spacer()
                Button { selectNextBatch() } label: {
                    Label("选下 50 张", systemImage: "wand.and.stars")
                }
                .secondaryAction()
                .controlSize(.small)
                .disabled(browser.images.isEmpty || browser.isFull)
            }
            if browser.truncated {
                NoticeBanner(style: .warning, title: "目录条目过多", message: "GitHub 一次最多返回 1000 条，请把图片分散到子目录。")
            }
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(visibleImages) { image in
                    ImageTile(image: image, repository: settings.repo, selectedOrder: browser.order(of: image), state: deliveryState(for: image), token: accessToken)
                        .onTapGesture { browser.toggle(image) }
                        .contextMenu {
                            Button { preview = image } label: { Label("查看大图", systemImage: "magnifyingglass") }
                            if browser.isSelected(image) {
                                Button { browser.remove(image) } label: { Label("取消选择", systemImage: "xmark.circle") }
                            } else {
                                Button { browser.toggle(image) } label: { Label("加入选择", systemImage: "checkmark.circle") }
                            }
                        }
                }
            }
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("已选 \(browser.selection.count) / 50")
                    .font(.subheadline.weight(.semibold))
                ProgressView(value: Double(browser.selection.count), total: 50)
                    .tint(.teal)
                    .frame(width: 120)
            }
            Spacer(minLength: 4)
            Button { showQueue = true } label: { Image(systemName: "list.number") }
                .secondaryAction()
                .disabled(browser.selection.isEmpty)
            Button { browser.clearSelection() } label: { Image(systemName: "trash") }
                .secondaryAction()
                .disabled(browser.selection.isEmpty)
            Button { confirmSend = true } label: { Label("发送", systemImage: "paperplane.fill") }
                .primaryAction()
                .disabled(!browser.isFull || sender.phase.isActive)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassSurface(cornerRadius: 26)
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    private var queueSheet: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(browser.selection.enumerated()), id: \.element.id) { index, image in
                        HStack(spacing: 12) {
                            Text("\(index + 1)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .frame(width: 26, alignment: .trailing)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(image.name).font(.subheadline).lineLimit(1)
                                Text(image.path).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if let state = deliveryState(for: image) {
                                Text(state == .sent ? "已发送" : "未确认")
                                    .font(.caption2)
                                    .foregroundStyle(state == .sent ? Color.green : Color.orange)
                                if state == .unconfirmed {
                                    Button {
                                        ledger.setState(.sent, image: image, repository: settings.repo, groupTag: settings.groupTag)
                                    } label: {
                                        Image(systemName: "checkmark.circle")
                                    }
                                    .buttonStyle(.borderless)
                                    Button {
                                        ledger.setState(nil, image: image, repository: settings.repo, groupTag: settings.groupTag)
                                    } label: {
                                        Image(systemName: "arrow.uturn.backward.circle")
                                    }
                                    .buttonStyle(.borderless)
                                }
                            }
                            Button { browser.remove(image) } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.borderless)
                        }
                    }
                    .onDelete { offsets in
                        let targets = offsets.map { browser.selection[$0] }
                        targets.forEach { browser.remove($0) }
                    }
                } header: {
                    Text("将按此顺序发送 \(browser.selection.count) 张")
                } footer: {
                    Text("每张图片单独一条 Markdown 消息，文件名与图片在同一条消息里。已确认发送的图片会被跳过。")
                }
            }
            .navigationTitle("发送队列")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showQueue = false }
                }
            }
        }
    }

    private var visibleImages: [RepoImage] {
        guard browser.hidesConfirmed else { return browser.images }
        return browser.images.filter { deliveryState(for: $0) == nil }
    }

    private func deliveryState(for image: RepoImage) -> DeliveryState? {
        ledger.state(for: LedgerKey.make(repository: settings.repo, groupTag: settings.groupTag, image: image))
    }

    private func selectNextBatch() {
        browser.selectNextBatch(from: browser.images) { image in
            deliveryState(for: image) != nil
        }
    }

    private func reload(force: Bool) async {
        do {
            let token = try settings.githubTokenValue()
            accessToken = token
            await browser.load(repository: settings.repo, token: token, force: force)
        } catch let failure as ConsoleFailure {
            accessToken = ""
            browser.present(failure.errorDescription ?? "读取失败。")
        } catch {
            accessToken = ""
            browser.present("读取失败。")
        }
    }

    private func open(_ folder: RepoEntry) async {
        await browser.open(folder, repository: settings.repo, token: accessToken)
    }

    private func goUp() async {
        await browser.goUp(repository: settings.repo, token: accessToken)
    }
}

struct FolderTile: View {
    let entry: RepoEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.teal.opacity(0.12))
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    Image(systemName: "folder.fill")
                        .font(.title2)
                        .foregroundStyle(.teal)
                }
            Text(entry.name)
                .font(.caption)
                .lineLimit(2)
        }
        .contentShape(Rectangle())
    }
}

struct ImageTile: View {
    let image: RepoImage
    let repository: RepoRef
    let selectedOrder: Int?
    let state: DeliveryState?
    let token: String

    @State private var thumbnail: UIImage?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.secondary.opacity(0.12))
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        if let thumbnail {
                            Image(uiImage: thumbnail)
                                .resizable()
                                .scaledToFill()
                        } else if failed {
                            Image(systemName: "photo")
                                .font(.title3)
                                .foregroundStyle(.secondary)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                if let selectedOrder {
                    Text("\(selectedOrder)")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.teal))
                        .padding(6)
                } else if state == .sent {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                        .padding(6)
                }
            }
            Text(image.name)
                .font(.caption)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            HStack(spacing: 4) {
                Text(image.format.displayName)
                Text(image.displaySize)
                if state == .unconfirmed {
                    Text("未确认").foregroundStyle(.orange)
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .task(id: image.id) {
            guard thumbnail == nil else { return }
            let loaded = await ThumbnailStore.shared.load(image, repository: repository, token: token)
            if let loaded {
                thumbnail = loaded
            } else {
                failed = true
            }
        }
    }
}

struct ImagePreview: View {
    let image: RepoImage
    let repository: RepoRef
    let token: String

    @Environment(\.dismiss) private var dismiss
    @State private var picture: UIImage?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.opacity(0.94).ignoresSafeArea()
                if let picture {
                    Image(uiImage: picture)
                        .resizable()
                        .scaledToFit()
                        .padding()
                } else if let failure {
                    Text(failure)
                        .font(.footnote)
                        .foregroundStyle(.white)
                        .padding()
                } else {
                    ProgressView().tint(.white)
                }
            }
            .navigationTitle(image.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("关闭") { dismiss() }
                }
            }
            .task {
                do {
                    let client = GitHubClient(repository: repository, token: token)
                    let data = try await client.data(for: image)
                    if let decoded = UIImage(data: data) {
                        picture = decoded
                    } else {
                        failure = "无法解码这张图片。"
                    }
                } catch let failure as ConsoleFailure {
                    self.failure = failure.errorDescription ?? "加载失败。"
                } catch {
                    self.failure = "加载失败。"
                }
            }
        }
    }
}
