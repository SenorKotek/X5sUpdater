import Foundation
import X5sCore

// In-memory fixture for container validation and packet accounting only.
func makeTestImage() -> Data {
    func header(_ name: String, flags: UInt8, offset: Int, size: Int, crc: UInt16, last: Bool) -> Data {
        var fields = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { fields.append(contentsOf: $0) }
        }
        append(crc)
        append(UInt32(offset))
        append(UInt32(size))
        append(flags)
        append(UInt8(0))
        append(UInt16(last ? 1 : 0))
        fields.append(contentsOf: name.utf8)
        fields.append(Data(count: 30 - fields.count))
        let checksum = Checksums.crc16(fields)
        return Data([UInt8(truncatingIfNeeded: checksum), UInt8(checksum >> 8)]) + fields
    }

    func directory(_ name: String, files: [(String, Data?)], last: Bool) -> Data {
        let start = 32 * (files.count + 1)
        var entries = Data()
        var payload = Data()
        for (index, file) in files.enumerated() {
            let bytes = file.1 ?? Data()
            entries.append(header(file.0, flags: file.1 == nil ? 0x10 : 0x82,
                                  offset: start + payload.count, size: bytes.count,
                                  crc: Checksums.crc16(bytes), last: index == files.count - 1))
            payload.append(bytes)
        }
        let contents = entries + payload
        return header(name, flags: 0x83, offset: 0, size: 32 + contents.count,
                      crc: Checksums.crc16(contents), last: last) + contents
    }

    let tone = directory("tone", files: [("test", Data([0]))], last: true)
    var dummy = Data("TEST ONLY GameSir-X5s GamePad05".utf8)
    dummy.append(Data(count: 408760 - 6 * 32 - tone.count - 1 - dummy.count))
    let app = directory("app_area_head", files: [
        ("app.bin", dummy), ("cfg_tool.bin", Data([0])),
        ("VM", nil), ("PRCT", nil), ("BTIF", nil)
    ], last: false)
    return FirmwareImage.sfc(app + tone)
}
