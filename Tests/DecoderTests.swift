import Foundation
import CoreVideo

@main
struct DecoderTests {
    // Synthetic red (160×90) and blue (90×160) x264 frames, two slices per picture,
    // no B-frames. AUD and parameter sets have 4-byte prefixes, slices have 3.
    static let landscape = Data(base64Encoded: "AAAAAQkQAAAAAWdkAAussgUb8mAiAAADAAIAAAMAeR4oVJAAAAABaOvDyyLA")!
    static let redIDR = Data(base64Encoded:
        "AAABZYiEBL/+6Mn8yysv49Q3s0Yps0mnHMI9HTDq9Ryj5DauJTJ32SFGV5K3VVskIeEA" +
        "AAFlD4iEBL/+6Mn8yysv49Q3s0Yps0mnHMI9HTDq9Ryj5DauJTJ32SFGV5K3VVskIeE=")!
    static let redP = Data(base64Encoded: "AAAAAQkwAAABQZo7EFP//taMsPeAAAABQQ+aOxBT//7WjLD3gA==")!
    static let portrait = Data(base64Encoded: "AAAAAQkQAAAAAWdkAAussgwryeAiAAADAAIAAAMAeR4oVJAAAAABaOvDyyLA")!
    static let blueIDR = Data(base64Encoded:
        "AAABZYiEBK/+6Mn8yy155nUaiZZaD5WnHMI9HTDq9PBYc3/Xg7N4DYZmPl7c1NgTMQAA" +
        "AWUPiIQEr/7oyfzLLXnmdRqJlloPlaccwj0dMOr08Fhzf9eDs3gNhmY+XtzU2BMx")!

    // Synthetic x265, 192×128 red then 192×256 blue, two slices and no B-frames.
    static let vps = Data(base64Encoded: "AAABQAEMAf//AWAAAAMAkAAAAwAAAwA8koCQ")!
    static let sps = Data(base64Encoded: "AAABQgEBAWAAAAMAkAAAAwAAAwA8oBggIFlkqSTK8BaAgAAAAwCAAAAPBA==")!
    static let pps = Data(base64Encoded: "AAABRAHBcrRCQA==")!
    static let hevcIDR = Data(base64Encoded:
        "AAABKAGvCGD57q1f/d/X9/RS5nK/n8rqTZ2cAAABKAEt4Qz57q1f/d/X9/RS5nK/n8rqTZ2c")!
    static let hevcP = Data(base64Encoded: "AAAAAUYBMAAAAQIB0Al+EMYQwPqnoAAAAQIBWgEvwhjCGPqnoA==")!
    static let hevcPortrait = Data(base64Encoded:
        "AAAAAUYBEAAAAAFAAQwB//8BYAAAAwCQAAADAAADADySgJAAAAABQgEBAWAAAAMAkAAA" +
        "AwAAAwA8oBggEBZZKkkyvAWgIAAAAwAgAAADA8EAAAABRAHBcrRCQA==")!
    static let hevcBlue = Data(base64Encoded:
        "AAABKAGvCCLK+e6tX/7jM+9R6fLS/n8rqTZ2UKhm2AVBAwAAASgBLPCCLKD57q1f/uMz71Hp8tL+fyupNnZQqGbYBUED")!

    static func check(_ output: CVPixelBuffer?, width: Int, height: Int, channel: Int) {
        guard let pixel = output else { fatalError("完整帧应立即输出，不等待下一帧") }
        precondition(CVPixelBufferGetPixelFormatType(pixel) == kCVPixelFormatType_32BGRA)
        precondition(CVPixelBufferGetWidth(pixel) == width && CVPixelBufferGetHeight(pixel) == height,
                     "输出分辨率应跟随手机旋转")
        CVPixelBufferLockBaseAddress(pixel, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
        for y in [height / 4, height * 3 / 4] {
            let row = CVPixelBufferGetBaseAddress(pixel)!.advanced(by: y * CVPixelBufferGetBytesPerRow(pixel))
            let center = row.assumingMemoryBound(to: UInt8.self).advanced(by: width / 2 * 4)
            precondition(center[channel] > 200 && center[2 - channel] < 45, "两个切片都应呈现当前帧的颜色")
        }
    }

    static func main() throws {
        let decoder = H264Decoder()
        for packet in [landscape, redP] {
            let beforeIDR = try decoder.decode(packet)
            precondition(beforeIDR == nil, "收到首个关键帧前不应输出画面")
        }
        check(try decoder.decode(redIDR), width: 160, height: 90, channel: 2)
        _ = try decoder.decode(landscape)
        check(try decoder.decode(redP), width: 160, height: 90, channel: 2)
        _ = try decoder.decode(portrait)
        let obsolete = try decoder.decode(redP)
        precondition(obsolete == nil, "切换分辨率后不能复用旧的参考帧")
        check(try decoder.decode(blueIDR), width: 90, height: 160, channel: 0)
        check(try decoder.decode(landscape + redIDR), width: 160, height: 90, channel: 2)
        let hevc = H264Decoder(hevc: true)
        for packet in [sps, pps, hevcIDR, vps, hevcP] {
            let waiting = try hevc.decode(packet)
            precondition(waiting == nil, "缺少 VPS 或首个 HEVC 关键帧时不能启用解码器")
        }
        check(try hevc.decode(hevcIDR), width: 192, height: 128, channel: 2)
        _ = try hevc.decode(vps + sps + pps)
        check(try hevc.decode(hevcP), width: 192, height: 128, channel: 2)
        let waiting = try hevc.decode(hevcPortrait + hevcP)
        precondition(waiting == nil, "HEVC 旋转后应等待新的关键帧")
        check(try hevc.decode(hevcBlue), width: 192, height: 256, channel: 0)
        check(try H264Decoder(hevc: true).decode(vps + sps + pps + hevcIDR),
              width: 192, height: 128, channel: 2)
        print("通过 H.264 / H.265 多切片、关键帧、P 帧、BGRA 颜色与横竖屏切换检查")
    }
}
