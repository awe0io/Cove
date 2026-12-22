import CoveKit
import SwiftUI

struct MeView: View {
    let account: ActiveAccount

    @Environment(AppModel.self) private var app
    @State private var capacity: Capacity?
    @State private var isConfirmingSignOut = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 4) {
                        Text(account.user.nickname.prefix(1).uppercased())
                            .font(.system(size: 44, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 104, height: 104)
                            .background(Color.accentColor, in: .circle)
                            .padding(.bottom, 8)
                            .accessibilityHidden(true)
                        Text(account.user.nickname).font(.title2.bold())
                        if let email = account.user.email {
                            Text(email).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                Section {
                    storage
                    LabeledContent("服务器", value: account.server.display)
                }
                Section {
                    NavigationLink {
                        TransfersView(uploads: account.uploads).hidesTabBarWithTransition()
                    } label: {
                        LabeledContent("传输", value: account.uploads.summary)
                    }
                    NavigationLink("我的分享") { SharesView(shares: account.shares).hidesTabBarWithTransition() }
                    NavigationLink("回收站") { TrashView(account: account) }
                }
                Section {
                    Button("退出登录", role: .destructive) { isConfirmingSignOut = true }
                        .confirmationDialog(signOutWarning, isPresented: $isConfirmingSignOut, titleVisibility: .visible) {
                            Button("退出登录", role: .destructive) { app.signOut() }
                        }
                }
            }
            .task { capacity = try? await account.client.capacity() }
        }
    }

    private var signOutWarning: String {
        let count = account.uploads.items.count { $0.stage != .done }
        return count > 0 ? "还有 \(count) 项没传完，退出后会取消。" : "退出后要重新输入密码才能登录。"
    }

    private var storage: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("空间") {
                if let capacity {
                    Text("已用 \(size(capacity.used))，共 \(size(capacity.total))")
                        .foregroundStyle(isNearlyFull ? Color.red : Color.secondary)
                } else {
                    Text("—")
                }
            }
            ProgressView(value: usedFraction)
                .tint(isNearlyFull ? .red : .accentColor)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
    }

    private var usedFraction: Double {
        guard let capacity, capacity.total > 0 else { return 0 }
        return min(1, max(0, Double(capacity.used) / Double(capacity.total)))
    }

    private var isNearlyFull: Bool { usedFraction > 0.9 }
    private func size(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }
}
