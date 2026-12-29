import AVFoundation

@main
struct AudioTests {
    static func main() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let data = Data([0,128, 255,127, 0,64, 0,192])
        let pcm = try AudioMonitor.buffer(data, format: format)
        let channels = pcm.floatChannelData!
        precondition(pcm.frameLength == 2 && channels[0][0] == -1 && channels[1][0] > 0.999)
        precondition(channels[0][1] == 0.5 && channels[1][1] == -0.5, "左右声道与符号应保留")
        precondition((try? AudioMonitor.buffer(Data([1,2]), format: format)) == nil)
        // Simulate the main thread being occupied by the first H.264 encode.
        // The pipe must drain and timestamp all packets before the UI resumes.
        let pipe = Pipe()
        let drained = DispatchSemaphore(value: 0)
        var packets: [(UInt8, CMTime)] = []
        let consume: (Data, CMTime) -> Void = { packet, time in
            packets.append((packet[0], time))
        }
        DispatchQueue.global().async {
            Bridge.audioFrames(pipe.fileHandleForReading, receive: consume)
            drained.signal()
        }
        for i: UInt8 in 1...3 {
            pipe.fileHandleForWriting.write(Data(repeating: i, count: 3840))
        }
        pipe.fileHandleForWriting.closeFile()
        precondition(drained.wait(timeout: .now() + 2) == .success, "编码器启动时不能阻塞音频读取")
        let resumed = CMClockGetTime(CMClockGetHostTimeClock())
        let deadline = Date().addingTimeInterval(2)
        while packets.count < 3 && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(packets.map { $0.0 } == [1, 2, 3] && packets.allSatisfy { $0.1 <= resumed },
                     "录屏首帧延迟不能推迟音频时间戳或改变包顺序")
        print("通过手机音频双声道采样、截断保护与编码启动时间戳检查")
    }
}
