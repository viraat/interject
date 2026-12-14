#if DEBUG
import AppKit
import AVFoundation

/// `Interject --demo clip.wav outdir "2.0:text to type" "5.0:@wrong=right" …` runs the real box and models on a recording,
/// with real key events, saves a picture after each step, prints the result and quits. Nothing is pasted.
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

    static func run(_ d: Dictation, _ panel: DictationPanel) {
        Task {
            if let m = ProcessInfo.processInfo.environment["DEMO_MODE"].flatMap(ModelMode.init) { Preferences.shared.mode = m }
            d.toggle()
            while d.state != .listening { try? await Task.sleep(for: .milliseconds(20)) }
            let t0 = ProcessInfo.processInfo.systemUptime
            func wait(_ t: Double) async { try? await Task.sleep(for: .seconds(max(0, t0 + t - ProcessInfo.processInfo.systemUptime))) }
            let view = panel.firstResponder as! NSTextView
            for (i, step) in args.dropFirst(4).enumerated() {
                let p = step.split(separator: ":", maxSplits: 1)
                await wait(Double(p[0])!)
                var text = String(p[1])
                if text.hasPrefix("@") {
                    let e = text.dropFirst().split(separator: "=").map(String.init)
                    let r = (view.string as NSString).range(of: e[0])
                    if r.location == NSNotFound { print("step \(i): \(e[0]) not on screen: \(view.string)"); continue }
                    view.setSelectedRange(r); text = e[1]
                }
                snap(panel, "\(i)a")
                for c in text {
                    let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                                             context: nil, characters: String(c), charactersIgnoringModifiers: String(c), isARepeat: false, keyCode: 0)!
                    panel.sendEvent(e)
                    try? await Task.sleep(for: .milliseconds(70))
                }
                print("step \(i): \(view.string)")
                snap(panel, "\(i)b")
            }
            await wait(source.seconds + 0.2)
            snap(panel, "end")
            d.finish()
        }
    }
    static func snap(_ p: NSWindow, _ name: String) {
        let v = p.contentView!, r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
        v.cacheDisplay(in: v.bounds, to: r)
        try? r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[3] + "/\(name).png"))
    }
}
#endif
