import SwiftUI

@main struct CoveApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup { RootView().environment(model) }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("hasSeenWelcome") private var hasSeenWelcome = false

    var body: some View {
        ZStack {
            Color.coveBackground.ignoresSafeArea()
            if let account = model.account {
                MainView(account: account).id(account.id).transition(.opacity)
            } else if hasSeenWelcome {
                SignInView().transition(.opacity)
            } else {
                WelcomeView { hasSeenWelcome = true }.transition(.opacity)
            }
        }
        .animation(Motion.gentle(reduceMotion), value: model.account?.id)
        .animation(Motion.gentle(reduceMotion), value: hasSeenWelcome)
    }
}

struct MainView: View {
    let account: ActiveAccount

    var body: some View {
        TabView {
            Tab("文件", systemImage: "folder") { FilesView(account: account) }
            Tab("我", systemImage: "person.crop.circle") { MeView(account: account) }
        }
        .tabBarMinimizeBehavior(.never)
    }
}
