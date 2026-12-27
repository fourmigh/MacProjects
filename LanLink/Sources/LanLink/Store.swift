import Foundation
import CryptoKit

/// 本机设备身份、长期密钥和已配对设备列表，持久化在宿主传入目录的 `lanlink.json`（权限 0600）。
public final class LanLinkStore: @unchecked Sendable {
    public let fileURL: URL
    private let lock = NSLock()
    private var state: State
    private var keyPair: LinkCrypto.KeyPair

    private struct State: Codable {
        var deviceId: String
        var deviceName: String
        var privateKey: String
        var trusted: [TrustedRecord]
    }

    private struct TrustedRecord: Codable {
        var deviceId: String
        var deviceName: String
        var publicKey: String
        var pairedAt: Int64
    }

    public init(directory: URL, defaultDeviceName: String) {
        let url = directory.appendingPathComponent("lanlink.json")
        self.fileURL = url
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var loadedState: State?
        var loadedKey: LinkCrypto.KeyPair?
        if let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode(State.self, from: data),
           let raw = Data(base64Encoded: saved.privateKey),
           let restored = try? LinkCrypto.restoreKeyPair(rawRepresentation: raw) {
            loadedState = saved
            loadedKey = restored
        }
        if let loadedState, let loadedKey {
            self.state = loadedState
            self.keyPair = loadedKey
        } else {
            let generated = LinkCrypto.generateKeyPair()
            self.keyPair = generated
            self.state = State(
                deviceId: UUID().uuidString.lowercased(),
                deviceName: defaultDeviceName,
                privateKey: generated.privateKeyData.base64EncodedString(),
                trusted: []
            )
            persistLocked()
        }
    }

    // MARK: 身份

    public var deviceId: String {
        lock.lock()
        defer { lock.unlock() }
        return state.deviceId
    }

    public var deviceName: String {
        get {
            lock.lock()
            defer { lock.unlock() }
            return state.deviceName
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != state.deviceName else { return }
            state.deviceName = String(trimmed.prefix(60))
            persistLocked()
        }
    }

    var identity: LinkIdentity {
        lock.lock()
        defer { lock.unlock() }
        return LinkIdentity(deviceId: state.deviceId, deviceName: state.deviceName, keyPair: keyPair)
    }

    // MARK: 已配对设备

    public var trustedDevices: [TrustedDevice] {
        lock.lock()
        defer { lock.unlock() }
        return state.trusted.map {
            TrustedDevice(
                deviceId: $0.deviceId,
                deviceName: $0.deviceName,
                publicKey: Data(base64Encoded: $0.publicKey) ?? Data(),
                pairedAt: $0.pairedAt
            )
        }
    }

    public func trustedDevice(for deviceId: String) -> TrustedDevice? {
        trustedDevices.first { $0.deviceId == deviceId }
    }

    /// 只有 deviceId 与长期公钥同时匹配才算已配对。
    public func isTrusted(deviceId: String, publicKey: Data) -> Bool {
        guard let device = trustedDevice(for: deviceId) else { return false }
        return LinkCrypto.constantTimeEquals(device.publicKey, publicKey)
    }

    @discardableResult
    public func addTrusted(deviceId: String, deviceName: String, publicKey: Data) -> TrustedDevice {
        lock.lock()
        defer { lock.unlock() }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        let name = deviceName.isEmpty ? "未知设备" : String(deviceName.prefix(60))
        let record = TrustedRecord(
            deviceId: deviceId,
            deviceName: name,
            publicKey: publicKey.base64EncodedString(),
            pairedAt: now
        )
        state.trusted.removeAll { $0.deviceId == deviceId }
        state.trusted.insert(record, at: 0)
        persistLocked()
        return TrustedDevice(deviceId: deviceId, deviceName: name, publicKey: publicKey, pairedAt: now)
    }

    public func removeTrusted(deviceId: String) {
        lock.lock()
        defer { lock.unlock() }
        let before = state.trusted.count
        state.trusted.removeAll { $0.deviceId == deviceId }
        if state.trusted.count != before {
            persistLocked()
        }
    }

    private func persistLocked() {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
