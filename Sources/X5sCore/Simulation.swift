import Foundation
public struct SimulationResult: Sendable {
    public let bytes: Int, blocks: Int, packets: Int, transcript: [String]
}
public enum OTASimulation {
    public static func run(_ image: Data, blockSize: Int = 1024, injectDuplicateAcknowledgements: Bool = false, requestReplayAtOffset: Int? = nil) throws -> SimulationResult {
        guard blockSize > 0, blockSize <= 65535 else { throw UpdateError("Invalid simulation block size.") }
        let session = OTASession(); var actions = session.start(image)
        var received = Data(), blocks = 0, packets = 0, transcript: [String] = []
        var replayRequested = false
        while !actions.isEmpty {
            let action = actions.removeFirst()
            switch action {
            case .control(let data):
                let b = [UInt8](data); transcript.append("FF11 → \(data.hex)")
                let response: Data
                switch b[1] {
                case 0x50:
                    guard data == (try KaiZhi.setup(crc:Checksums.crc16(image),size:image.count)) else { throw UpdateError("Invalid update start command.") }
                    response = Data([3,0x50,0])
                case 0x51: response = Data([5,0x51,0,UInt8(blockSize>>8),UInt8(blockSize&255)])
                case 0x53:
                    guard received == image else { throw UpdateError("The transferred file differs from the original.") }
                    response = Data([3,0x53,0])
                default: throw UpdateError("The simulator received an unknown command.")
                }
                transcript.append("FF11 ← \(response.hex)"); actions += session.receive(response)
            case .block(let data,let offset):
                guard offset == received.count else { throw UpdateError("The simulator detected missing or duplicate data.") }
                if offset == requestReplayAtOffset && !replayRequested {
                    replayRequested = true; blocks += 1; packets += (data.count+19)/20
                    session.sentBlock()
                    // Receiver timer discards the incomplete attempt. Nothing is
                    // committed, then the same boundary is requested a second later.
                    let response = Data([8,0x52,0,0,UInt8((offset>>24)&255),UInt8((offset>>16)&255),UInt8((offset>>8)&255),UInt8(offset&255)])
                    let clock = ProcessInfo.processInfo.systemUptime
                    actions += session.receive(response,now:clock)
                    actions += session.receive(response,now:clock+1)
                    continue
                }
                for start in stride(from:0,to:data.count,by:20) {
                    let slice = data.subdata(in:start..<min(start+20,data.count)); received.append(slice); packets += 1
                }
                if injectDuplicateAcknowledgements {
                    let old = session.accepted
                    let duplicate = Data([8,0x52,0,0,UInt8((old>>24)&255),UInt8((old>>16)&255),UInt8((old>>8)&255),UInt8(old&255)])
                    func ignoredDuplicate() throws {
                        let before = session.stage
                        let ignored = session.receive(duplicate)
                        guard session.stage == before, session.accepted == old,
                              ignored.allSatisfy({ if case .log = $0 { return true }; return false }) else {
                            throw UpdateError("A duplicate acknowledgment caused a repeat, a gap or an unexpected stage change.")
                        }
                    }
                    try ignoredDuplicate() // Notification before final transport callback.
                    session.sentBlock()
                    try ignoredDuplicate() // Same notification after final callback.
                    try ignoredDuplicate() // Repeated notifications must not trigger replay.
                } else { session.sentBlock() }
                blocks += 1; let n = received.count
                let response = Data([8,0x52,0,n == image.count ? 100 : 0,UInt8((n>>24)&255),UInt8((n>>16)&255),UInt8((n>>8)&255),UInt8(n&255)])
                actions += session.receive(response)
            case .delayFinish: actions += session.finishDelayElapsed()
            case .delayRetry: actions += session.retryDelayElapsed()
            case .failure(let text): throw UpdateError(text)
            case .complete: transcript.append("Transfer confirmed. The received file matches the original byte for byte.")
            default: break
            }
        }
        guard session.stage == .completed else { throw UpdateError("The simulation did not finish.") }
        return SimulationResult(bytes:received.count,blocks:blocks,packets:packets,transcript:transcript)
    }
}
