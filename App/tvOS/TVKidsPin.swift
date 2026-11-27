import AMDBCore
import AMDBKit
import SwiftUI

/// The PIN pad for the remote: four dots, a 3×4 grid of digits (1-2-3 / 4-5-6 / 7-8-9 / 0 and delete, focus starts on
/// 1), "Forgot PIN?" (put.io's code sign-in with the account this app uses) and Cancel. The digits are never logged.
struct TVPinPadView: View {
    let model: PinEntryModel
    var cancel: (() -> Void)?
    @State private var forgetting = false
    @FocusState private var focused: Key?

    private enum Key: Hashable { case digit(Int), delete, forgot, cancel }

    /// Where focus starts: 1, or "Forgot PIN?" when no digits can be typed (no PIN set yet, or the wait after too many
    /// tries).
    private var startKey: Key { model.keysEnabled || !model.canForget ? .digit(1) : .forgot }

    var body: some View {
        VStack(spacing: 30) {
            Text(model.title)
                .font(.system(size: 52, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 28) {
                ForEach(0..<KidsPin.digits, id: \.self) { index in
                    Circle()
                        .fill(index < model.digits.count ? Color.white : .clear)
                        .overlay(Circle().strokeBorder(.white.opacity(0.8), lineWidth: 3))
                        .frame(width: 28, height: 28)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("\(model.digits.count) of \(KidsPin.digits) digits")
            Text(model.notice ?? " ")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(Theme.poor)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 1100)
                .fixedSize(horizontal: false, vertical: true)
            Grid(horizontalSpacing: 26, verticalSpacing: 22) {
                ForEach([[1, 2, 3], [4, 5, 6], [7, 8, 9]], id: \.self) { row in
                    GridRow { ForEach(row, id: \.self) { key($0) } }
                }
                GridRow {
                    Color.clear.frame(width: Self.keySize.width, height: Self.keySize.height)
                    key(0)
                    Button { model.deleteLast() } label: {
                        Image(systemName: "delete.left").font(.system(size: 36, weight: .medium))
                            .frame(width: Self.keySize.width, height: Self.keySize.height)
                    }
                    .buttonStyle(TVPinKeyStyle())
                    .focused($focused, equals: .delete)
                    .accessibilityLabel("Delete")
                    .accessibilityIdentifier("pin-delete")
                }
            }
            // Not disabled while no digits can be typed (a disabled key would drop focus): dimmed, and the model ignores
            // them.
            .opacity(model.keysEnabled ? 1 : 0.4)
            .focusSection()
            HStack(spacing: 40) {
                if model.canForget {
                    Button("Forgot PIN?") { forgetting = true }
                        .tvPill()
                        .focused($focused, equals: .forgot)
                        .accessibilityIdentifier("pin-forgot")
                }
                if let cancel {
                    Button("Cancel", action: cancel)
                        .tvPill()
                        .focused($focused, equals: .cancel)
                        .accessibilityIdentifier("pin-cancel")
                }
            }
            .frame(minHeight: 76)
            .focusSection()
        }
        .defaultFocus($focused, startKey)
        .fullScreenCover(isPresented: $forgetting) { TVForgotPinView(model: model) }
    }

    private static let keySize = CGSize(width: 130, height: 88)

    private func key(_ digit: Int) -> some View {
        Button { model.type(digit) } label: {
            Text("\(digit)").font(.system(size: 42, weight: .semibold))
                .frame(width: Self.keySize.width, height: Self.keySize.height)
        }
        .buttonStyle(TVPinKeyStyle())
        .focused($focused, equals: .digit(digit))
        .accessibilityLabel("\(digit)")
        .accessibilityIdentifier("pin-key-\(digit)")
    }
}

/// A PIN key: frosted at rest, white with black text when focused, as the app's pills.
private struct TVPinKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { KeyBody(configuration: configuration) }

    private struct KeyBody: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.isFocused) private var focused

        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Color.black : .white)
                .background {
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(focused ? AnyShapeStyle(.white) : AnyShapeStyle(.ultraThinMaterial))
                }
                .scaleEffect(configuration.isPressed ? 0.95 : (focused ? 1.1 : 1))
                .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 20, y: 10)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

/// "Forgot PIN?" on Apple TV: put.io's code sign-in (put.io/link or the QR code) with the account this app uses. The
/// same account goes on to a new PIN, asked twice; another account, or put.io not answering, says so on the pad. The
/// token put.io gives is only asked whose account it is, then dropped: never kept, never used to sign in.
struct TVForgotPinView: View {
    let model: PinEntryModel
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var signIn: DeviceSignIn?
    @State private var accountName: String?
    @State private var checking = false

