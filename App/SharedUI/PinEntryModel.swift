import AMDBKit
import Foundation
import Observation

/// The 4-digit PIN pad's state on every platform: checking the PIN (`check`), making one (`create`, asked twice), or
/// changing it (`change`: the current one, then a new one twice). `done` runs once it's through. The digits typed are
/// only held here until they're checked or set; they're never logged.
@Observable @MainActor
final class PinEntryModel {
    enum Purpose { case check, create, change }
    enum Stage: Equatable { case current, new, again(String) }

    let purpose: Purpose
    private(set) var stage: Stage
    private(set) var digits = ""
    private(set) var message: String?
    private(set) var lockedSeconds: Int?
    private(set) var busy = false
    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let done: () -> Void
    @ObservationIgnored private var countdown: Task<Void, Never>?

    init(_ purpose: Purpose, app: AppModel, done: @escaping () -> Void) {
        self.purpose = purpose
        self.app = app
        self.done = done
        stage = purpose == .create ? .new : .current
        refreshLock()
    }

    var title: String {
        switch stage {
        case .current: "Enter PIN"
        case .new: purpose == .change ? "Enter a new PIN" : "Create a PIN"
        case .again: "Enter it again"
        }
    }

    var lockedText: String? { lockedSeconds.map { "Too many tries. Try again in \($0) seconds." } }

    /// The current PIN is asked but none is set (a Kids profile made on another device, or by an older build): no
    /// digits are a way through, only "Forgot PIN?".
    var needsPinFirst: Bool { stage == .current && app.kidsPinState == .notSet }

    /// What shows under the dots: the wait, then what went wrong, then why the keys are off.
    var notice: String? {
        lockedText ?? message ?? (needsPinFirst ? "No PIN is set yet. Use Forgot PIN? to sign in to put.io and make one." : nil)
    }

    /// The digit keys take a PIN (not while waiting, saving, or with no PIN to check against).
    var keysEnabled: Bool { lockedSeconds == nil && !busy && !needsPinFirst }

    /// "Forgot PIN?" is offered while the current PIN is asked (even during the wait after too many tries), once the
    /// main profile is here to keep a new one.
    var canForget: Bool { stage == .current && app.kidsPinState.canReset }

    func type(_ digit: Int) {
        guard keysEnabled, digits.count < KidsPin.digits, (0...9).contains(digit) else { return }
        digits.append(String(digit))
        message = nil
        if digits.count == KidsPin.digits { submit() }
    }

    func deleteLast() {
        guard !busy, !digits.isEmpty else { return }
        digits.removeLast()
    }

    /// What put.io said about the account "Forgot PIN?" signed in with. The same one: a new PIN, asked twice.
    func forgot(_ check: PutioAccountCheck) {
        digits = ""
        switch check {
        case .same:
            // A lockout from before ends: the keys work for the new PIN at once.
            app.clearKidsPinAttempts()
            message = nil
            stage = .new
        case .different:
            message = "That's a different put.io account. Sign in with the one this app uses."
        case .couldNotCheck:
            forgotFailed()
        }
    }

    /// put.io's sign-in failed (not cancelled) or sent no token back.
    func forgotFailed() { message = "Couldn't reach put.io. Try again." }

    private func submit() {
        let pin = digits
        digits = ""
        switch stage {
        case .current:
            switch app.checkKidsPin(pin) {
            case .correct:
                passed()
            case .noPin:
                // Nothing to check against is never a way through (`KidsPinState`). Profiles not read yet: the
                // main profile may still come; with no PIN set the keys are off and only Forgot PIN? goes on.
                message = "Wrong PIN. Try again."
            case .wrong:
                message = "Wrong PIN. Try again."
            case .locked:
                refreshLock()
            }
        case .new:
            stage = .again(pin)
        case let .again(first):
            guard pin == first else {
                message = "The PINs didn't match. Try again."
                stage = .new
                return
            }
            busy = true
            Task {
                let saved = await app.setKidsPin(pin)
                busy = false
                // Either way the first entry isn't kept.
                stage = .new
                guard saved else {
                    // No main profile to keep it in yet (profiles not read): asked again.
                    message = app.profiles.problem ?? "Couldn't save the PIN. Try again."
                    return
                }
                done()
            }
        }
    }

    private func passed() {
        if purpose == .change { stage = .new } else { done() }
    }

    private func refreshLock() {
        countdown?.cancel()
        lockedSeconds = app.kidsPinLockedSeconds()
        guard lockedSeconds != nil else { return }
        message = nil
        countdown = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                lockedSeconds = app.kidsPinLockedSeconds()
                if lockedSeconds == nil { return }
            }
        }
    }
}
