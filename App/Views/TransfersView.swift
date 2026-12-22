import CoveKit
import SwiftUI

extension UploadCenter {
    /// 有没有要在底栏上方说的。
    var hasNews: Bool { preparing > 0 || justFinished || items.contains { $0.stage != .done } }

    /// “我”页那一行的行尾。
    var summary: String {
        if !conflicts.isEmpty { return "\(conflicts.count) 项重名" }
        if !active.isEmpty || preparing > 0 { return "正在上传 \(active.count + preparing) 项" }
        return failed.isEmpty ? "" : "\(failed.count) 项没传成"
    }
}

/// 底栏上方那一条：圆环 + 几项 + 还要多久。
struct TransferBar: View {
    let uploads: UploadCenter

    var body: some View {
        HStack(spacing: 12) {
            icon.frame(width: 24, height: 24)
            Text(title).font(.subheadline.weight(.medium)).foregroundStyle(color).lineLimit(1)
            Spacer(minLength: 8)
            if let detail { Text(detail).font(.footnote).monospacedDigit().foregroundStyle(.secondary).lineLimit(1) }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityHint("打开传输列表")
    }

    private var isWorking: Bool { !uploads.active.isEmpty || uploads.preparing > 0 }
    private var isWaiting: Bool { !uploads.active.isEmpty && !uploads.offline.isEmpty }

    @ViewBuilder private var icon: some View {
        if isWorking {
            if uploads.active.isEmpty { ProgressView() } else { ProgressRing(fraction: uploads.totalFraction) }
        } else if uploads.justFinished {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        } else {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(color)
        }
    }

    private var title: String {
        if isWaiting { return "等待网络" }
        if !uploads.active.isEmpty { return "正在上传 \(uploads.active.count) 项" }
        if uploads.preparing > 0 { return "正在读取 \(uploads.preparing) 项" }
        if uploads.justFinished { return "全部传完" }
        if !uploads.conflicts.isEmpty { return "\(uploads.conflicts.count) 项重名，点这里处理" }
        return "\(uploads.failed.count) 项没传成，点这里查看"
    }

    private var color: Color {
        if isWaiting { return .blue }
        if isWorking { return .primary }
        if uploads.justFinished { return .green }
        return uploads.conflicts.isEmpty ? .red : .blue
    }

    private var detail: String? {
        guard !isWaiting, let seconds = uploads.remaining, !uploads.active.isEmpty else { return nil }
        if seconds < 60 { return "不到 1 分钟" }
        return "约 \(Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes], width: .wide, maximumUnitCount: 2)))"
    }
}

/// 圆环进度。
struct ProgressRing: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color(.systemFill), lineWidth: 3)
            Circle().trim(from: 0, to: fraction)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(1.5)
        .animation(.linear(duration: 0.3), value: fraction)
        .accessibilityElement()
        .accessibilityLabel("进度")
        .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
    }
}

/// 正在上传的一行，文件夹里和传输列表里共用。
struct UploadRow: View {
    let item: UploadItem
    let uploads: UploadCenter

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: FileKind(name: item.name).image)
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 40, height: 40)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Text(status).font(.footnote).monospacedDigit().foregroundStyle(color).lineLimit(2)
            }
            Spacer(minLength: 8)
            trailing
        }
        .frame(minHeight: 44)
        .swipeActions(edge: .trailing) {
            Button(item.stage == .done ? "移除" : "取消上传", systemImage: "xmark", role: .destructive) { uploads.remove(item) }
        }
    }

    @ViewBuilder private var trailing: some View {
        switch item.stage {
        case .waiting, .uploading: ProgressRing(fraction: uploads.fraction(item)).frame(width: 26, height: 26)
        case .finishing: ProgressView()
        case .conflict:
            Menu("处理") { ConflictButtons { uploads.resolve(item, $0, wholeBatch: false) } }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
        case .failed:
            Button("重试") { uploads.retry(item) }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("已传完")
        }
    }

    private var status: String {
        let size = item.size.formatted(.byteCount(style: .file))
        if uploads.offline.contains(item.id) { return "等待网络" }
        return switch item.stage {
        case .waiting: "等待上传 · \(size)"
        case .uploading: "\(uploads.fraction(item).formatted(.percent.precision(.fractionLength(0)))) · \(size)"
        case .finishing: "正在完成处理"
        case .conflict: "这里已经有同名的文件"
        case .failed(let reason): reason
        case .done: size
        }
    }

    private var color: Color {
        if uploads.offline.contains(item.id) { return .blue }
        return switch item.stage {
        case .failed: .red
        case .conflict: .blue
        default: .secondary
        }
    }
}

struct TransfersView: View {
    let uploads: UploadCenter
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let unfinished = uploads.items.filter { $0.stage != .done }
        let done = uploads.items.filter { $0.stage == .done }
        List {
            if !unfinished.isEmpty {
                Section { ForEach(unfinished) { UploadRow(item: $0, uploads: uploads) } }
            }
            if !done.isEmpty {
                Section("已传完") { ForEach(done.reversed()) { UploadRow(item: $0, uploads: uploads) } }
            }
        }
        .animation(Motion.standard(reduceMotion), value: uploads.items.map(\.id))
        .contentMargins(.top, 8, for: .scrollContent)
        .overlay {
            if uploads.items.isEmpty {
                ContentUnavailableView("没有正在上传的文件", systemImage: "arrow.up.circle", description: Text("在文件夹里点右上角的加号上传。"))
            }
        }
        .navigationTitle("传输")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if uploads.failed.count > 1 {
                ToolbarItem(placement: .topBarTrailing) { Button("全部重试") { uploads.retryAll() } }
            } else if !done.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { Button("清除已传完") { uploads.clearDone() } }
            }
        }
    }
}

private struct ConflictButtons: View {
    let choose: (UploadItem.Resolution) -> Void

    var body: some View {
        Button("保留两者", systemImage: "plus.square.on.square") { choose(.keepBoth) }
        Button("覆盖", systemImage: "arrow.triangle.2.circlepath") { choose(.overwrite) }
        Button("跳过", systemImage: "forward") { choose(.skip) }
    }
}

/// 重名时问一次怎么办。往下拉就是先放着，之后在传输列表里处理。
struct ConflictView: View {
    let item: UploadItem
    let uploads: UploadCenter
    @State private var appliesToAll = false

    private var othersInBatch: Int { uploads.items.count { $0.batch == item.batch && $0.id != item.id && $0.stage != .done } }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ConflictButtons { uploads.resolve(item, $0, wholeBatch: appliesToAll) }.foregroundStyle(.primary)
                } header: {
                    Text("“\(item.originalName)”已经存在").textCase(nil)
                } footer: {
                    Text("保留两者会给新的加上编号。覆盖后，旧的内容会换成新的。")
                }
                if othersInBatch > 0 {
                    Toggle("这次选的其他文件也这样处理", isOn: $appliesToAll)
                }
            }
            .navigationTitle("有同名的文件")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
    }
}
