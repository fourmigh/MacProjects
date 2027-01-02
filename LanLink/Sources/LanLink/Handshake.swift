import Foundation
import CryptoKit

/// 本机通道身份：设备 id、名称和长期 ECDH 密钥。
struct LinkIdentity {
    let deviceId: String
    var deviceName: String
    let keyPair: LinkCrypto.KeyPair
}

/// 握手派生出的密钥与 SAS。
struct HandshakeKeys {
    let authKey: Data
    let c2sKey: Data
    let s2cKey: Data
    let sas: String
    let transcript: Data
}

/// 线上协议编解码。所有整数为大端；字符串是 u16 长度 + UTF-8。
/// 与 Android 版 `Wire` 逐字节一致。
enum Wire {
    static let version: UInt8 = 1
    static let domain = Data("webfilm-lanlink-v1".utf8)
    static let maxFrame = 16 * 1024 * 1024
    static let maxStringBytes = 512
    static let publicKeyLength = 65

    static let typeHello: UInt8 = 0x01
    static let typeHelloAck: UInt8 = 0x02
    static let typeClientAuth: UInt8 = 0x03
    static let typeServerAuth: UInt8 = 0x04
    static let typePairAccept: UInt8 = 0x05
    static let typePairReject: UInt8 = 0x06
    static let typeRequest: UInt8 = 0x20
    static let typeResponse: UInt8 = 0x21
    static let typeNotify: UInt8 = 0x22
    static let typeError: UInt8 = 0x7f

    static let intentSession: UInt8 = 0
    static let intentPair: UInt8 = 1

    // MARK: 基础类型

    static func appendUInt16(_ value: UInt16, to data: inout Data) {
        data.append(UInt8((value >> 8) & 0xff))
        data.append(UInt8(value & 0xff))
    }

