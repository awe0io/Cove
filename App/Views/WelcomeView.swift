import SwiftUI

/// 第一次打开时的欢迎页，版式和出场节奏照 Beam。看过一次就不再出现。
struct WelcomeView: View {
    let onContinue: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isTitleVisible = false
    @State private var visibleFeatures = 0
    @State private var isActionVisible = false
    @State private var continued = 0

    private let features: [(icon: String, title: String, detail: String)] = [
        ("folder", "你的网盘，随身带着", "连上自己的 Cloudreve，文件都在手边。"),
        ("arrow.up.arrow.down", "整理起来很顺手", "文件夹逐级浏览，按名字、时间、大小排序。"),
        ("lock.shield", "只连你的服务器", "Cove 没有自己的服务器，密码也不会存下来。"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("欢迎使用")
                    Text("Cove").foregroundStyle(Color.accentColor)
                }
                .font(.largeTitle.bold())
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                .reveal(isTitleVisible, rise: 14, reduceMotion: reduceMotion, animation: .easeOut(duration: 0.34))

                VStack(alignment: .leading, spacing: 20) {
                    ForEach(features.indices, id: \.self) { index in
                        row(index).reveal(
                            index < visibleFeatures, rise: 18, reduceMotion: reduceMotion,
                            animation: .spring(response: 0.58, dampingFraction: 0.86)
                        )
                    }
                }
            }
            .padding(.top, 72)
            .padding(.horizontal, 42)
            .frame(maxWidth: 520, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 16) {
                Text("Cove 是第三方客户端，和 Cloudreve 官方没有关系。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                OnboardingButton(title: "继续") {
                    continued += 1
                    onContinue()
                }
                .disabled(!isActionVisible)
            }
            .padding(.horizontal, 42)
            .padding(.bottom, 8)
            .reveal(isActionVisible, rise: 16, reduceMotion: reduceMotion, animation: .spring(response: 0.56, dampingFraction: 0.84))
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: isTitleVisible) { _, visible in visible }
        .sensoryFeedback(.impact(flexibility: .soft), trigger: visibleFeatures) { old, new in new > old }
        .sensoryFeedback(.success, trigger: isActionVisible) { _, visible in visible }
        .sensoryFeedback(.selection, trigger: continued)
        .task { await playEntrance() }
    }

    private func row(_ index: Int) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: features[index].icon)
                .font(.title)
                .foregroundStyle(Color.accentColor)
                .frame(width: 42)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(features[index].title).font(.headline)
                Text(features[index].detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func playEntrance() async {
        guard !isActionVisible else { return }
        do {
            try await Task.sleep(for: .seconds(0.12))
            isTitleVisible = true
            try await Task.sleep(for: .seconds(0.34))
            for count in 1...features.count {
                visibleFeatures = count
                try await Task.sleep(for: .seconds(0.10))
            }
            try await Task.sleep(for: .seconds(0.10))
            isActionVisible = true
        } catch {}
    }
}

private extension View {
    func reveal(_ visible: Bool, rise: CGFloat, reduceMotion: Bool, animation: Animation) -> some View {
        opacity(visible ? 1 : 0)
            .offset(y: visible || reduceMotion ? 0 : rise)
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : animation, value: visible)
    }
}
