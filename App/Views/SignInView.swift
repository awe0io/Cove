import CoveKit
import SwiftUI

/// 分步登录：一次只问一项，做完的收成顶上的小条，点了能回去改。
struct SignInView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = SignInModel()
    @FocusState private var isFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                finished
                Text(title)
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                    .contentTransition(.opacity)
                if model.step == .captcha { captchaImage }
                field
                    .focused($isFocused)
                    .font(.body)
                    .padding(.horizontal, 20)
                    .frame(minHeight: 53)
                    .background(Color.coveSurface, in: .rect(cornerRadius: 26, style: .continuous))
                    .modifier(Shake(trigger: model.failures, enabled: !reduceMotion))
                Text(model.problem ?? hint)
                    .font(.footnote)
                    .foregroundStyle(model.problem == nil ? Color.secondary : Color.red)
                    .padding(.horizontal, 20)
                OnboardingButton(title: model.step < .password ? "继续" : "登录", isWorking: model.isWorking, action: submit)
                    .disabled(!model.canSubmit)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
            }
            .padding(.horizontal, 16)
            .padding(.top, 48)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .animation(Motion.standard(reduceMotion), value: model.step)
        .sensoryFeedback(.success, trigger: model.step) { old, new in new > old }
        .sensoryFeedback(.error, trigger: model.failures)
        .onChange(of: model.step) { isFocused = true }
        .onChange(of: model.oneTimeCode) { _, code in
            // 只留数字，满 6 位自动提交。
            let digits = String(code.filter(\.isWholeNumber).prefix(6))
            if digits != code { model.oneTimeCode = digits } else if digits.count == 6 { submit() }
        }
        .onAppear { isFocused = true }
    }

    private var title: String {
        switch model.step {
        case .server: "你的服务器地址"
        case .email: "登录邮箱"
        case .password: "密码"
        case .captcha: "图里写的是什么"
        case .oneTimeCode: "两步验证码"
        }
    }

    private var hint: String {
        switch model.step {
        case .server: app.signInNotice ?? "就是平时在浏览器里打开网盘的地址。"
        case .email: "已连上“\(model.site?.title ?? "Cloudreve")”。"
        case .password: "密码只用来登录，不会存下来。"
        case .captcha: "看不清就点图片换一张。"
        case .oneTimeCode: "打开验证器 App，输入 6 位数字。"
        }
    }

    @ViewBuilder private var field: some View {
        switch model.step {
        case .server:
            TextField("cloud.example.com", text: $model.serverText)
                .keyboardType(.URL).textContentType(.URL).submitLabel(.continue)
                .textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit(submit)
        case .email:
            TextField("you@example.com", text: $model.email)
                .keyboardType(.emailAddress).textContentType(.username).submitLabel(.continue)
                .textInputAutocapitalization(.never).autocorrectionDisabled().onSubmit(submit)
        case .password:
            SecureField("密码", text: $model.password)
                .textContentType(.password).submitLabel(.go).onSubmit(submit)
        case .captcha:
            TextField("验证码", text: $model.captchaText)
                .textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go).onSubmit(submit)
        case .oneTimeCode:
            TextField("6 位数字", text: $model.oneTimeCode)
                .keyboardType(.numberPad).textContentType(.oneTimeCode).monospacedDigit()
        }
    }

    @ViewBuilder private var finished: some View {
        if model.step > .server {
            VStack(spacing: 8) {
                summary("server.rack", model.server?.display ?? "", step: .server)
                if model.step > .email { summary("envelope", model.email, step: .email) }
            }
        }
    }

    private func summary(_ icon: String, _ text: String, step: SignInModel.Step) -> some View {
        Button { model.edit(step) } label: {
            HStack(spacing: 12) {
                Image(systemName: icon).foregroundStyle(.secondary).frame(width: 24)
                Text(text).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                Text("修改").foregroundStyle(Color.accentColor)
            }
            .font(.subheadline)
            .padding(.horizontal, 20)
            .frame(minHeight: 44)
            .background(Color.coveSurface, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityHint("点两下回去修改")
        .transition(.opacity)
    }

    private var captchaImage: some View {
        Button { Task { await model.reloadCaptcha() } } label: {
            Group {
                if let data = model.captcha?.imageData, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 72)
            .background(.white, in: .rect(cornerRadius: 16, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("图片验证码，点两下换一张")
    }

    private func submit() {
        Task {
            guard let (server, account) = await model.submit() else { return }
            app.signIn(server, account)
        }
    }
}

/// 出错时左右晃一下。
private struct Shake: ViewModifier {
    let trigger: Int
    let enabled: Bool

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: CGFloat.zero, trigger: enabled ? trigger : 0) { view, x in
            view.offset(x: x)
        } keyframes: { _ in
            KeyframeTrack {
                CubicKeyframe(-8, duration: 0.07)
                CubicKeyframe(7, duration: 0.07)
                CubicKeyframe(-4, duration: 0.07)
                CubicKeyframe(0, duration: 0.07)
            }
        }
    }
}
