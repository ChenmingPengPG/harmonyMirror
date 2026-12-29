import AppKit

@main
struct Coordinates {
    @MainActor
    static func main() {
        let view = PhoneView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        func image(_ width: Int, _ height: Int) -> CGImage {
            let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            return context!.makeImage()!
        }
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint? {
            view.phonePoint(NSPoint(x: x, y: y))
        }

        precondition(point(400, 300) == nil, "收到首帧前不得触发手机操作")

        // Landscape fills the width and leaves 100 points above and below.
        view.frameImage = image(3200, 1600)
        precondition(point(400, 99) == nil && point(400, 501) == nil, "上下黑边不可点击")
        precondition(point(400, 300) == NSPoint(x: 1600, y: 800), "原始尺寸 H.264 画面应映射到真机中心")
        precondition(point(200, 400) == NSPoint(x: 800, y: 400), "手机坐标应从左上角开始")
        precondition(point(200, 200) == NSPoint(x: 800, y: 1200), "向下移动应增大手机纵坐标")
        precondition(point(799.9, 100) == NSPoint(x: 3199, y: 1599), "边缘点击不得超出手机分辨率")

        // After rotation the same view has 250 points of padding on each side.
        view.frameImage = image(1600, 3200)
        precondition(point(249, 300) == nil && point(551, 300) == nil, "竖屏左右黑边不可点击")
        precondition(point(400, 300) == NSPoint(x: 800, y: 1600), "旋转后应更新真机中心坐标")
        precondition(point(325, 450) == NSPoint(x: 400, y: 800), "竖屏坐标应扣除左侧黑边")
        view.frameImage = image(1920, 960)
        view.phoneSize = CGSize(width: 3200, height: 1600)
        precondition(point(400, 300) == NSPoint(x: 1600, y: 800), "降采样后仍应按手机原始尺寸点击")
        view.phoneSize = CGSize(width: 1600, height: 3200)
        precondition(point(299, 300) == nil && point(501, 300) == nil, "编码画布内的旋转黑边不可点击")
        precondition(point(350, 400) == NSPoint(x: 400, y: 800), "编码画布中的触摸需映射到旋转后的手机")
        print("通过横竖屏坐标、纵轴方向、黑边与边界检查")
    }
}
