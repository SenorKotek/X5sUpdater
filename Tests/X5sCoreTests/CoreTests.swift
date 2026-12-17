import Foundation
import X5sCore
final class CoreTests {
    // Match the transfer length of a real session without distributing firmware.
    private let testImage = makeTestImage()

    func fixture(_ name:String) throws -> Data { try Data(contentsOf:Bundle.module.resourceURL!.appendingPathComponent("Fixtures/\(name)")) }
    func ack(_ offset:Int,status:UInt8 = 0) -> Data { Data([8,0x52,0,status,UInt8((offset>>24)&255),UInt8((offset>>16)&255),UInt8((offset>>8)&255),UInt8(offset&255)]) }
    func session(size:Int = 50,block:Int = 20) -> OTASession {
        let s = OTASession(); _ = s.start(Data((0..<size).map { UInt8($0&255) }))
        _ = s.receive(Data([3,0x50,0])); _ = s.receive(Data([5,0x51,0,UInt8(block>>8),UInt8(block&255)])); return s
    }
    func testCRCReferenceVectors() {
        expectEqual(Checksums.crc16(Data("123456789".utf8)),0x31c3)
        expectEqual(Checksums.crc32(Data("123456789".utf8)),0xcbf43926)
        expectEqual(Checksums.crc16(Data()),0); expectEqual(Checksums.crc32(Data()),0)
    }
    func testSetupWireGoldenVector() throws {
        expectEqual(try KaiZhi.setup(crc:0x6c6e,size:408760),Data([8,0x50,0,0x6c,0x6e,6,0x3c,0xb8]))
        expectEqual(KaiZhi.command(0x51),Data([3,0x51,0])); expectEqual(KaiZhi.command(0x53),Data([3,0x53,0]))
        expectThrows(try KaiZhi.setup(crc:0,size:0)); expectThrows(try KaiZhi.setup(crc:0,size:0x1000000))
    }
    func testFramerFragmentedAndCoalesced() throws {
        var f = ResponseFramer(); expectEqual(try f.append(Data([5,0x51,0])),[])
        expectEqual(try f.append(Data([4,0,3,0x50,0])),[Data([5,0x51,0,4,0]),Data([3,0x50,0])])
    }
    func testInvalidFrameLengths() {
        for n:UInt8 in [0,1,2,65,255] { var f = ResponseFramer(); expectThrows(try f.append(Data([n,0,0]))) }
        var f = ResponseFramer(); expectThrows(try f.append(Data(repeating:0,count:1025)))
    }
    func testHandshakeAndRawBlock() {
        let s = OTASession(); let image = Data(0..<50)
        expectEqual(s.start(image).last,.control(Data([8,0x50,0,0xd9,0xe1,0,0,50])))
        expectEqual(s.receive(Data([3,0x50,0])),[.control(Data([3,0x51,0]))])
        let actions = s.receive(Data([5,0x51,0,0,20])); expectEqual(actions.last,.block(Data(0..<20),offset:0)); expectEqual(s.accepted,0)
        s.sentBlock(); expectEqual(s.stage,.acknowledgement(start:0,end:20))
    }
    func testDeviceRejectsSetup() {
        let s = OTASession(); _ = s.start(Data([1])); _ = s.receive(Data([3,0x50,4])); expectEqual(s.stage,.failed)
    }
    func testDeviceRejectsBlockSize() {
        let s = OTASession(); _ = s.start(Data([1])); _ = s.receive(Data([3,0x50,0])); _ = s.receive(Data([5,0x51,1,0,20])); expectEqual(s.stage,.failed)
    }
    func testZeroBlockSizeRejected() { let s = session(block:0); expectEqual(s.stage,.failed) }
    func testWrongOpcodeDoesNotAdvance() {
        let s = OTASession(); _ = s.start(Data([1])); _ = s.receive(Data([3,0x53,0])); expectEqual(s.stage,.setup)
    }
    func testTruncatedACKRejected() {
        let s = session(); s.sentBlock(); _ = s.receive(Data([3,0x52,0])); expectEqual(s.stage,.failed)
    }
    func testDeclaredLengthMismatchRejected() {
        let s = session(); s.sentBlock(); _ = s.receive(Data([8,0x52,0])); expectEqual(s.stage,.failed)
    }
    func testProgressRequiresAcknowledgement() {
        let s = session(); expectEqual(s.accepted,0); s.sentBlock(); expectEqual(s.accepted,0)
        _ = s.receive(ack(20)); expectEqual(s.accepted,20); expectEqual(s.stage,.sending(start:20,end:40))
    }
    func testEarlyACKRejected() { let s = session(); _ = s.receive(ack(20)); expectEqual(s.stage,.failed) }
    func testStaleACKWhileSendingIgnored() {
        let s = session(); _ = s.receive(ack(0)); expectEqual(s.stage,.sending(start:0,end:20)); expectEqual(s.accepted,0)
    }
    func testACKBeyondSentRangeRejected() { let s = session(); s.sentBlock(); _ = s.receive(ack(40)); expectEqual(s.stage,.failed) }
    func testHugeACKRejected() { let s = session(); s.sentBlock(); _ = s.receive(ack(0xffffffff)); expectEqual(s.stage,.failed) }
    func testRegressingACKRejected() {
        let s = session(); s.sentBlock(); _ = s.receive(ack(20)); s.sentBlock(); _ = s.receive(ack(19)); expectEqual(s.stage,.failed)
    }
    func testPartialACKRejectedWithoutSkipping() {
        let s = session(); s.sentBlock(); _ = s.receive(ack(10)); expectEqual(s.stage,.failed); expectEqual(s.accepted,0)
    }
    func testNonAdvancingACKNeverReplaysData() {
        let s = session()
        s.sentBlock()
        for _ in 0..<3 {
            let actions = s.receive(ack(0))
            expectTrue(actions.allSatisfy { if case .log = $0 { return true }; return false })
            expectEqual(s.accepted,0); expectEqual(s.stage,.acknowledgement(start:0,end:20))
        }
        _ = s.timeout(); expectEqual(s.stage,.failed)
    }
    func testDelayedBoundaryACKDoesNotResendOrSkip() {
        let s = session(size:100,block:20)
        s.sentBlock(); _ = s.receive(ack(20))
        s.sentBlock(); _ = s.receive(ack(40))
        s.sentBlock()
        for offset in [0,20,40,40] {
            let actions = s.receive(ack(offset))
            expectTrue(actions.allSatisfy { if case .log = $0 { return true }; return false })
            expectEqual(s.accepted,40); expectEqual(s.stage,.acknowledgement(start:40,end:60))
        }
        expectEqual(s.receive(ack(60)).last,.block(Data(60..<80),offset:60))
    }
    func testRecorded93600DuplicateACK() {
        let s = session(size:100000,block:400)
        for offset in stride(from:400,through:93600,by:400) { s.sentBlock(); _ = s.receive(ack(offset)) }
        s.sentBlock()
        let actions = s.receive(Data([8,0x52,0,0,0,1,0x6d,0xa0]))
        expectTrue(actions.allSatisfy { if case .log = $0 { return true }; return false })
        expectEqual(s.stage,.acknowledgement(start:93600,end:94000)); expectEqual(s.accepted,93600)
        expectEqual(s.receive(ack(94000)).last,.block(Data((94000..<94400).map { UInt8($0&255) }),offset:94000))
    }
    func testRecorded94020RemainsRejected() {
        let s = session(size:100000,block:400)
        for offset in stride(from:400,through:93600,by:400) { s.sentBlock(); _ = s.receive(ack(offset)) }
        s.sentBlock(); _ = s.receive(ack(93600)); _ = s.receive(Data([8,0x52,0,0,0,1,0x6f,0x44]))
        expectEqual(s.stage,.failed); expectEqual(s.accepted,93600)
    }
    func testFullFirmware400ByteBlocksWithDuplicateACKs() throws {
        let raw = testImage
        let result = try OTASimulation.run(raw,blockSize:400,injectDuplicateAcknowledgements:true)
        expectEqual(result.bytes,raw.count); expectEqual(result.blocks,1022); expectEqual(result.packets,20438)
    }
    func testReceiverTimerRequestsReplayAfterSecondNotification() {
        let s = session(size:1000,block:400); s.sentBlock()
        _ = s.receive(ack(0),now:10)
        let fastDuplicate = s.receive(ack(0),now:10.1)
        expectTrue(!fastDuplicate.contains(.delayRetry)); expectEqual(s.stage,.acknowledgement(start:0,end:400))
        expectTrue(s.receive(ack(0),now:11).contains(.delayRetry))
        expectEqual(s.stage,.retryDelay(start:0,end:400)); expectEqual(s.accepted,0)
        expectEqual(s.retryDelayElapsed(),[.block(Data((0..<400).map { UInt8($0&255) }),offset:0)])
    }
    func testReplayBoundedToTwoPerOffset() {
        let s = session(size:1000,block:400)
        for n in 0..<2 { s.sentBlock(); _ = s.receive(ack(0),now:Double(n*10)); expectTrue(s.receive(ack(0),now:Double(n*10+1)).contains(.delayRetry)); _ = s.retryDelayElapsed() }
        s.sentBlock(); _ = s.receive(ack(0),now:30); _ = s.receive(ack(0),now:31); expectEqual(s.stage,.failed)
    }
    func testOldBoundaryCannotRequestReplayOfNewBlock() {
        let s = session(size:1000,block:400); s.sentBlock(); _ = s.receive(ack(400)); s.sentBlock()
        _ = s.receive(ack(0),now:10); let actions = s.receive(ack(0),now:11)
        expectTrue(!actions.contains(.delayRetry)); expectEqual(s.stage,.acknowledgement(start:400,end:800))
    }
    func testLateProgressCancelsScheduledReplay() {
        let s = session(size:1000,block:400); s.sentBlock(); _ = s.receive(ack(0),now:10); _ = s.receive(ack(0),now:11)
        expectEqual(s.receive(ack(400)).last,.block(Data((400..<800).map { UInt8($0&255) }),offset:400))
        expectEqual(s.retryDelayElapsed(),[]); expectEqual(s.accepted,400)
    }
    func testTimerCannotRequestReplayWhileStillSending() {
        let s = session(size:1000,block:400); _ = s.receive(ack(0),now:10)
        expectTrue(!s.receive(ack(0),now:11).contains(.delayRetry)); expectEqual(s.stage,.sending(start:0,end:400))
    }
    func testFullFirmwareWithReceiverTimeoutAndReplay() throws {
        let raw = testImage
        let result = try OTASimulation.run(raw,blockSize:400,requestReplayAtOffset:99200)
        expectEqual(result.bytes,raw.count); expectEqual(result.blocks,1023); expectEqual(result.packets,20458)
    }
    func testDataErrorRejected() { let s = session(); s.sentBlock(); _ = s.receive(ack(0,status:5)); expectEqual(s.stage,.failed) }
    func testEarlyDoneRejected() { let s = session(); s.sentBlock(); _ = s.receive(ack(20,status:100)); expectEqual(s.stage,.failed) }
    func testFinishOnlyAfterWholeImageAndDelay() {
        let s = session(size:10); s.sentBlock()
        expectEqual(s.receive(ack(10,status:100)),[.progress(10),.delayFinish]); expectEqual(s.stage,.finishDelay)
        expectEqual(s.finishDelayElapsed(),[.control(Data([3,0x53,0]))]); expectEqual(s.stage,.finish)
        expectEqual(s.receive(Data([3,0x53,0])),[.complete]); expectEqual(s.stage,.completed)
    }
    func testZeroStatusAtEOFAlsoFinishes() { let s = session(size:10); s.sentBlock(); _ = s.receive(ack(10)); expectEqual(s.stage,.finishDelay) }
    func testFinishRejectionIsNotSuccess() {
        let s = session(size:10); s.sentBlock(); _ = s.receive(ack(10)); _ = s.finishDelayElapsed(); _ = s.receive(Data([3,0x53,1])); expectEqual(s.stage,.failed)
    }
    func testTimeoutNeverRetriesOrCompletes() {
        let s = session(); s.sentBlock(); let actions = s.timeout(); expectEqual(s.stage,.failed)
        expectEqual(actions.count,1); if case .failure = actions[0] {} else { recordFailure("Expected failure") }
        expectEqual(s.receive(ack(20)),[]); expectEqual(s.finishDelayElapsed(),[])
    }
    func testDisconnectCannotBecomeSuccess() { let s = session(); _ = s.fail("Disconnected"); expectEqual(s.receive(ack(50,status:100)),[]); expectEqual(s.stage,.failed) }
    func testRepeatedStartDoesNotResetSession() { let s = session(); _ = s.start(Data([99])); expectEqual(s.imageSize,50); expectEqual(s.stage,.sending(start:0,end:20)) }
    func testSyntheticImageAndCatalog() throws {
        let image = try FirmwareImage(payload:testImage)
        expectEqual(image.checkedHeaders, 8)
        expectEqual(image.checkedPayloads, 5)
        expectTrue(!image.known)
        expectTrue(!image.canRestoreDS4)
        expectThrows(try image.restoringDS4())
        let reference = "fa6d64776a72faf042799dddb66420a33050ca94d3cf5ed230296e584859ebb0"
        expectTrue(FirmwareImage.catalog[reference] != nil)
    }
    func testZIPMatchesBinary() throws {
        let packed = try fixture("deflated.zip"), raw = Data("ZIP reference payload".utf8)
        expectEqual(try FirmwareArchive.payload(packed,isZIP:true),raw)
    }
    func testCorruptZIPCRCRejected() throws {
        var zip = try fixture("deflated.zip"); let b = [UInt8](zip)
        let central = (0..<(b.count-4)).first { Array(b[$0..<($0+4)]) == [0x50,0x4b,0x01,0x02] }!
        zip[central+16] ^= 1; expectThrows(try FirmwareArchive.payload(zip,isZIP:true))
    }
    func testTruncatedZIPRejected() throws { expectThrows(try FirmwareArchive.payload(fixture("deflated.zip").dropLast(8),isZIP:true)) }
    func testOversizedArchiveRejected() { expectThrows(try FirmwareArchive.payload(Data(repeating:0,count:FirmwareArchive.limit+1),isZIP:true)) }
    func testDecodedImageCannotBeFlashed() throws {
        let raw = testImage; expectThrows(try FirmwareImage(payload:FirmwareImage.sfc(raw)))
        expectEqual(FirmwareImage.sfc(FirmwareImage.sfc(raw)),raw)
    }
    func testCorruptFirmwareHeaderRejected() throws { var raw = testImage; raw[0] ^= 1; expectThrows(try FirmwareImage(payload:raw)) }
    func testCorruptFirmwareDataRejected() throws { var raw = testImage; raw[0x200] ^= 1; expectThrows(try FirmwareImage(payload:raw)) }
    func testFullFirmwareEndToEnd() throws {
        let raw = testImage, result = try OTASimulation.run(raw)
        expectEqual(result.bytes,408760); expectEqual(result.blocks,400); expectEqual(result.packets,20758)
    }
    func testStoredZIP() throws { expectEqual(try FirmwareArchive.payload(fixture("stored.zip"),isZIP:true),Data("ZIP reference payload".utf8)) }
    func testZIPWithDataDescriptor() throws { expectEqual(try FirmwareArchive.payload(fixture("descriptor.zip"),isZIP:true),Data("ZIP reference payload".utf8)) }
    func centralOffset(_ zip:Data) -> Int {
        let b = [UInt8](zip)
        return (0..<(b.count-4)).first { Array(b[$0..<($0+4)]) == [0x50,0x4b,0x01,0x02] }!
    }
    func testZIPExtraEntriesRejected() throws {
        var zip = try fixture("stored.zip"); zip[zip.count-14] = 2; zip[zip.count-12] = 2
        expectThrows(try FirmwareArchive.payload(zip,isZIP:true))
    }
    func testZIPPathRejected() throws {
        var zip = try fixture("stored.zip"); let c = centralOffset(zip); zip[30] = 0x2f; zip[c+46] = 0x2f
        expectThrows(try FirmwareArchive.payload(zip,isZIP:true))
    }
    func testZIPEncryptionRejected() throws {
        var zip = try fixture("stored.zip"); let c = centralOffset(zip); zip[6] |= 1; zip[c+8] |= 1
        expectThrows(try FirmwareArchive.payload(zip,isZIP:true))
    }
    func testZIPOversizedDeclarationRejected() throws {
        var zip = try fixture("stored.zip"); let c = centralOffset(zip)
        for i in 0..<4 { zip[c+24+i] = 0xff }
        expectThrows(try FirmwareArchive.payload(zip,isZIP:true))
    }
    func testZIPCorruptStoredPayloadRejected() throws {
        var zip = try fixture("stored.zip"); zip[37] ^= 1
        expectThrows(try FirmwareArchive.payload(zip,isZIP:true))
    }
    func testZIPCorruptDescriptorRejected() throws {
        var zip = try fixture("descriptor.zip"); let c = centralOffset(zip); zip[c-12] ^= 1
        expectThrows(try FirmwareArchive.payload(zip,isZIP:true))
    }
    func testMultipleNegotiatedBlockSizes() throws {
        let data = Data((0..<503).map { UInt8($0&255) })
        for size in [1,19,20,21,64,255,256,1024,65535] { expectEqual(try OTASimulation.run(data,blockSize:size).bytes,data.count) }
    }
}

