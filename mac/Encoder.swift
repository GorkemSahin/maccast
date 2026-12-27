import CoreMedia
import Foundation
import VideoToolbox

/// Hardware encoder. Output is Annex B with parameter sets before each key frame.
final class Encoder {
    let hevc: Bool, fps: Int
    /// Overrides the choice below, for measurements.
    static var lowLatency: Bool?
    private var s: VTCompressionSession!
    /// timestamp, data (nil if the encoder dropped the frame), is key frame
    var onFrame: (Int64, Data?, Bool) -> Void = { _, _, _ in }

    init(_ q: Quality, bitrate: Int) throws {
        hevc = q.hevc
        fps = q.fps
        let (width, height) = q.size, lowLatency = Encoder.lowLatency ?? !q.film
        var spec: [CFString: Any] = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true]
        // Keeps every frame close to the average size, so a sudden screen change does not flood the Wi-Fi.
        // Film mode has a buffer for that, and the normal mode gives a clearly better picture at the same bitrate.
        if lowLatency { spec[kVTVideoEncoderSpecification_EnableLowLatencyRateControl] = true }
        let st = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
            codecType: hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264, encoderSpecification: spec as CFDictionary,
            imageBufferAttributes: nil, compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        guard st == noErr else { throw NSError(domain: "Encoder", code: Int(st)) }
        set(kVTCompressionPropertyKey_RealTime, true)
        set(kVTCompressionPropertyKey_AllowFrameReordering, false)
        set(kVTCompressionPropertyKey_ExpectedFrameRate, q.fps)
        set(kVTCompressionPropertyKey_MaxKeyFrameInterval, 36000)
        // Without a floor the normal mode always spends the whole bitrate, even when nobody can see the difference.
        if !lowLatency { set(kVTCompressionPropertyKey_MinAllowedFrameQP, 14) }
        set(kVTCompressionPropertyKey_ProfileLevel, hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_High_AutoLevel)
        set(kVTCompressionPropertyKey_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2)
        set(kVTCompressionPropertyKey_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2)
        set(kVTCompressionPropertyKey_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        setBitrate(bitrate)
        VTCompressionSessionPrepareToEncodeFrames(s)
    }

    private func set(_ k: CFString, _ v: Any) { VTSessionSetProperty(s, key: k, value: v as CFTypeRef) }
    func setBitrate(_ b: Int) { set(kVTCompressionPropertyKey_AverageBitRate, b) }

    func encode(_ pb: CVPixelBuffer, ts: Int64, key: Bool) {
        let opts = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let st = VTCompressionSessionEncodeFrame(s, imageBuffer: pb, presentationTimeStamp: CMTime(value: ts, timescale: 1_000_000),
            duration: CMTime(value: 1, timescale: Int32(fps)), frameProperties: opts, infoFlagsOut: nil) { [weak self] st, _, sb in
            guard let self else { return }
            guard st == noErr, let sb, let d = self.annexB(sb) else { return self.onFrame(ts, nil, false) }
            self.onFrame(ts, d.0, d.1)
        }
        if st != noErr { onFrame(ts, nil, false) }
    }

    func stop() { VTCompressionSessionInvalidate(s) }

    private func annexB(_ sb: CMSampleBuffer) -> (Data, Bool)? {
        guard let bb = CMSampleBufferGetDataBuffer(sb), let fmt = CMSampleBufferGetFormatDescription(sb) else { return nil }
        let att = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]])?.first
        let key = !((att?[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
        let start: [UInt8] = [0, 0, 0, 1]
        var out = Data()
        if key {
            var n = 0
            let get = hevc ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex : CMVideoFormatDescriptionGetH264ParameterSetAtIndex
            _ = get(fmt, 0, nil, nil, &n, nil)
            for i in 0..<n {
                var p: UnsafePointer<UInt8>?, len = 0
                if get(fmt, i, &p, &len, nil, nil) == noErr, let p {
                    var set = Data(bytes: p, count: len)
                    // Type 33 is the SPS. Without a frame rate in it, the TV shows 60 fps like a 24 fps film. See FrameRate.swift.
                    if hevc, set[0] >> 1 & 63 == 33, let better = withFrameRate(set, fps: UInt32(fps)) { set = better }
                    out.append(contentsOf: start)
                    out.append(set)
                }
            }
        }
        let head = out.count, len = CMBlockBufferGetDataLength(bb)
        out.count += len
        out.withUnsafeMutableBytes { raw in
            let b = raw.baseAddress!.advanced(by: head).assumingMemoryBound(to: UInt8.self)
            CMBlockBufferCopyDataBytes(bb, atOffset: 0, dataLength: len, destination: b)
            var i = 0
            while i + 4 <= len {
                let n = Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3])
                b[i] = 0; b[i + 1] = 0; b[i + 2] = 0; b[i + 3] = 1
                i += 4 + n
            }
        }
        // An access unit delimiter after the frame tells the decoder that the frame is complete.
        out.append(contentsOf: hevc ? [0, 0, 0, 1, 0x46, 0x01, 0x50] : [0, 0, 0, 1, 0x09, 0xF0])
        return (out, key)
    }
}
