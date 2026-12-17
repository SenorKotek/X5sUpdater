import SwiftUI
import AppKit
import X5sCore

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    weak var controller: BluetoothController?
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        guard controller?.busy == true else { return .terminateNow }
        let alert = NSAlert(); alert.messageText = "Firmware Update in Progress"
        alert.informativeText = "Closing the app would interrupt the transfer. Wait for the update to finish."
        alert.addButton(withTitle:"Continue Update"); alert.runModal(); return .terminateCancel
    }
    func windowShouldClose(_ sender:NSWindow) -> Bool {
        guard controller?.busy == true else { return true }
        _ = applicationShouldTerminate(NSApplication.shared); return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool { true }
}
@main struct X5sUpdaterApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var controller = BluetoothController()
    var body: some Scene {
        WindowGroup("X5s Updater") {
            ContentView(model:controller).onAppear {
                delegate.controller = controller
                DispatchQueue.main.async { NSApp.windows.first(where: { $0.title == "X5s Updater" })?.delegate = delegate }
            }
                .frame(minWidth:850,minHeight:720)
        }.defaultSize(width:1000,height:850)
        .commands { CommandGroup(replacing:.newItem) {} }
    }
}
struct ContentView: View {
    @ObservedObject var model: BluetoothController
    private let ink = Color(red:0.83,green:0.94,blue:0.4)
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            HStack(alignment:.top) {
                VStack(alignment:.leading,spacing:7) {
                    Text("X5s / UPDATER").font(.system(size:13,weight:.semibold,design:.monospaced)).tracking(3).foregroundStyle(ink)
                    Text("GameSir X5s · Bluetooth OTA · Experimental").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Label(model.phase,systemImage:model.busy ? "arrow.up.circle.fill" : model.ready ? "checkmark.circle.fill" : "circle.dotted")
                    .font(.system(size:12,weight:.medium)).padding(10).background(.white.opacity(0.06),in:Capsule())
            }
            HStack(alignment:.top,spacing:16) {
                card("01", "Controller") {
                    HStack {
                        Button(model.scanning ? "Scanning…" : "Find X5s") { model.scan() }
                            .disabled(model.isActive || model.scanning || model.connected)
                        Spacer()
                        if model.connected { Button("Disconnect") { model.disconnect() }.disabled(model.isActive) }
                    }
                    Picker("Device",selection:$model.selection) {
                        Text("Select an X5s").tag(Optional<UUID>.none)
                        ForEach(model.devices) { device in Text("\(device.name) · \(device.rssi) dBm").tag(Optional(device.id)) }
                    }.labelsHidden().disabled(model.connected || model.isActive)
                    HStack {
                        Button("Connect") { model.connect() }.disabled(model.selection == nil || model.connected || model.isActive)
                        Spacer()
                        if model.ready {
                            Text("Device checks passed").font(.caption).foregroundStyle(ink)
                        }
                    }
                    Divider().padding(.vertical,3)
                    HStack { fact("Manufacturer",model.manufacturer); Spacer(); fact("Firmware Version",model.firmware) }
                }
                card("02", "Firmware") {
                    Button("Choose File…") { model.chooseFile() }.disabled(model.isActive)
                    Text(model.fileName).font(.system(size:12,design:.monospaced)).lineLimit(1).truncationMode(.middle)
                    if model.stock503 != nil {
                        Toggle("Restore DualShock 4 Support", isOn: Binding(
                            get: { model.ds4Enabled },
                            set: { model.setDS4Enabled($0) }
                        ))
                        .toggleStyle(.checkbox)
                        .disabled(model.isActive)
                    }
                    if let image = model.image {
                        Text(image.title).font(.system(size:13,weight:.medium)).foregroundStyle(ink)
                        Text("\(image.bytes.count.formatted()) bytes · \(image.checkedHeaders) headers verified").font(.caption).foregroundStyle(.secondary)
                        Text("SHA-256 \(image.sha256)").font(.system(size:10,design:.monospaced)).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2)
                    } else {
                        Text(model.checking ? "Verifying the file and its checksums…" : "Choose a BIN file or a ZIP containing ota.bin.")
                            .font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity,minHeight:60,alignment:.leading)
                    }
                }
            }
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Text("03").font(.system(size:12,design:.monospaced)).foregroundStyle(ink)
                    Text("Transfer").font(.headline); Spacer()
                    if let image = model.image { Text("\(model.accepted.formatted()) / \(image.bytes.count.formatted()) bytes confirmed").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                }
                ProgressView(value:model.progress).tint(ink)
                Text(model.status).font(.system(size:13)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                HStack {
                    Button { model.simulate() } label: { Label(model.simulating ? "Simulating…" : "Simulate Update",systemImage:"testtube.2") }
                        .disabled(model.image == nil || model.isActive)
                    Spacer()
                    Button { model.confirmUpdate() } label: { Label("Start Update",systemImage:"arrow.up.circle.fill").padding(.horizontal,6) }
                        .buttonStyle(.borderedProminent).tint(ink).foregroundStyle(model.canUpdate ? Color.black : Color.secondary).disabled(!model.canUpdate)
                }
                if let text = model.simulationText { Text(text).font(.caption).foregroundStyle(ink) }
                Text("The update starts after you click Start Update and confirm.")
                    .font(.system(size:11)).foregroundStyle(.secondary)
            }.padding(18).background(.white.opacity(0.035),in:RoundedRectangle(cornerRadius:15))
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    Text("Log").font(.headline); Spacer()
                    Button("Show in Finder") { model.revealLog() }.disabled(model.logText.isEmpty)
                    Button("Save a Copy…") { model.exportLog() }.disabled(model.logText.isEmpty)
                }
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(model.logText.isEmpty ? "File checks and controller responses will appear here." : model.logText)
                            .font(.system(size:11,design:.monospaced)).foregroundStyle(.secondary)
                            .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading).padding(12)
                        Color.clear.frame(height:1).id("tail")
                    }.background(.black.opacity(0.22),in:RoundedRectangle(cornerRadius:10))
                        .onChange(of:model.logText) { _ in proxy.scrollTo("tail",anchor:.bottom) }
                }.frame(minHeight:105,maxHeight:.infinity)
            }
        }.padding(25).background(Color(red:0.075,green:0.085,blue:0.095)).preferredColorScheme(.dark)
    }
    private func fact(_ title:String,_ value:String) -> some View {
        VStack(alignment:.leading,spacing:5) { Text(title).font(.caption).foregroundStyle(.secondary); Text(value).font(.system(size:13,weight:.medium)) }
    }
    private func card<Content:View>(_ number:String,_ title:String,@ViewBuilder content:()->Content) -> some View {
        VStack(alignment:.leading,spacing:12) {
            HStack { Text(number).font(.system(size:12,design:.monospaced)).foregroundStyle(ink); Text(title).font(.headline) }
            content()
        }.frame(maxWidth:.infinity,minHeight:190,alignment:.topLeading).padding(18).background(.white.opacity(0.035),in:RoundedRectangle(cornerRadius:15))
    }
}
