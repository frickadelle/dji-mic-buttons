// dji-mic-buttons: use the buttons of a DJI Mic Mini (paired to the Mac over Bluetooth) to
// control push-to-talk dictation apps such as Hex.
//
//   LINK  press -> hold the dictation key (--key option|fn|control|command), press again -> release it
//   POWER short press -> Enter (only when not dictating)
//
// How: idle or recording, the mic sends a DJI frame stream on RFCOMM channel 12 (SPP). Each
// 125-byte record carries one status byte and one LC3 audio frame (48 kHz, 5 ms, 111 bytes).
// 22 status bytes form a status message: byte 12 = 01 on a link press, byte 11 bit 7 on a power
// press (format and CRC: github.com/jtc268/dji-mic-mini-action-button; audio layout:
// github.com/w1ne/stereo-bridge). We decode the audio and play it into a virtual input
// (BlackHole 2ch) that the dictation app records from. The Mac never opens the mic as a Bluetooth
// headset (SCO); that would stop the stream and with it the buttons.
//
// Usage: dji-mic-buttons [--key option] [--no-power] [--enter-with command|shift|option|control] [--device "BlackHole 2ch"] [--gain 20] [--hex] [--mic AA-BB-..] [--dry] [--selftest FILE]
//   --hex   no virtual device: record between two link presses, `hex transcribe`, paste.
import AVFoundation
import AppKit
import IOBluetooth

let args = CommandLine.arguments
func arg(_ k: String) -> String? { args.firstIndex(of: k).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
let dry = args.contains("--dry")
let hexMode = args.contains("--hex")
let outputDevice = hexMode ? nil : (arg("--device") ?? "BlackHole 2ch")
let gainDB = Float(arg("--gain") ?? "20") ?? 20  // the stream is ~20 dB quieter than the headset mic
let sppChannel: BluetoothRFCOMMChannelID = 12
let maxDictationSeconds = 600.0

let clock = DateFormatter(); clock.dateFormat = "HH:mm:ss.SSS"
func log(_ s: String) { print("\(clock.string(from: Date())) \(s)"); fflush(stdout) }

// MARK: stream parser (pure, self-tested)

func crc8(_ b: ArraySlice<UInt8>) -> UInt8 {
    var c: UInt8 = 0x77
    for x in b { c ^= x; for _ in 0..<8 { c = c & 1 != 0 ? (c >> 1) ^ 0x8c : c >> 1 } }
    return c
}

final class StreamParser {
    private var buf = [UInt8](), status = [UInt8]()
    // A retry or a stream of broken packets cannot carry a LINK release.
    private(set) var lastStatus = Date.distantPast
    func buttonsLost(at now: Date) -> Bool { now.timeIntervalSince(lastStatus) > 3 }
    var onMessage: ([UInt8]) -> Void = { _ in }
    var onAudio: (UInt8, ArraySlice<UInt8>) -> Void = { _, _ in }  // sequence, one 111-byte LC3 frame
    func feed(_ data: [UInt8]) {
        buf += data
        var i = 0
        while buf.count - i >= 4 {
            guard buf[i] == 0xaa else { i += 1; continue }
            let h = Int(buf[i + 1]) << 8 | Int(buf[i + 2])
            let frames = (h >> 10) & 15, len = frames * 125 + (h & 1023)
            guard h >> 14 == 0, frames <= 8 else { i += 1; continue }
            guard buf.count - i >= 4 + len else { break }
            guard buf[i + 3 + len] == 0xa5 else { i += 1; continue }
            for f in 0..<frames {
                let s = i + 3 + f * 125
                if buf[s + 6] == 0x55 && buf[s + 10] == 0x10 { status(buf[s + 11]); onAudio(buf[s + 12], buf[s + 13..<s + 124]) }
            }
            i += 4 + len
        }
        buf.removeFirst(i)
    }
    private func status(_ b: UInt8) {
        status.append(b); if status.count > 22 { status.removeFirst() }
        guard status.count == 22, status[0] == 0x55, status[1] & 0x7f == 22, status[7] == 1, status[8] == 0x77,
              crc8(status[10...]) == status[9] else { return }
        lastStatus = Date()
        onMessage(status); status.removeAll()
    }
}

if let i = args.firstIndex(of: "--selftest") {
    let d = [UInt8](try! Data(contentsOf: URL(fileURLWithPath: args[i + 1])))
    let p = StreamParser(); var n = 0, frames = 0
    p.onMessage = { m in n += 1; precondition(m[12] == 0) }
    p.onAudio = { _, f in frames += 1; precondition(f.count == 111) }
    for c in stride(from: 0, to: d.count, by: 997) { p.feed(Array(d[c..<min(c + 997, d.count)])) }  // odd chunking on purpose
    precondition(n == 73 && frames == 1610, "expected 73 messages / 1610 frames, got \(n) / \(frames)")
    // A valid transport frame without button status must not postpone release.
    let last = p.lastStatus
    precondition(last != .distantPast && !p.buttonsLost(at: last.addingTimeInterval(3)))
    p.feed([0xaa, 0, 0, 0xa5])
    precondition(p.lastStatus == last && p.buttonsLost(at: last.addingTimeInterval(3.01)))
    print("selftest ok: \(n) messages, \(frames) audio frames"); exit(0)
}

// MARK: keys

var holding = false, bridge: Bridge?  // declared before use: top-level globals initialize in source order
// The hold-to-talk key: Hex uses Option, Wispr Flow and FluidVoice use Fn by default.
// Flags include the device-dependent bit for the right-hand key, as a real keyboard sends.
let holdKeys: [String: (CGKeyCode, UInt64)] = [
    "option": (61, CGEventFlags.maskAlternate.rawValue | 0x40),
    "fn": (63, CGEventFlags.maskSecondaryFn.rawValue),
    "control": (62, CGEventFlags.maskControl.rawValue | 0x2000),
    "command": (54, CGEventFlags.maskCommand.rawValue | 0x10),
]
let holdKeyName = arg("--key") ?? "option", powerIsEnter = !args.contains("--no-power")
let holdKey: (CGKeyCode, UInt64) = holdKeys[holdKeyName] ?? { print("--key must be one of: \(holdKeys.keys.sorted().joined(separator: ", "))"); exit(2) }()
// --enter-with adds a modifier to the Power Enter, e.g. command for Cmd+Enter (send or queue in some apps).
let enterMods: [String: CGEventFlags] = ["none": [], "command": .maskCommand, "shift": .maskShift, "option": .maskAlternate, "control": .maskControl]
let enterWith = arg("--enter-with") ?? "none"
let enterFlags: CGEventFlags = enterMods[enterWith] ?? { print("--enter-with must be one of: \(enterMods.keys.sorted().joined(separator: ", "))"); exit(2) }()
func setHoldKey(_ down: Bool) {
    guard !dry else { return }
    let e = CGEvent(keyboardEventSource: nil, virtualKey: holdKey.0, keyDown: down)!
    e.type = .flagsChanged
    e.flags = down ? CGEventFlags(rawValue: holdKey.1) : []
    e.post(tap: .cghidEventTap)
}
func tap(_ key: CGKeyCode, _ flags: CGEventFlags = []) {
    guard !dry else { return }
    for down in [true, false] { let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)!; e.flags = flags; e.post(tap: .cghidEventTap) }
}
for sig in [SIGINT, SIGTERM, SIGHUP] { signal(sig) { _ in if holding { setHoldKey(false) }; exit(0) } }  // never leave the key held