    static func appendUInt32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 0xff))
        data.append(UInt8((value >> 16) & 0xff))
        data.append(UInt8((value >> 8) & 0xff))
        data.append(UInt8(value & 0xff))
    }

    static func uint32(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return (UInt32(data[base]) << 24)
            | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8)
            | UInt32(data[base + 3])
    }

    static func appendString(_ string: String, to data: inout Data) throws {
        let bytes = Data(string.utf8)
        guard bytes.count <= maxStringBytes else { throw LanLinkError.badRequest("字符串过长") }
        appendUInt16(UInt16(bytes.count), to: &data)
        data.append(bytes)
    }

    static func readString(_ payload: Data, offset: inout Int) throws -> String {
        guard offset + 2 <= payload.count else { throw LanLinkError.badRequest("消息过短") }
        let base = payload.startIndex
        let length = Int(payload[base + offset]) << 8 | Int(payload[base + offset + 1])
        offset += 2
        guard length <= maxStringBytes, offset + length <= payload.count else {
            throw LanLinkError.badRequest("字符串长度不正确")
        }
        let start = base + offset
        guard let text = String(data: payload[start..<(start + length)], encoding: .utf8) else {
            throw LanLinkError.badRequest("字符串编码不正确")
        }
        offset += length
        return text
    }

    static func validPublicKey(_ data: Data) -> Bool {
        data.count == publicKeyLength && data.first == 0x04
    }

    // MARK: HELLO / HELLO_ACK

    static func helloPayload(intent: UInt8, identity: LinkIdentity, ephemeralPub: Data) throws -> Data {
        var data = Data([typeHello, version, intent])
        try appendString(identity.deviceId, to: &data)
        try appendString(identity.deviceName, to: &data)
        data.append(identity.keyPair.publicKeyData)
        data.append(ephemeralPub)
        return data
    }

    struct Hello: Sendable {
        let intent: UInt8
        let deviceId: String
        let deviceName: String
        let staticPub: Data
        let ephemeralPub: Data
    }

    static func parseHello(_ payload: Data) throws -> Hello {
        guard payload.count >= 3, payload[payload.startIndex] == typeHello else {
            throw LanLinkError.badRequest("不是 HELLO")
        }
        guard payload[payload.startIndex + 1] == version else { throw LanLinkError.badVersion }
        let intent = payload[payload.startIndex + 2]
        var offset = 3
        let deviceId = try readString(payload, offset: &offset)
        let deviceName = try readString(payload, offset: &offset)
        guard offset + publicKeyLength * 2 <= payload.count else {
            throw LanLinkError.badRequest("公钥长度不正确")
        }
        let start = payload.startIndex + offset
        let staticPub = Data(payload[start..<(start + publicKeyLength)])
        let ephemeralPub = Data(payload[(start + publicKeyLength)..<(start + publicKeyLength * 2)])
        guard validPublicKey(staticPub), validPublicKey(ephemeralPub) else {
            throw LanLinkError.badRequest("公钥格式不正确")
        }
        return Hello(
            intent: intent,
            deviceId: deviceId,
            deviceName: deviceName,
            staticPub: staticPub,
            ephemeralPub: ephemeralPub
        )
    }

    static func helloAckPayload(identity: LinkIdentity, ephemeralPub: Data) throws -> Data {
        var data = Data([typeHelloAck, version])
        try appendString(identity.deviceId, to: &data)
        try appendString(identity.deviceName, to: &data)
        data.append(identity.keyPair.publicKeyData)
        data.append(ephemeralPub)
        return data
    }

    struct HelloAck: Sendable {
        let deviceId: String
        let deviceName: String
        let staticPub: Data
        let ephemeralPub: Data
    }

    static func parseHelloAck(_ payload: Data) throws -> HelloAck {
        guard payload.count >= 2, payload[payload.startIndex] == typeHelloAck else {
            throw LanLinkError.badRequest("不是 HELLO_ACK")
        }
        guard payload[payload.startIndex + 1] == version else { throw LanLinkError.badVersion }
        var offset = 2
        let deviceId = try readString(payload, offset: &offset)
        let deviceName = try readString(payload, offset: &offset)
        guard offset + publicKeyLength * 2 <= payload.count else {
            throw LanLinkError.badRequest("公钥长度不正确")
        }
        let start = payload.startIndex + offset
        let staticPub = Data(payload[start..<(start + publicKeyLength)])
        let ephemeralPub = Data(payload[(start + publicKeyLength)..<(start + publicKeyLength * 2)])
        guard validPublicKey(staticPub), validPublicKey(ephemeralPub) else {
            throw LanLinkError.badRequest("公钥格式不正确")
        }
        return HelloAck(
            deviceId: deviceId,
            deviceName: deviceName,
            staticPub: staticPub,
            ephemeralPub: ephemeralPub
        )
    }

    // MARK: AUTH / PAIR / ERROR

    static func macPayload(_ type: UInt8, _ mac: Data) -> Data {
        var data = Data([type])
        data.append(mac)
        return data
    }

    static func parseMac(_ payload: Data, expectedType: UInt8) throws -> Data {
        guard payload.count == 33, payload[payload.startIndex] == expectedType else {
            throw LanLinkError.authFailed
        }
        return Data(payload.dropFirst())
    }

    static func errorPayload(code: UInt8, message: String) -> Data {
        var data = Data([typeError, code])
        let bytes = Data(String(message.prefix(160)).utf8)
        appendUInt16(UInt16(min(bytes.count, maxStringBytes)), to: &data)
        data.append(bytes.prefix(maxStringBytes))
        return data
    }

    static func parseError(_ payload: Data) throws -> (code: UInt8, message: String) {
        guard payload.count >= 2, payload[payload.startIndex] == typeError else {
            throw LanLinkError.badRequest("不是 ERROR")
        }
        var offset = 2
        let message = (try? readString(payload, offset: &offset)) ?? ""
        return (payload[payload.startIndex + 1], message)
    }

    static func pairRejectPayload(code: UInt8, message: String) -> Data {
        var data = Data([typePairReject, code])
        let bytes = Data(String(message.prefix(160)).utf8)
        let clipped = bytes.prefix(maxStringBytes)
        appendUInt16(UInt16(clipped.count), to: &data)
        data.append(clipped)
        return data
    }

    // MARK: 加密通道内的业务消息

    static func requestPayload(route: String, payload: Data) throws -> Data {
        try routeMessage(type: typeRequest, route: route, payload: payload)
    }

    static func parseRequest(_ payload: Data) throws -> (route: String, payload: Data) {
        try parseRouteMessage(payload, type: typeRequest, label: "REQUEST")
    }

    /// 单向通知帧：携带 route + 不透明负载，服务端不返回 RESPONSE，用于持久会话里的连续动作。
    static func notifyPayload(route: String, payload: Data) throws -> Data {
        try routeMessage(type: typeNotify, route: route, payload: payload)
    }

    static func parseNotify(_ payload: Data) throws -> (route: String, payload: Data) {
        try parseRouteMessage(payload, type: typeNotify, label: "NOTIFY")
    }

    private static func routeMessage(type: UInt8, route: String, payload: Data) throws -> Data {
        var data = Data([type])
        try appendString(route, to: &data)
        data.append(payload)
        return data
    }

    private static func parseRouteMessage(
        _ payload: Data,
        type: UInt8,
        label: String
    ) throws -> (route: String, payload: Data) {
        guard payload.count >= 1, payload[payload.startIndex] == type else {
            throw LanLinkError.badRequest("不是 \(label)")
        }
        var offset = 1
        let route = try readString(payload, offset: &offset)
        return (route, Data(payload.dropFirst(offset)))
    }

    static func responsePayload(status: UInt8, payload: Data) -> Data {
        var data = Data([typeResponse, status])
        data.append(payload)
        return data
    }

    static func parseResponse(_ payload: Data) throws -> (status: UInt8, payload: Data) {
        guard payload.count >= 2, payload[payload.startIndex] == typeResponse else {
            throw LanLinkError.badRequest("不是 RESPONSE")
        }
        return (payload[payload.startIndex + 1], Data(payload.dropFirst(2)))
    }
}

