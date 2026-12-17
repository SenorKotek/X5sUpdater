import Foundation
import X5sCore
// This executable deliberately has no CoreBluetooth dependency.
let args = Array(CommandLine.arguments.dropFirst())
guard args.count == 1 || args.count == 3 && args[1] == "--block-size" else {
    fputs("Usage: x5s-check FILE.bin|FILE.zip [--block-size N]\nOffline validation and OTA simulation only. No Bluetooth, no flashing.\n",stderr); exit(2)
}
do {
    let image = try FirmwareImage(contentsOf:URL(fileURLWithPath:args[0]))
    let blockSize: Int
    if args.count == 3 { guard let value = Int(args[2]) else { throw UpdateError("Invalid block size") }; blockSize = value } else { blockSize = 1024 }
    let result = try OTASimulation.run(image.bytes,blockSize:blockSize)
    let object: [String:Any] = ["sha256":image.sha256,"title":image.title,"bytes":image.bytes.count,"headers":image.checkedHeaders,"payload_crcs":image.checkedPayloads,"crc16":String(format:"%04x",image.crc16),"simulation_blocks":result.blocks,"simulation_packets":result.packets,"passed":true,"bluetooth_access":false]
    let data = try JSONSerialization.data(withJSONObject:object,options:[.prettyPrinted,.sortedKeys]); print(String(decoding:data,as:UTF8.self))
} catch { fputs("\(error.localizedDescription)\n",stderr); exit(1) }
