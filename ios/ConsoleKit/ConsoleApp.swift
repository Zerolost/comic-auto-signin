import SwiftUI

@main
struct QQBotConsoleApp: App {
    @StateObject private var settings = SettingsStore()
    @StateObject private var ledger = DeliveryLedger()
    @StateObject private var sender = SendController()
    @StateObject private var pairing = PairingController()
    @StateObject private var library = LibraryModel()
    @StateObject private var media = MediaRegistry()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings)
                .environmentObject(ledger)
                .environmentObject(sender)
                .environmentObject(pairing)
                .environmentObject(library)
                .environmentObject(media)
                .tint(.teal)
        }
    }
}

struct RootView: View {
    enum RootTab: Hashable {
        case library
        case run
        case settings
    }

    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var ledger: DeliveryLedger
    @EnvironmentObject private var sender: SendController
    @EnvironmentObject private var library: LibraryModel
    @EnvironmentObject private var media: MediaRegistry
    @Environment(\.scenePhase) private var scenePhase

    @State private var tab: RootTab = .library
    @State private var alertText: String?

    var body: some View {
        TabView(selection: $tab) {
            LibraryScreen(start: startSelected)
                .tabItem { Label("素材", systemImage: "photo.on.rectangle.angled") }
                .tag(RootTab.library)
            RunScreen(goToLibrary: { tab = .library })
                .tabItem { Label("发送", systemImage: "paperplane") }
                .tag(RootTab.run)
            SettingsScreen()
                .tabItem { Label("设置", systemImage: "slider.horizontal.3") }
                .tag(RootTab.settings)
        }
        .tint(.teal)
        .onChange(of: sender.phase) { _, newValue in
            if newValue.isActive { tab = .run }
        }
        .onChange(of: scenePhase) { _, newValue in
            if newValue == .active { settings.refreshSecrets() }
        }
        .alert("无法开始", isPresented: Binding(get: { alertText != nil }, set: { if !$0 { alertText = nil } })) {
            Button("好", role: .cancel) { alertText = nil }
        } message: {
            Text(alertText ?? "")
        }
    }

    private func startSelected() {
        do {
            guard settings.repo.isConfigured else {
                throw ConsoleFailure.configuration("请先在设置中填写 GitHub 仓库、分支和图片目录。")
            }
            guard library.selection.count == LibraryModel.maximumSelection else {
                throw ConsoleFailure.invalidSelection("请正好选择 50 张图片。")
            }
            let token = try settings.githubTokenValue()
            let credentials = try settings.qqCredentials()
            let group = try settings.groupOpenIDValue()
            let job = SendJob(repository: settings.repo, githubToken: token, credentials: credentials, groupOpenID: group, groupTag: settings.groupTag, images: library.selection)
            sender.start(job: job, ledger: ledger, registry: media)
            tab = .run
        } catch let failure as ConsoleFailure {
            alertText = failure.errorDescription ?? "配置不完整。"
        } catch {
            alertText = "配置不完整。"
        }
    }
}

struct GlassSurfaceModifier: ViewModifier {
    var cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}

struct PrimaryActionModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glassProminent)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}

struct SecondaryActionModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.buttonStyle(.glass)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

extension View {
    func glassSurface(cornerRadius: CGFloat = 20) -> some View {
        modifier(GlassSurfaceModifier(cornerRadius: cornerRadius))
    }

    func primaryAction() -> some View {
        modifier(PrimaryActionModifier())
    }

    func secondaryAction() -> some View {
        modifier(SecondaryActionModifier())
    }
}

struct Backdrop: View {
    var body: some View {
        LinearGradient(colors: [Color.teal.opacity(0.20), Color.indigo.opacity(0.12), Color.clear], startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}

struct NoticeBanner: View {
    enum Style {
        case failure
        case warning
        case success
        case info
    }

    let style: Style
    let title: String
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var symbol: String {
        switch style {
        case .failure: return "exclamationmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .success: return "checkmark.seal.fill"
        case .info: return "info.circle.fill"
        }
    }

    private var tint: Color {
        switch style {
        case .failure: return .red
        case .warning: return .orange
        case .success: return .green
        case .info: return .teal
        }
    }
}

struct SectionTitle: View {
    private let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
    }
}

struct EmptyStateView: View {
    let title: String
    let message: String
    let systemImage: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 16)
        .glassSurface()
    }
}

struct SettingCard<Content: View>: View {
    private let title: String
    private let systemImage: String
    private let detail: String
    private let content: Content

    init(title: String, systemImage: String, detail: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.systemImage = systemImage
        self.detail = detail
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: systemImage).foregroundStyle(.teal)
                Text(title).font(.headline)
                Spacer(minLength: 8)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: 24)
    }
}
