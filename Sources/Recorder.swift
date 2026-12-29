import AVFoundation

final class Recorder {
    // The decoded frame and PCM timestamps share the Core Media host clock.
    private let writer: AVAssetWriter
    private let sound: AVAssetWriterInput?
    private let pcmFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000,
                                          channels: 2, interleaved: true)!
    private var picture: AVAssetWriterInput?
    private var firstTime: CMTime?
    private var lastImage: CVPixelBuffer?
    private var lastTime = CMTime.invalid
    private var audioEnd = CMTime.zero
    private let frameDuration = CMTime(value: 1, timescale: 60)

    init(url: URL, audio: Bool) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw CocoaError(.fileWriteFileExists)
        }
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        if audio {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000,
                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128000
            ])
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
            writer.add(input)
            sound = input
        } else {
            sound = nil
        }
    }

    func video(_ pixel: CVPixelBuffer, at time: CMTime) throws {
        guard time.isNumeric else { return }
        if firstTime == nil {
            // Keep the first canvas through rotation. H.264 needs even dimensions.
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: (CVPixelBufferGetWidth(pixel) + 1) & ~1,
                AVVideoHeightKey: (CVPixelBufferGetHeight(pixel) + 1) & ~1,
                AVVideoScalingModeKey: AVVideoScalingModeResizeAspect,
                AVVideoCompressionPropertiesKey: [AVVideoAllowFrameReorderingKey: false]
            ])
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
            writer.add(input)
            guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
            writer.startSession(atSourceTime: time)
            firstTime = time
            picture = input
        }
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
