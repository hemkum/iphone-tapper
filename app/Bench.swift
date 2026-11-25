// Bench: `Tapper --bench [sim] [trials]` measures latency on the iPhone (or the simulator) and prints it. No window.
// Run it on the lock screen or the home screen. Each trial drags 15% to the right and back before it lifts, so the
// screen only peeks and snaps back: nothing opens. (Injected touches cannot do the home gesture.)
// `Tapper --bench [sim] --look <file.png> [--size <px>]` sends no touch: it only saves the phone's picture (400 px tall).
// `--home` presses the iPhone's Home button first (device helper only).
//   1. Transport: 200 request/reply round trips to dtuhidd (the helper's --rtt). A touch report takes about half.
//   2. Round trip: a finger moves on the home screen. The time until the Mac has a frame that shows the home screen
//      moving: Mac -> touch on the phone -> render -> screen capture -> encode -> USB -> Mac.
import CoreImage
import CoreMedia
import Foundation
import VideoToolbox

private struct Frame {
    let arrived: UInt64  // ns, when the frame came out of the helper's pipe
    let decoded: UInt64  // ns, when the Mac finished decoding it
    let sig: [UInt8]     // coarse luma grid of the picture
}

private func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
private func ms(_ ns: UInt64) -> Double { Double(ns) / 1e6 }

final class Bench {
    private let lock = NSLock()
    private var frames: [Frame] = []  // the newest 400, under lock
    private var lastImage: CVPixelBuffer?  // under lock
    private var decoder: VTDecompressionSession?
    private var format: CMVideoFormatDescription?
    private var params: [[UInt8]] = []
    private let ready = DispatchSemaphore(value: 0)
    private var failed = false

    /// Runs the whole bench on the calling (main) thread. Returns false when it could not run.
    func run(device: Bool, trials: Int, look: String?, drag: Bool = false, home: Bool = false, size: Double = 400) -> Bool {
        setvbuf(stdout, nil, _IOLBF, 0)
        let name = device ? "tapper-helper" : "simhelper"
        guard let url = Bundle.main.url(forAuxiliaryExecutable: name) else {
            print("\(name) is not in the app: run app/build.sh")
            return false
        }
        let helper: Helper
        do {
            helper = try Helper(url, arguments: ["--app", "--rtt", "200"], onMessage: { [self] tag, body in
                if tag == UInt8(ascii: "S") {
                    let text = String(decoding: body, as: UTF8.self)
                    print("  \(name): \(text)")
                    if text.hasPrefix("error") { failed = true }
                    if text == "ready" || failed { ready.signal() }
                } else if tag == UInt8(ascii: "K") || tag == UInt8(ascii: "F") {
                    feed(body, key: tag == UInt8(ascii: "K"), arrived: now())
                }
            }, onExit: { _ in })
        } catch {
            print("cannot start \(name): \(error)")
            return false
        }
        defer { helper.stop() }
        guard ready.wait(timeout: .now() + 60) == .success, !failed else { return false }
        helper.send("k")
        if home {  // the Home button: injected touches cannot do the home gesture
            helper.send("b 12 64 1")
            Thread.sleep(forTimeInterval: 0.1)
            helper.send("b 12 64 0")
        }
        Thread.sleep(forTimeInterval: 1.5)
        guard latest() != nil else {
            print("no video arrived")
            return false
        }
        if let look {
            if drag {  // hold a finger dragged to the right while the picture is taken, to see a touch land
                for i in 0...10 {
                    helper.send(touch(0.5 + 0.03 * Double(i), 0.55))
                    Thread.sleep(forTimeInterval: 0.02)
                }
                Thread.sleep(forTimeInterval: 0.5)
            }
            defer {
                if drag {
                    helper.send(touch(0.5, 0.55))
                    Thread.sleep(forTimeInterval: 0.1)
                    helper.send("u 0")
                }
            }
            lock.lock()
            let image = lastImage
            lock.unlock()
            guard let image else { return false }
            let ci = CIImage(cvPixelBuffer: image)
            let k = min(1, size / ci.extent.height)  // --size: picture height in pixels (default 400, small)
            let small = ci.transformed(by: CGAffineTransform(scaleX: k, y: k))
            do {
                try CIContext().writePNGRepresentation(of: small, to: URL(fileURLWithPath: look), format: .RGBA8,
                                                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            } catch {
                print("cannot write \(look): \(error)")
                return false
            }
            print("saved the phone's picture to \(look)")
            return true
        }
        var arrive: [Double] = [], decode: [Double] = [], gaps: [Double] = []
        var misses = 0
        for _ in 0..<trials {
            helper.send(touch(0.5, 0.55))
            Thread.sleep(forTimeInterval: 0.25)  // longer than the icon highlight delay, shorter than a long press
            guard let base = latest()?.sig else { break }
            let t0 = now()
            helper.send(touch(0.65, 0.55))  // rightward only: leftward on the lock screen would peek at the camera
            var hit: Frame?
            while hit == nil && now() - t0 < 1_000_000_000 {
                hit = firstChange(after: t0, from: base)
                if hit == nil { usleep(250) }
            }
            helper.send(touch(0.5, 0.55))  // back to the start, then lift with no speed: the page snaps back
            Thread.sleep(forTimeInterval: 0.1)
            helper.send("u 0")
            Thread.sleep(forTimeInterval: 0.8)
            guard let hit else {
                misses += 1
                continue
            }
            arrive.append(ms(hit.arrived - t0))
            decode.append(ms(hit.decoded - t0))
            gaps += frameGaps(from: t0, to: t0 + 400_000_000)
        }
        print("")
        print("Round trip, finger move -> moved frame at the Mac:   \(summary(arrive))")
        print("Round trip, finger move -> moved frame decoded:      \(summary(decode))")
        print("Video frame gap while moving:                        \(summary(gaps))")
        print("Missed trials (no visible move within 1 s): \(misses) of \(trials)")
        return true
    }

    private func touch(_ x: Double, _ y: Double) -> String { "d 0 \(Int(x * 65535)) \(Int(y * 65535))" }

    private func latest() -> Frame? {
        lock.lock()
        defer { lock.unlock() }
        return frames.last
    }

    private func firstChange(after t: UInt64, from base: [UInt8]) -> Frame? {
        lock.lock()
        defer { lock.unlock() }
        return frames.first { $0.arrived > t && changed($0.sig, base) }
    }

    private func frameGaps(from a: UInt64, to b: UInt64) -> [Double] {
        lock.lock()
        let t = frames.map(\.arrived).filter { $0 >= a && $0 <= b }
        lock.unlock()
        return zip(t.dropFirst(), t).map { ms($0 - $1) }
    }

    /// Runs on the helper's reader thread: decodes each frame and keeps its signature.
    private func feed(_ frame: [UInt8], key: Bool, arrived: UInt64) {
        let units = annexBUnits(frame)
        if key {
            let ps = units.filter { (32...34).contains(nalType($0)) }
            if !ps.isEmpty, ps != params, let f = makeFormat(ps) {
                params = ps
                format = f
                if let d = decoder { VTDecompressionSessionInvalidate(d) }
                decoder = nil
                let attrs = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange] as CFDictionary
                VTDecompressionSessionCreate(allocator: nil, formatDescription: f, decoderSpecification: nil,
                                             imageBufferAttributes: attrs, outputCallback: nil, decompressionSessionOut: &decoder)
            }
        }
        guard let decoder, let format else { return }
        var data: [UInt8] = []
        for u in units where !(32...34).contains(nalType(u)) {
            withUnsafeBytes(of: UInt32(u.count).bigEndian) { data.append(contentsOf: $0) }
            data.append(contentsOf: u)
        }
        guard !data.isEmpty, let sample = makeSample(data, format) else { return }
        VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { [self] status, _, image, _, _ in
            guard status == noErr, let image else { return }
            let f = Frame(arrived: arrived, decoded: now(), sig: signature(image))
            lock.lock()
            lastImage = image
            frames.append(f)
            if frames.count > 400 { frames.removeFirst(frames.count - 400) }
            lock.unlock()
        }
    }
}

