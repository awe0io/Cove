import UIKit

/// 切到后台后向系统多要一点时间，把手头的事做完。
@MainActor final class BackgroundTime {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    static func run(_ work: @escaping @MainActor () async -> Void) {
        let time = BackgroundTime()
        time.identifier = UIApplication.shared.beginBackgroundTask { time.end() }
        Task {
            await work()
            time.end()
        }
    }

    private func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
