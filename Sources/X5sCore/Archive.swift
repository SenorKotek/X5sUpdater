import Foundation
import CZip
/// A deliberately narrow ZIP reader: one root ota.bin, stored or raw deflate.
/// Nothing is extracted to disk and all allocation sizes are bounded.
public enum FirmwareArchive {
    public static let limit = 2 * 1024 * 1024
    public static func payload(_ data: Data, isZIP: Bool) throws -> Data {
        guard data.count <= limit else { throw UpdateError("The file exceeds the 2 MB limit.") }
        if !isZIP { return data }
        let b = [UInt8](data)
        guard b.count >= 22 else { throw UpdateError("The ZIP archive is incomplete.") }
        let lower = max(0, b.count - 22 - 65535)
        guard let end = stride(from: b.count-22, through: lower, by: -1).first(where: {
            u32(b,$0) == 0x06054b50 && $0 + 22 + u16(b,$0+20) == b.count
        }) else { throw UpdateError("The ZIP archive has an invalid end record.") }
        guard u16(b,end+4) == 0, u16(b,end+6) == 0, u16(b,end+8) == 1, u16(b,end+10) == 1 else {
            throw UpdateError("The ZIP must contain only ota.bin at the top level.")
        }
        let central = u32(b,end+16), centralSize = u32(b,end+12)
        guard central >= 0, central + centralSize == end, centralSize >= 46, central + 46 <= end,
              u32(b,central) == 0x02014b50 else { throw UpdateError("The ZIP directory is damaged.") }
        let flags = u16(b,central+8), method = u16(b,central+10)
        let checksum = UInt32(u32(b,central+16)), compressed = u32(b,central+20), size = u32(b,central+24)
        let nameLength = u16(b,central+28), extra = u16(b,central+30), comment = u16(b,central+32)
        let local = u32(b,central+42)
        guard flags & ~0x080e == 0, method == 0 || method == 8, size > 0, size <= limit,
              compressed > 0, compressed <= limit, u16(b,central+34) == 0,
              central + 46 + nameLength + extra + comment == end,
              String(bytes: b[(central+46)..<(central+46+nameLength)], encoding: .utf8) == "ota.bin",
              local == 0, local + 30 <= central, u32(b,local) == 0x04034b50 else {
            throw UpdateError("Unsupported ZIP format. Use a standard ZIP containing only ota.bin.")
        }
        let localName = u16(b,local+26), localExtra = u16(b,local+28)
        let start = local+30+localName+localExtra, finish = start+compressed
        guard localName == nameLength, start <= central, finish <= central,
              b[(local+30)..<(local+30+localName)].elementsEqual(b[(central+46)..<(central+46+nameLength)]),
              u16(b,local+6) == flags, u16(b,local+8) == method else { throw UpdateError("The ZIP headers do not match.") }
        if flags & 8 == 0 {
            guard u32(b,local+14) == Int(checksum), u32(b,local+18) == compressed, u32(b,local+22) == size,
                  finish == central else { throw UpdateError("The ZIP header contains an invalid size or CRC.") }
        } else {
            let descriptorSize = central-finish
            let signed = descriptorSize == 16 && u32(b,finish) == 0x08074b50
            guard signed || descriptorSize == 12 else { throw UpdateError("The ZIP data descriptor is damaged.") }
            let p = finish + (signed ? 4 : 0)
            guard u32(b,p) == Int(checksum), u32(b,p+4) == compressed, u32(b,p+8) == size else {
                throw UpdateError("The ZIP data descriptor does not match the directory.")
            }
        }
        let packed = Data(b[start..<finish]); let output: Data
        if method == 0 {
            guard compressed == size else { throw UpdateError("The uncompressed file size in the ZIP is incorrect.") }; output = packed
        } else {
            var buffer = [UInt8](repeating: 0, count: size)
            let result = packed.withUnsafeBytes { p in buffer.withUnsafeMutableBytes { q in
                x5s_inflate_raw(p.bindMemory(to: UInt8.self).baseAddress, packed.count,
                                q.bindMemory(to: UInt8.self).baseAddress, size)
            }}
            guard result == 0 else { throw UpdateError("Could not extract ota.bin.") }; output = Data(buffer)
        }
        guard Checksums.crc32(output) == checksum else { throw UpdateError("The CRC check failed for ota.bin.") }
        return output
    }
}