enum HandshakeRole {
    case initiator
    case responder
}

/// 握手密钥派生，两端计算顺序固定：
/// ikm = ee || ss || es || se，th = SHA256(domain || hello || helloAck)，
/// prk = HKDF-Extract(salt = th, ikm)，再分别派生 auth / c2s / s2c / sas。
enum Handshake {
    static func derive(
        role: HandshakeRole,
        hello: Data,
        helloAck: Data,
        staticKey: P256.KeyAgreement.PrivateKey,
        peerStaticPub: Data,
        ephemeralKey: P256.KeyAgreement.PrivateKey,
        peerEphemeralPub: Data
    ) throws -> HandshakeKeys {
        let ee = try LinkCrypto.ecdh(ephemeralKey, peerEphemeralPub)
        let ss = try LinkCrypto.ecdh(staticKey, peerStaticPub)
        let es: Data
        let se: Data
        switch role {
        case .initiator:
            es = try LinkCrypto.ecdh(ephemeralKey, peerStaticPub)
            se = try LinkCrypto.ecdh(staticKey, peerEphemeralPub)
        case .responder:
            es = try LinkCrypto.ecdh(staticKey, peerEphemeralPub)
            se = try LinkCrypto.ecdh(ephemeralKey, peerStaticPub)
        }
        var ikm = Data()
        ikm.append(ee)
        ikm.append(ss)
        ikm.append(es)
        ikm.append(se)
        var transcriptInput = Wire.domain
        transcriptInput.append(hello)
        transcriptInput.append(helloAck)
        let transcript = LinkCrypto.sha256(transcriptInput)
        let prk = LinkCrypto.hkdfExtract(salt: transcript, ikm: ikm)
        return HandshakeKeys(
            authKey: LinkCrypto.hkdfExpand(prk: prk, info: Data("lanlink auth".utf8), length: 32),
            c2sKey: LinkCrypto.hkdfExpand(prk: prk, info: Data("lanlink c2s".utf8), length: 32),
            s2cKey: LinkCrypto.hkdfExpand(prk: prk, info: Data("lanlink s2c".utf8), length: 32),
            sas: LinkCrypto.sas(from: LinkCrypto.hkdfExpand(prk: prk, info: Data("lanlink sas".utf8), length: 4)),
            transcript: transcript
        )
    }

    static func clientAuth(_ keys: HandshakeKeys) -> Data {
        LinkCrypto.hmac(key: keys.authKey, data: Data("client".utf8) + keys.transcript)
    }

    static func serverAuth(_ keys: HandshakeKeys) -> Data {
        LinkCrypto.hmac(key: keys.authKey, data: Data("server".utf8) + keys.transcript)
    }

    static func acceptMac(_ keys: HandshakeKeys) -> Data {
        LinkCrypto.hmac(key: keys.authKey, data: Data("accept".utf8) + keys.transcript)
    }
}

/// 握手完成后的加密帧通道：AES-256-GCM，双向各自计数 nonce（4 字节 0 + 8 字节计数器）。
/// 用 actor 串行化收发，保证计数器与帧顺序一致。
actor EncryptedChannel {
    private let connection: FrameConnection
    private let sendKey: Data
    private let receiveKey: Data
    private var sendCounter: UInt64 = 0
    private var receiveCounter: UInt64 = 0

    init(connection: FrameConnection, keys: HandshakeKeys, isInitiator: Bool) {
        self.connection = connection
        self.sendKey = isInitiator ? keys.c2sKey : keys.s2cKey
        self.receiveKey = isInitiator ? keys.s2cKey : keys.c2sKey
    }

    private static func nonce(_ counter: UInt64) -> Data {
        var data = Data(count: 12)
        let base = data.startIndex
        for i in 0..<8 {
            data[base + 11 - i] = UInt8((counter >> (UInt64(i) * 8)) & 0xff)
        }
        return data
    }

    func send(_ plaintext: Data) async throws {
        let nonce = Self.nonce(sendCounter)
        sendCounter += 1
        let sealed = try LinkCrypto.seal(key: sendKey, nonce: nonce, plaintext: plaintext)
        var frame = nonce
        frame.append(sealed)
        try await connection.sendFrame(frame)
    }

    func receive() async throws -> Data {
        let frame = try await connection.receiveFrame()
        guard frame.count >= 12 + 16 else { throw LanLinkError.authenticationFailed }
        let nonce = Data(frame.prefix(12))
        guard LinkCrypto.constantTimeEquals(nonce, Self.nonce(receiveCounter)) else {
            throw LanLinkError.authenticationFailed
        }
        receiveCounter += 1
        return try LinkCrypto.open(key: receiveKey, nonce: nonce, combined: Data(frame.dropFirst(12)))
    }
}
