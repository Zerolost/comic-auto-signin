import SwiftUI

struct RunScreen: View {
    @EnvironmentObject private var sender: SendController
    @EnvironmentObject private var ledger: DeliveryLedger
    let goToLibrary: () -> Void

    var body: some View {
        NavigationStack {
            ZStack {
                Backdrop()
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if case .halted(let message) = sender.phase {
                                NoticeBanner(style: .warning, title: "需要人工确认", message: message + " 请先到目标群确认这条消息；程序不会自动重发。")
                            }
                            statusCard
                            logCard
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 40)
                    }
                    .onChange(of: sender.logs.count) { _, _ in
                        guard let last = sender.logs.last else { return }
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            }
            .navigationTitle("发送")
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: phaseSymbol)
                    .font(.title2)
                    .foregroundStyle(phaseColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(phaseTitle).font(.headline)
                    Text(phaseDetail)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            ProgressView(value: sender.progress)
                .tint(phaseColor)
            HStack(alignment: .bottom) {
                metric("已选", "\(sender.total)")
                metric("跳过", "\(sender.skipped)")
                metric("已发送", "\(sender.completed)")
                Spacer()
                if sender.phase.isActive {
                    Button("停止") { sender.cancel() }
                        .secondaryAction()
                } else {
                    Button("去选图") { goToLibrary() }
                        .secondaryAction()
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: 24)
    }

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("运行日志").font(.headline)
                Spacer()
                Text("\(sender.logs.count) 条")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if sender.logs.isEmpty {
                Text("发送进度会显示在这里；日志会自动隐藏令牌、群标识和任何链接。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(sender.logs) { entry in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: levelSymbol(entry.level))
                                .font(.caption2)
                                .foregroundStyle(levelColor(entry.level))
                                .padding(.top, 2)
                            Text(entry.at.formatted(date: .omitted, time: .standard))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                            Text(entry.text)
                                .font(.caption)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .id(entry.id)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(cornerRadius: 24)
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(minWidth: 52, alignment: .leading)
    }

    private var phaseTitle: String {
        switch sender.phase {
        case .idle: return "空闲"
        case .preparing: return "预检中"
        case .sending: return "发送中"
        case .finished: return "已完成"
        case .cancelled: return "已停止"
        case .halted: return "待人工确认"
        case .failed: return "失败"
        }
    }

    private var phaseDetail: String {
        switch sender.phase {
        case .idle:
            if ledger.sentCount == 0 {
                return "还没有发送记录。去素材页选择正好 50 张图片后开始。"
            }
            return "已确认 \(ledger.sentCount) 张，未确认 \(ledger.unconfirmedCount) 张。"
        case .preparing:
            let pending = max(1, sender.total - sender.skipped)
            return "正在预检 \(sender.prepared)/\(pending) 张图片，全部通过后才会发出第一条消息。"
        case .sending:
            if let name = sender.currentName { return "正在发送：" + name }
            return "正在发送…"
        case .finished:
            return "本次确认发送 \(sender.completed) 张，跳过 \(sender.skipped) 张。"
        case .cancelled:
            return "已停止：本次确认发送 \(sender.completed) 张，未发送的图片不会自动重试。"
        case .halted(let message):
            return message
        case .failed(let message):
            return message
        }
    }

    private var phaseSymbol: String {
        switch sender.phase {
        case .idle: return "moon.zzz"
        case .preparing: return "checklist"
        case .sending: return "paperplane.fill"
        case .finished: return "checkmark.seal.fill"
        case .cancelled: return "pause.circle.fill"
        case .halted: return "questionmark.diamond.fill"
        case .failed: return "exclamationmark.octagon.fill"
        }
    }

    private var phaseColor: Color {
        switch sender.phase {
        case .idle: return .secondary
        case .preparing: return .teal
        case .sending: return .teal
        case .finished: return .green
        case .cancelled: return .orange
        case .halted: return .orange
        case .failed: return .red
        }
    }

    private func levelSymbol(_ level: LogEntry.Level) -> String {
        switch level {
        case .info: return "circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .failure: return "xmark.octagon.fill"
        }
    }

    private func levelColor(_ level: LogEntry.Level) -> Color {
        switch level {
        case .info: return .secondary
        case .success: return .green
        case .warning: return .orange
        case .failure: return .red
        }
    }
}
