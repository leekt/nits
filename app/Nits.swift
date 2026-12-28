// Nits: control your monitor over DDC/CI. No arguments: menu-bar app. With arguments: CLI (see `usage`).
// Build: ./build-app.sh
import IOKit
import ServiceManagement
import SwiftUI

// MARK: DDC/CI

// ponytail: Apple Silicon only. These IOKit calls are private, so they're looked up by name; Intel needs IOI2CRequest.
private func sym<T>(_ name: String) -> T {
    unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), name), to: T.self) // -2 = RTLD_DEFAULT
}
private typealias I2C = @convention(c) (CFTypeRef, UInt32, UInt32, UnsafeMutableRawPointer, UInt32) -> IOReturn
private let avCreate: @convention(c) (CFAllocator?, io_service_t) -> Unmanaged<CFTypeRef>? = sym("IOAVServiceCreateWithService")
private let avWrite: I2C = sym("IOAVServiceWriteI2C")
private let avRead: I2C = sym("IOAVServiceReadI2C")

/// A DDC/CI request as it goes on the wire after the 0x51 sub-address: length, payload, checksum.
func frame(_ payload: [UInt8]) -> [UInt8] {
    let p = [0x80 | UInt8(payload.count)] + payload
    return p + [p.reduce(0x6E ^ 0x51, ^)]
}

struct Display {
    let index: Int
    let name: String
    let av: CFTypeRef

    /// External monitors, in IO registry order. A monitor's name sits on its framebuffer node, which comes
    /// before its DCPAVServiceProxy (the I2C port) in the registry walk.
    static func all() -> [Display] {
        var it: io_iterator_t = 0
        guard IORegistryCreateIterator(kIOMainPortDefault, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &it)
            == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [Display] = [], name = "Monitor"
        while case let e = IOIteratorNext(it), e != 0 {
            defer { IOObjectRelease(e) }
            func prop(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(e, key as CFString, nil, 0)?.takeRetainedValue()
            }
            if let product = (prop("DisplayAttributes") as? [String: Any])?["ProductAttributes"] as? [String: Any],
               let n = product["ProductName"] as? String { name = n }
            var cls = [CChar](repeating: 0, count: 128)
            IOObjectGetClass(e, &cls)
            if String(cString: cls) == "DCPAVServiceProxy", prop("Location") as? String == "External",
               let av = avCreate(nil, e)?.takeRetainedValue() {
                out.append(Display(index: out.count, name: name, av: av))
            }
        }
        return out
    }

    /// One DDC/CI exchange. Returns the reply's payload (up to `reply` bytes, checksum verified), [] if no
    /// reply is wanted, nil on failure. Retries, because the bus drops and garbles packets.
    func ddc(_ payload: [UInt8], reply: Int = 0) -> [UInt8]? {
        var packet = frame(payload)
        for _ in 0..<5 {
            usleep(50_000) // monitors need a pause between commands
            guard avWrite(av, 0x37, 0x51, &packet, UInt32(packet.count)) == KERN_SUCCESS else { continue }
            if reply == 0 { return [] }
            usleep(50_000)
            var r = [UInt8](repeating: 0, count: reply + 3) // source address, length, payload, checksum
            guard avRead(av, 0x37, 0, &r, UInt32(r.count)) == KERN_SUCCESS else { continue }
            let n = Int(r[1] & 0x7F)
            // n == 0 is the monitor's "not ready" null message: ask again.
            if r[1] & 0x80 != 0, 1...reply ~= n, r[..<(n + 2)].reduce(0x50, ^) == r[n + 2] { return Array(r[2..<(n + 2)]) }
        }
        return nil
    }

    func get(_ code: UInt8) -> (value: Int, max: Int)? {
        guard let r = ddc([0x01, code], reply: 8), r.count == 8, r[0] == 0x02, r[1] == 0, r[2] == code else { return nil }
        return (Int(r[6]) << 8 | Int(r[7]), Int(r[4]) << 8 | Int(r[5]))
    }

    @discardableResult
    func set(_ code: UInt8, _ value: Int) -> Bool {
        ddc([0x03, code, UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]) != nil
    }

    /// The capabilities string, which the monitor hands out 32 bytes at a time.
    func capabilities() -> String? {
        var out: [UInt8] = []
        while true {
            let hi = UInt8(out.count >> 8), lo = UInt8(out.count & 0xFF)
            guard let r = ddc([0xF3, hi, lo], reply: 35), r.count >= 3, r[0] == 0xE3, r[1] == hi, r[2] == lo else { return nil }
            if r.count == 3 { break }
            out += r[3...]
        }
        return String(decoding: out.prefix { $0 != 0 }, as: UTF8.self)
    }
}

let features: [(name: String, code: UInt8)] = [
    ("brightness", 0x10), ("contrast", 0x12), ("input", 0x60), ("sharpness", 0x87),
    ("red", 0x16), ("green", 0x18), ("blue", 0x1A), ("preset", 0x14), ("mode", 0xDC),
    ("autobright", 0x66), ("language", 0xCC), ("power", 0xD6), ("firmware", 0xC9), ("refresh", 0xAE),
    ("reset", 0x04), ("reset-picture", 0x05), ("reset-color", 0x08),
]
// ponytail: U2725QE input codes, from its capabilities string (`nits caps`, vcp 60).
let inputs = ["tb": 0x19, "usbc": 0x19, "dp": 0x0F, "hdmi": 0x11]

func num(_ s: String) -> Int? { s.hasPrefix("0x") ? Int(s.dropFirst(2), radix: 16) : Int(s) }

