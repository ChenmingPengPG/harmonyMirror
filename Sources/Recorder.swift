import AVFoundation

final class Recorder {
    // The decoded frame and PCM timestamps share the Core Media host clock.
    private var writer: AVAssetWriter
    private let hevc: Bool
    private(set) var writingHEVC = false
    private let includeAudio: Bool
    private var sound: AVAssetWriterInput?
    private let pcmFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000,
                                          channels: 2, interleaved: true)!
    private var picture: AVAssetWriterInput?
    private var firstTime: CMTime?
    private var lastImage: CVPixelBuffer?
    private var lastTime = CMTime.invalid
    private var audioEnd = CMTime.zero
    private let frameDuration = CMTime(value: 1, timescale: 60)

    init(url: URL, audio: Bool, hevc: Bool = true) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        self.hevc = hevc
        includeAudio = audio
    }

    private func start(_ pixel: CVPixelBuffer, at time: CMTime, codec: AVVideoCodecType) throws {
        // Keep the first canvas through rotation. Both encoders need even dimensions.
        let settings: [String: Any] = [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: (CVPixelBufferGetWidth(pixel) + 1) & ~1,
            AVVideoHeightKey: (CVPixelBufferGetHeight(pixel) + 1) & ~1,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
            AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false]
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        video.expectsMediaDataInRealTime = true
        guard writer.canAdd(video) else { throw CocoaError(.fileWriteUnknown) }
        writer.add(video)
        picture = video
        if includeAudio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128000
            ])
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
            writer.add(input)
            sound = input
        }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: time)
        try append(pixel, at: time)
        firstTime = time
        writingHEVC = codec == .hevc
    }

    func video(_ pixel: CVPixelBuffer, at time: CMTime) throws {
        guard time.isNumeric else { return }
        if firstTime != nil {
            try append(pixel, at: time)
            return
        }
        do {
            try start(pixel, at: time, codec: hevc ? .hevc : .h264)
        } catch where hevc {
            // Only retry before any sample is committed. Never mix codecs in one track.
            writer.cancelWriting()
            writer = try AVAssetWriter(outputURL: writer.outputURL, fileType: .mp4)
            try start(pixel, at: time, codec: .h264)
        }
    }

    private func append(_ pixel: CVPixelBuffer, at time: CMTime) throws {
        guard let input = picture, writer.status == .writing else {
            throw writer.error ?? CocoaError(.fileWriteUnknown)
        }
        guard !lastTime.isValid || time > lastTime, input.isReadyForMoreMediaData else { return }
        let timing = CMSampleTimingInfo(duration: frameDuration, presentationTimeStamp: time,
                                        decodeTimeStamp: .invalid)
        let format = try CMVideoFormatDescription(imageBuffer: pixel)
        let sample = try CMSampleBuffer(imageBuffer: pixel, formatDescription: format, sampleTiming: timing)
        guard input.append(sample) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        lastTime = time
        lastImage = pixel
    }

    func audio(_ pcm: Data, at time: CMTime) throws {
        guard let input = sound, let start = firstTime, time.isNumeric, time >= start, !pcm.isEmpty else { return }
        guard pcm.count % 4 == 0 else { throw CocoaError(.fileReadCorruptFile) }
        guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        guard input.isReadyForMoreMediaData else { return }
        let block = try CMBlockBuffer(length: pcm.count)
        try pcm.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
        let pts = max(audioEnd, time)
        let timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48000),
                                        presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        let sample = try CMSampleBuffer(dataBuffer: block, formatDescription: pcmFormat.formatDescription,
                                        numSamples: pcm.count / 4, sampleTimings: [timing], sampleSizes: [4])
        guard input.append(sample) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        audioEnd = pts + sample.duration
    }

    func finish(_ completion: @escaping (Error?) -> Void) {
        guard let pixel = lastImage, writer.status == .writing else {
            writer.cancelWriting()
            completion(writer.error ?? CocoaError(.fileWriteUnknown))
            return
        }
        // The phone can remain still until disconnect. Hold its last image to the stop time.
        let end = max(CMClockGetTime(CMClockGetHostTimeClock()), audioEnd, lastTime + frameDuration)
        if end - lastTime > frameDuration + frameDuration {
            do {
                try video(pixel, at: end - frameDuration)
            } catch {
                writer.cancelWriting()
                completion(error)
                return
            }
        }
        writer.endSession(atSourceTime: end)
        picture?.markAsFinished()
        sound?.markAsFinished()
        writer.finishWriting { [writer] in
            completion(writer.status == .completed ? nil : writer.error ?? CocoaError(.fileWriteUnknown))
        }
    }
}
