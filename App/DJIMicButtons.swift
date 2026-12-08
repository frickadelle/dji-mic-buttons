// DJI Mic Buttons: menu bar app around the dji-mic-buttons helper.
// One place to see the mic status, pick the dictation app, fix setup steps and start at login.
// The helper binary sits next to this app's executable; the app runs it, restarts it and reads its log.
import AppKit
import ApplicationServices
import IOBluetooth
import ServiceManagement
import SwiftUI

struct DictationApp: Identifiable {
    let name: String, bundleID: String
    let key: String?  // hold-to-talk key the app uses by default; nil = records whole meetings, no key
    var id: String { bundleID }
    var url: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) }
}

let knownApps = [
    DictationApp(name: "Hex", bundleID: "anomaly.hex", key: "option"),
    DictationApp(name: "Wispr Flow", bundleID: "com.electron.wispr-flow", key: "fn"),
    DictationApp(name: "FluidVoice", bundleID: "com.FluidApp.app", key: "fn"),
    DictationApp(name: "superwhisper", bundleID: "com.superduper.superwhisper", key: "option"),
    DictationApp(name: "Granola", bundleID: "com.granola.app", key: nil),
]

@MainActor final class Model: ObservableObject {
    @Published var streaming = false
    @Published var builtInMic = false
    @Published var micConnected = false
    @Published var micPaired = false
    @Published var blackHole = false
    @Published var trusted = false
    @Published var lines: [String] = []
    // Settings live in UserDefaults; a change restarts the helper with the new arguments.
    let d = UserDefaults.standard
    @Published var appID: String { didSet { d.set(appID, forKey: "app"); applyApp(); restart() } }
    @Published var key: String { didSet { d.set(key, forKey: "key"); restart() } }
    @Published var powerIsEnter: Bool { didSet { d.set(powerIsEnter, forKey: "power"); restart() } }
    var loginItem: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set { try? newValue ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister(); objectWillChange.send() }
    }
    private var helper: Process?, quitting = false

    init() {
        appID = d.string(forKey: "app") ?? "anomaly.hex"
        key = d.string(forKey: "key") ?? "option"
        powerIsEnter = d.object(forKey: "power") as? Bool ?? true
        refresh(); start()
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in Task { @MainActor in self.refresh() } }
    }

    func refresh() {
        blackHole = FileManager.default.fileExists(atPath: "/Library/Audio/Plug-Ins/HAL/BlackHole2ch.driver")
        trusted = AXIsProcessTrusted()
        let mic = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice])?.first { $0.name?.hasPrefix("DJI Mic Mini") == true }
        micPaired = mic != nil; micConnected = mic?.isConnected() == true
    }

    func start() {
        guard !quitting, helper == nil else { return }
        let p = Process(), out = Pipe()
        p.executableURL = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("dji-mic-buttons")
        p.arguments = ["--key", key] + (powerIsEnter ? [] : ["--no-power"])
        p.standardOutput = out; p.standardError = out
        out.fileHandleForReading.readabilityHandler = { h in
            let text = String(decoding: h.availableData, as: UTF8.self)
            Task { @MainActor in text.split(separator: "\n").forEach { self.handle(String($0)) } }
        }
        p.terminationHandler = { _ in
            Task { @MainActor in
                self.helper = nil; self.streaming = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.start() }  // keep it alive
            }
        }
        do { try p.run(); helper = p } catch { handle("cannot start helper: \(error)") }
    }

    func restart() { helper?.terminate() }  // the termination handler starts it again with the new settings
    func quit() { quitting = true; helper?.terminate(); NSApp.terminate(nil) }

    func handle(_ line: String) {
        if line.contains(" status ") { return }
        if line.contains("button stream on") { streaming = true }
        if line.contains("button stream off") || line.contains("reconnecting") { streaming = false }
        if line.contains("-> built-in mic ->") { builtInMic = true }
        if line.contains("built-in mic off") { builtInMic = false }
        lines = Array((lines + [line]).suffix(6))
    }

    // Hex can be configured from its CLI; other apps get a hint in the window.
    func applyApp() {
        if let k = knownApps.first(where: { $0.id == appID })?.key { key = k }
        guard appID == "anomaly.hex", FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/hex") else { return }
        for a in [["microphone", "BlackHole 2ch"], ["sound_effects", "false"]] {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/hex"); p.arguments = ["settings", "set"] + a
            try? p.run(); p.waitUntilExit()
        }
    }

    func installBlackHole() {
        let cmd = "brew install --cask blackhole-2ch && sudo killall coreaudiod"
        if FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/brew") {
            NSAppleScript(source: "tell application \"Terminal\" to do script \"\(cmd)\"\ntell application \"Terminal\" to activate")?.executeAndReturnError(nil)
        } else {
            NSWorkspace.shared.open(URL(string: "https://existential.audio/blackhole/")!)
        }
    }

    func openAccessibility() {
        // Registers the app in the list; macOS shows its own prompt only once, so also open the pane.
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

struct Row<Trailing: View>: View {
    let ok: Bool, title: String, detail: String
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(ok ? .green : .orange)
                .accessibilityLabel(ok ? "Ready" : "Needs setup")
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            trailing
        }
    }
}

