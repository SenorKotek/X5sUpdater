import Foundation
import CoreBluetooth
import AppKit
import UniformTypeIdentifiers
import X5sCore

struct ControllerChoice: Identifiable { let id: UUID; let name: String; let rssi: Int }
@MainActor
final class BluetoothController: NSObject, ObservableObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    @Published var devices: [ControllerChoice] = []
    @Published var selection: UUID?
    @Published var status = "Connect your X5s to check its firmware version."
    @Published var scanning = false
    @Published var connected = false
    @Published var connecting = false
    @Published var ready = false
    @Published var busy = false
    @Published var checking = false
    @Published var simulating = false
    @Published var progress = 0.0
    @Published var accepted = 0
    @Published private(set) var image: FirmwareImage?
    @Published private(set) var stock503: FirmwareImage?
    var ds4Enabled: Bool { stock503 != nil && image?.canRestoreDS4 == false }

    func setDS4Enabled(_ enabled: Bool) {
        guard !isActive, let stock503 else { return }
        accepted = 0
        progress = 0
        simulationText = nil
        do {
            let target = enabled ? try stock503.restoringDS4() : stock503
            image = target
            log("Selected \(target.title), SHA-256 \(target.sha256).")
        } catch {
            image = nil
            self.stock503 = nil
            status = error.localizedDescription
            log("PATCH ERROR: \(status)")
        }
    }

    @Published var fileName = "No file selected"
    @Published var firmware = "—"
    @Published var manufacturer = "—"
    @Published var deviceName = "—"
    @Published var phase = "Idle"
    @Published var logText = ""
    @Published var simulationText: String?
    var isActive: Bool { busy || simulating || checking || connecting }
    var canUpdate: Bool { ready && image != nil && !isActive }
    private var central: CBCentralManager?
    private var peers: [UUID:CBPeripheral] = [:]
    private var peripheral: CBPeripheral?
    private var control: CBCharacteristic?, upload: CBCharacteristic?
    private var session: OTASession?
    private var framer = ResponseFramer()
    private var scanWhenPowered = false
    private var timer: Task<Void,Never>?, deadlineToken = UUID()
    private var finishTask: Task<Void,Never>?
    private var retryTask: Task<Void,Never>?
    private let store = LogStore()
    private var queue: [(Data,CBCharacteristic)] = []
    private var queueFinished: (() -> Void)?
    private var pumping = false, pumpGeneration = UUID()
    private var activity: NSObjectProtocol?
    func log(_ message: String) { store.append(message); logText = store.text }
    private func setDeadline(_ seconds: TimeInterval, _ handler: @escaping () -> Void) {
        timer?.cancel(); let token = UUID(); deadlineToken = token
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds:UInt64(seconds*1_000_000_000))
            guard !Task.isCancelled, let self, self.deadlineToken == token else { return }; handler()
        }
    }
    private func clearDeadline() { timer?.cancel(); timer = nil; deadlineToken = UUID() }
    private func ensureCentral() { if central == nil { central = CBCentralManager(delegate:self,queue:.main) } }
    func scan() {
        guard !isActive, !connected else { return }
        scanWhenPowered = true; ensureCentral()
        if central?.state == .poweredOn { beginScan() }
    }
    private func beginScan() {
        guard let central, !scanning else { return }
        scanWhenPowered = false; devices = []; peers = [:]; selection = nil; scanning = true
        status = "Looking for nearby X5s controllers…"; phase = "Scanning"; log("Scanning for GamePad05 and GameSir-X5s.")
        for p in central.retrieveConnectedPeripherals(withServices:[CBUUID(string:KaiZhi.service)]) where Self.isX5sName(p.name ?? "") {
            peers[p.identifier] = p
            devices.append(ControllerChoice(id:p.identifier,name:p.name ?? "GamePad05",rssi:0))
            if devices.count == 1 { selection = p.identifier }
            log("Found an existing Bluetooth connection to \(p.name ?? "GamePad05").")
        }
        central.scanForPeripherals(withServices:nil,options:[CBCentralManagerScanOptionAllowDuplicatesKey:false])
        setDeadline(8) { [weak self] in
            guard let self else { return }; self.central?.stopScan(); self.scanning = false
            self.status = self.devices.isEmpty ? "No X5s found. Put the controller in Bluetooth pairing mode and scan again." : "Select your controller and click Connect."
            self.phase = "Idle"
        }
    }
    static func isX5sName(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        return n == "gamepad05" || n == "gamesir-x5s" || n == "gamepad05(1)"
    }
    func connect() {
        guard !isActive, !connected, let id = selection, let p = peers[id], Self.isX5sName(p.name ?? devices.first(where:{$0.id==id})?.name ?? "") else { return }
        connecting = true
        central?.stopScan(); scanning = false; clearDeadline(); phase = "Connecting"; status = "Connecting to the controller…"
        peripheral = p; p.delegate = self; deviceName = p.name ?? "GamePad05"; firmware = "—"; manufacturer = "—"
        control = nil; upload = nil; framer = ResponseFramer(); ready = false
        central?.connect(p,options:nil); log("Connecting to \(deviceName), UUID \(p.identifier).")
        setDeadline(15) { [weak self] in self?.connectionError("Could not connect and read the device information within 15 seconds.") }
    }
    func disconnect() {
        guard !busy else { return }
        central?.stopScan(); scanning = false; scanWhenPowered = false
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        connecting = false; connected = false; ready = false; clearDeadline(); status = "Controller disconnected."; phase = "Idle"
    }
    private func connectionError(_ message: String) {
        log(message); status = message; phase = "Connection failed"; ready = false; connected = false; connecting = false
        clearDeadline(); if let p = peripheral { central?.cancelPeripheralConnection(p) }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn { if scanWhenPowered { beginScan() }; return }
        let text: String
        switch central.state {
        case .unauthorized: text = "Allow X5s Updater to use Bluetooth in System Settings → Privacy & Security → Bluetooth."
        case .poweredOff: text = "Turn on Bluetooth on your Mac."
        case .unsupported: text = "Bluetooth LE is unavailable on this Mac."
        case .resetting: text = "Bluetooth is restarting."
        default: text = "Waiting for Bluetooth to become available."
        }
        scanning = false; ready = false
        if busy { failTransfer(text) } else { status = text }
    }
    func centralManager(_ central:CBCentralManager,didDiscover p:CBPeripheral,advertisementData:[String:Any],rssi:NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
        guard Self.isX5sName(name) else { return }
        peers[p.identifier] = p
        if !devices.contains(where:{$0.id==p.identifier}) { devices.append(ControllerChoice(id:p.identifier,name:name,rssi:rssi.intValue)); log("Found \(name), RSSI \(rssi) dBm.") }
        if devices.count == 1 { selection = p.identifier }
    }
    func centralManager(_ central:CBCentralManager,didConnect p:CBPeripheral) {
        guard p === peripheral else { return }
        connected = true; status = "Checking Bluetooth services and device information…"; phase = "Checking device"
        p.discoverServices([CBUUID(string:KaiZhi.service),CBUUID(string:"180A")])
    }
    func centralManager(_ central:CBCentralManager,didFailToConnect p:CBPeripheral,error:Error?) { guard p === peripheral else { return }; connectionError("Could not connect. \(error?.localizedDescription ?? "Unknown error.")") }
    func centralManager(_ central:CBCentralManager,didDisconnectPeripheral p:CBPeripheral,error:Error?) {
        guard p === peripheral else { return }
        connecting = false; connected = false; ready = false; control = nil; upload = nil
        if busy { failTransfer("Connection lost during the update. The controller did not confirm completion. \(error?.localizedDescription ?? "")") }
        else {
            clearDeadline()
            if session?.stage == .completed { phase = "Update complete"; status = "The controller disconnected after confirming the update. Check that it starts, responds to Home+B and pairs over Bluetooth."; log(status) }
            else if session?.stage == .failed { log("The controller disconnected after the error.") }
            else { phase = "Disconnected"; status = "Controller disconnected."; log(status) }
        }
    }
    func peripheral(_ p:CBPeripheral,didDiscoverServices error:Error?) {
        guard p === peripheral else { return }
        if let error { connectionError(error.localizedDescription); return }
        guard let services = p.services, services.contains(where:{$0.uuid == CBUUID(string:KaiZhi.service)}), services.contains(where:{$0.uuid == CBUUID(string:"180A")}) else { connectionError("The controller is missing a required service for OTA updates or device information."); return }
        for service in services {
            p.discoverCharacteristics(service.uuid == CBUUID(string:KaiZhi.service) ? [CBUUID(string:KaiZhi.control),CBUUID(string:KaiZhi.data)] : [CBUUID(string:"2A26"),CBUUID(string:"2A29")],for:service)
        }
    }
    func peripheral(_ p:CBPeripheral,didDiscoverCharacteristicsFor service:CBService,error:Error?) {
        guard p === peripheral else { return }
        if let error { connectionError(error.localizedDescription); return }
        for c in service.characteristics ?? [] {
            if service.uuid == CBUUID(string:KaiZhi.service) {
                if c.uuid == CBUUID(string:KaiZhi.control), c.properties.contains(.writeWithoutResponse), c.properties.contains(.notify) { control = c; p.setNotifyValue(true,for:c) }
                if c.uuid == CBUUID(string:KaiZhi.data), c.properties.contains(.writeWithoutResponse) { upload = c }
            } else if c.properties.contains(.read) { p.readValue(for:c) }
        }
        if service.uuid == CBUUID(string:KaiZhi.service), (control == nil || upload == nil) { connectionError("The OTA channels do not support the required Bluetooth operations."); return }
        updateReadiness()
    }
    func peripheral(_ p:CBPeripheral,didUpdateNotificationStateFor c:CBCharacteristic,error:Error?) {
        guard p === peripheral else { return }
        if let error { if busy { failTransfer(error.localizedDescription) } else { connectionError(error.localizedDescription) }; return }
        if busy && c.uuid == CBUUID(string:KaiZhi.control) && !c.isNotifying { failTransfer("The controller stopped sending OTA notifications before confirming the update."); return }
        updateReadiness()
    }
    private func updateReadiness() {
        guard connected, !busy, let p = peripheral, let c = control, c.isNotifying, upload != nil,
              manufacturer != "—", firmware != "—" else { return }
        guard manufacturer.caseInsensitiveCompare("GameSir") == .orderedSame else { connectionError("The device did not identify GameSir as its manufacturer."); return }
        guard p.maximumWriteValueLength(for:.withoutResponse) >= 20 else { connectionError("The Bluetooth connection requires a packet size of at least 20 bytes."); return }
        ready = true; connecting = false; clearDeadline(); phase = "Ready to update"
        status = "X5s connected. Current firmware version \(firmware)."
        log("Device checks passed. FF11 notifications enabled, FF12 available, manufacturer \(manufacturer), firmware \(firmware).")
    }
    func peripheral(_ p:CBPeripheral,didUpdateValueFor c:CBCharacteristic,error:Error?) {
        guard p === peripheral else { return }
        if let error { if busy { failTransfer(error.localizedDescription) } else { connectionError(error.localizedDescription) }; return }
        guard let value = c.value else { return }
        if c.uuid == CBUUID(string:"2A26") || c.uuid == CBUUID(string:"2A29") {
            guard let text = String(data:value,encoding:.utf8)?.trimmingCharacters(in:.controlCharacters.union(.whitespacesAndNewlines)), !text.isEmpty else { connectionError("The controller returned invalid device information."); return }
            if c.uuid == CBUUID(string:"2A26") { firmware = text } else { manufacturer = text }
            updateReadiness(); return
        }
        guard c.uuid == CBUUID(string:KaiZhi.control), busy, let session else { return }
        log("FF11 ← \(value.hex)")
        do {
            for frame in try framer.append(value) {
                let before = session.stage; let actions = session.receive(frame)
                if session.stage != before { clearDeadline() }
                apply(actions)
            }
        } catch { failTransfer(error.localizedDescription) }
    }
    func peripheralIsReady(toSendWriteWithoutResponse p:CBPeripheral) { if p === peripheral { pump() } }
    private func enqueue(_ packets:[Data],characteristic:CBCharacteristic,done:@escaping ()->Void) {
        guard queue.isEmpty, queueFinished == nil else { failTransfer("Internal error. Two transfer blocks overlap."); return }
        queue = packets.map { ($0,characteristic) }; queueFinished = done
        setDeadline(KaiZhi.timeout) { [weak self] in self?.failTransfer("The Bluetooth queue did not clear within 3 seconds. Transfer stopped.") }
        pump()
    }
    private func pump() {
        guard !pumping, busy, let p = peripheral else { return }
        guard !queue.isEmpty else {
            if let done = queueFinished { queueFinished = nil; clearDeadline(); done() }; return
        }
        guard p.canSendWriteWithoutResponse else { return }
        pumping = true; let generation = pumpGeneration
        setDeadline(KaiZhi.timeout) { [weak self] in self?.failTransfer("The Bluetooth transfer stalled for 3 seconds.") }
        let packet = queue.removeFirst(); p.writeValue(packet.0,for:packet.1,type:.withoutResponse)
        if queue.isEmpty {
            pumping = false
            if let done = queueFinished { queueFinished = nil; clearDeadline(); done() }
            return
        }
        // Keep short raw packets spaced instead of filling CoreBluetooth's queue.
        // CoreBluetooth backpressure is checked again before every write.
        DispatchQueue.main.asyncAfter(deadline:.now()+KaiZhi.packetSpacing) { [weak self] in
            guard let self, self.pumpGeneration == generation else { return }; self.pumping = false; self.pump()
        }
    }
    private func apply(_ actions:[OTAAction]) {
        for action in actions {
            switch action {
            case .log(let text): log(text)
            case .control(let data):
                guard let control else { failTransfer("The control channel is unavailable."); return }
                phase = data[1] == 0x50 ? "Starting update" : data[1] == 0x51 ? "Negotiating block size" : "Finishing update"
                log("FF11 → \(data.hex)")
                enqueue([data],characteristic:control) { [weak self] in
                    self?.setDeadline(KaiZhi.timeout) { [weak self] in guard let self, let session = self.session else { return }; self.apply(session.timeout()) }
                }
            case .block(let data,let offset):
                guard let upload else { failTransfer("The data channel is unavailable."); return }
                phase = "Transferring firmware"; log("FF12 → block \(offset)..<\(offset+data.count), \(data.count) bytes.")
                let slices = stride(from:0,to:data.count,by:20).map { data.subdata(in:$0..<min($0+20,data.count)) }
                enqueue(slices,characteristic:upload) { [weak self] in
                    guard let self else { return }; self.session?.sentBlock()
                    self.setDeadline(KaiZhi.timeout) { [weak self] in guard let self, let session = self.session else { return }; self.apply(session.timeout()) }
                }
            case .progress(let count):
                retryTask?.cancel(); retryTask = nil
                accepted = count; progress = Double(count)/Double(image?.bytes.count ?? 1)
            case .delayRetry:
                clearDeadline(); phase = "Retrying block"; retryTask?.cancel()
                retryTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds:UInt64(KaiZhi.retrySettleDelay*1_000_000_000))
                    guard !Task.isCancelled, let self, self.busy, let session = self.session else { return }
                    self.apply(session.retryDelayElapsed())
                }
            case .delayFinish:
                clearDeadline(); phase = "Finishing update"; finishTask?.cancel()
                finishTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds:100_000_000)
                    guard !Task.isCancelled, let self, let session = self.session else { return }; self.apply(session.finishDelayElapsed())
                }
            case .complete:
                cleanupTransfer(); phase = "Update confirmed"; ready = false
                status = "The controller confirmed the update. After it restarts, check Home+B and Bluetooth pairing."
                log(status)
            case .failure(let message):
                cleanupTransfer(); ready = false; phase = "Update interrupted"; status = message; log("ERROR: \(message)")
            }
        }
    }
    private func cleanupTransfer() {
        clearDeadline(); finishTask?.cancel(); finishTask = nil; retryTask?.cancel(); retryTask = nil; busy = false
        queue = []; queueFinished = nil; pumpGeneration = UUID(); pumping = false
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
    }
    private func failTransfer(_ message:String) { guard let session, busy else { return }; apply(session.fail(message)) }
    func confirmUpdate() {
        guard canUpdate, let image else { return }
        let alert = NSAlert(); alert.messageText = "Update the firmware on your X5s?"
        alert.informativeText = "\(image.title)\n\(image.bytes.count.formatted()) bytes\n\nThis will replace the controller’s firmware. Compatibility with modified images and recovery after a failed update have not been verified. Keep the controller powered on and close to your Mac during the transfer."
        alert.alertStyle = .warning; alert.addButton(withTitle:"Start Update"); alert.addButton(withTitle:"Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        startUpdate()
    }
    private func startUpdate() {
        guard canUpdate, let image, connected, control?.isNotifying == true else { return }
        session = OTASession(); framer = ResponseFramer(); accepted = 0; progress = 0; busy = true; ready = false
        activity = ProcessInfo.processInfo.beginActivity(options:[.userInitiated,.idleSystemSleepDisabled],reason:"Updating GameSir X5s firmware")
        log("Source \(fileName), target \(image.title), SHA-256 \(image.sha256), device \(deviceName), firmware \(firmware).")
        apply(session!.start(image.bytes))
    }
    func chooseFile() {
        guard !isActive else { return }
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.zip, UTType(filenameExtension:"bin") ?? .data]; panel.allowsMultipleSelection = false
        panel.message = "Choose an X5s firmware file (.bin) or a ZIP containing ota.bin."
        if panel.runModal() == .OK, let url = panel.url { load(url) }
    }
    private func load(_ url:URL) {
        guard !isActive else { return }
        checking = true; stock503 = nil; image = nil; accepted = 0; progress = 0; fileName = url.lastPathComponent; simulationText = nil
        log("Checking \(fileName).")
        Task { [weak self] in
            let result = await Task.detached { Result { try FirmwareImage(contentsOf:url) } }.value
            guard let self else { return }; self.checking = false
            switch result {
            case .success(let value):
                self.stock503 = value.canRestoreDS4 ? value : nil
                self.image = value; self.log("Verified \(value.title), \(value.bytes.count) bytes, \(value.checkedHeaders) headers, \(value.checkedPayloads) data checksums, SHA-256 \(value.sha256).")
            case .failure(let error): self.status = error.localizedDescription; self.log("FILE ERROR: \(error.localizedDescription)")
            }
        }
    }
    func simulate() {
        guard !isActive, let image else { return }; simulating = true; simulationText = "Simulating the firmware transfer…"
        Task { [weak self] in
            let result = await Task.detached { Result { try OTASimulation.run(image.bytes) } }.value
            guard let self else { return }; self.simulating = false
            switch result {
            case .success(let r): self.simulationText = "Simulation passed. Transferred \(r.bytes.formatted()) bytes in \(r.blocks) blocks without Bluetooth."; self.log(self.simulationText!); for line in r.transcript { self.log("SIMULATION: \(line)") }
            case .failure(let error): self.simulationText = error.localizedDescription; self.log("SIMULATION ERROR: \(error.localizedDescription)")
            }
        }
    }
    func exportLog() {
        let panel = NSSavePanel(); panel.nameFieldStringValue = "X5sUpdater-session.log"; panel.allowedContentTypes = [.plainText]
        if panel.runModal() == .OK, let url = panel.url { do { try store.text.write(to:url,atomically:true,encoding:.utf8) } catch { status = error.localizedDescription } }
    }
    func revealLog() { if let url = store.url { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
}