// MARK: audio devices

func devices() -> [AudioDeviceID] {
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size)
    var ids = [AudioDeviceID](repeating: 0, count: Int(size) / 4)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &ids)
    return ids
}
func name(_ id: AudioDeviceID) -> String? {
    var a = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var n: Unmanaged<CFString>?; var s = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    return AudioObjectGetPropertyData(id, &a, 0, nil, &s, &n) == noErr ? n?.takeRetainedValue() as String? : nil
}
func uInt32(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32 {
    var a = AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    var v: UInt32 = 0, s = UInt32(4); AudioObjectGetPropertyData(id, &a, 0, nil, &s, &v); return v
}
func builtIn(_ scope: AudioObjectPropertyScope) -> AudioDeviceID? {
    devices().first { id in
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var s: UInt32 = 0; AudioObjectGetPropertyDataSize(id, &a, 0, nil, &s)
        return s > 0 && uInt32(id, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeBuiltIn
    }
}
func builtInSpeaker() -> AudioDeviceID? { builtIn(kAudioObjectPropertyScopeOutput) }

// Any sound played to the DJI (e.g. a dictation app's start chime) opens SCO and kills the stream, and
// macOS makes the DJI the default output again on every reconnect. Keep both outputs on the speakers.
func keepOutputOffMic() {
    for sel in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice] {
        let cur = uInt32(AudioObjectID(kAudioObjectSystemObject), sel)
        guard name(cur)?.hasPrefix("DJI") == true, var id = builtInSpeaker() else { continue }
        var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, 4, &id)
        log("output was the DJI -> moved to the built-in speakers")
    }
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    let cur = uInt32(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultInputDevice)
    guard name(cur)?.hasPrefix("DJI") == true, let v = outputDevice, var id = devices().first(where: { name($0) == v }) else { return }
    AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, 4, &id)
    log("default input was the DJI -> moved to \(v)")
}

