import Foundation
import LocalAuthentication
import os

/// Face ID for the app's own lock. Biometrics only: there is no passcode
/// fallback, because someone who has watched you type your passcode must not
/// be able to open the journal. The recovery key is the only other way in.
/// The same authenticated context unlocks the Vault, so Face ID is asked once.
nonisolated enum AppLock {
    enum Outcome {
        case unlocked
        case cancelled
        /// Face ID didn't recognise the face.
        case failed
        /// Too many failed attempts; iOS wants the passcode to re-enable
        /// Face ID, which this app doesn't accept.
        case lockedOut
        /// No Face ID on this phone, or none enrolled.
        case biometryUnavailable
        /// Face ID passed, but the device key no longer works: Face ID was
        /// re-enrolled and `.biometryCurrentSet` invalidated it.
        case keyUnavailable
    }

    private static let logger = Logger(subsystem: "AllDayRecorder", category: "AppLock")

    /// A short technical reason for the last failure, shown under the
    /// unlock button so a stuck lock can be diagnosed.
    nonisolated(unsafe) private(set) static var lastFailure: String?

    static func authenticate() async -> Outcome {
        let outcome = await evaluate()
        logger.notice("Unlock outcome: \(String(describing: outcome), privacy: .public) \(lastFailure ?? "", privacy: .public)")
        return outcome
    }

    private static func evaluate() async -> Outcome {
        lastFailure = nil
        let vault = Vault.shared
        let context = LAContext()
        context.localizedCancelTitle = String(localized: "Not Now")
        // An empty title hides the "Enter Passcode" button.
        context.localizedFallbackTitle = ""

        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            lastFailure = "canEvaluate \(error?.code ?? 0)"
            if let error, LAError.Code(rawValue: error.code) == .biometryLockout {
                return .lockedOut
            }
            // The Simulator has no Secure Enclave and usually no Face ID.
            #if targetEnvironment(simulator)
            if vault.protection == .software, (try? vault.unlock(with: context)) != nil {
                return .unlocked
            }
            #endif
            return .biometryUnavailable
        }

        do {
            guard try await context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: String(localized: "Unlock your journal")
            ) else {
                return .cancelled
            }
        } catch let error as LAError {
            lastFailure = "evaluate \(error.code.rawValue)"
            switch error.code {
            case .authenticationFailed: return .failed
            case .biometryLockout: return .lockedOut
            case .biometryNotAvailable, .biometryNotEnrolled: return .biometryUnavailable
            default: return .cancelled
            }
        } catch {
            lastFailure = "evaluate \((error as NSError).code)"
            return .cancelled
        }

        do {
            try vault.unlock(with: context)
            return .unlocked
        } catch {
            lastFailure = "key \(vault.protection == .software ? "sw" : "se") \(vault.lastUnlockError ?? String(describing: error))"
            return .keyUnavailable
        }
    }

    /// Whether this phone has a passcode at all; without one there is nothing
    /// protecting the files at rest.
    static var deviceHasPasscode: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }
}