func feature(_ s: String) -> UInt8? {
    features.first { $0.name == s }?.code ?? num(s).flatMap { UInt8(exactly: $0) }
}

func value(_ code: UInt8, _ s: String) -> Int? {
    (code == 0x60 ? inputs[s] : nil) ?? num(s).flatMap { 0...0xFFFF ~= $0 ? $0 : nil }
}

// MARK: CLI

let usage = """
    usage: nits [-d n] status | list | caps | get <feature> | set <feature> <value>
           nits login on|off      start the menu-bar app at login
    features: \(features.map(\.name).joined(separator: " ")), or a VCP code like 0x87
    """

/// Runs one CLI command. Returns an error message, or nil on success.
func cli(_ args: [String]) -> String? {
    var args = args, only: Int?
    if args.first == "-d" {
        guard args.count > 1, let n = Int(args[1]) else { return "bad -d index" }
        only = n
        args.removeFirst(2)
    }
    switch (args.first, args.count) {
    case ("selftest", 1):
        precondition(frame([0x01, 0x10]) == [0x82, 0x01, 0x10, 0xAC]) // the DDC/CI spec's "get brightness" packet
        precondition(feature("brightness") == 0x10 && feature("0xd6") == 0xD6)
        precondition(feature("nope") == nil && feature("0x1ff") == nil)
        precondition(value(0x60, "usbc") == 0x19 && value(0x10, "40") == 40)
        precondition(value(0x10, "usbc") == nil && value(0x10, "-1") == nil)
        print("ok")
        return nil
    case ("login", 2) where args[1] == "on" || args[1] == "off":
        do { try args[1] == "on" ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister() }
        catch { return "login \(args[1]): \(error.localizedDescription)" }
        return nil
    case ("status", 1), ("list", 1), ("caps", 1), ("get", 2), ("set", 3): break
    default: return usage
    }

    let displays = Display.all().filter { only == nil || $0.index == only }
    if displays.isEmpty {
        return only.map { "no monitor \($0) (see `nits list`)" }
            ?? "no DDC/CI monitors found (is DDC/CI enabled in the monitor's on-screen menu?)"
    }
    for d in displays {
        let tag = "[\(d.index)] \(d.name)"
        switch args[0] {
        case "status":
            print(tag)
            for f in features.prefix(3) {
                let label = "    " + f.name.padding(toLength: 11, withPad: " ", startingAt: 0)
                // ponytail: Dell mirrors the input code in both bytes (0x1919), so show the low byte.
                switch d.get(f.code) {
                case let v? where f.code == 0x60: print(label + String(format: "0x%02X", v.value & 0xFF))
                case let v?: print(label + "\(v.value) / \(v.max)")
                case nil: print(label + "error: no reply")
                }
            }
        case "list": print(tag)
        case "caps":
            guard let c = d.capabilities() else { return "\(tag): no reply" }
            print("\(tag)\n\(c)")
        case "get":
            guard let code = feature(args[1]) else { return "unknown feature '\(args[1])'\n\(usage)" }
            guard let v = d.get(code) else { return "\(tag): no reply" }
            print("\(tag): \(v.value) / \(v.max)")
        default: // set
            guard let code = feature(args[1]) else { return "unknown feature '\(args[1])'\n\(usage)" }
            guard let v = value(code, args[2]) else { return "bad value '\(args[2])'" }
            guard d.set(code, v) else { return "\(tag): write failed" }
        }
    }
    return nil
}

// MARK: Menu-bar app

// ponytail: one serial queue so the slow DDC bus never sees two commands at once.
let bus = DispatchQueue(label: "ddc")

final class Monitor: ObservableObject {
    @Published var value: [String: Int] = [:]
    @Published var max: [String: Int] = [:]
    @Published var displays: [Display] = []
    @Published var selected = 0

    static let shown = ["brightness", "contrast", "sharpness", "red", "green", "blue", "preset", "mode",
                        "autobright", "input", "language", "firmware", "refresh"]

    init() { load() }

    func load() {
        let wanted = selected
        bus.async {
            let displays = Display.all()
            // Keep the chosen monitor if it's still connected, else fall back to the first one.
            let d = displays.first { $0.index == wanted } ?? displays.first
            var v: [String: Int] = [:], m: [String: Int] = [:]
            if let d {
                for f in Self.shown { if let code = feature(f), let r = d.get(code) { v[f] = r.value; m[f] = r.max } }
            }
            v["input"] = v["input"].map { $0 & 0xFF } // Dell mirrors the code in both bytes (0x1919)
            DispatchQueue.main.async {
                self.displays = displays; self.selected = d?.index ?? 0; self.value = v; self.max = m
            }
        }
    }

    func select(_ display: Int) {
        selected = display
        value = [:]
        load()
    }

    func set(_ f: String, _ v: Int, reload: Bool = false) {
        value[f] = v
        if let d = displays.first(where: { $0.index == selected }), let code = feature(f) {
            bus.async { d.set(code, v) }
        }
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
            if !known { Text("–").tag(-1) } // DDC reads can fail: show unknown, don't guess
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

struct NitsApp: App {
    var body: some Scene {
        MenuBarExtra("Nits", systemImage: "sun.max") { Panel() }.menuBarExtraStyle(.window)
    }
}

@main
enum Main {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.isEmpty { return NitsApp.main() }
        if let error = cli(args) {
            FileHandle.standardError.write(Data("nits: \(error)\n".utf8))
            exit(1)
        }
    }
}
