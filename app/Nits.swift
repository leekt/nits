// Nits menu-bar app. Drives the `nits` CLI (bundled next to this binary, or on PATH).
// Build: ./build-app.sh
import ServiceManagement
import SwiftUI

let cli: String = {
    let here = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().path
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let candidates = ["\(here)/../Resources/nits", "\(home)/.cargo/bin/nits", "/opt/homebrew/bin/nits", "/usr/local/bin/nits"]
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? candidates[0]
}()

// ponytail: one serial queue so the slow DDC bus never sees two commands at once.
let ddc = DispatchQueue(label: "ddc")

@discardableResult
func run(_ args: [String]) -> String? {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: cli)
    p.arguments = args
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    guard (try? p.run()) != nil else { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
}

// "[0] DELL U2725QE: 15 / 100" -> (15, 100)
func get(_ display: Int, _ feature: String) -> (Int, Int)? {
    guard let tail = run(["-d", String(display), "get", feature])?.split(separator: ":").last else { return nil }
    let n = tail.split(separator: "/").compactMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    return n.count == 2 ? (n[0], n[1]) : nil
}

final class Monitor: ObservableObject {
    @Published var value: [String: Int] = [:]
    @Published var max: [String: Int] = [:]
    @Published var displays: [(index: Int, name: String)] = []
    @Published var selected = 0

    static let features = ["brightness", "contrast", "sharpness", "red", "green", "blue", "preset", "mode",
                           "autobright", "input", "language", "firmware", "refresh"]

    init() { load() }

    func load() {
        let wanted = selected
        ddc.async {
            // "[1] LG HDR 4K" -> (1, "LG HDR 4K")
            let displays = (run(["list"]) ?? "").split(separator: "\n").compactMap { line -> (index: Int, name: String)? in
                guard let close = line.firstIndex(of: "]"), let i = Int(line.dropFirst().prefix(upTo: close)) else { return nil }
                return (i, String(line[line.index(close, offsetBy: 2)...]))
            }
            // Keep the chosen monitor if it's still connected, else fall back to the first one.
            let sel = displays.contains { $0.index == wanted } ? wanted : displays.first?.index ?? 0
            var v: [String: Int] = [:], m: [String: Int] = [:]
            for f in Self.features { if let (x, mx) = get(sel, f) { v[f] = x; m[f] = mx } }
            v["input"] = v["input"].map { $0 & 0xFF } // Dell mirrors the code in both bytes (0x1919)
            DispatchQueue.main.async {
                self.displays = displays; self.selected = sel; self.value = v; self.max = m
            }
        }
    }

    func select(_ display: Int) {
        selected = display
        value = [:]
        load()
    }

    func set(_ feature: String, _ v: Int, reload: Bool = false) {
        value[feature] = v
        let d = String(selected)
        ddc.async { run(["-d", d, "set", feature, String(v)]) }
        if reload { load() }
    }
}

struct Panel: View {
    @StateObject private var m = Monitor()
    @State private var atLogin = SMAppService.mainApp.status == .enabled

    func slider(_ title: String, _ f: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("\(title)  \(m.value[f].map(String.init) ?? "–")").font(.caption)
            // Write only on release: monitors choke on a flood of DDC writes.
            Slider(value: Binding(get: { Double(m.value[f] ?? 0) }, set: { m.value[f] = Int($0) }),
                   in: 0...Double(Swift.max(m.max[f] ?? 100, 1))) { editing in
                if !editing, let v = m.value[f] { m.set(f, v) }
            }
        }
    }

    func picker(_ title: String, _ f: String, _ options: [(String, Int)]) -> some View {
        let known = options.contains { $0.1 == m.value[f] }
        return Picker(title, selection: Binding(get: { known ? m.value[f]! : -1 }, set: { m.set(f, $0) })) {
            if !known { Text("–").tag(-1) } // DDC reads are flaky on some Macs: show unknown, don't guess
            ForEach(options.indices, id: \.self) { Text(options[$0].0).tag(options[$0].1) }
        }
    }

    func confirm(_ text: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = text
        a.addButton(withTitle: "Reset")
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    var info: String {
        let hz = m.value["refresh"].map { String(format: "%.2f Hz", Double($0) / 100) } ?? "–"
        let fw = m.value["firmware"].map { String(format: "0x%04X", $0) } ?? "–"
        return "Refresh \(hz) · Firmware \(fw)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if m.displays.count > 1 {
                Picker("Monitor", selection: Binding(get: { m.selected }, set: { m.select($0) })) {
                    ForEach(m.displays, id: \.index) { Text($0.name).tag($0.index) }
                }
            } else {
                Text(m.displays.first?.name ?? "No monitor found").font(.headline)
            }

            slider("Brightness", "brightness")
            slider("Contrast", "contrast")
            slider("Sharpness", "sharpness")
            picker("Auto brightness", "autobright", [("Off", 1), ("On", 2)])
            picker("Preset mode", "mode", [("Standard", 0), ("Movie", 3), ("Game", 5)])

            Divider()
            picker("Color", "preset", [("sRGB", 1), ("5000K", 4), ("6500K", 5), ("7500K", 6),
                                       ("9300K", 8), ("10000K", 9), ("User 1", 11), ("User 2", 12)])
            slider("Red", "red")
            slider("Green", "green")
            slider("Blue", "blue")

            Divider()
            picker("Input", "input", [("USB-C", 0x19), ("DisplayPort", 0x0F), ("HDMI", 0x11)])
            picker("Menu language", "language", [("English", 2), ("French", 3), ("German", 4), ("Japanese", 6),
                                                 ("Russian", 9), ("Spanish", 10), ("Chinese", 13), ("Portuguese", 14)])
            HStack {
                Text("Power").font(.caption)
                Button("Standby") { m.set("power", 4) }
                Button("Off") { m.set("power", 5) }
            }
            HStack {
                Text("Reset").font(.caption)
                Button("Picture") { m.set("reset-picture", 1, reload: true) }
                Button("Color") { m.set("reset-color", 1, reload: true) }
                Button("Factory…") {
                    if confirm("Reset the monitor to factory settings?") { m.set("reset", 1, reload: true) }
                }
            }

            Divider()
            Text(info).font(.caption2).foregroundStyle(.secondary)
            Toggle("Launch at login", isOn: $atLogin).onChange(of: atLogin) { _, on in
                do { try on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
                catch { atLogin = SMAppService.mainApp.status == .enabled }
            }
            HStack {
                Button("Refresh") { m.load() }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding()
        .frame(width: 280)
    }
}

@main
struct NitsApp: App {
    var body: some Scene {
        MenuBarExtra("Nits", systemImage: "sun.max") { Panel() }.menuBarExtraStyle(.window)
    }
}