/// A 16 x 32 grid of mean luma over the picture without its status bar and home indicator (10% to 90% height).
private func signature(_ pb: CVPixelBuffer) -> [UInt8] {
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let w = CVPixelBufferGetWidthOfPlane(pb, 0), h = CVPixelBufferGetHeightOfPlane(pb, 0)
    let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
    guard let base = CVPixelBufferGetBaseAddressOfPlane(pb, 0)?.assumingMemoryBound(to: UInt8.self) else { return [] }
    let cols = 16, rows = 32
    var sig: [UInt8] = []
    for r in 0..<rows {
        for c in 0..<cols {
            var sum = 0
            for j in 0..<4 {
                for i in 0..<4 {
                    let x = ((c * 4 + i) * 2 + 1) * w / (cols * 8)
                    let y = h / 10 + ((r * 4 + j) * 2 + 1) * (h * 8 / 10) / (rows * 8)
                    sum += Int(base[y * stride + x])
                }
            }
            sig.append(UInt8(sum / 16))
        }
    }
    return sig
}

/// Changed when at least 2% of the grid cells moved by more than 12 luma levels (encoder noise stays below that).
private func changed(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    a.count == b.count && zip(a, b).filter { abs(Int($0) - Int($1)) > 12 }.count >= max(1, a.count / 50)
}

private func summary(_ v: [Double]) -> String {
    guard !v.isEmpty else { return "no data" }
    let s = v.sorted()
    let q = { (p: Double) in s[Int((Double(s.count - 1) * p).rounded())] }
    return String(format: "min %5.1f  p50 %5.1f  p95 %5.1f  max %5.1f ms  (n=%d)", s[0], q(0.5), q(0.95), s[s.count - 1], s.count)
}

// MARK: remote driver

