import SwiftUI

struct SettingsScreen: View {
    private enum PendingAction: String, Identifiable {
        case clearLedger
        case unbind

        var id: String { rawValue }
    }

    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var ledger: DeliveryLedger
    @EnvironmentObject private var pairing: PairingController

    @State private var owner = ""
    @State private var repositoryName = ""
    @State private var branch = "main"
    @State private var directory = ""
    @State private var githubToken = ""
    @State private var appID = ""
    @State private var appSecret = ""
    @State private var notice: String?
    @State private var noticeIsError = false
    @State private var testing = false
    @State private var pendingAction: PendingAction?

    var body: some View {
        NavigationStack {
            ZStack {
                Backdrop()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let notice {
                            NoticeBanner(style: noticeIsError ? .failure : .success, title: noticeIsError ? "操作未完成" : "已完成", message: notice)
                                .onTapGesture { self.notice = nil }
                        }
                        githubCard
                        qqCard
                        pairingCard
                        ledgerCard
                        limitsCard
                    }
                    .padding(16)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("设置")
            .onAppear(perform: synchronize)
            .onChange(of: settings.appID) { _, newValue in
                appID = newValue
            }
            .confirmationDialog("请确认", isPresented: Binding(get: { pendingAction != nil }, set: { if !$0 { pendingAction = nil } }), titleVisibility: .visible, presenting: pendingAction) { action in
                switch action {
                case .clearLedger:
                    Button("清除发送记录", role: .destructive) {
                        ledger.clear()
                        pendingAction = nil
                        show("发送记录已清除。", error: false)
                    }
                case .unbind:
                    Button("解除绑定", role: .destructive) {
                        unbindGroup()
                        pendingAction = nil
                    }
                }
                Button("取消", role: .cancel) { pendingAction = nil }
            } message: { action in
                Text(action == .clearLedger ? "已发送的图片会重新参与发送。" : "解除后需要重新生成配对码并配对。")
            }
        }
    }

