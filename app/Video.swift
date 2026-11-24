// Video: Annex-B HEVC frames from a helper, shown on an AVSampleBufferDisplayLayer as soon as each one arrives
// (no clock, no buffering). Both helpers send the same frames, so this one path serves the simulator and the iPhone.
import AVFoundation
import CoreMedia

final class Video {
    let layer = AVSampleBufferDisplayLayer()
    /// Runs on the main thread when the picture size changes.
    var onSize: ((CGSize) -> Void)?
    /// Runs on the reader thread when the decoder needs a key frame.
    var onNeedKeyFrame: (() -> Void)?
    private(set) var frames = 0
    private var format: CMVideoFormatDescription?
    private var params: [[UInt8]] = []
    private var waitForKey = true

    init() {
        layer.videoGravity = .resize  // the view sizes the layer to the picture's aspect ratio
    }

    /// Runs on the helper's reader thread.
    func feed(_ frame: [UInt8], key: Bool) {
        let renderer = layer.sampleBufferRenderer
        if renderer.status == .failed {
            NSLog("tapper: video decode failed (%@), asking for a key frame", String(describing: renderer.error))
            renderer.flush()
            waitForKey = true
            onNeedKeyFrame?()
        }
        let units = annexBUnits(frame)
        if key {
            let ps = units.filter { (32...34).contains(nalType($0)) }  // VPS, SPS, PPS
            if !ps.isEmpty, ps != params, let f = makeFormat(ps) {
                params = ps
                format = f
                let d = CMVideoFormatDescriptionGetDimensions(f)
                DispatchQueue.main.async { self.onSize?(CGSize(width: Int(d.width), height: Int(d.height))) }
            }
            waitForKey = false
        }
        guard !waitForKey, let format else { return }
        var data: [UInt8] = []
        for u in units where !(32...34).contains(nalType(u)) {
            withUnsafeBytes(of: UInt32(u.count).bigEndian) { data.append(contentsOf: $0) }
            data.append(contentsOf: u)
        }
        guard !data.isEmpty, let sample = makeSample(data, format) else { return }
        renderer.enqueue(sample)
        frames += 1
    }
}

/// Splits Annex-B data into NAL units without their start codes.
func annexBUnits(_ b: [UInt8]) -> [[UInt8]] {
    var units: [[UInt8]] = []
    var start = -1, i = 0
    func close(_ end: Int) {
        var e = end
        while e > start && b[e - 1] == 0 { e -= 1 }  // the leading zero of the next 4-byte start code
        if e > start { units.append(Array(b[start..<e])) }
    }
    while i + 2 < b.count {
        if b[i] == 0 && b[i + 1] == 0 && b[i + 2] == 1 {
            if start >= 0 { close(i) }
            i += 3
            start = i
        } else {
            i += 1
        }
    }
    if start >= 0 { close(b.count) }
    return units
}

func nalType(_ unit: [UInt8]) -> UInt8 { unit.isEmpty ? 255 : (unit[0] >> 1) & 0x3f }

func makeFormat(_ ps: [[UInt8]]) -> CMVideoFormatDescription? {
    let copies = ps.map { p -> UnsafeMutablePointer<UInt8> in
        let m = UnsafeMutablePointer<UInt8>.allocate(capacity: p.count)
        m.initialize(from: p, count: p.count)
        return m
    }
    defer { copies.forEach { $0.deallocate() } }
    var f: CMFormatDescription?
    let st = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
        allocator: kCFAllocatorDefault, parameterSetCount: ps.count,
        parameterSetPointers: copies.map { UnsafePointer($0) }, parameterSetSizes: ps.map(\.count),
        nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &f)
    return st == noErr ? f : nil
}

/// One length-prefixed frame as a sample that the layer shows at once.
func makeSample(_ data: [UInt8], _ format: CMVideoFormatDescription) -> CMSampleBuffer? {
    var block: CMBlockBuffer?
    guard CMBlockBufferCreateWithMemoryBlock(
              allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count, blockAllocator: kCFAllocatorDefault,
              customBlockSource: nil, offsetToData: 0, dataLength: data.count, flags: kCMBlockBufferAssureMemoryNowFlag,
              blockBufferOut: &block) == kCMBlockBufferNoErr,
          let block,
          CMBlockBufferReplaceDataBytes(with: data, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count) == kCMBlockBufferNoErr
    else { return nil }
    var sample: CMSampleBuffer?
    var size = data.count
    guard CMSampleBufferCreateReady(
              allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
              sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1, sampleSizeArray: &size,
              sampleBufferOut: &sample) == noErr,
          let sample,
          let atts = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(atts) > 0
    else { return nil }
    let dict = unsafeBitCast(CFArrayGetValueAtIndex(atts, 0), to: CFMutableDictionary.self)
    CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                         Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
    return sample
}