extension Bench {
    /// `Tapper --remote <dir>`: one long USB session (with video) for an agent that drives the phone by pictures.
    /// Commands go one per line into the FIFO <dir>/in. Each finished command appends a line to <dir>/out.
    ///   rot <0|90|180|270>              how the picture turns upright (a landscape game: 90 or 270)
    ///   snap <file> [long side px]      the newest frame as PNG, upright (default 1400 px)
    ///   tap <u> <v> [ms]                u, v: 0...1 of the upright picture from its top-left (default 80 ms)
    ///   swipe <u1> <v1> <u2> <v2> [ms]  one finger from 1 to 2 (default 300 ms)
    ///   down <id> <u> <v>, up <id>      finger 0...4 held or lifted
    ///   home, quit
    func remote(dir: String) -> Bool {
        setvbuf(stdout, nil, _IOLBF, 0)
        guard let url = Bundle.main.url(forAuxiliaryExecutable: "tapper-helper") else {
            print("tapper-helper is not in the app")
            return false
        }
        let helper: Helper
        do {
            helper = try Helper(url, arguments: ["--app"], onMessage: { [self] tag, body in
                if tag == UInt8(ascii: "S") {
                    let text = String(decoding: body, as: UTF8.self)
                    print("  helper: \(text)")
                    if text.hasPrefix("error") { failed = true }
                    if text == "ready" || failed { ready.signal() }
                } else if tag == UInt8(ascii: "K") || tag == UInt8(ascii: "F") {
                    feed(body, key: tag == UInt8(ascii: "K"), arrived: now())
                }
            }, onExit: { _ in })
        } catch {
            print("cannot start the helper: \(error)")
            return false
        }
        defer { helper.stop() }
        guard ready.wait(timeout: .now() + 60) == .success, !failed else { return false }
        helper.send("k")
        let fifo = dir + "/in", outPath = dir + "/out"
        unlink(fifo)
        guard mkfifo(fifo, 0o600) == 0, let input = fopen(fifo, "r+") else {
            print("cannot make \(fifo)")
            return false
        }
        FileManager.default.createFile(atPath: outPath, contents: nil)
        guard let out = FileHandle(forWritingAtPath: outPath) else { return false }
        var rot = 0
        func native(_ u: Double, _ v: Double) -> String {
            let (x, y) = toNative(min(max(u, 0), 1), min(max(v, 0), 1), rot)
            return "\(Int(x * 65535)) \(Int(y * 65535))"
        }
        print("remote ready: commands to \(fifo)")
        var buf = [CChar](repeating: 0, count: 512)
        while fgets(&buf, 512, input) != nil {
            let f = String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").map(String.init)
            guard let cmd = f.first else { continue }
            let n = f.dropFirst().compactMap(Double.init)
            var reply = "ok \(f.joined(separator: " "))"
            switch cmd {
            case "rot":
                rot = Int(n.first ?? 0)
            case "snap":
                reply = snap(f.count > 1 ? f[1] : dir + "/snap.png", size: f.count > 2 ? Double(f[2]) ?? 1400 : 1400, rot: rot)
            case "tap" where n.count >= 2:
                helper.send("d 4 \(native(n[0], n[1]))")
                usleep(useconds_t((n.count > 2 ? n[2] : 80) * 1000))
                helper.send("u 4")
            case "swipe" where n.count >= 4:
                let ms = n.count > 4 ? n[4] : 300, steps = max(2, Int(ms / 16))
                for i in 0...steps {
                    let k = Double(i) / Double(steps)
                    helper.send("d 4 \(native(n[0] + (n[2] - n[0]) * k, n[1] + (n[3] - n[1]) * k))")
                    usleep(16_000)
                }
                helper.send("u 4")
            case "down" where n.count >= 3:
                helper.send("d \(Int(n[0])) \(native(n[1], n[2]))")
            case "up" where n.count >= 1:
                helper.send("u \(Int(n[0]))")
            case "home":
                helper.send("b 12 64 1")
                usleep(100_000)
                helper.send("b 12 64 0")
            case "quit":
                out.write(Data("ok quit\n".utf8))
                return true
            default:
                reply = "bad \(f.joined(separator: " "))"
            }
            out.write(Data((reply + "\n").utf8))
        }
        return true
    }

    /// The newest frame, turned upright, as a PNG. Returns the reply line.
    private func snap(_ path: String, size: Double, rot: Int) -> String {
        lock.lock()
        let image = lastImage
        lock.unlock()
        guard let image else { return "bad snap: no video yet" }
        var ci = CIImage(cvPixelBuffer: image).transformed(by: CGAffineTransform(rotationAngle: CGFloat(rot) * .pi / 180))
        ci = ci.transformed(by: CGAffineTransform(translationX: -ci.extent.minX, y: -ci.extent.minY))
        let k = min(1, size / max(ci.extent.width, ci.extent.height))
        ci = ci.transformed(by: CGAffineTransform(scaleX: k, y: k))
        do {
            try CIContext().writePNGRepresentation(of: ci, to: URL(fileURLWithPath: path), format: .RGBA8,
                                                   colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        } catch {
            return "bad snap: \(error)"
        }
        return "ok snap \(path)"
    }
}
