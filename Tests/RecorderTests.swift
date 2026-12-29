import AVFoundation

@main
struct RecorderTests {
    static func whiteFrame(_ width: Int, _ height: Int) -> CVPixelBuffer {
        var frame: CVPixelBuffer?
        precondition(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &frame) == kCVReturnSuccess)
        let pixel = frame!
        CVPixelBufferLockBaseAddress(pixel, [])
        memset(CVPixelBufferGetBaseAddress(pixel)!, 255, CVPixelBufferGetBytesPerRow(pixel) * height)
        CVPixelBufferUnlockBaseAddress(pixel, [])
        return pixel
    }

    static func finish(_ recorder: Recorder) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            recorder.finish { error in
                if let error = error { continuation.resume(throwing: error) }
                else { continuation.resume() }
            }
        }
    }

    static func main() async throws {
        let temp = ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()
        let folder = URL(fileURLWithPath: temp).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("rotation.mp4")
        let recorder = try Recorder(url: url, audio: true)
        let start = CMClockGetTime(CMClockGetHostTimeClock())
        try recorder.video(whiteFrame(320, 180), at: start)
        let silence = Data(count: 4800 * 4)
        for i in 0..<20 {
            let time = start + CMTime(value: Int64(i), timescale: 10)
            if i == 10 { try recorder.video(whiteFrame(180, 320), at: time) }
            try recorder.audio(silence, at: time)
        }
        try await finish(recorder)
        let asset = AVURLAsset(url: url)
        let (playable, duration) = try await asset.load(.isPlayable, .duration)
        precondition(playable && abs(duration.seconds - 2) < 0.1, "音视频应对齐到两秒")
        let video = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        precondition(video.count == 1 && audio.count == 1, "应保存一个视频轨和一个音频轨")
        let videoInfo = try await video[0].load(.formatDescriptions)
        let audioInfo = try await audio[0].load(.formatDescriptions)
        #if arch(arm64)
        precondition(videoInfo.first?.mediaSubType == .hevc, "Apple 芯片上应默认录制 HEVC")
        #else
        precondition(videoInfo.first?.mediaSubType == .hevc || videoInfo.first?.mediaSubType == .h264,
                     "不支持 HEVC 的 Mac 应回退到 H.264")
        #endif
        precondition(audioInfo.first?.mediaSubType.rawValue == kAudioFormatMPEG4AAC, "音频应编码为 AAC")
        let format = CMAudioFormatDescriptionGetStreamBasicDescription(audioInfo[0])!.pointee
        precondition(format.mSampleRate == 48000 && format.mChannelsPerFrame == 2, "应保留 48 kHz 立体声")
        let audioRange = try await audio[0].load(.timeRange)
        precondition(abs(audioRange.duration.seconds - 2) < 0.1, "静音样本也应覆盖整个录制区间")
        let reader = try AVAssetReader(asset: asset)
        let decoded = AVAssetReaderTrackOutput(track: video[0], outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        reader.add(decoded)
        precondition(reader.startReading())
        var count = 0
        while let sample = decoded.copyNextSampleBuffer(), let pixel = sample.imageBuffer {
            precondition(CVPixelBufferGetWidth(pixel) == 320 && CVPixelBufferGetHeight(pixel) == 180,
                         "旋转后应保持最初画布尺寸")
            CVPixelBufferLockBaseAddress(pixel, .readOnly)
            let row = CVPixelBufferGetBaseAddress(pixel)!.advanced(by: 90 * CVPixelBufferGetBytesPerRow(pixel))
            let bytes = row.assumingMemoryBound(to: UInt8.self)
            precondition(bytes[160 * 4] > 220, "画面中央应保留白色内容")
            if count == 0 {
                precondition(bytes[20 * 4] > 220, "首帧应填满横屏画布")
            } else {
                // A 180 × 320 frame inside 320 × 180 occupies about 101 centered pixels.
                precondition(bytes[100 * 4] < 30 && bytes[120 * 4] > 220 &&
                             bytes[200 * 4] > 220 && bytes[220 * 4] < 30, "竖屏应等比缩放并补黑边")
            }
            CVPixelBufferUnlockBaseAddress(pixel, .readOnly)
            count += 1
        }
        precondition(reader.status == .completed && count >= 2, "应能解码横竖屏两张画面")
        do {
            _ = try Recorder(url: url, audio: false)
            fatalError("禁止覆盖已有录像")
        } catch CocoaError.fileWriteFileExists {}

        let stillURL = folder.appendingPathComponent("still.mp4")
        let still = try Recorder(url: stillURL, audio: false, hevc: false)
        let tenSecondsAgo = CMClockGetTime(CMClockGetHostTimeClock()) - CMTime(value: 10, timescale: 1)
        try still.video(whiteFrame(180, 320), at: tenSecondsAgo)
        try await finish(still)
        let staticAsset = AVURLAsset(url: stillURL)
        let stillVideo = try await staticAsset.loadTracks(withMediaType: .video)
        let stillInfo = try await stillVideo[0].load(.formatDescriptions)
        precondition(stillInfo.first?.mediaSubType == .h264, "关闭 HEVC 时应保留 H.264 兼容录制")
        let silent = try await staticAsset.loadTracks(withMediaType: .audio)
        let length = try await staticAsset.load(.duration)
        precondition(silent.isEmpty && length.seconds >= 9.9, "静帧断开时应保留实际时长且不带音轨")
        print("通过 HEVC / H.264 MP4 音视频、旋转黑边、静帧收尾与文件保护检查")
    }
}