// MARK: audio: LC3 frames -> PCM -> virtual input

final class Bridge {
    let dec: lc3_decoder_t, gain: Float
    var lastSeq: UInt8?, pcm = [Float](repeating: 0, count: 240)
    var ring = [Float](repeating: 0, count: 48000), r = 0, w = 0, lock = NSLock()  // r, w only grow
    var engine: AVAudioEngine?, recording = false, rec = [Float]()
    init(gainDB: Float) {
        gain = pow(10, gainDB / 20)
        dec = lc3_setup_decoder(5000, 48000, 48000, UnsafeMutableRawPointer.allocate(byteCount: Int(lc3_decoder_size(5000, 48000)), alignment: 16))
    }
    func push(_ seq: UInt8, _ frame: ArraySlice<UInt8>) {
        if let l = lastSeq {
            if seq == l { return }
            if seq &- l > 1, seq &- l < 20 { for _ in 1..<Int(seq &- l) { decode(nil) } }  // conceal lost frames
        }
        lastSeq = seq; decode(frame)
    }
    private func decode(_ f: ArraySlice<UInt8>?) {
        if let f { _ = f.withContiguousStorageIfAvailable { lc3_decode(dec, $0.baseAddress, 111, LC3_PCM_FORMAT_FLOAT, &pcm, 1) } }
        else { _ = lc3_decode(dec, nil, 0, LC3_PCM_FORMAT_FLOAT, &pcm, 1) }
        for i in 0..<240 { pcm[i] = tanh(pcm[i] * gain) }  // soft clip after the gain
        pcm.withUnsafeBufferPointer { write($0) }
    }
    func write(_ samples: UnsafeBufferPointer<Float>) {
        if recording { rec += samples }
        lock.lock(); defer { lock.unlock() }
        for x in samples { ring[w % ring.count] = x; w += 1 }
        if w - r > 9600 { r = w - 2400 }  // keep latency under 200 ms after a stall
    }
    // Without the DJI stream, the virtual input would be silent. While a dictation key is held,
    // feed it from the built-in mic instead, so the app's microphone setting never has to change.
    var fallback: AVAudioEngine?
    func useBuiltInMic(_ on: Bool) {
        if !on { fallback?.inputNode.removeTap(onBus: 0); fallback?.stop(); if fallback != nil { log("built-in mic off") }; fallback = nil; return }
        guard fallback == nil, var id = builtIn(kAudioObjectPropertyScopeInput) else { return }
        let e = AVAudioEngine(), input = e.inputNode
        guard AudioUnitSetProperty(input.audioUnit!, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, 4) == noErr else { return }
        let inFmt = input.outputFormat(forBus: 0), outFmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        guard let conv = AVAudioConverter(from: inFmt, to: outFmt) else { return }
        input.installTap(onBus: 0, bufferSize: 1024, format: inFmt) { [unowned self] buf, _ in
            let out = AVAudioPCMBuffer(pcmFormat: outFmt, frameCapacity: AVAudioFrameCount(Double(buf.frameLength) * 48000 / inFmt.sampleRate) + 16)!
            var fed = false
            conv.convert(to: out, error: nil) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true; status.pointee = .haveData; return buf
            }
            DispatchQueue.main.async { self.write(UnsafeBufferPointer(start: out.floatChannelData![0], count: Int(out.frameLength))) }
        }
        do { try e.start(); fallback = e; log("DJI stream down -> built-in mic -> \(outputDevice ?? "recording")") }
        catch { log("built-in mic failed: \(error)") }
    }
    func start(device: String) -> Bool {
        // A new engine first opens the default output; if that is still the DJI, it opens SCO and kills the stream.
        keepOutputOffMic()
        guard let id = devices().first(where: { name($0) == device }) else { log("no audio device named \(device) (is BlackHole installed?)"); return false }
        let e = AVAudioEngine(), fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1)!
        var dev = id
        guard AudioUnitSetProperty(e.outputNode.audioUnit!, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &dev, 4) == noErr else { return false }
        let src = AVAudioSourceNode(format: fmt) { [unowned self] _, _, n, abl in
            let out = UnsafeMutableAudioBufferListPointer(abl)[0].mData!.assumingMemoryBound(to: Float.self)
            lock.lock(); defer { lock.unlock() }
            for i in 0..<Int(n) { if r < w { out[i] = ring[r % ring.count]; r += 1 } else { out[i] = 0 } }
            return noErr
        }
        e.attach(src); e.connect(src, to: e.mainMixerNode, format: fmt)
        do { try e.start() } catch { log("audio start failed: \(error)"); return false }
        engine = e; log("mic audio -> \(device)")
        // Device changes (e.g. the mic reconnecting) stop the engine; build a fresh one.
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: e, queue: .main) { [unowned self] _ in
            guard engine === e, !e.isRunning else { return }  // starting fires this too
            log("audio configuration changed -> restarting"); engine = nil
            if !start(device: device) { log("audio restart failed") }
        }
        return true
    }
}

