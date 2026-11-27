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

    /// "Forgot PIN?" is offered while the current PIN is asked (even during the wait after too many tries).
    var canForget: Bool { stage == .current }

    func type(_ digit: Int) {
        guard !busy, lockedSeconds == nil, digits.count < KidsPin.digits, (0...9).contains(digit) else { return }
        digits.append(String(digit))
        message = nil
        if digits.count == KidsPin.digits { submit() }
    }

    func deleteLast() {
        guard !busy, !digits.isEmpty else { return }
        digits.removeLast()
    }

    /// put.io said it's the account this app uses: a new PIN, asked twice.
    func forgotConfirmed() {
        digits = ""
        message = nil
        stage = .new
    }

    func note(_ text: String) { message = text }

    private func submit() {
        let pin = digits
        digits = ""
        switch stage {
        case .current:
            switch app.checkKidsPin(pin) {
            case .correct:
                passed()
            case .noPin:
                // No PIN was ever made: nothing to check. Profiles not read yet (no main profile here) can't tell,
                // so that's never a way through.
                if app.profiles.all.contains(where: \.isMain) { passed() } else { message = "Wrong PIN. Try again." }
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
                guard saved else {
                    // No main profile to keep it in yet (profiles not read): asked again.
                    message = app.profiles.problem ?? "Couldn't save the PIN. Try again."
                    stage = .new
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