    var body: some View {
        HStack(alignment: .center, spacing: 120) {
            VStack(alignment: .leading, spacing: 28) {
                Text("Forgot PIN?").font(.system(size: 64, weight: .bold))
                Text(accountLine)
                    .font(.system(size: 32, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 14) {
                    Label("On your phone or computer, go to put.io/link", systemImage: "1.circle")
                    Label("Enter this code", systemImage: "2.circle")
                }
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(TVMetrics.secondaryText)
                if checking {
                    HStack(spacing: 20) {
                        ProgressView()
                        Text("Checking the account…").font(.system(size: 28))
                    }
                } else {
                    switch signIn?.phase {
                    case let .waiting(code)?:
                        Text(code.code)
                            .font(.system(size: 110, weight: .semibold, design: .monospaced))
                            .tracking(16)
                            .accessibilityLabel("Code \(code.code.map(String.init).joined(separator: " "))")
                    case let .failed(message)?:
                        Text(message).font(.system(size: 28)).foregroundStyle(Theme.poor)
                        Button("Try Again") { signIn?.start() }.tvPill()
                    default:
                        ProgressView()
                    }
                }
                Button("Cancel") { dismiss() }
                    .tvPill()
                    .accessibilityIdentifier("forgot-cancel")
            }
            .frame(maxWidth: 900, alignment: .leading)
            if !checking, case let .waiting(code)? = signIn?.phase, let qr = code.qrCodeURL {
                TVPutioQRCode(url: qr)
            }
        }
        .padding(100)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tvPageBackground()
        .task { accountName = try? await app.putio?.accountInfo().username }
        .onAppear {
            guard signIn == nil else { return }
            let session = DeviceSignIn(appID: "9877") { [app, model, dismiss] token in
                checking = true
                Task { @MainActor in
                    model.forgot(await app.checkPutioAccount(token: token))
                    dismiss()
                }
            }
            signIn = session
            session.start()
        }
        .onDisappear { signIn?.cancel() }
    }

    /// Which account it must be, so a parent signs in with the right one.
    private var accountLine: String {
        if let accountName { return "Sign in with \(accountName), the put.io account this app uses." }
        return "Sign in with the put.io account this app uses."
    }
}

/// Shows `content` outside a Kids profile; inside one, only after the parent PIN (the sidebar's Switch Profile and
/// Settings pages). Locks again once another page is chosen or the app goes to the background (`TVRouter.pinUnlocked`).
/// What's unlocked is kept in the router, outside the sidebar that's built again into or out of a Kids profile.
struct TVKidsPinGate<Content: View>: View {
    let tab: TVTab
    let cancel: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(AppModel.self) private var app
    @Environment(TVRouter.self) private var router
    @State private var pin: PinEntryModel?

    init(tab: TVTab, cancel: @escaping () -> Void, @ViewBuilder content: @escaping () -> Content) {
        self.tab = tab
        self.cancel = cancel
        self.content = content
    }

    private var open: Bool {
        guard app.isKidsActive, !router.pinUnlocked.contains(tab) else { return true }
        // A pick made on the Switch Profile page is under way (into a Kids profile too): the page stays as it is until
        // the switch is done (then Home). Not a pick in the launch picker, over it.
        let launchPicker = router.picking || app.needsPicker
        return tab == .profiles && router.switchingProfileTo != nil && !launchPicker
    }

    var body: some View {
        Group {
            if open {
                content()
            } else {
                ZStack {
                    Color.clear
                    if let pin { TVPinPadView(model: pin, cancel: cancel) }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .tvPageBackground()
            }
        }
        .onAppear { if pin == nil { pin = makePin() } }
        // Anything typed goes when the page is left, or once it's open.
        .onChange(of: router.tab) { _, now in if now != tab { pin = makePin() } }
        .onChange(of: open) { _, isOpen in if isOpen { pin = makePin() } }
    }

    private func makePin() -> PinEntryModel {
        PinEntryModel(.check, app: app) { [router, tab] in router.pinUnlocked.insert(tab) }
    }
}

/// Making the PIN (`create`, asked twice) or changing it (`change`), full screen. `done` runs once it's through, after
/// the cover is asked to close; Cancel and Menu only close it.
struct TVPinSheet: View {
    let purpose: PinEntryModel.Purpose
    let done: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: PinEntryModel?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let model { TVPinPadView(model: model, cancel: { if !model.busy { dismiss() } }) }
        }
        .onExitCommand { if model?.busy != true { dismiss() } }
        .interactiveDismissDisabled(model?.busy ?? false)
        .onAppear { if model == nil { model = PinEntryModel(purpose, app: app) { dismiss(); done() } } }
    }
}
