import AVFoundation

protocol AudioSource: AnyObject {
    var onSamples: (([Float]) -> Void)? { get set }
    var onError: ((String) -> Void)? { get set }
    func start() throws
    func stop()
    func sampleIndex(at uptime: TimeInterval) -> Int
}

final class AudioCapture: AudioSource {
    var onSamples: (([Float]) -> Void)?
    var onError: ((String) -> Void)?

    private let queue = DispatchQueue(label: "Interject.AudioCapture")
    private let queueKey = DispatchSpecificKey<Void>()
    private let output = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private var converter: AVAudioConverter?
    private var delivered = 0

    // Each device has its own clock origin. Gaps during a restart add no samples.
    private struct Segment {
        let base: Int
        var origin: TimeInterval
        var inputDuration: TimeInterval = 0
    }
    private var segments: [Segment] = []

    init() { queue.setSpecific(key: queueKey, value: ()) }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
    }

    static func requestPermission() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    private func sync<T>(_ work: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return try work() }
        return try queue.sync(execute: work)
    }

    func start() throws {
        try sync {
            guard engine == nil else { return }
            delivered = 0
            segments.removeAll()
            try connect()
        }
    }

    func stop() { sync { disconnect() } }

    func sampleIndex(at uptime: TimeInterval) -> Int {
        sync {
            var limit = engine == nil ? delivered : Int.max
            for segment in segments.reversed() {
                if uptime >= segment.origin {
                    let frames = (uptime - segment.origin) * output.sampleRate
                    if frames >= Double(limit - segment.base) { return limit }
                    return segment.base + Int(frames.rounded())
                }
                limit = segment.base
            }
            return 0
        }
    }

    private func connect() throws {
        let device = AVAudioEngine()
        let input = device.inputNode
        let hardware = input.inputFormat(forBus: 0)
        guard hardware.channelCount > 0, hardware.sampleRate > 0 else {
            throw Failure("No microphone is available. Check the input device in System Settings.")
        }
        let format = input.outputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0,
              let resampler = AVAudioConverter(from: format, to: output) else {
            throw Failure("The microphone’s audio format is unavailable or unsupported.")
        }

        engine = device
        converter = resampler
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: device, queue: nil
        ) { [weak self, weak device] _ in
            self?.queue.async { [weak self, weak device] in
                guard let self, let device, self.engine === device else { return }
                self.disconnect()
                do { try self.connect() }
                catch { self.report("Could not restart the microphone. \(error.localizedDescription)") }
            }
        }

        // The minimum supported tap duration is 100 ms.
        let frames = AVAudioFrameCount(ceil(format.sampleRate / 10))
        input.installTap(onBus: 0, bufferSize: frames, format: nil) { [weak self, weak device] buffer, time in
            guard buffer.frameLength > 0,
                  let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return }
            copy.frameLength = buffer.frameLength
            let sources = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            let targets = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
            for (src, dst) in zip(sources, targets) {
                memcpy(dst.mData!, src.mData!, Int(dst.mDataByteSize))
            }
            let duration = Double(copy.frameLength) / copy.format.sampleRate
            let start = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime)
                                             : ProcessInfo.processInfo.systemUptime - duration
            self?.queue.async { [weak self, weak device] in
                guard let self, let device, self.engine === device,
                      copy.format.isEqual(format) else { return }
                // The converter can hold back frames. Anchor to input time, not output latency.
                let index = self.segments.count - 1
                self.segments[index].origin = start - self.segments[index].inputDuration
                self.segments[index].inputDuration += duration
                self.convert(copy)
            }
        }
        let started = ProcessInfo.processInfo.systemUptime
        do {
            try device.start()
            segments.append(Segment(base: delivered, origin: started))
        } catch {
            disconnect()
            throw error
        }
    }

    private func disconnect() {
        guard let device = engine else { return }
        engine = nil // Reject late callbacks from this tap, even after a restart.
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        device.inputNode.removeTap(onBus: 0)
        device.stop()
        convert(nil)
    }

    private func convert(_ input: AVAudioPCMBuffer?) {
        // Small output requests keep the converter from holding most of a tap until the next one.
        guard let converter,
              let buffer = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 160) else { return }
        if input == nil { self.converter = nil }
        var samples = [Float]()
        var pending = input
        while true {
            var error: NSError?
            let status = converter.convert(to: buffer, error: &error) { _, state in
                if let chunk = pending {
                    pending = nil
                    state.pointee = .haveData
                    return chunk
                }
                state.pointee = input == nil ? .endOfStream : .noDataNow
                return nil
            }
            if status == .error {
                report(error?.localizedDescription ?? "Could not convert microphone audio.")
                break
            }
            if buffer.frameLength > 0 {
                samples.append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![0],
                                                              count: Int(buffer.frameLength)))
            }
            if status != .haveData { break }
        }
        guard !samples.isEmpty else { return }
        delivered += samples.count
        onSamples?(samples)
    }

    private func report(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.onError?(message) }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
}
