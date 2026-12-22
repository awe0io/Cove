import SwiftUI

/// 动效参数集中在这里。减弱动态效果时换成缓动，不回弹。
enum Motion {
    static func standard(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.18) : .interpolatingSpring(stiffness: 210, damping: 28)
    }

    static func gentle(_ reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.2) : .spring(duration: 0.36, bounce: 0.1)
    }
}

extension Color {
    /// 所有页面同一个底色，上面放白色分组。
    static let coveBackground = Color(uiColor: .systemGroupedBackground)
    static let coveSurface = Color(uiColor: .secondarySystemGroupedBackground)
}

/// 引导流程里唯一的提交按钮：居中的玻璃胶囊，不整宽。
struct OnboardingButton: View {
    let title: String
    var isWorking = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Text(title).opacity(isWorking ? 0 : 1)
                if isWorking { ProgressView() }
            }
            .font(.body.weight(.semibold))
            .frame(width: 188, height: 30)
        }
        .buttonStyle(.glassProminent)
        .buttonBorderShape(.capsule)
        .accessibilityLabel(isWorking ? "\(title)，请稍候" : title)
    }
}