struct SwitchRow: View {
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        HStack { Text(title); Spacer(); Toggle(title, isOn: $isOn).labelsHidden().toggleStyle(.switch).controlSize(.small) }
    }
}

struct Section<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) { content }
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
        }
    }
}

struct Panel: View {
    @ObservedObject var m: Model
    @State private var showLog = false
    var installed: [DictationApp] { knownApps.filter { $0.url != nil } }
    var current: DictationApp? { knownApps.first { $0.id == m.appID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: m.streaming ? "mic.fill" : "mic.slash").font(.title2).foregroundStyle(m.streaming ? .green : .secondary)
                VStack(alignment: .leading) {
                    Text("DJI Mic Buttons").font(.headline)
                    Text(m.streaming ? "Buttons live · audio from the DJI" : m.builtInMic ? "DJI busy · audio from the Mac mic" : "Waiting for the DJI stream")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Section(title: "Setup") {
                Group {
                    Row(ok: m.micConnected, title: "DJI Mic Mini", detail: m.micConnected ? "Connected over Bluetooth" : m.micPaired ? "Paired, not connected: take it out of the case" : "Pair it in System Settings › Bluetooth") {
                        if !m.micPaired { Button("Open") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!) } }
                    }
                    Row(ok: m.blackHole, title: "BlackHole 2ch", detail: "Virtual mic that carries the DJI audio to your apps") {
                        if !m.blackHole { Button("Install") { m.installBlackHole() } }
                    }
                    Row(ok: m.trusted, title: "Accessibility", detail: "Needed to press the dictation key") {
                        if !m.trusted { Button("Allow") { m.openAccessibility() } }
                    }
                }
            }

            Section(title: "Dictation app") {
                Group {
                    if installed.isEmpty { Text("No known dictation app found.").font(.caption) }
                    ForEach(installed) { a in
                        Button { m.appID = a.id } label: {
                            HStack {
                                Image(systemName: m.appID == a.id ? "largecircle.fill.circle" : "circle")
                                Image(nsImage: NSWorkspace.shared.icon(forFile: a.url!.path)).resizable().frame(width: 18, height: 18)
                                Text(a.name)
                                Spacer()
                                Text(a.key.map { "hold \($0)" } ?? "meetings").font(.caption).foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    Text(current?.id == "anomaly.hex" ? "Hex is set to BlackHole 2ch with sounds off."
                         : "In \(current?.name ?? "the app"): microphone → \"System Default\" or \"BlackHole 2ch\", sounds off.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Link holds").font(.caption).foregroundStyle(.secondary)
                        Picker("Link holds", selection: $m.key) {
                            ForEach(["option", "fn", "control", "command"], id: \.self) { Text($0).tag($0) }
                        }.pickerStyle(.segmented).labelsHidden()
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                SwitchRow(title: "Power button = Enter", isOn: $m.powerIsEnter)
                SwitchRow(title: "Open at login", isOn: Binding(get: { m.loginItem }, set: { m.loginItem = $0 }))
            }

            // A plain title only reacts on its chevron on macOS; a button makes the word clickable too.
            DisclosureGroup(isExpanded: $showLog) {
                Text(m.lines.joined(separator: "\n")).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: { Button("Log") { showLog.toggle() }.buttonStyle(.plain) }.font(.caption)

            HStack {
                Text("LINK: dictation on/off · POWER: Enter").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Quit") { m.quit() }
            }
        }
        .padding(14).frame(width: 340)
    }
}

@main struct DJIMicButtonsApp: App {
    @StateObject private var m = Model()
    var body: some Scene {
        // A normal window too: opens at launch and when the app is opened again, because a full menu bar
        // (or the notch) can hide the menu bar icon.
        Window("DJI Mic Buttons", id: "main") { Panel(m: m) }.windowResizability(.contentSize)
        MenuBarExtra { Panel(m: m) } label: { Image(systemName: m.streaming ? "mic.fill" : m.builtInMic ? "mic.badge.xmark" : "mic.slash") }
            .menuBarExtraStyle(.window)
    }
}
