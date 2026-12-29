import AVFoundation
import VideoToolbox

// Closing the input pipe lets Python clean up the phone and HDC tunnel before exit.
final class Bridge {
    let task = Process()
    private let lifetime = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private(set) var stopping = false

    func start(_ arguments: [String], read: @escaping (FileHandle) throws -> Void,
               ended: @escaping (String) -> Void) throws {
        task.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        task.arguments = ["-IB", Bundle.main.path(forResource: "bridge", ofType: "py")!] + arguments
        task.standardInput = lifetime
        task.standardOutput = output
        task.standardError = errors
        try task.run()
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            var problem = ""
            do { try read(output.fileHandleForReading) }
            catch { problem = error.localizedDescription }
            output.fileHandleForReading.closeFile()
            DispatchQueue.main.async { self.closePipe() }
            let details = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            task.waitUntilExit()
            let message = problem.isEmpty ? details : problem
            DispatchQueue.main.async { ended(message) }
        }
    }

    private var closed = false
    private func closePipe() {
        if !closed {
            closed = true
            lifetime.fileHandleForWriting.closeFile()
        }
    }

    func stop() {
        stopping = true
        closePipe()
    }

    static func line(_ input: FileHandle) -> String {
        var line = Data()
        while line.count < 256 {
            let part = input.readData(ofLength: 1)
            guard let byte = part.first else { break }
            if byte == 10 { return String(decoding: line, as: UTF8.self) }
            line.append(byte)
        }
        return ""
    }

    // Starting a high-resolution encoder can occupy the main thread for several
    // audio packets. Timestamp them on arrival, with at most 320 ms in flight.
    static func audioFrames(_ input: FileHandle, receive: @escaping (Data, CMTime) -> Void) {
        let slots = DispatchSemaphore(value: 16)
        while true {
            let data = input.readData(ofLength: 3840) // 20 ms, 48 kHz, stereo Int16
            guard data.count == 3840 else { break }
            let time = CMClockGetTime(CMClockGetHostTimeClock())
            slots.wait()
            DispatchQueue.main.async {
                defer { slots.signal() }
                receive(data, time)
            }
        }
    }

    static func frames(_ input: FileHandle, hevc: Bool,
                       receive: (String, CVPixelBuffer, CGImage, CMTime, CGSize?) -> Void) throws {
        let serial = line(input)
        guard !serial.isEmpty else { return }
        let decoder = H264Decoder(hevc: hevc)
        func readSize() throws -> CGSize? {
            let dimensions = input.readData(ofLength: 8)
            if dimensions.isEmpty { return nil }
            guard dimensions.count == 8 else { throw CocoaError(.fileReadCorruptFile) }
            let w = dimensions.prefix(4).reduce(0) { $0 * 256 + Int($1) }
            let h = dimensions.suffix(4).reduce(0) { $0 * 256 + Int($1) }
            guard (1...16384).contains(w), (1...16384).contains(h) else { throw CocoaError(.fileReadCorruptFile) }
            return CGSize(width: w, height: h)
        }
        var phoneSize = hevc ? try readSize() : nil
        if hevc && phoneSize == nil { return } // Forward the bridge error on authorization timeout.
        while true {
            let header = input.readData(ofLength: 4)
            if header.isEmpty { return }
            if hevc && header == Data("HMV1".utf8) {
                phoneSize = try readSize()
                continue
            }
            let size = header.reduce(0) { $0 * 256 + Int($1) }
            guard header.count == 4, (1...16_777_216).contains(size) else { throw CocoaError(.fileReadCorruptFile) }
            let data = input.readData(ofLength: size)
            if data.count != size { return }
            let time = CMClockGetTime(CMClockGetHostTimeClock())
            try autoreleasepool {
                guard let pixel = try decoder.decode(data) else { return }
                var output: CGImage?
                let status = VTCreateCGImageFromCVPixelBuffer(pixel, options: nil, imageOut: &output)
                guard status == noErr, let image = output else { throw CocoaError(.fileReadCorruptFile) }
                receive(serial, pixel, image, time, phoneSize)
            }
        }
    }
}

// Framed by the audio sample count, not TCP reads. Use a bounded playout queue
// so a burst after a Wi-Fi stall cannot add unbounded lip-sync delay.
final class AudioMonitor {
    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    private var scheduled = 0
    private var next = CMTime.invalid

    init() throws {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        try engine.start()
        player.play()
    }

    deinit {
        player.stop()
        engine.stop()
    }

    static func buffer(_ pcm: Data, format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let frames = AVAudioFrameCount(pcm.count / 4)
        guard frames > 0, pcm.count % 4 == 0, format.channelCount == 2, !format.isInterleaved,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let channels = buffer.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
        buffer.frameLength = frames
        pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            for i in 0..<Int(frames) {
                channels[0][i] = Float(samples[2*i]) / 32768
                channels[1][i] = Float(samples[2*i+1]) / 32768
            }
        }
        return buffer
    }

    func enqueue(_ data: Data, received: CMTime) throws -> CMTime {
        let buffer = try Self.buffer(data, format: format)
        let duration = CMTime(value: Int64(buffer.frameLength), timescale: 48000)
        if !next.isValid || abs((next - received).seconds) > 0.12 {
            next = received
        }
        let pts = next
        next = next + duration
        // Throttle the speakers only. The movie still needs every PCM block.
        guard scheduled < 6 else { return pts }
        scheduled += 1
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async { self?.scheduled -= 1 }
        }
        return pts
    }
}
