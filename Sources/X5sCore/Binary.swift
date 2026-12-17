import Foundation
public struct UpdateError: Error, LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
extension Data {
    public var hex: String { map { String(format: "%02x", $0) }.joined() }
}
func u16(_ b: [UInt8], _ p: Int) -> Int { Int(b[p]) | Int(b[p+1]) << 8 }
func u32(_ b: [UInt8], _ p: Int) -> Int { u16(b,p) | u16(b,p+2) << 16 }
public enum Checksums {
    public static func crc16(_ bytes: some Sequence<UInt8>) -> UInt16 {
        var crc: UInt16 = 0
        for byte in bytes {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 { crc = (crc << 1) ^ ((crc & 0x8000) != 0 ? 0x1021 : 0) }
        }
        return crc
    }
    public static func crc32(_ bytes: some Sequence<UInt8>) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) != 0 ? 0xedb88320 : 0) }
        }
        return crc ^ 0xffffffff
    }
}
