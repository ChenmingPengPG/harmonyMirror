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
        print("通过手机音频双声道采样和截断保护检查")
    }
}