    private var githubCard: some View {
        SettingCard(title: "GitHub 仓库", systemImage: "shippingbox", detail: settings.repo.isConfigured ? settings.repo.slug : "未配置") {
            HStack(spacing: 10) {
                field("所有者", text: $owner, prompt: "owner")
                field("仓库名", text: $repositoryName, prompt: "name")
            }
            field("分支", text: $branch, prompt: "main")
            field("图片目录", text: $directory, prompt: "jobs/20261126-示例/images")
            HStack(spacing: 10) {
                Button("保存仓库") { saveRepository() }
                    .primaryAction()
                Button(testing ? "正在检查…" : "测试连接") { testConnection() }
                    .secondaryAction()
                    .disabled(testing)
            }
            Divider().opacity(0.35)
            secureField("GitHub 个人访问令牌（公开仓库可留空）", text: $githubToken, prompt: "github_pat_…")
            HStack(spacing: 10) {
                Button("保存令牌") { saveToken() }
                    .primaryAction()
                    .disabled(githubToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if settings.hasGitHubToken {
                    Button("移除令牌", role: .destructive) { clearToken() }
                        .secondaryAction()
                }
                Spacer(minLength: 4)
                Label(settings.hasGitHubToken ? "已保存" : "未保存", systemImage: settings.hasGitHubToken ? "checkmark.seal.fill" : "key.slash")
                    .font(.caption)
                    .foregroundStyle(settings.hasGitHubToken ? Color.green : Color.secondary)
            }
            Text("公开仓库可以留空令牌；留空时只读取公开内容。令牌只写入钥匙串，不会出现在界面、日志或文件里。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var qqCard: some View {
        SettingCard(title: "QQ 官方机器人", systemImage: "bubble.left.and.bubble.right", detail: settings.appID.isEmpty ? "未配置" : "AppID " + settings.appID) {
            field("AppID", text: $appID, prompt: "1020xxxxx")
                .keyboardType(.numberPad)
            Button("保存 AppID") { saveAppID() }
                .primaryAction()
            secureField("AppSecret", text: $appSecret, prompt: "机器人密钥")
            HStack(spacing: 10) {
                Button("保存 AppSecret") { saveSecret() }
                    .primaryAction()
                    .disabled(appSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if settings.hasAppSecret {
                    Button("移除密钥", role: .destructive) { clearSecret() }
                        .secondaryAction()
                }
                Spacer(minLength: 4)
                Label(settings.hasAppSecret ? "已保存" : "未保存", systemImage: settings.hasAppSecret ? "checkmark.seal.fill" : "key.slash")
                    .font(.caption)
                    .foregroundStyle(settings.hasAppSecret ? Color.green : Color.secondary)
            }
            Text("AppID 保存在本机偏好设置；AppSecret 与群标识只写入钥匙串，并按 AppID 绑定。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var pairingCard: some View {
        SettingCard(title: "目标群绑定", systemImage: "person.2.badge.gearshape", detail: settings.groupFingerprint.map { "群标识 ··" + $0 } ?? "未绑定") {
            pairingContent
        }
    }

    @ViewBuilder
    private var pairingContent: some View {
        switch pairing.phase {
        case .idle:
            pairingIntroduction
            startPairingButton
            if settings.groupFingerprint != nil {
                Button("解除已有绑定", role: .destructive) { pendingAction = .unbind }
                    .secondaryAction()
            }
        case .connecting:
            HStack(spacing: 10) {
                ProgressView()
                Text("正在连接 QQ 事件网关…").font(.footnote)
            }
            Button("取消") { pairing.cancel() }
                .secondaryAction()
        case .waiting:
            waitingContent
        case .linked:
            Label("已绑定目标群，群标识只保存在钥匙串", systemImage: "checkmark.seal.fill")
                .font(.footnote)
                .foregroundStyle(.green)
            Button("解除绑定", role: .destructive) { pendingAction = .unbind }
                .secondaryAction()
        case .expired:
            NoticeBanner(style: .warning, title: "配对码已过期", message: "请重新生成配对码，并在 5 分钟内于目标群发送。")
            startPairingButton
        case .failed(let message):
            NoticeBanner(style: .failure, title: "配对失败", message: message)
            startPairingButton
        }
    }

    private var pairingIntroduction: some View {
        Text("生成一次性配对码后，在目标群里 @机器人 并发送这 6 位数字。机器人会在本机通过官方事件网关读取该群的群标识，不需要手动复制。")
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var startPairingButton: some View {
        Button("生成配对码并连接") { beginPairing() }
            .primaryAction()
            .disabled(settings.appID.isEmpty || !settings.hasAppSecret)
    }

    private var waitingContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("在目标群里 @机器人，发送下面的配对码：")
                .font(.footnote)
            Text(pairing.code)
                .font(.system(size: 36, weight: .bold, design: .monospaced))
                .tracking(6)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            HStack {
                Label("\(pairing.remaining) 秒后过期", systemImage: "timer")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("延长 2 分钟") { pairing.extend() }
                    .secondaryAction()
                Spacer()
                Button("取消") { pairing.cancel() }
                    .secondaryAction()
            }
            Text("配对码只用于这一次绑定，成功后立即失效；群标识不会显示在界面上，也无法从本机以外读取。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var ledgerCard: some View {
        SettingCard(title: "发送记录", systemImage: "checkmark.circle", detail: "已确认 \(ledger.sentCount)") {
            Text("已确认发送 \(ledger.sentCount) 张，状态未确认 \(ledger.unconfirmedCount) 张。")
                .font(.footnote)
            Text("续发会跳过已确认的图片；状态未确认的图片也不会自动重发。清除记录后才会允许重新发送全部图片。")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Button("清除发送记录", role: .destructive) { pendingAction = .clearLedger }
                .secondaryAction()
        }
    }

    private var limitsCard: some View {
        SettingCard(title: "使用限制", systemImage: "shield.lefthalf.filled", detail: "50 张 / 批") {
            VStack(alignment: .leading, spacing: 6) {
                bullet("每批正好 50 张，逐张单独发送，每张一条 Markdown 消息，图片与文件名在同一条消息里。")
                bullet("支持 jpg / jpeg / png / gif / webp，每张不超过 10 MB；发送前会全部预检，不通过则一条都不发。")
                bullet("单条之间固定间隔 4 秒，低于 QQ 群主动消息的频控上限；单群每天上限由 QQ 平台决定。")
                bullet("图片先上传到 QQ 素材库（prepare → 直传 → complete），全程不使用任何公网图片地址。")
                bullet("素材库单机器人上限 100 张，名额不足时会在预检后按最旧顺序清理，已发出的消息不受影响。")
                bullet("消息请求一旦超时或网络中断，程序立即停止并把该图标记为待人工确认，绝不自动重发。")
                bullet("不做后台保活；离开 App 会中断发送，重新进入后会从未确认的位置继续。")
            }
        }
    }

    private func field(_ title: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(prompt, text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .font(.system(.subheadline, design: .monospaced))
                .padding(10)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func secureField(_ title: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            SecureField(prompt, text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .privacySensitive()
                .font(.system(.subheadline, design: .monospaced))
                .padding(10)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bullet(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "circle.fill")
                .font(.system(size: 4))
                .foregroundStyle(.teal)
                .padding(.top, 6)
            Text(text)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func synchronize() {
        owner = settings.repo.owner
        repositoryName = settings.repo.name
        branch = settings.repo.branch
        directory = settings.repo.directory
        appID = settings.appID
        githubToken = ""
        appSecret = ""
        settings.refreshSecrets()
    }

    private func show(_ message: String, error: Bool) {
        notice = message
        noticeIsError = error
    }

    private func saveRepository() {
        do {
            try settings.saveRepository(owner: owner, name: repositoryName, branch: branch, directory: directory)
            show("仓库设置已保存：" + settings.repo.slug, error: false)
        } catch let failure as ConsoleFailure {
            show(failure.errorDescription ?? "保存失败。", error: true)
        } catch {
            show("保存失败。", error: true)
        }
    }

    private func saveToken() {
        do {
            try settings.saveGitHubToken(githubToken)
            githubToken = ""
            show("GitHub 令牌已写入钥匙串。", error: false)
        } catch let failure as ConsoleFailure {
            show(failure.errorDescription ?? "保存失败。", error: true)
        } catch {
            show("保存失败。", error: true)
        }
    }

    private func clearToken() {
        do {
            try settings.clearGitHubToken()
            githubToken = ""
            show("GitHub 令牌已移除。", error: false)
        } catch {
            show("无法移除令牌。", error: true)
        }
    }

    private func saveAppID() {
        do {
            try settings.saveAppID(appID)
            show("AppID 已保存。", error: false)
        } catch let failure as ConsoleFailure {
            show(failure.errorDescription ?? "保存失败。", error: true)
        } catch {
            show("保存失败。", error: true)
        }
    }

    private func saveSecret() {
        do {
            try settings.saveAppSecret(appSecret)
            appSecret = ""
            show("AppSecret 已写入钥匙串。", error: false)
        } catch let failure as ConsoleFailure {
            show(failure.errorDescription ?? "保存失败。", error: true)
        } catch {
            show("保存失败。", error: true)
        }
    }

    private func clearSecret() {
        do {
            try settings.clearAppSecret()
            appSecret = ""
            show("AppSecret 已移除。", error: false)
        } catch {
            show("无法移除 AppSecret。", error: true)
        }
    }

    private func beginPairing() {
        do {
            let credentials = try settings.qqCredentials()
            pairing.begin(credentials: credentials) { openID in
                do {
                    guard settings.appID == credentials.appID else { throw ConsoleFailure.configuration("AppID 已更换，请重新配对。") }
                    try settings.storeGroupOpenID(openID)
                    show("已绑定目标群，群标识已写入钥匙串。", error: false)
                } catch {
                    show("已收到群标识，但写入钥匙串失败，请重试。", error: true)
                }
            }
        } catch let failure as ConsoleFailure {
            show(failure.errorDescription ?? "无法开始配对。", error: true)
        } catch {
            show("无法开始配对。", error: true)
        }
    }

    private func unbindGroup() {
        do {
            try settings.unbindGroup()
            pairing.cancel()
            show("目标群绑定已解除。", error: false)
        } catch {
            show("无法解除绑定。", error: true)
        }
    }

    private func testConnection() {
        testing = true
        Task {
            defer { testing = false }
            do {
                let repo = try RepositoryValidator.validate(owner: owner, name: repositoryName, branch: branch, directory: directory)
                let typed = githubToken.trimmingCharacters(in: .whitespacesAndNewlines)
                let token = typed.isEmpty ? try settings.githubTokenValue() : typed
                let summary = try await GitHubClient(repository: repo, token: token).verify()
                let visibility = summary.isPrivate ? "私有" : "公开"
                show("已连接 \(summary.fullName)（\(visibility)）· 目录内 \(summary.imageCount) 张图片、\(summary.folderCount) 个子目录。", error: false)
            } catch let failure as ConsoleFailure {
                show(failure.errorDescription ?? "连接失败。", error: true)
            } catch {
                show("连接失败。", error: true)
            }
        }
    }
}
