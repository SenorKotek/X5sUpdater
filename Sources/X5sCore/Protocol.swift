import Foundation
public enum KaiZhi {
    public static let service = "FF10", control = "FF11", data = "FF12"
    public static let timeout: TimeInterval = 3
    public static let packetSpacing: TimeInterval = 0.035
    public static let retrySettleDelay: TimeInterval = 0.15
    public static func command(_ opcode: UInt8, payload: [UInt8] = []) -> Data {
        Data([UInt8(payload.count+3), opcode, 0] + payload)
    }
    public static func setup(crc: UInt16, size: Int) throws -> Data {
        guard size > 0, size <= 0xffffff else { throw UpdateError("The firmware size is outside the range supported by the OTA command.") }
        return command(0x50, payload:[UInt8(crc >> 8),UInt8(truncatingIfNeeded:crc),UInt8((size>>16)&255),UInt8((size>>8)&255),UInt8(size&255)])
    }
}
public struct ResponseFramer {
    private var buffer: [UInt8] = []
    public init() {}
    public mutating func append(_ data: Data) throws -> [Data] {
        guard buffer.count + data.count <= 1024 else { throw UpdateError("The OTA response is too large.") }
        buffer.append(contentsOf:data); var frames: [Data] = []
        while !buffer.isEmpty {
            let count = Int(buffer[0])
            guard count >= 3, count <= 64 else { throw UpdateError("Invalid OTA response length.") }
            if buffer.count < count { break }
            frames.append(Data(buffer.prefix(count))); buffer.removeFirst(count)
        }
        return frames
    }
}
public enum OTAStage: Equatable {
    case idle, setup, blockSize, sending(start:Int,end:Int), acknowledgement(start:Int,end:Int), retryDelay(start:Int,end:Int), finishDelay, finish, completed, failed
    public var active: Bool { self != .idle && self != .completed && self != .failed }
}
public enum OTAAction: Equatable {
    case control(Data), block(Data,offset:Int), delayRetry, delayFinish, progress(Int), log(String), complete, failure(String)
}
/// A transport-independent state machine. No timers, Bluetooth or hidden retries.
public final class OTASession {
    public private(set) var stage: OTAStage = .idle
    public private(set) var accepted = 0
    public private(set) var blockSize = 0
    public private(set) var imageSize = 0
    private var image = Data()
    private var firstNoProgress: TimeInterval?
    private var retriesAtOffset = 0
    public init() {}
    public func start(_ image: Data) -> [OTAAction] {
        guard stage == .idle else { return [.log("This update session has already started.")] }
        do {
            let command = try KaiZhi.setup(crc:Checksums.crc16(image),size:image.count)
            self.image = image; imageSize = image.count; stage = .setup
            return [.log("Starting OTA transfer of \(image.count) bytes, CRC16 \(String(format:"%04x",Checksums.crc16(image)))."),.control(command)]
        } catch { return fail(error.localizedDescription) }
    }
    public func sentBlock() { if case let .sending(start,end) = stage { stage = .acknowledgement(start:start,end:end) } }
    public func finishDelayElapsed() -> [OTAAction] {
        guard stage == .finishDelay else { return [] }
        stage = .finish; return [.control(KaiZhi.command(0x53))]
    }
    public func retryDelayElapsed() -> [OTAAction] {
        guard case .retryDelay = stage else { return [] }
        return nextBlock()
    }
    public func fail(_ message: String) -> [OTAAction] {
        guard stage != .completed && stage != .failed else { return [] }
        stage = .failed; return [.failure(message)]
    }
    public func timeout() -> [OTAAction] { fail("The controller did not respond within 3 seconds. The transfer stopped without confirmation and will not retry automatically.") }
    private func nextBlock() -> [OTAAction] {
        firstNoProgress = nil
        let end = min(accepted+blockSize,image.count)
        stage = .sending(start:accepted,end:end)
        return [.block(image.subdata(in:accepted..<end),offset:accepted)]
    }
    public func receive(_ data: Data, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [OTAAction] {
        guard stage.active else { return [] }
        let b = [UInt8](data)
        guard b.count >= 3, b.count == Int(b[0]) else { return fail("Invalid OTA response.") }
        let expected: UInt8
        switch stage {
        case .setup: expected = 0x50
        case .blockSize: expected = 0x51
        case .sending, .acknowledgement, .retryDelay: expected = 0x52
        case .finish: expected = 0x53
        default: return [.log("Ignored a response outside the expected stage (\(data.hex)).")]
        }
        guard b[1] == expected else { return [.log("Ignored an unexpected or late response (\(data.hex)).")] }
        let statusOffset = expected == 0x52 ? 3 : 2
        let minimum = expected == 0x52 ? 8 : expected == 0x51 ? 5 : 3
        guard b.count >= minimum else { return fail("Incomplete response to command 0x\(String(expected,radix:16)).") }
        let status = Int(b[statusOffset])
        if expected != 0x52 && status != 0 { return fail("The controller rejected command 0x\(String(expected,radix:16)) with error code \(status).") }
        switch stage {
        case .setup:
            stage = .blockSize; return [.control(KaiZhi.command(0x51))]
        case .blockSize:
            blockSize = Int(b[3]) << 8 | Int(b[4])
            guard blockSize > 0 else { return fail("The controller returned a block size of zero.") }
            return [.log("Negotiated a block size of \(blockSize) bytes.")] + nextBlock()
        case let .sending(_,end), let .acknowledgement(_,end), let .retryDelay(_,end):
            guard status == 0 || status == 100 else { return fail("Write failed with error code \(status). The controller confirmed \(accepted) bytes.") }
            let offset = Int(b[4]) << 24 | Int(b[5]) << 16 | Int(b[6]) << 8 | Int(b[7])
            // A single old ACK is ambiguous. Firmware 0x15564 periodically resets
            // an incomplete block and advertises its committed boundary. Only a
            // repeated CURRENT boundary separated by a timer interval may request
            // a paced replay, after the application queue has fully drained.
            if status == 0 && offset <= accepted && offset % blockSize == 0 {
                if offset == accepted, case .acknowledgement = stage {
                    if let first = firstNoProgress, now - first >= 0.75 {
                        guard retriesAtOffset < 2 else { return fail("Transfer stopped after two unsuccessful retries at offset \(accepted).") }
                        retriesAtOffset += 1; firstNoProgress = nil
                        stage = .retryDelay(start:accepted,end:end)
                        return [.log("The controller requested offset \(accepted) again after a delay. Pausing before retry \(retriesAtOffset) of 2."),.delayRetry]
                    }
                    if firstNoProgress == nil { firstNoProgress = now }
                }
                return [.log("Ignored an acknowledgment at offset \(offset). Waiting for offset \(end).")]
            }
            if case .sending = stage {
                return fail("The controller acknowledged a block before the app finished sending it. Transfer stopped.")
            }
            guard offset >= accepted, offset <= end, offset <= imageSize else { return fail("Invalid acknowledgment at offset \(offset). Expected \(end).") }
            guard offset == end else { return fail("The controller confirmed only \(offset) of \(end) bytes. The transfer cannot continue safely.") }
            guard status != 100 || offset == imageSize else { return fail("The controller reported completion before receiving the entire file.") }
            accepted = offset
            retriesAtOffset = 0; firstNoProgress = nil
            if offset == imageSize { stage = .finishDelay; return [.progress(offset),.delayFinish] }
            return [.progress(offset)] + nextBlock()
        case .finish:
            stage = .completed; return [.complete]
        default: return []
        }
    }
}
