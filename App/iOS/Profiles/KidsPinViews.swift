import AMDBKit
import AuthenticationServices
import SwiftUI

/// The PIN pad: four dots, digits 0–9, delete, "Forgot PIN?" (put.io's own sign-in, same account) and Cancel. A
/// hardware keyboard types the digits too (iPad, Mac).
struct PinPadView: View {
    let model: PinEntryModel
    var cancel: (() -> Void)?
    @Environment(AppModel.self) private var app
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var forgetting = false
    @FocusState private var keysFocused: Bool

    var body: some View {
        VStack(spacing: 26) {
            Text(model.title).font(.title2.weight(.semibold)).foregroundStyle(.white).accessibilityAddTraits(.isHeader)
            HStack(spacing: 18) {
                ForEach(0..<KidsPin.digits, id: \.self) { index in
                    Circle()
                        .fill(index < model.digits.count ? Color.white : .clear)
                        .overlay(Circle().strokeBorder(.white.opacity(0.8), lineWidth: 1.5))
                        .frame(width: 16, height: 16)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("\(model.digits.count) of \(KidsPin.digits) digits")
            Text(model.notice ?? " ")
                .font(.footnote).foregroundStyle(Theme.poor).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(80), spacing: 18), count: 3), spacing: 14) {
                ForEach(1...9, id: \.self) { key($0) }
                Color.clear.frame(width: 72, height: 72)
                key(0)
                Button { model.deleteLast() } label: {
                    Image(systemName: "delete.left").font(.title2).foregroundStyle(.white).frame(width: 72, height: 72)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete")
                .accessibilityIdentifier("pin-delete")
            }
            .disabled(!model.keysEnabled || forgetting)
            if model.canForget {
                Button("Forgot PIN?") { Task { await forgot() } }
                    .font(.subheadline.weight(.semibold))
                    .tint(Theme.good)
                    .disabled(forgetting)
                    .accessibilityIdentifier("pin-forgot")
            }
            if let cancel {
                Button("Cancel", action: cancel).foregroundStyle(.secondary).accessibilityIdentifier("pin-cancel")
            }
        }
        .padding(30)
        .frame(maxWidth: 420)
        .focusable()
        .focusEffectDisabled()
        .focused($keysFocused)
        .onKeyPress(characters: .decimalDigits, phases: .down) { press in
            guard let digit = press.characters.first?.wholeNumberValue else { return .ignored }
            model.type(digit)
            return .handled
        }
        .onKeyPress(.delete, phases: .down) { _ in
            model.deleteLast()
            return .handled
        }
        .onAppear { keysFocused = true }
    }

    private func key(_ digit: Int) -> some View {
        Button { model.type(digit) } label: {
            Text("\(digit)").font(.system(size: 30, weight: .medium)).foregroundStyle(.white)
                .frame(width: 72, height: 72)
                .background(.white.opacity(0.1), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("pin-key-\(digit)")
    }

    /// put.io's sign-in page in a private browser session (the password, not the browser's saved sign-in); the token
    /// is only asked whose account it is, then dropped.
    private func forgot() async {
        forgetting = true
        defer { forgetting = false }
        let token: String
        do {
            token = try await PutioWebSignIn.requestToken(webAuthenticationSession, ephemeral: true)
        } catch where PutioWebSignIn.isCancelled(error) {
            return   // closed: the pad stays as it was
        } catch {
            model.forgotFailed()
            return
        }
        model.forgot(await app.checkPutioAccount(token: token))
    }
}

private struct KidsPinUnlockedKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// Inside a `KidsPinGate` that's open: what's shown there doesn't ask for the PIN again (Who's watching?).
    var kidsPinUnlocked: Bool {
        get { self[KidsPinUnlockedKey.self] }
        set { self[KidsPinUnlockedKey.self] = newValue }
    }
}

/// Shows `content` outside a Kids profile; inside one, only after the PIN (Settings, Who's watching?). Decided when it
/// opens: a profile switched to from inside (a Kids profile picked in Who's watching?) doesn't swap it for the pad.
/// `closesWhenKidsStarts`: a Kids profile picked while it's open closes it (Settings).
struct KidsPinGate<Content: View>: View {
    let closesWhenKidsStarts: Bool
    @ViewBuilder let content: () -> Content
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var open: Bool?
    @State private var pin: PinEntryModel?

    init(closesWhenKidsStarts: Bool = false, @ViewBuilder content: @escaping () -> Content) {
        self.closesWhenKidsStarts = closesWhenKidsStarts
        self.content = content
    }

    var body: some View {
        Group {
            if open ?? !app.isKidsActive {
                content().environment(\.kidsPinUnlocked, true)
            } else {
                ZStack {
                    Theme.background.ignoresSafeArea()
                    if let pin { PinPadView(model: pin, cancel: { dismiss() }) }
                }
                .preferredColorScheme(.dark)
                .onAppear {
                    // Once it opens the pad's model (and anything typed) goes.
                    if pin == nil { pin = PinEntryModel(.check, app: app) { open = true; pin = nil } }
                }
            }
        }
        .onAppear { if open == nil { open = !app.isKidsActive } }
        .onChange(of: app.isKidsActive) { _, kids in
            if kids, closesWhenKidsStarts, open == true { dismiss() }
        }
    }
}

/// A PIN pad in a sheet with its own model: checking the PIN (`check`), making it (`create`) or changing it
/// (`change`). `done` runs once it's through, after the sheet is asked to close; Cancel only closes it.
struct PinSheet: View {
    let purpose: PinEntryModel.Purpose
    let done: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model: PinEntryModel?

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if let model { PinPadView(model: model, cancel: { dismiss() }) }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(model?.busy ?? false)
        .onAppear { if model == nil { model = PinEntryModel(purpose, app: app) { dismiss(); done() } } }
    }
}