// Standalone offline test runner; works with Command Line Tools without XCTest/Xcode.
private var failures = 0
private var assertions = 0
func recordFailure(_ message:String, file:StaticString = #filePath, line:UInt = #line) {
    failures += 1; print("FAIL \(file):\(line): \(message)")
}
func expectEqual<T:Equatable>(_ a:T,_ b:T,file:StaticString = #filePath,line:UInt = #line) {
    assertions += 1; if a != b { recordFailure("\(a) != \(b)",file:file,line:line) }
}
func expectTrue(_ a:Bool,file:StaticString = #filePath,line:UInt = #line) {
    assertions += 1; if !a { recordFailure("Expected true",file:file,line:line) }
}
func expectThrows<T>(_ a:@autoclosure () throws -> T,file:StaticString = #filePath,line:UInt = #line) {
    assertions += 1; do { _ = try a(); recordFailure("Expected an error",file:file,line:line) } catch {}
}
@main struct SelfTest {
    static func main() {
        let suite = CoreTests()
        var tests: [(String,() throws -> Void)] = [
            ("testCRCReferenceVectors",suite.testCRCReferenceVectors),
            ("testSetupWireGoldenVector",suite.testSetupWireGoldenVector),
            ("testFramerFragmentedAndCoalesced",suite.testFramerFragmentedAndCoalesced),
            ("testInvalidFrameLengths",suite.testInvalidFrameLengths),
            ("testHandshakeAndRawBlock",suite.testHandshakeAndRawBlock),
            ("testDeviceRejectsSetup",suite.testDeviceRejectsSetup),
            ("testDeviceRejectsBlockSize",suite.testDeviceRejectsBlockSize),
            ("testZeroBlockSizeRejected",suite.testZeroBlockSizeRejected),
            ("testWrongOpcodeDoesNotAdvance",suite.testWrongOpcodeDoesNotAdvance),
            ("testTruncatedACKRejected",suite.testTruncatedACKRejected),
            ("testDeclaredLengthMismatchRejected",suite.testDeclaredLengthMismatchRejected),
            ("testProgressRequiresAcknowledgement",suite.testProgressRequiresAcknowledgement),
            ("testEarlyACKRejected",suite.testEarlyACKRejected),
            ("testStaleACKWhileSendingIgnored",suite.testStaleACKWhileSendingIgnored),
            ("testACKBeyondSentRangeRejected",suite.testACKBeyondSentRangeRejected),
            ("testHugeACKRejected",suite.testHugeACKRejected),
            ("testRegressingACKRejected",suite.testRegressingACKRejected),
            ("testPartialACKRejectedWithoutSkipping",suite.testPartialACKRejectedWithoutSkipping),
            ("testNonAdvancingACKNeverReplaysData",suite.testNonAdvancingACKNeverReplaysData),
            ("testDelayedBoundaryACKDoesNotResendOrSkip",suite.testDelayedBoundaryACKDoesNotResendOrSkip),
            ("testRecorded93600DuplicateACK",suite.testRecorded93600DuplicateACK),
            ("testRecorded94020RemainsRejected",suite.testRecorded94020RemainsRejected),
            ("testFullFirmware400ByteBlocksWithDuplicateACKs",suite.testFullFirmware400ByteBlocksWithDuplicateACKs),
            ("testReceiverTimerRequestsReplayAfterSecondNotification",suite.testReceiverTimerRequestsReplayAfterSecondNotification),
            ("testReplayBoundedToTwoPerOffset",suite.testReplayBoundedToTwoPerOffset),
            ("testOldBoundaryCannotRequestReplayOfNewBlock",suite.testOldBoundaryCannotRequestReplayOfNewBlock),
            ("testLateProgressCancelsScheduledReplay",suite.testLateProgressCancelsScheduledReplay),
            ("testTimerCannotRequestReplayWhileStillSending",suite.testTimerCannotRequestReplayWhileStillSending),
            ("testFullFirmwareWithReceiverTimeoutAndReplay",suite.testFullFirmwareWithReceiverTimeoutAndReplay),
            ("testDataErrorRejected",suite.testDataErrorRejected),
            ("testEarlyDoneRejected",suite.testEarlyDoneRejected),
            ("testFinishOnlyAfterWholeImageAndDelay",suite.testFinishOnlyAfterWholeImageAndDelay),
            ("testZeroStatusAtEOFAlsoFinishes",suite.testZeroStatusAtEOFAlsoFinishes),
            ("testFinishRejectionIsNotSuccess",suite.testFinishRejectionIsNotSuccess),
            ("testTimeoutNeverRetriesOrCompletes",suite.testTimeoutNeverRetriesOrCompletes),
            ("testDisconnectCannotBecomeSuccess",suite.testDisconnectCannotBecomeSuccess),
            ("testRepeatedStartDoesNotResetSession",suite.testRepeatedStartDoesNotResetSession),
            ("testSyntheticImageAndCatalog",suite.testSyntheticImageAndCatalog),
            ("testZIPMatchesBinary",suite.testZIPMatchesBinary),
            ("testCorruptZIPCRCRejected",suite.testCorruptZIPCRCRejected),
            ("testTruncatedZIPRejected",suite.testTruncatedZIPRejected),
            ("testOversizedArchiveRejected",suite.testOversizedArchiveRejected),
            ("testDecodedImageCannotBeFlashed",suite.testDecodedImageCannotBeFlashed),
            ("testCorruptFirmwareHeaderRejected",suite.testCorruptFirmwareHeaderRejected),
            ("testCorruptFirmwareDataRejected",suite.testCorruptFirmwareDataRejected),
            ("testFullFirmwareEndToEnd",suite.testFullFirmwareEndToEnd),
            ("testStoredZIP",suite.testStoredZIP),
            ("testZIPWithDataDescriptor",suite.testZIPWithDataDescriptor),
            ("testZIPExtraEntriesRejected",suite.testZIPExtraEntriesRejected),
            ("testZIPPathRejected",suite.testZIPPathRejected),
            ("testZIPEncryptionRejected",suite.testZIPEncryptionRejected),
            ("testZIPOversizedDeclarationRejected",suite.testZIPOversizedDeclarationRejected),
            ("testZIPCorruptStoredPayloadRejected",suite.testZIPCorruptStoredPayloadRejected),
            ("testZIPCorruptDescriptorRejected",suite.testZIPCorruptDescriptorRejected),
            ("testMultipleNegotiatedBlockSizes",suite.testMultipleNegotiatedBlockSizes)
        ]
        if let path = ProcessInfo.processInfo.environment["X5S_STOCK_503"] {
            tests.append(("testDS4Patch", {
                let stock = try FirmwareImage(contentsOf: URL(fileURLWithPath: path))
                let original = stock.bytes
                let patched = try stock.restoringDS4()
                expectEqual(stock.bytes, original)
                expectEqual(patched.sha256, "135ba8f25befbbd29fea24c6a30fe9524fe45e6fcf111797f20f6c712ac66afd")
                expectTrue(!patched.canRestoreDS4)
                expectThrows(try patched.restoringDS4())
                let result = try OTASimulation.run(patched.bytes, blockSize: 400)
                expectEqual(result.bytes, original.count)
            }))
        }
        for (name,test) in tests {
            let before = failures
            do { try test() } catch { recordFailure("\(name): \(error)") }
            print("\(before == failures ? "PASS" : "FAIL") \(name)")
        }
        print("{\"tests\":\(tests.count),\"assertions\":\(assertions),\"failures\":\(failures),\"bluetooth_access\":false}")
        exit(failures == 0 ? 0 : 1)
    }
}
