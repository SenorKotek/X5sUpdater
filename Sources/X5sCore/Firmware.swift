import Foundation
import CryptoKit
public struct FirmwareImage: Sendable {
    public let bytes: Data
    public let sha256: String
    public let crc16: UInt16
    public let title: String
    public let known: Bool
    public let checkedHeaders: Int
    public let checkedPayloads: Int
    public static let catalog: [String:String] = [
        "01d1188a84ad7a4c6b17d65371d53f7e48ecf9f9c8c5f1f7c1ecc1687e97ce38": "GameSir 5.03 · Stock firmware",
        "135ba8f25befbbd29fea24c6a30fe9524fe45e6fcf111797f20f6c712ac66afd": "5.03 DS4 · USB and wake from sleep · Experimental",
        "f29be0da8b1cb182210b657696e12b163428570acf873d7c84e023953a0bef6e": "GameSir 5.01 · Stock firmware",
        "fa6d64776a72faf042799dddb66420a33050ca94d3cf5ed230296e584859ebb0": "5.01 DS4 r1 · Experimental patch",
        "9d6c1a1343a447b515c64ae67e5e2e7b60f2e741e2bf847dea6dd57510b43d36": "5.01 DS4 r3 · USB and wake from sleep · Experimental",
        "69408a535e6823c0ad4e8166b8fe516c7617d080d60e04b50fd634c110079b6a": "GameSir 1.18",
        "f21871608748388d2e648660e3a2a12ad446dbbccae0c12434266a914aba82bc": "GameSir 1.13",
        "ee841c128c6f0be114215792dd84f4bb236b238bcb68fc8371b8fe6728a2ff38": "GameSir 1.12"
    ]
    public init(contentsOf url: URL) throws {
        let resource = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard resource.isRegularFile == true, let size = resource.fileSize, size <= FirmwareArchive.limit else {
            throw UpdateError("Choose a BIN or ZIP file up to 2 MB.")
        }
        let ext = url.pathExtension.lowercased()
        guard ext == "bin" || ext == "zip" else { throw UpdateError("Only .bin and .zip files are supported.") }
        try self.init(payload: FirmwareArchive.payload(Data(contentsOf: url), isZIP: ext == "zip"))
    }
    public init(payload: Data) throws {
        guard payload.count >= 192, payload.count <= FirmwareArchive.limit else { throw UpdateError("Invalid firmware image size.") }
        let decoded = Self.sfc(payload); var validator = JLFS(bytes: [UInt8](decoded)); try validator.check()
        guard decoded.range(of: Data("GameSir-X5s".utf8)) != nil,
              decoded.range(of: Data("GamePad05".utf8)) != nil else {
            throw UpdateError("The firmware is missing the GameSir X5s identifiers. The update is blocked.")
        }
        self.bytes = payload
        self.sha256 = SHA256.hash(data: payload).map { String(format:"%02x",$0) }.joined()
        self.crc16 = Checksums.crc16(payload)
        self.known = Self.catalog[self.sha256] != nil
        self.title = Self.catalog[self.sha256] ?? "Unknown X5s build"
        self.checkedHeaders = validator.headers; self.checkedPayloads = validator.payloads
    }
    public static func sfc(_ data: Data) -> Data {
        let b = [UInt8](data); var out = b
        for off in stride(from: 0, to: b.count, by: 32) {
            var key = UInt16(truncatingIfNeeded: 0xa80f ^ (off >> 2))
            for p in off..<min(off+32,b.count) {
                out[p] = b[p] ^ UInt8(truncatingIfNeeded: key)
                key = (key << 1) ^ (key & 0x8000 != 0 ? 0x1021 : 0)
            }
        }
        return Data(out)
    }
}
private struct JLFS {
    let bytes: [UInt8]
    var headers = 0, payloads = 0
    struct Entry { let at: Int, pointer: Int, size: Int, flags: Int, last: Int, name: String }
    mutating func header(_ at: Int, bound: Int) throws -> Entry {
        guard at >= 0, at+32 <= bound, bound <= bytes.count,
              Checksums.crc16(bytes[(at+2)..<(at+32)]) == UInt16(u16(bytes,at)) else {
            throw UpdateError("Invalid firmware header at 0x\(String(at, radix:16)). Choose the original OTA file if this image has been decoded.")
        }
        headers += 1
        let nameBytes = bytes[(at+16)..<(at+32)].prefix(while: { $0 != 0 })
        guard let name = String(bytes:nameBytes,encoding:.ascii), !name.isEmpty else { throw UpdateError("Invalid JLFS segment name.") }
        return Entry(at:at,pointer:u32(bytes,at+4),size:u32(bytes,at+8),flags:Int(bytes[at+12]),last:u16(bytes,at+14),name:name)
    }
    mutating func directory(_ e: Entry) throws -> Int {
        let end = e.at + e.size
        guard e.flags == 0x83, e.size >= 64, end <= bytes.count,
              Checksums.crc16(bytes[(e.at+32)..<end]) == UInt16(u16(bytes,e.at+2)) else {
            throw UpdateError("The CRC check failed for the \(e.name) directory.")
        }
        payloads += 1
        var entries: [Entry] = [], at = e.at+32, names = Set<String>()
        repeat {
            guard entries.count < 128 else { throw UpdateError("Too many JLFS segments.") }
            let child = try header(at,bound:end)
            guard names.insert(child.name).inserted, child.last <= 1 else { throw UpdateError("Duplicate JLFS segment or invalid segment index.") }
            entries.append(child); at += 32
        } while entries.last!.last == 0
        if e.name == "app_area_head" {
            guard entries.map(\.name) == ["app.bin","cfg_tool.bin","VM","PRCT","BTIF"] else { throw UpdateError("Unrecognized X5s application layout.") }
        }
        var ranges: [Range<Int>] = []
        for child in entries {
            if child.flags == 0x82 {
                let start = e.at+child.pointer, finish = start+child.size
                guard child.size > 0, start >= at, finish <= end,
                      !ranges.contains(where: { $0.overlaps(start..<finish) }),
                      Checksums.crc16(bytes[start..<finish]) == UInt16(u16(bytes,child.at+2)) else {
                    throw UpdateError("Invalid size or CRC for segment \(child.name).")
                }
                ranges.append(start..<finish); payloads += 1
            } else {
                guard e.name == "app_area_head", ["VM","PRCT","BTIF"].contains(child.name), child.flags & 0x10 != 0 else {
                    throw UpdateError("Unsupported segment \(child.name).")
                }
            }
        }
        return end
    }
    mutating func check() throws {
        let root = try header(0,bound:bytes.count)
        guard root.name == "app_area_head", root.last == 0 else { throw UpdateError("Unsupported X5s OTA image layout.") }
        let end = try directory(root), tone = try header(end,bound:bytes.count)
        guard tone.name == "tone", tone.last == 1, try directory(tone) == bytes.count else { throw UpdateError("Invalid end of the OTA image.") }
    }
}
