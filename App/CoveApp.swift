import SwiftUI

@main struct CoveApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup { RootView().environment(model) }
            // 后台传完一批块，系统把 App 叫起来接着传下一块。
            .backgroundTask(.urlSession(BackgroundUploader.identifier)) { [model] in
                await model.account?.uploads.continueInBackground()
            }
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
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var actions = account.actions
        @Bindable var uploads = account.uploads
        TabView {
            Tab("文件", systemImage: "folder") { FilesView(account: account) }
            Tab("我", systemImage: "person.crop.circle") { MeView(account: account) }
        }
        .tabBarMinimizeBehavior(.never)
        .modifier(BottomAccessory(actions: account.actions, uploads: account.uploads))
        .modifier(NoticeOverlay(actions: account.actions))
        .sheet(item: $actions.destinationRequest) { DestinationPicker(request: $0, account: account) }
        .sheet(item: $actions.shareRequest) { ShareSheet(files: $0.files, account: account) }
        .sheet(item: $uploads.asking) { ConflictView(item: $0, uploads: account.uploads) }
        .environment(\.fileCache, account.files)
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                account.actions.settleInBackground()
                BackgroundTime.run { await account.uploads.continueInBackground() }
            case .active: account.uploads.wake()
            default: break
            }
        }
    }
}