// MARK: the mic and its stream

func findMic() -> IOBluetoothDevice? {
    if let a = arg("--mic") { return IOBluetoothDevice(addressString: a) }
    return (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice])?.first { $0.name?.hasPrefix("DJI Mic Mini") == true }
}

final class Spp: NSObject, IOBluetoothRFCOMMChannelDelegate {
    var channel: IOBluetoothRFCOMMChannel?
    var streaming = false, lastData = Date.distantPast, lastRx = Date(), lastPress = Date.distantPast, lastPower = Date.distantPast
    let parser = StreamParser()
    override init() {
        super.init()
        parser.onMessage = { [unowned self] m in
            // The mic repeats a power press every ~0.55 s for ~2 s: act on the first of a burst only.
            let powerStart = m[11] & 0x80 != 0 && Date().timeIntervalSince(lastPower) > 1.5
            if m[11] & 0x80 != 0 { lastPower = Date() }
            if powerStart {
                log("POWER press" + (holding || !powerIsEnter ? " (ignored)" : " -> \(enterWith == "none" ? "" : enterWith + "+")Enter"))
                if !holding && powerIsEnter { tap(36, enterFlags) }
            }
            if m[12] == 1, Date().timeIntervalSince(lastPress) > 0.5 {
                lastPress = Date()
                if holding { stopDictation("LINK press") } else { startDictation() }
            }
        }
    }
    func open() {
        guard channel == nil, let d = findMic(), d.isConnected() else { return }
        lastData = Date()
        var c: IOBluetoothRFCOMMChannel?
        if d.openRFCOMMChannelAsync(&c, withChannelID: sppChannel, delegate: self) == kIOReturnSuccess { channel = c }
    }
    func close() { channel?.setDelegate(nil); channel?.close(); channel = nil; streaming = false }
    func rfcommChannelData(_ c: IOBluetoothRFCOMMChannel!, data p: UnsafeMutableRawPointer!, length n: Int) {
        if !streaming { streaming = true; log("button stream on") }
        lastData = Date(); lastRx = lastData; parser.feed(Array(UnsafeRawBufferPointer(start: p, count: n)))
    }
    func rfcommChannelClosed(_ c: IOBluetoothRFCOMMChannel!) { channel = nil }
}
let spp = Spp()
let b = Bridge(gainDB: gainDB)
if let d = outputDevice, !b.start(device: d) { exit(1) }
spp.parser.onAudio = b.push
bridge = b

// MARK: dictation

// Is any app recording from the virtual input right now (hold, hands-free lock, meeting recorder, ...)?
func virtualInputInUse() -> Bool {
    guard let dev = outputDevice.flatMap({ n in devices().first { name($0) == n } }) else { return false }
    var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size)
    var procs = [AudioObjectID](repeating: 0, count: Int(size) / 4)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &a, 0, nil, &size, &procs)
    return procs.contains { p in
        guard uInt32(p, kAudioProcessPropertyIsRunningInput) != 0 else { return false }
        var da = AudioObjectPropertyAddress(mSelector: kAudioProcessPropertyDevices, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var ds: UInt32 = 0; AudioObjectGetPropertyDataSize(p, &da, 0, nil, &ds)
        var ids = [AudioDeviceID](repeating: 0, count: Int(ds) / 4); AudioObjectGetPropertyData(p, &da, 0, nil, &ds, &ids)
        return ids.contains(dev)
    }
}
func updateSource() { b.useBuiltInMic((holding || virtualInputInUse()) && !spp.streaming) }

