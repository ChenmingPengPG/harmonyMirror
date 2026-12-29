import Foundation
import VideoToolbox

// One serial decoder per stream. Each packet contains parameter sets or one access unit.
final class H264Decoder {
    private let hevc: Bool
    private var vps = Data()
    private var sps = Data()
    private var pps = Data()
    private var session: VTDecompressionSession?
    private var format: CMVideoFormatDescription?

    init(hevc: Bool = false) { self.hevc = hevc }

    deinit { reset() }

    private func reset() {
        if let session = session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
    }

    private func start() throws {
        let description = try hevc
            ? CMVideoFormatDescription(hevcParameterSets: [vps, sps, pps])
            : CMVideoFormatDescription(h264ParameterSets: [sps, pps])
        let options = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: true] as CFDictionary
        let pixels = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
        let status = VTDecompressionSessionCreate(allocator: nil, formatDescription: description,
                                                  decoderSpecification: options, imageBufferAttributes: pixels,
                                                  outputCallback: nil, decompressionSessionOut: &session)
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        format = description
    }

    func decode(_ frame: Data) throws -> CVPixelBuffer? {
        // Both Annex B prefixes end in 00 00 01. Strip any preceding zero padding.
        let marker = Data([0, 0, 1])
        guard var prefix = frame.range(of: marker) else { throw CocoaError(.fileReadCorruptFile) }
        var sampleData = Data()
        var keyframe = false
        while true {
            let start = prefix.upperBound
            let next = frame.range(of: marker, in: start..<frame.endIndex)
            var end = next?.lowerBound ?? frame.endIndex
            while end > start && frame[end - 1] == 0 { end -= 1 }
            guard end - start >= (hevc ? 2 : 1) else { throw CocoaError(.fileReadCorruptFile) }
            let unit = frame[start..<end]
            let type = hevc ? (frame[start] >> 1) & 0x3f : frame[start] & 0x1f
            switch (hevc, type) {
            case (true, 32):
                if unit != vps { vps = Data(unit); reset() }
            case (false, 7), (true, 33):
                if unit != sps { sps = Data(unit); reset() }
            case (false, 8), (true, 34):
                if unit != pps { pps = Data(unit); reset() }
            case (false, 1), (false, 5), (true, 0...9), (true, 16...21):
                // Preserve every slice of the same picture. HEVC BLA, IDR and CRA start a new chain.
                keyframe = keyframe || (hevc ? type >= 16 : type == 5)
                withUnsafeBytes(of: UInt32(unit.count).bigEndian) { sampleData.append(contentsOf: $0) }
                sampleData.append(unit)
            default:
                break
            }
            guard let following = next else { break }
            prefix = following
        }
        guard !sampleData.isEmpty else { return nil }
        if session == nil {
            // A P-frame from the old orientation cannot start a new reference chain.
            guard keyframe, !sps.isEmpty, !pps.isEmpty, !hevc || !vps.isEmpty else { return nil }
            try start()
        }
        guard let decoder = session, let description = format else { throw CocoaError(.fileReadCorruptFile) }
        let block = try CMBlockBuffer(length: sampleData.count)
        try sampleData.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
        let sample = try CMSampleBuffer(dataBuffer: block, formatDescription: description, numSamples: 1,
                                        sampleTimings: [], sampleSizes: [sampleData.count])
        // No asynchronous decompression or temporal reordering. The callback runs before return.
        var pixel: CVPixelBuffer?
        var result = noErr
        let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) {
            error, _, buffer, _, _ in
            result = error
            pixel = buffer
        }
        guard status == noErr && result == noErr else {
            reset()
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status == noErr ? result : status))
        }
        return pixel
    }
}
