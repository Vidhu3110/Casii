import CryptoKit
import Foundation
import LocalAuthentication
import Security

enum VaultError: Error {
    case locked
    case malformedBox
    case keyUnavailable
    case invalidRecoveryKey
    case wrongRecoveryKey
}

/// Envelope encryption.
///
/// Each finished day gets a random data key (a "batch"). That key is wrapped
/// twice: to the device key, a P256 key in the Secure Enclave behind
/// `.biometryCurrentSet`, and to the recovery key, whose private half exists
/// only on the paper the user wrote it down on. Wrapping needs only public
/// keys, so sealing runs in the background without Face ID.
///
/// If Face ID is re-enrolled the device key is invalidated; the recovery key
/// then opens every day key, and they are re-wrapped to a new device key.
/// On hardware without a Secure Enclave (the Simulator) the device key is a
/// software key in the Keychain, which `protection` reports.
nonisolated final class Vault: @unchecked Sendable {
    enum Protection: String {
        case secureEnclaveBiometric = "Secure Enclave, Face ID"
        case secureEnclavePasscode = "Secure Enclave, passcode"
        case software = "Software key (no Secure Enclave)"
    }

    static let shared = Vault()

    private static let service = "AllDayRecorder.vault"
    private static let privateKeyAccount = "private-key"
    private static let publicKeyAccount = "public-key"
    private static let protectionAccount = "protection"
    private static let recoveryPublicKeyAccount = "recovery-public-key"
    private static let sharedInfo = Data("AllDayRecorder.seal.v1".utf8)
    private static let formatVersion: UInt8 = 1
    private static let batchFormatVersion: UInt8 = 2

    private let lock = NSLock()
    private var publicKey: P256.KeyAgreement.PublicKey?
    private var recoveryPublicKey: P256.KeyAgreement.PublicKey?
    private var unlockedAgreement: ((P256.KeyAgreement.PublicKey) throws -> SharedSecret)?
    /// Set when the recovery key, rather than Face ID, opened this session.
    private var unlockedByRecovery = false
    private var openedBatchKeys: [UUID: SymmetricKey] = [:]
    private(set) var protection: Protection = .software

    /// Looks up a batch's device-wrapped key; set by the database that stores them.
    var sealedBatchKey: (@Sendable (UUID) -> Data?)?

    var isUnlocked: Bool {
        lock.withLock { unlockedAgreement != nil || unlockedByRecovery }
    }

    var hasRecoveryKey: Bool {
        lock.withLock { recoveryPublicKey != nil }
    }

    /// Creates the device key on first launch. Needs no authentication.
    func prepare() {
        lock.withLock {
            if let data = Self.read(account: Self.recoveryPublicKeyAccount) {
                recoveryPublicKey = try? P256.KeyAgreement.PublicKey(x963Representation: data)
            }
            if let publicData = Self.read(account: Self.publicKeyAccount),
               let key = try? P256.KeyAgreement.PublicKey(x963Representation: publicData) {
                publicKey = key
                let raw = Self.read(account: Self.protectionAccount).flatMap { String(data: $0, encoding: .utf8) }
                protection = raw.flatMap(Protection.init(rawValue:)) ?? .software
                return
            }
            createKeyPair()
        }
    }

    // MARK: - Unlocking

    /// Uses an already-authenticated context so Face ID isn't asked twice.
    /// Throws `keyUnavailable` when the key no longer works, e.g. because
    /// Face ID was re-enrolled and `.biometryCurrentSet` invalidated it.
    func unlock(with context: LAContext) throws {
        try lock.withLock {
            lastUnlockError = nil
            var status: OSStatus = errSecSuccess
            guard let blob = Self.read(account: Self.privateKeyAccount, context: context, status: &status) else {
                lastUnlockError = "read \(status)"
                throw VaultError.keyUnavailable
            }
            let agreement: (P256.KeyAgreement.PublicKey) throws -> SharedSecret
            do {
                switch protection {
                case .secureEnclaveBiometric, .secureEnclavePasscode:
                    let key = try SecureEnclave.P256.KeyAgreement.PrivateKey(
                        dataRepresentation: blob,
                        authenticationContext: context
                    )
                    agreement = { try key.sharedSecretFromKeyAgreement(with: $0) }
                case .software:
                    let key = try P256.KeyAgreement.PrivateKey(rawRepresentation: blob)
                    agreement = { try key.sharedSecretFromKeyAgreement(with: $0) }
                }
            } catch {
                lastUnlockError = "load \((error as NSError).domain) \((error as NSError).code)"
                throw VaultError.keyUnavailable
            }
            // An invalidated Secure Enclave key still loads; it only fails when used.
            do {
                _ = try agreement(P256.KeyAgreement.PrivateKey().publicKey)
            } catch {
                lastUnlockError = "use \((error as NSError).domain) \((error as NSError).code)"
                throw VaultError.keyUnavailable
            }
            unlockedAgreement = agreement
        }
    }

    /// Which step of the last failed unlock went wrong, for diagnostics.
    private(set) var lastUnlockError: String?

    /// Opens this session with day keys recovered via the recovery key.
    func unlock(recoveredKeys: [UUID: SymmetricKey]) {
        lock.withLock {
            openedBatchKeys.merge(recoveredKeys) { _, new in new }
            unlockedByRecovery = true
        }
    }

    func lockNow() {
        lock.withLock {
            unlockedAgreement = nil
            unlockedByRecovery = false
            openedBatchKeys.removeAll()
        }
    }

    // MARK: - Day keys

    /// One random data key shared by a day's rows and audio. Only this key is
    /// wrapped with public-key crypto, so opening a day costs one Secure
    /// Enclave operation instead of one per row.
    struct Batch {
        let id: UUID
        /// Wrapped to the device key.
        let sealedKey: Data
        /// Wrapped to the recovery key; nil if none has been set up yet.
        let recoveryKey: Data?
        fileprivate let key: SymmetricKey
    }

    func makeBatch() throws -> Batch {
        let key = SymmetricKey(size: .bits256)
        let raw = key.withUnsafeBytes { Data($0) }
        let sealedKey = try seal(raw)
        let recovery = try lock.withLock { recoveryPublicKey }.map { try Self.seal(raw, to: $0) }
        return Batch(id: UUID(), sealedKey: sealedKey, recoveryKey: recovery, key: key)
    }

    func seal(_ data: Data, in batch: Batch) throws -> Data {
        guard let combined = try AES.GCM.seal(data, using: batch.key).combined else {
            throw VaultError.malformedBox
        }
        var box = Data([Self.batchFormatVersion])
        box.append(withUnsafeBytes(of: batch.id.uuid) { Data($0) })
        box.append(combined)
        return box
    }

    func seal(_ text: String, in batch: Batch) throws -> Data {
        try seal(Data(text.utf8), in: batch)
    }

    private func openBatchBox(_ box: Data) throws -> Data {
        let start = box.startIndex + 1
        guard box.count > 1 + 16 else { throw VaultError.malformedBox }
        let idBytes = Array(box[start..<(start + 16)])
        let id = UUID(uuid: (
            idBytes[0], idBytes[1], idBytes[2], idBytes[3], idBytes[4], idBytes[5], idBytes[6], idBytes[7],
            idBytes[8], idBytes[9], idBytes[10], idBytes[11], idBytes[12], idBytes[13], idBytes[14], idBytes[15]
        ))
        let key = try batchKey(id)
        let sealed = try AES.GCM.SealedBox(combined: box[(start + 16)...])
        return try AES.GCM.open(sealed, using: key)
    }

    private func batchKey(_ id: UUID) throws -> SymmetricKey {
        if let cached = lock.withLock({ openedBatchKeys[id] }) {
            return cached
        }
        guard let sealedKey = sealedBatchKey?(id) else { throw VaultError.keyUnavailable }
        let key = SymmetricKey(data: try open(sealedKey))
        lock.withLock { openedBatchKeys[id] = key }
        return key
    }

    // MARK: - Recovery

    /// Replaces the recovery key. Returns the only copy of its private half,
    /// to show the user once. Existing day keys must be re-wrapped with
    /// `recoveryWrap(batch:)` while unlocked.
    func installNewRecoveryKey() -> RecoveryKey {
        let recovery = RecoveryKey.generate()
        let publicKey = recovery.privateKey.publicKey
        lock.withLock {
            Self.write(publicKey.x963Representation, account: Self.recoveryPublicKeyAccount, accessControl: nil)
            recoveryPublicKey = publicKey
        }
        return recovery
    }

    /// Wraps an existing day key to the current recovery key. Needs the
    /// vault unlocked, because the day key has to be opened first.
    func recoveryWrap(batch id: UUID) throws -> Data {
        guard let recipient = lock.withLock({ recoveryPublicKey }) else { throw VaultError.keyUnavailable }
        let raw = try batchKey(id).withUnsafeBytes { Data($0) }
        return try Self.seal(raw, to: recipient)
    }

    func matches(_ recovery: RecoveryKey) -> Bool {
        guard let stored = lock.withLock({ recoveryPublicKey }) else { return false }
        return stored.x963Representation == recovery.privateKey.publicKey.x963Representation
    }

    func openRecoveryWrapped(_ box: Data, with recovery: RecoveryKey) throws -> SymmetricKey {
        let key = recovery.privateKey
        let raw = try Self.open(box, recipient: key.publicKey) { try key.sharedSecretFromKeyAgreement(with: $0) }
        return SymmetricKey(data: raw)
    }

    /// Creates a fresh device key, bound to the Face IDs enrolled now. Day
    /// keys wrapped to the old one must be re-wrapped with `wrapForDevice`.
    func replaceDeviceKey() {
        lock.withLock {
            for account in [Self.privateKeyAccount, Self.publicKeyAccount, Self.protectionAccount] {
                Self.delete(account: account)
            }
            unlockedAgreement = nil
            publicKey = nil
            createKeyPair()
        }
    }

    func wrapForDevice(_ key: SymmetricKey) throws -> Data {
        try seal(key.withUnsafeBytes { Data($0) })
    }

    // MARK: - Sealing

    /// A standalone box to the device key. Used to wrap day keys; older
    /// builds also used it for rows and audio, which still open.
    func seal(_ plaintext: Data) throws -> Data {
        guard let recipient = lock.withLock({ publicKey }) else { throw VaultError.keyUnavailable }
        return try Self.seal(plaintext, to: recipient)
    }

    func open(_ box: Data) throws -> Data {
        let (agreement, recipient) = try lock.withLock { () throws -> ((P256.KeyAgreement.PublicKey) throws -> SharedSecret, P256.KeyAgreement.PublicKey) in
            guard let agreement = unlockedAgreement else { throw VaultError.locked }
            guard let recipient = publicKey else { throw VaultError.keyUnavailable }
            return (agreement, recipient)
        }
        return try Self.open(box, recipient: recipient, agreement: agreement)
    }

    func seal(_ text: String) throws -> Data {
        try seal(Data(text.utf8))
    }

    /// Opens either a day box or a standalone box.
    func openData(_ box: Data) throws -> Data {
        box.first == Self.batchFormatVersion ? try openBatchBox(box) : try open(box)
    }

    func openString(_ box: Data) throws -> String {
        String(decoding: try openData(box), as: UTF8.self)
    }

    /// ECIES: [version][ephemeral public key][AES-GCM combined].
    private static func seal(_ plaintext: Data, to recipient: P256.KeyAgreement.PublicKey) throws -> Data {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let secret = try ephemeral.sharedSecretFromKeyAgreement(with: recipient)
        let key = symmetricKey(from: secret, ephemeral: ephemeral.publicKey, recipient: recipient)
        guard let combined = try AES.GCM.seal(plaintext, using: key).combined else {
            throw VaultError.malformedBox
        }
        var box = Data([formatVersion])
        box.append(ephemeral.publicKey.x963Representation)
        box.append(combined)
        return box
    }

    private static func open(
        _ box: Data,
        recipient: P256.KeyAgreement.PublicKey,
        agreement: (P256.KeyAgreement.PublicKey) throws -> SharedSecret
    ) throws -> Data {
        let keyLength = 65
        guard box.count > 1 + keyLength, box.first == formatVersion else { throw VaultError.malformedBox }
        let start = box.startIndex + 1
        let ephemeral = try P256.KeyAgreement.PublicKey(x963Representation: box[start..<(start + keyLength)])
        let sealed = try AES.GCM.SealedBox(combined: box[(start + keyLength)...])
        let secret = try agreement(ephemeral)
        let key = symmetricKey(from: secret, ephemeral: ephemeral, recipient: recipient)
        return try AES.GCM.open(sealed, using: key)
    }

    private static func symmetricKey(
        from secret: SharedSecret,
        ephemeral: P256.KeyAgreement.PublicKey,
        recipient: P256.KeyAgreement.PublicKey
    ) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: ephemeral.x963Representation + recipient.x963Representation,
            sharedInfo: sharedInfo,
            outputByteCount: 32
        )
    }

    // MARK: - Key creation

    private func createKeyPair() {
        if SecureEnclave.isAvailable {
            let options: [(SecAccessControlCreateFlags, Protection)] = [
                ([.privateKeyUsage, .biometryCurrentSet], .secureEnclaveBiometric),
                ([.privateKeyUsage, .userPresence], .secureEnclavePasscode)
            ]
            for (flags, kind) in options {
                guard let access = SecAccessControlCreateWithFlags(
                    nil,
                    kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                    flags,
                    nil
                ), let key = try? SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access) else {
                    continue
                }
                // The blob is only usable by this device's Secure Enclave; it is not the key itself.
                store(privateBlob: key.dataRepresentation, publicKey: key.publicKey, protection: kind, accessControl: nil)
                return
            }
        }

        let key = P256.KeyAgreement.PrivateKey()
        let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .biometryCurrentSet, nil)
        store(privateBlob: key.rawRepresentation, publicKey: key.publicKey, protection: .software, accessControl: access)
    }

    private func store(
        privateBlob: Data,
        publicKey key: P256.KeyAgreement.PublicKey,
        protection kind: Protection,
        accessControl: SecAccessControl?
    ) {
        let storedPrivate = Self.write(privateBlob, account: Self.privateKeyAccount, accessControl: accessControl)
            // No passcode or biometry enrolled (e.g. a fresh Simulator): keep the key device-only.
            || Self.write(privateBlob, account: Self.privateKeyAccount, accessControl: nil)
        guard storedPrivate else { return }
        _ = Self.write(key.x963Representation, account: Self.publicKeyAccount, accessControl: nil)
        _ = Self.write(Data(kind.rawValue.utf8), account: Self.protectionAccount, accessControl: nil)
        publicKey = key
        protection = kind
    }

    // MARK: - Background tier

    private static let backgroundKeyAccount = "background-key"
    private static let backgroundFormatVersion: UInt8 = 3
    private var backgroundKey: SymmetricKey?

    /// Seals data the pipeline must read while the phone is locked, such as
    /// voice embeddings for speaker matching. Face ID can't gate these
    /// (nobody is there to look at the phone), so the AES-GCM key lives in
    /// the Keychain as AfterFirstUnlockThisDeviceOnly: never synced, never
    /// backed up, unreadable before the first unlock after a reboot, and
    /// useless on any other device.
    func sealForBackground(_ plaintext: Data) throws -> Data {
        guard let combined = try AES.GCM.seal(plaintext, using: try loadBackgroundKey()).combined else {
            throw VaultError.malformedBox
        }
        return Data([Self.backgroundFormatVersion]) + combined
    }

    func openFromBackground(_ box: Data) throws -> Data {
        guard box.first == Self.backgroundFormatVersion else { throw VaultError.malformedBox }
        let sealed = try AES.GCM.SealedBox(combined: box.dropFirst())
        return try AES.GCM.open(sealed, using: try loadBackgroundKey())
    }

    private func loadBackgroundKey() throws -> SymmetricKey {
        try lock.withLock {
            if let backgroundKey { return backgroundKey }
            var status: OSStatus = errSecSuccess
            if let stored = Self.read(account: Self.backgroundKeyAccount, context: nil, status: &status) {
                let key = SymmetricKey(data: stored)
                backgroundKey = key
                return key
            }
            // Only a key that doesn't exist yet may be created. Any other
            // failure (e.g. errSecInteractionNotAllowed before the first
            // unlock) is temporary, and writing a new key would delete the
            // old one and orphan every voice profile sealed with it.
            guard status == errSecItemNotFound else { throw VaultError.keyUnavailable }
            let key = SymmetricKey(size: .bits256)
            guard Self.write(key.withUnsafeBytes { Data($0) }, account: Self.backgroundKeyAccount, accessControl: nil) else {
                throw VaultError.keyUnavailable
            }
            backgroundKey = key
            return key
        }
    }

    // MARK: - Keychain

    @discardableResult
    private static func write(_ data: Data, account: String, accessControl: SecAccessControl?) -> Bool {
        delete(account: account)
        var item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data
        ]
        if let accessControl {
            item[kSecAttrAccessControl as String] = accessControl
        } else {
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    private static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    private static func read(account: String, context: LAContext? = nil) -> Data? {
        var status: OSStatus = errSecSuccess
        return read(account: account, context: context, status: &status)
    }

    private static func read(account: String, context: LAContext?, status: inout OSStatus) -> Data? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        if let context {
            query[kSecUseAuthenticationContext as String] = context
        }
        var result: AnyObject?
        status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }
}