var dictationStart = Date(), startedWithStream = false

func startDictation() {
    guard !holding else { return }
    holding = true; dictationStart = Date(); startedWithStream = spp.streaming
    if hexMode { log("LINK press -> recording"); b.rec = []; b.recording = true; return }
    log("LINK press -> hold \(holdKeyName) (dictation on)"); setHoldKey(true)
}

func stopDictation(_ why: String) {
    guard holding else { return }
    holding = false
    if hexMode {
        b.recording = false; let pcm = b.rec; b.rec = []
        log("\(why) -> transcribing \(String(format: "%.1f", Double(pcm.count) / 48000)) s"); transcribeAndPaste(pcm); return
    }
    log("\(why) -> release \(holdKeyName) (dictation off)"); setHoldKey(false)
}

// MARK: --hex: transcribe the recorded audio with Hex's CLI and paste it

func wav(_ pcm: [Float]) -> Data {
    var d = Data(); func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d += $0 } }
    func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d += $0 } }
    d += "RIFF".utf8; u32(36 + pcm.count * 2); d += "WAVEfmt ".utf8; u32(16); u16(1); u16(1); u32(48000); u32(96000); u16(2); u16(16)
    d += "data".utf8; u32(pcm.count * 2)
    for x in pcm { withUnsafeBytes(of: Int16(max(-1, min(1, x)) * 32767).littleEndian) { d += $0 } }
    return d
}

func transcribeAndPaste(_ pcm: [Float]) {
    guard pcm.count > 48000 / 2 else { log("too short, nothing to transcribe"); return }
    DispatchQueue.global().async {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dji-mic-buttons.wav")
        try? wav(pcm).write(to: url)
        let p = Process(), out = Pipe(); p.executableURL = URL(fileURLWithPath: "/opt/homebrew/bin/hex")
        p.arguments = ["transcribe", url.path]; p.standardOutput = out; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { log("hex transcribe failed: \(error)"); return }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        p.waitUntilExit(); try? FileManager.default.removeItem(at: url)
        guard p.terminationStatus == 0, !text.isEmpty else { log("no speech heard (hex exit \(p.terminationStatus))"); return }
        DispatchQueue.main.async { paste(text + " ") }
    }
}

func paste(_ text: String) {
    log("pasting \(text.count) characters")
    guard !dry else { return }
    let pb = NSPasteboard.general, old = pb.string(forType: .string)
    pb.clearContents(); pb.setString(text, forType: .string)
    tap(9, .maskCommand)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if let old { pb.clearContents(); pb.setString(old, forType: .string) } }  // give the clipboard back
}

// MARK: main loop

// Test hook: kill -USR1 simulates a link press.
signal(SIGUSR1, SIG_IGN)
let usr1 = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
usr1.setEventHandler { holding ? stopDictation("USR1") : startDictation() }; usr1.resume()

guard findMic() != nil else { log("no paired DJI Mic Mini found; pair it in System Settings > Bluetooth"); exit(1) }
log("ready\(dry ? " (dry run)" : ""): LINK = dictation on/off\(hexMode ? " (hex transcribe)" : ""), POWER = \(!powerIsEnter ? "off" : enterWith == "none" ? "Enter" : enterWith + "+Enter")")
var lastReconnect = Date.distantPast
Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
    keepOutputOffMic(); updateSource()
    if holding, Date().timeIntervalSince(dictationStart) > maxDictationSeconds { stopDictation("time limit") }
    if spp.streaming, Date().timeIntervalSince(spp.lastData) > 1.5 { spp.streaming = false; log("button stream off (is an app using the DJI as microphone?)") }
    if holding, startedWithStream, spp.parser.buttonsLost(at: Date()) { stopDictation("stream lost") }  // LINK could not stop it any more
    // The mic sometimes stops the stream for good (seen after a CoreAudio restart). A fresh
    // baseband connection brings it back. Not sooner: after a reconnect the stream often pauses ~30 s by itself.
    if Date().timeIntervalSince(spp.lastRx) > 45, Date().timeIntervalSince(lastReconnect) > 120, let d = findMic(), d.isConnected() {
        lastReconnect = Date(); log("stream silent for 45 s -> reconnecting the mic")
        spp.close(); d.closeConnection()
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { d.openConnection(); spp.lastData = Date(); spp.lastRx = Date() }
        return
    }
    if spp.channel == nil || Date().timeIntervalSince(spp.lastData) > 4 { spp.close(); spp.open() }  // retry until it flows
}
NSApplication.shared.run()
