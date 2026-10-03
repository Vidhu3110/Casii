import CryptoKit
import Foundation

/// The private half of the recovery key pair, written as 56 characters of
/// Crockford base32 in groups of four. 32 bytes of key plus a 3-byte
/// checksum, so a typo is caught before any decryption is attempted.
nonisolated struct RecoveryKey: Sendable {
    let privateKey: P256.KeyAgreement.PrivateKey

    private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
    private static let checksumLength = 3

    static func generate() -> RecoveryKey {
        // Almost every 32-byte value is a valid P256 scalar; retry the rest.
        while true {
            let raw = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            if let key = try? P256.KeyAgreement.PrivateKey(rawRepresentation: raw) {
                return RecoveryKey(privateKey: key)
            }
        }
    }

    init(privateKey: P256.KeyAgreement.PrivateKey) {
        self.privateKey = privateKey
    }

    init(parsing text: String) throws {
        let cleaned = text.uppercased()
            .filter { !$0.isWhitespace && $0 != "-" }
            .map { character -> Character in
                switch character {
                case "O": "0"
                case "I", "L": "1"
                default: character
                }
            }
        guard cleaned.count == 56 else { throw VaultError.invalidRecoveryKey }

        var bytes: [UInt8] = []
        var buffer = 0
        var bits = 0
        for character in cleaned {
            guard let value = Self.alphabet.firstIndex(of: character) else { throw VaultError.invalidRecoveryKey }
            buffer = (buffer << 5) | value
            bits += 5
            if bits >= 8 {
                bits -= 8
                bytes.append(UInt8((buffer >> bits) & 0xFF))
                buffer &= (1 << bits) - 1
            }
        }
        let raw = Data(bytes.prefix(32))
        guard bytes.count == 32 + Self.checksumLength,
              Data(bytes.suffix(Self.checksumLength)) == Self.checksum(raw),
              let key = try? P256.KeyAgreement.PrivateKey(rawRepresentation: raw) else {
            throw VaultError.invalidRecoveryKey
        }
        privateKey = key
    }

    var displayString: String {
        let raw = privateKey.rawRepresentation
        let bytes = Array(raw + Self.checksum(raw))
        var characters: [Character] = []
        var buffer = 0
        var bits = 0
        for byte in bytes {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                characters.append(Self.alphabet[(buffer >> bits) & 0x1F])
            }
            buffer &= (1 << bits) - 1
        }
        return stride(from: 0, to: characters.count, by: 4)
            .map { String(characters[$0..<min($0 + 4, characters.count)]) }
            .joined(separator: "-")
    }

    private static func checksum(_ raw: Data) -> Data {
        Data(SHA256.hash(data: raw).prefix(checksumLength))
    }
}
