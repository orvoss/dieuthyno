import Foundation

/// Pure 80-byte C-ABI packet encoder/decoder for macOS `AppleSMC` (`SMCKeyData_t`).
///
/// Using an explicit byte array rather than relying on Swift struct layout guarantees
/// the exact 80-byte offsets expected by `IOConnectCallStructMethod` on both arm64 and x86_64:
/// - `0..3`:   `key` (UInt32, host endian)
/// - `28..31`: `keyInfo.dataSize` (UInt32, host endian)
/// - `32..35`: `keyInfo.dataType` (UInt32, host endian)
/// - `36`:     `keyInfo.dataAttributes` (UInt8)
/// - `40`:     `result` (UInt8)
/// - `41`:     `status` (UInt8)
/// - `42`:     `data8` (UInt8 selector)
/// - `44..47`: `data32` (UInt32, host endian)
/// - `48..79`: `bytes` (32-byte payload)
public struct SMCPacket: Equatable, Sendable {
    public static let size = 80
    public static let maxPayloadLength = 32

    public static let keyOffset = 0
    public static let dataSizeOffset = 28
    public static let dataTypeOffset = 32
    public static let dataAttributesOffset = 36
    public static let resultOffset = 40
    public static let statusOffset = 41
    public static let data8Offset = 42
    public static let data32Offset = 44
    public static let bytesOffset = 48

    public enum Selector: UInt8, Sendable {
        case handleYPCEvent = 2
        case readKey = 5
        case writeKey = 6
        case getKeyInfo = 9
    }

    public enum ResultCode: UInt8, Sendable {
        case success = 0
        case error = 1
        case keyNotFound = 132 // 0x84
    }

    public var buffer: [UInt8]

    public init() {
        self.buffer = Array(repeating: 0, count: Self.size)
    }

    public init(buffer: [UInt8]) {
        precondition(buffer.count == Self.size, "SMCPacket must be exactly \(Self.size) bytes.")
        self.buffer = buffer
    }

    public var key: UInt32 {
        get { readUInt32(at: Self.keyOffset) }
        set { writeUInt32(newValue, at: Self.keyOffset) }
    }

    public var dataSize: UInt32 {
        get { readUInt32(at: Self.dataSizeOffset) }
        set { writeUInt32(newValue, at: Self.dataSizeOffset) }
    }

    public var dataType: UInt32 {
        get { readUInt32(at: Self.dataTypeOffset) }
        set { writeUInt32(newValue, at: Self.dataTypeOffset) }
    }

    public var dataAttributes: UInt8 {
        get { buffer[Self.dataAttributesOffset] }
        set { buffer[Self.dataAttributesOffset] = newValue }
    }

    public var result: UInt8 {
        get { buffer[Self.resultOffset] }
        set { buffer[Self.resultOffset] = newValue }
    }

    public var status: UInt8 {
        get { buffer[Self.statusOffset] }
        set { buffer[Self.statusOffset] = newValue }
    }

    public var data8: UInt8 {
        get { buffer[Self.data8Offset] }
        set { buffer[Self.data8Offset] = newValue }
    }

    public var data32: UInt32 {
        get { readUInt32(at: Self.data32Offset) }
        set { writeUInt32(newValue, at: Self.data32Offset) }
    }

    public func payloadBytes(count: Int) -> [UInt8] {
        let clamped = min(max(count, 0), Self.maxPayloadLength)
        return Array(buffer[Self.bytesOffset..<(Self.bytesOffset + clamped)])
    }

    public mutating func setPayloadBytes(_ bytes: [UInt8]) {
        let clamped = min(bytes.count, Self.maxPayloadLength)
        for i in 0..<Self.maxPayloadLength {
            buffer[Self.bytesOffset + i] = i < clamped ? bytes[i] : 0
        }
    }

    public static func fourCC(_ string: String) -> UInt32? {
        let utf8 = Array(string.utf8)
        guard utf8.count == 4 else { return nil }
        return (UInt32(utf8[0]) << 24)
            | (UInt32(utf8[1]) << 16)
            | (UInt32(utf8[2]) << 8)
            | UInt32(utf8[3])
    }

    public static func makeKeyInfoRequest(key: String) -> SMCPacket? {
        guard let code = fourCC(key) else { return nil }
        var packet = SMCPacket()
        packet.key = code
        packet.data8 = Selector.getKeyInfo.rawValue
        return packet
    }

    public static func makeReadRequest(key: String, dataSize: UInt32) -> SMCPacket? {
        guard let code = fourCC(key), dataSize > 0, dataSize <= UInt32(Self.maxPayloadLength) else {
            return nil
        }
        var packet = SMCPacket()
        packet.key = code
        packet.dataSize = dataSize
        packet.data8 = Selector.readKey.rawValue
        return packet
    }

    public static func makeWriteRequest(key: String, bytes: [UInt8], dataType: UInt32 = 0) -> SMCPacket? {
        guard let code = fourCC(key), !bytes.isEmpty, bytes.count <= Self.maxPayloadLength else {
            return nil
        }
        var packet = SMCPacket()
        packet.key = code
        packet.dataSize = UInt32(bytes.count)
        packet.dataType = dataType
        packet.data8 = Selector.writeKey.rawValue
        packet.setPayloadBytes(bytes)
        return packet
    }

    private func readUInt32(at offset: Int) -> UInt32 {
        // Host-endian (little-endian on arm64 & x86_64) matching C struct memory layout.
        UInt32(buffer[offset])
            | (UInt32(buffer[offset + 1]) << 8)
            | (UInt32(buffer[offset + 2]) << 16)
            | (UInt32(buffer[offset + 3]) << 24)
    }

    private mutating func writeUInt32(_ value: UInt32, at offset: Int) {
        buffer[offset] = UInt8(truncatingIfNeeded: value)
        buffer[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
        buffer[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
        buffer[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
    }
}
