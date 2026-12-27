import Foundation
import CryptoKit

/// 通道用到的密码学原语：ECDH P-256、HKDF-SHA256、HMAC-SHA256、AES-256-GCM。
/// 全部来自系统 CryptoKit，与 Android 版（javax.crypto + 手写 HKDF）逐字节兼容。
enum LinkCrypto {

    struct KeyPair {
        let privateKey: P256.KeyAgreement.PrivateKey

        /// 未压缩公钥点：0x04 || X(32) || Y(32)，共 65 字节。
        var publicKeyData: Data { privateKey.publicKey.x963Representation }

        /// 私钥原始 32 字节（持久化用）。
        var privateKeyData: Data { privateKey.rawRepresentation }
    }

    static func generateKeyPair() -> KeyPair {
        KeyPair(privateKey: P256.KeyAgreement.PrivateKey())
    }

    static func restoreKeyPair(rawRepresentation: Data) throws -> KeyPair {
        KeyPair(privateKey: try P256.KeyAgreement.PrivateKey(rawRepresentation: rawRepresentation))
    }

    /// ECDH，返回 32 字节共享密钥（X 坐标）。
    static func ecdh(_ privateKey: P256.KeyAgreement.PrivateKey, _ peerPublicKey: Data) throws -> Data {
        let pub: P256.KeyAgreement.PublicKey
        do {
            pub = try P256.KeyAgreement.PublicKey(x963Representation: peerPublicKey)
        } catch {
            throw LanLinkError.badRequest("公钥格式不正确")
        }
        let secret: SharedSecret
        do {
            secret = try privateKey.sharedSecretFromKeyAgreement(with: pub)
        } catch {
            throw LanLinkError.authFailed
        }
        return secret.withUnsafeBytes { Data($0) }
    }

    static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    static func hmac(key: Data, data: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    static func hkdfExtract(salt: Data, ikm: Data) -> Data {
        hmac(key: salt, data: ikm)
    }

    static func hkdfExpand(prk: Data, info: Data, length: Int) -> Data {
        var okm = Data()
        var block = Data()
        var counter: UInt8 = 1
        while okm.count < length {
            var input = Data()
            input.append(block)
            input.append(info)
            input.append(counter)
            block = hmac(key: prk, data: input)
            okm.append(block)
            counter = counter &+ 1
        }
        return okm.prefix(length)
    }

    static func hkdf(ikm: Data, salt: Data, info: String, length: Int) -> Data {
        let prk = hkdfExtract(salt: salt, ikm: ikm)
        return hkdfExpand(prk: prk, info: Data(info.utf8), length: length)
    }

    /// 6 位数字（SAS）：取 4 字节大端整数对 1_000_000 取模，左侧补零。
    static func sas(from bytes: Data) -> String {
        var value: UInt32 = 0
        for byte in bytes.prefix(4) {
            value = (value << 8) | UInt32(byte)
        }
        return String(format: "%06u", value % 1_000_000)
    }

    static func constantTimeEquals(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }

    /// AES-256-GCM 加密，返回 密文 || 16 字节 tag。
    static func seal(key: Data, nonce: Data, plaintext: Data) throws -> Data {
        do {
            let box = try AES.GCM.seal(
                plaintext,
                using: SymmetricKey(data: key),
                nonce: try AES.GCM.Nonce(data: nonce)
            )
            guard let combined = box.combined else { throw LanLinkError.authenticationFailed }
            // CryptoKit 的 combined 是 nonce(12) || 密文 || tag(16)
            return combined.dropFirst(12)
        } catch let error as LanLinkError {
            throw error
        } catch {
            throw LanLinkError.authenticationFailed
        }
    }

    /// 解密 密文 || 16 字节 tag。
    static func open(key: Data, nonce: Data, combined: Data) throws -> Data {
        guard combined.count >= 16 else { throw LanLinkError.authenticationFailed }
        let ciphertext = combined.prefix(combined.count - 16)
        let tag = combined.suffix(16)
        do {
            let box = try AES.GCM.SealedBox(
                nonce: try AES.GCM.Nonce(data: nonce),
                ciphertext: ciphertext,
                tag: tag
            )
            return try AES.GCM.open(box, using: SymmetricKey(data: key))
        } catch {
            throw LanLinkError.authenticationFailed
        }
    }
}
