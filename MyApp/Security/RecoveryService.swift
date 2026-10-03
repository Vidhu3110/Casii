import CryptoKit
import Foundation

/// The recovery-key side of envelope encryption: creating the key, keeping
/// every day key wrapped to it, and using it when Face ID can't open the
/// device key.
nonisolated struct RecoveryService: Sendable {
    let database: RecordingDatabase
    let vault: Vault

    /// Creates a new recovery key and wraps every existing day key to it.
    /// Call while unlocked; returns the key to show once.
    func installNewRecoveryKey() -> RecoveryKey {
        let recovery = vault.installNewRecoveryKey()
        for id in (try? database.fetchBatchIds()) ?? [] {
            if let wrapped = try? vault.recoveryWrap(batch: id) {
                try? database.setBatchRecoveryKey(id: id, recoveryKey: wrapped)
            }
        }
        return recovery
    }

    /// Day keys made before a recovery key existed get wrapped to it on the
    /// next unlock.
    func wrapMissingDayKeys() {
        guard vault.hasRecoveryKey, vault.isUnlocked,
              ((try? database.countBatchesWithoutRecovery()) ?? 0) > 0 else { return }
        for id in (try? database.fetchBatchIds()) ?? [] {
            if let wrapped = try? vault.recoveryWrap(batch: id) {
                try? database.setBatchRecoveryKey(id: id, recoveryKey: wrapped)
            }
        }
    }

    /// Opens the journal with the recovery key.
    ///
    /// With `replaceDeviceKey` (Face ID was re-enrolled, so the old Secure
    /// Enclave key is gone), a new device key is created and every day key is
    /// re-wrapped to it, so Face ID works again from the next unlock.
    @discardableResult
    func unlock(with text: String, replaceDeviceKey: Bool) throws -> Int {
        let recovery = try RecoveryKey(parsing: text)
        guard vault.matches(recovery) else { throw VaultError.wrongRecoveryKey }

        var opened: [UUID: SymmetricKey] = [:]
        for batch in try database.fetchRecoveryWrappedBatches() {
            opened[batch.id] = try vault.openRecoveryWrapped(batch.recoveryKey, with: recovery)
        }

        if replaceDeviceKey {
            vault.replaceDeviceKey()
            for (id, key) in opened {
                try database.setBatchSealedKey(id: id, sealedKey: try vault.wrapForDevice(key))
            }
        }
        vault.unlock(recoveredKeys: opened)
        return opened.count
    }
}
