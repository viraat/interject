#if DEBUG
import AppKit
import AVFoundation

/// `Interject --demo clip.wav com.apple.TextEdit "2.0:text to type" …` dictates a recording into that app, which must be
/// in front with the caret in a text box, and presses real keys at the given times. Stops if another app comes forward.
/// In the text, < is backspace and ~ is return.
final class DemoSource: AudioSource {
    var onSamples: (([Float]) -> Void)?, onError: ((String) -> Void)?
    private var started = 0.0, thread: Thread?
    private let pcm: [Float]
    init(_ path: String) throws {
        let f = try AVAudioFile(forReading: URL(fileURLWithPath: path), commonFormat: .pcmFormatFloat32, interleaved: false)
        let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
        try f.read(into: b)
        pcm = Array(UnsafeBufferPointer(start: b.floatChannelData![0], count: Int(b.frameLength)))
    }
    func start() throws {
        started = ProcessInfo.processInfo.systemUptime
        let t = Thread { [self] in
            for i in stride(from: 0, to: pcm.count, by: 1600) where !Thread.current.isCancelled {   // 100 ms, like the microphone
                let n = min(i + 1600, pcm.count)
                Thread.sleep(forTimeInterval: max(0, started + Double(n) / 16000 - ProcessInfo.processInfo.systemUptime))
                onSamples?(Array(pcm[i..<n]))
            }
        }
        thread = t; t.start()
    }
    func stop() { thread?.cancel() }
    func sampleIndex(at t: TimeInterval) -> Int { max(0, Int((t - started) * 16000)) }
    var seconds: Double { Double(pcm.count) / 16000 }
}

@MainActor enum Demo {
    static let args = CommandLine.arguments
    static var isOn: Bool { args.count > 3 && args[1] == "--demo" }
    static let source = try! DemoSource(args[2])
    static var isInFront: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == args[3] }

    static func run(_ d: Dictation) {
        Task {
            if let m = ProcessInfo.processInfo.environment["DEMO_MODE"].flatMap(ModelMode.init) { Preferences.shared.mode = m }
            func quit(_ why: String) -> Never { print(why); exit(why.hasPrefix("RESULT") ? 0 : 1) }
            guard isInFront else { quit("\(args[3]) is not in front") }
            d.toggle()
            while d.state == .starting || d.state == .idle { if let n = d.notice { quit(n) }; try? await Task.sleep(for: .milliseconds(20)) }
            let t0 = ProcessInfo.processInfo.systemUptime
            func wait(_ t: Double) async { try? await Task.sleep(for: .seconds(max(0, t0 + t - ProcessInfo.processInfo.systemUptime))) }
            for step in args.dropFirst(4) {
                let p = step.split(separator: ":", maxSplits: 1)
                await wait(Double(p[0])!)
                for c in p[1] {
                    guard isInFront else { quit("Another app came forward") }
                    for down in [true, false] {
                        let e = CGEvent(keyboardEventSource: nil, virtualKey: c == "<" ? 51 : c == "~" ? 36 : 0, keyDown: down)!
                        e.flags = []
                        if c != "<", c != "~" { let u = Array(String(c).utf16); e.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u) }
                        e.post(tap: .cghidEventTap)
                    }
                    try? await Task.sleep(for: .milliseconds(90))
                }
            }
            await wait(source.seconds + 0.2)
            d.finish()
            while d.state != .idle { try? await Task.sleep(for: .milliseconds(20)) }
            try? await Task.sleep(for: .milliseconds(300))
            var el: CFTypeRef?, box: CFTypeRef?
            AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute as CFString, &el)
            if let el { AXUIElementCopyAttributeValue(el as! AXUIElement, kAXValueAttribute as CFString, &box) }
            print("BOX: \(box as? String ?? "unreadable")")
            quit("RESULT: \(d.last)" + (d.notice.map { "\nNOTICE: \($0)" } ?? ""))
        }
    }
}
#endif
