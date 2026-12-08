// DJI Mic Buttons: menu bar app around the dji-mic-buttons helper.
// One place to see the mic status, pick the dictation app, fix setup steps and start at login.
// The helper binary sits next to this app's executable; the app runs it, restarts it and reads its log.
import AppKit
import ApplicationServices
import IOBluetooth
import ServiceManagement
import SwiftUI

// Keys Link can hold, with the SF Symbol a Mac keyboard prints on them.
let holdKeys: [(id: String, symbol: String)] = [("fn", "globe"), ("control", "control"), ("option", "option"), ("command", "command")]
let enterKeys: [(id: String, symbol: String)] = [("shift", "shift"), ("control", "control"), ("option", "option"), ("command", "command")]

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
    @Published var key: String { didSet { d.set(key, forKey: "key"); restart() } }
    @Published var powerIsEnter: Bool { didSet { d.set(powerIsEnter, forKey: "power"); restart() } }
    @Published var enterWith: String { didSet { d.set(enterWith, forKey: "enterWith"); restart() } }
    var loginItem: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set { try? newValue ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister(); objectWillChange.send() }
    }
    private var helper: Process?, quitting = false, restarting = false

    init() {
        key = d.string(forKey: "key") ?? "option"
        powerIsEnter = d.object(forKey: "power") as? Bool ?? true
        enterWith = d.string(forKey: "enterWith") ?? "none"
        refresh(); start()
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in Task { @MainActor in self.refresh() } }
    }

    // After a phone used the mic, the mic only reconnects to the phone; the Mac has to call it itself.
    func connectMic() {
        (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice])?.first { $0.name?.hasPrefix("DJI Mic Mini") == true }?.openConnection()
        refresh()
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
        p.arguments = ["--key", key] + (powerIsEnter ? ["--enter-with", enterWith] : ["--no-power"])
        p.standardOutput = out; p.standardError = out
        out.fileHandleForReading.readabilityHandler = { h in
            let text = String(decoding: h.availableData, as: UTF8.self)
            Task { @MainActor in text.split(separator: "\n").forEach { self.handle(String($0)) } }
        }
        p.terminationHandler = { _ in
            Task { @MainActor in
                self.helper = nil; self.streaming = false
                // A settings change restarts at once; a crash waits so it cannot spin.
                DispatchQueue.main.asyncAfter(deadline: .now() + (self.restarting ? 0.2 : 5)) { self.restarting = false; self.start() }
            }
        }
        do { try p.run(); helper = p } catch { handle("cannot start helper: \(error)") }
    }

    func restart() { restarting = true; helper?.terminate() }  // the termination handler starts it again with the new settings
    func quit() { quitting = true; helper?.terminate(); NSApp.terminate(nil) }

    func handle(_ line: String) {
        if line.contains(" status ") { return }
        if line.contains("button stream on") { streaming = true }
        if line.contains("button stream off") || line.contains("reconnecting") { streaming = false }
        if line.contains("-> built-in mic ->") { builtInMic = true }
        if line.contains("built-in mic off") { builtInMic = false }
        lines = Array((lines + [line]).suffix(6))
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

// Looks like a key on a Mac keyboard; the selected one is lit.
struct KeyCap: View {
    let symbol: String, name: String, selected: Bool
    var label: String? = nil
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            // Same layout as a Mac keyboard: symbol top right, name bottom left; the fn key swaps them.
            VStack(spacing: 0) {
                HStack { Spacer(); if name == "fn" { Text("fn").font(.system(size: 11)) } else { Image(systemName: symbol).font(.system(size: 12)) } }
                Spacer(minLength: 0)
                HStack { if name == "fn" { Image(systemName: symbol).font(.system(size: 12)) } else { Text(name).font(.system(size: 10)).lineLimit(1).fixedSize() }; Spacer(minLength: 0) }
            }
            .padding(6).frame(maxWidth: .infinity, minHeight: 50, maxHeight: 50)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.accentColor : Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.25), radius: 0.5, y: 1))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.primary.opacity(selected ? 0 : 0.12)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label ?? name).accessibilityAddTraits(selected ? .isSelected : [])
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

            // Setup only shows what is still missing; once all is done it disappears.
            if !(m.micConnected && m.blackHole && m.trusted) {
                Section(title: "Setup") {
                    if !m.micConnected {
                        Row(ok: false, title: "DJI Mic Mini", detail: m.micPaired ? "Not connected. Out of the case? Then the phone may still hold it." : "Pair it in System Settings › Bluetooth") {
                            if !m.micPaired { Button("Open") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings")!) } }
                            else { Button("Connect") { m.connectMic() } }
                        }
                    }
                    if !m.blackHole {
                        Row(ok: false, title: "BlackHole 2ch", detail: "Virtual mic that carries the DJI audio to your apps") { Button("Install") { m.installBlackHole() } }
                    }
                    if !m.trusted {
                        Row(ok: false, title: "Accessibility", detail: "Needed to press the dictation key") { Button("Allow") { m.openAccessibility() } }
                    }
                }
            }

            Section(title: "Link holds this key") {
                HStack(spacing: 8) {
                    ForEach(holdKeys, id: \.id) { k in KeyCap(symbol: k.symbol, name: k.id, selected: m.key == k.id) { m.key = k.id } }
                }
                Text("Use the key your dictation app listens to (Hex: option, Wispr Flow and FluidVoice: fn). Set its microphone to \"System Default\" or \"BlackHole 2ch\" and turn its sounds off.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            Section(title: "Power button") {
                SwitchRow(title: "Press Enter", isOn: $m.powerIsEnter)
                if m.powerIsEnter {
                    // Tap a key to send it with Enter (Cmd+Enter to queue, Shift+Enter for a new line); tap it again for plain Enter.
                    HStack(spacing: 8) {
                        ForEach(enterKeys, id: \.id) { k in
                            KeyCap(symbol: k.symbol, name: k.id, selected: m.enterWith == k.id, label: "Enter with \(k.id)") { m.enterWith = m.enterWith == k.id ? "none" : k.id }
                        }
                    }
                    Text(m.enterWith == "none" ? "Sends plain Enter. Tap a key to add it, e.g. command for Cmd+Enter."
                         : "Sends \(m.enterWith)+Enter. Tap it again for plain Enter.")
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2, reservesSpace: true).fixedSize(horizontal: false, vertical: true)
                }
            }

            SwitchRow(title: "Open at login", isOn: Binding(get: { m.loginItem }, set: { m.loginItem = $0 }))

            // A plain title only reacts on its chevron on macOS; a button makes the word clickable too.
            DisclosureGroup(isExpanded: $showLog) {
                Text(m.lines.joined(separator: "\n")).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } label: { Button("Log") { showLog.toggle() }.buttonStyle(.plain) }.font(.caption)

            HStack {
                Text("LINK: dictation on/off · POWER: " + (!m.powerIsEnter ? "off" : m.enterWith == "none" ? "Enter" : "\(m.enterWith)+Enter")).font(.caption2).foregroundStyle(.secondary)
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
