// Core: the saved mappings, coordinate math, the finger allocator and the helper process. No UI here.
import AppKit

/// One key bound to one screen spot, or a joystick (`stick`) bound to 4 keys. x and y are 0...1 in the phone's
/// native portrait orientation, which is the space the HID report uses.
struct Binding: Codable, Equatable {
    var key: UInt16    // macOS virtual key code: the physical key, the same on every keyboard layout. Unused by a stick.
    var label: String  // the key's name at bind time, shown on the marker. A stick: one character per direction.
    var x: Double
    var y: Double
    var stick: Stick? = nil
    var aim: Aim? = nil
    var tap: Bool? = nil  // true: a quick tap on key down (lifts after 50 ms) instead of holding while the key is held
    var layer: String? = nil  // "foot" or "vehicle" (Caps Lock on); nil: both

    /// A plain tap/hold spot: not a joystick, not an aim area.
    var isSpot: Bool { stick == nil && aim == nil }
}

/// Mouse look. While aiming, mouse moves drag a finger from this spot. When the finger gets `radius` away it
/// lifts and lands again at the spot, like a thumb swiping the camera area again and again.
struct Aim: Codable, Equatable {
    var radius: Double  // 0...1 of the phone's native width
    var speed: Double   // phone points the finger moves per Mac mouse point
}

/// Mouse buttons bind like keys, with codes above the keyboard's: left 1000, right 1001, middle 1002, then 1003...
let leftMouse: UInt16 = 1000

func mouseLabel(_ code: UInt16) -> String {
    let names = ["LMB", "RMB", "MMB"]
    let i = Int(code) - Int(leftMouse)
    return names.indices.contains(i) ? names[i] : "M\(i + 1)"
}

/// A random offset in phone points: normal, standard deviation `sd`, cut at 2.5 sd (Box-Muller). Human taps on the
/// same spot scatter like this. 0 gives no offset.
func gaussianOffset(_ sd: Double) -> (Double, Double) {
    guard sd > 0 else { return (0, 0) }
    let r = sd * min((-2 * log(Double.random(in: Double.ulpOfOne..<1))).squareRoot(), 2.5)
    let a = Double.random(in: 0..<(2 * Double.pi))
    return (r * cos(a), r * sin(a))
}

/// Moves an aim finger at `p` by a mouse delta (Mac points, as the picture shows it, y down). Returns nil when the
/// finger would leave the aim circle around `c`. `phonePoints` is the phone's native size in points.
func aimStep(from p: (Double, Double), center c: (Double, Double), delta: (Double, Double), aim: Aim, rotation: Int,
             phonePoints: (Double, Double)) -> (Double, Double)? {
    let (dx, dy) = toNativeDirection(delta.0 * aim.speed, delta.1 * aim.speed, rotation)
    let n = (p.0 + dx / phonePoints.0, p.1 + dy / phonePoints.1)
    let ox = (n.0 - c.0) * phonePoints.0, oy = (n.1 - c.1) * phonePoints.1
    return (ox * ox + oy * oy).squareRoot() > aim.radius * phonePoints.0 ? nil : n
}

/// A joystick driven by 4 keys. Its finger goes down at the binding's spot and moves `radius` toward the held keys.
struct Stick: Codable, Equatable {
    var keys: [UInt16]  // up, left, down, right, as the picture shows them
    var radius: Double  // 0...1 of the phone's native width (its short side)
}

/// A direction as the picture shows it (y down) to the phone's native direction.
func toNativeDirection(_ u: Double, _ v: Double, _ rot: Int) -> (Double, Double) {
    switch rot {
    case 90: return (-v, u)
    case 180: return (-u, -v)
    case 270: return (v, -u)
    default: return (u, v)
    }
}

/// Where a stick's finger goes while these keys are held: its spot plus `radius` toward them (diagonals too).
/// `aspect` is the phone's native width / height: it keeps the circle round.
func stickPoint(_ b: Binding, _ held: Set<UInt16>, rotation: Int, aspect: Double) -> (Double, Double) {
    guard let s = b.stick else { return (b.x, b.y) }
    let dirs: [(Double, Double)] = [(0, -1), (-1, 0), (0, 1), (1, 0)]
    var u = 0.0, v = 0.0
    for (k, d) in zip(s.keys, dirs) where held.contains(k) {
        u += d.0
        v += d.1
    }
    let len = (u * u + v * v).squareRoot()
    guard len > 0 else { return (b.x, b.y) }
    let (dx, dy) = toNativeDirection(u / len, v / len, rotation)
    return (min(max(b.x + dx * s.radius, 0), 1), min(max(b.y + dy * s.radius * aspect, 0), 1))
}

struct Config: Codable {
    var bindings: [Binding] = []
    var rotation = 0     // picture rotation, degrees counterclockwise: 0, 90, 180 or 270
    var backend = "sim"  // "sim" (iOS Simulator) or "device" (iPhone over USB)
    var spread: Double? = nil  // phone points: random spread of each touch-down, like a human finger. nil or 0: exact
    var playVideo: Bool? = nil // iPhone: keep the screen picture while playing. nil/false: the phone sends no video then
    var profile: String? = nil // the game profile in use; its layout is also saved in profiles/<name>.json

    /// The current game's controls, as a profile saves them.
    var layout: Layout { Layout(bindings: bindings, rotation: rotation, spread: spread) }

    mutating func use(_ l: Layout) {
        bindings = l.bindings
        rotation = l.rotation
        spread = l.spread
    }

    /// ~/Library/Application Support/Tapper/config.json, or $TAPPER_CONFIG.
    static let url: URL = {
        if let path = ProcessInfo.processInfo.environment["TAPPER_CONFIG"] { return URL(fileURLWithPath: path) }
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Tapper")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("config.json")
    }()

    /// Returns the saved config and a warning. A file that does not parse is moved to config.bad.json,
    /// so the next save cannot destroy it.
    static func load() -> (Config, String?) {
        guard let data = try? Data(contentsOf: url) else { return (Config(), nil) }
        do {
            return (try JSONDecoder().decode(Config.self, from: data), nil)
        } catch {
            let bad = url.deletingPathExtension().appendingPathExtension("bad.json")
            try? FileManager.default.removeItem(at: bad)
            try? FileManager.default.moveItem(at: url, to: bad)
            return (Config(), "config did not parse, moved to \(bad.path)")
        }
    }

    func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Config.url, options: .atomic)
    }
}

/// One game's controls: what a profile saves, and the file that Export and Import share.
struct Layout: Codable {
    var bindings: [Binding] = []
    var rotation = 0
    var spread: Double? = nil

    init(bindings: [Binding] = [], rotation: Int = 0, spread: Double? = nil) {
        self.bindings = bindings
        self.rotation = rotation
        self.spread = spread
    }

    /// Values from a shared file, kept inside their ranges. Joysticks without 4 keys are dropped.
    func sanitized() -> Layout {
        func clamp(_ v: Double, _ lo: Double, _ hi: Double, _ fallback: Double) -> Double { v.isFinite ? min(max(v, lo), hi) : fallback }
        var l = self
        l.rotation = [0, 90, 180, 270].contains(rotation) ? rotation : 0
        l.spread = spread.map { clamp($0, 0, 20, 0) }
        l.bindings = bindings.filter { $0.stick == nil || $0.stick?.keys.count == 4 }.map { b in
            var b = b
            b.x = clamp(b.x, 0, 1, 0.5)
            b.y = clamp(b.y, 0, 1, 0.5)
            if let r = b.stick?.radius { b.stick?.radius = clamp(r, 0.03, 0.5, 0.12) }
            if let r = b.aim?.radius { b.aim?.radius = clamp(r, 0.03, 0.5, 0.25) }
            if let s = b.aim?.speed { b.aim?.speed = clamp(s, 0.1, 5, 1) }
            return b
        }
        return l
    }

    /// Missing fields take their defaults, so a hand-written or older shared file still imports.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        bindings = try c.decodeIfPresent([Binding].self, forKey: .bindings) ?? []
        rotation = try c.decodeIfPresent(Int.self, forKey: .rotation) ?? 0
        spread = try c.decodeIfPresent(Double.self, forKey: .spread)
    }
}

/// Game profiles: one layout file per game in profiles/, next to config.json.
enum Profiles {
    static var dir: URL { Config.url.deletingLastPathComponent().appendingPathComponent("profiles") }

    static func url(_ name: String) -> URL {
        dir.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + ".json")
    }

    static func names() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return files.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func load(_ name: String) throws -> Layout { try decodeLayout(Data(contentsOf: url(name))) }

    static func save(_ layout: Layout, as name: String) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try encodeLayout(layout).write(to: url(name), options: .atomic)
    }
}

func encodeLayout(_ layout: Layout) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(layout)
}

func decodeLayout(_ data: Data) throws -> Layout { try JSONDecoder().decode(Layout.self, from: data) }

/// A name not in `taken`: "BGMI", then "BGMI 2", "BGMI 3", ...
func uniqueName(_ base: String, taken: [String]) -> String {
    let base = base.isEmpty ? "Game" : base
    guard taken.contains(base) else { return base }
    var n = 2
    while taken.contains("\(base) \(n)") { n += 1 }
    return "\(base) \(n)"
}

/// A point of the picture as shown (0...1, y down) to the phone's native portrait point.
/// `rot` is the picture rotation in degrees counterclockwise.
func toNative(_ u: Double, _ v: Double, _ rot: Int) -> (Double, Double) {
    switch rot {
    case 90: return (1 - v, u)
    case 180: return (1 - u, 1 - v)
    case 270: return (v, 1 - u)
    default: return (u, v)
    }
}

/// The inverse of toNative.
func toShown(_ x: Double, _ y: Double, _ rot: Int) -> (Double, Double) {
    switch rot {
    case 90: return (y, 1 - x)
    case 180: return (1 - x, 1 - y)
    case 270: return (1 - y, x)
    default: return (x, y)
    }
}

/// The phone takes up to 5 fingers. Each source (a key code, or the mouse) holds at most one.
struct Fingers {
    private(set) var held: [Int: Int] = [:]  // source -> finger id
    private var next = 0

    /// Takes a free finger id for `source`. Returns nil when the source already holds one or all 5 are down.
    /// Round robin: a just-lifted id is reused last, so the helper never merges its lift with a new touch.
    mutating func take(_ source: Int) -> Int? {
        guard held[source] == nil else { return nil }
        for i in 0..<5 {
            let id = (next + i) % 5
            if !held.values.contains(id) {
                held[source] = id
                next = (id + 1) % 5
                return id
            }
        }
        return nil
    }

    mutating func drop(_ source: Int) -> Int? { held.removeValue(forKey: source) }
    mutating func dropAll() { held.removeAll() }
}

/// Names for keys whose characters do not show well on a marker.
let keyNames: [UInt16: String] = [
    36: "↩", 48: "⇥", 49: "Space", 123: "←", 124: "→", 125: "↓", 126: "↑",
    56: "⇧", 60: "R⇧", 59: "⌃", 62: "R⌃", 58: "⌥", 61: "R⌥",
    122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
    98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
]

/// Shift, Control and Option can be bound. They arrive as flagsChanged events. These device masks
/// (IOLLEvent.h NX_DEVICE*KEYMASK) tell left from right, and down from up.
let modifierMasks: [UInt16: UInt] = [56: 0x02, 60: 0x04, 59: 0x01, 62: 0x2000, 58: 0x20, 61: 0x40]

func keyLabel(_ e: NSEvent) -> String {
    if let name = keyNames[e.keyCode] { return name }
    if e.type == .keyDown, let c = e.charactersIgnoringModifiers, !c.isEmpty { return c.uppercased() }
    return "#\(e.keyCode)"
}

/// Runs one backend helper with --app: simhelper (simulator) or tapper-helper (iPhone over USB).
/// Commands go to its stdin, one line each. Its stdout carries [tag u8][len u32 LE][payload] messages.
/// Use it from the main thread only, except for the reader thread it starts.
final class Helper {
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private let fd: Int32
    private var stopped = false

    /// `onMessage` runs on the reader thread. `onExit` runs on the main thread.
    init(_ executable: URL, arguments: [String] = ["--app"], onMessage: @escaping (UInt8, [UInt8]) -> Void,
         onExit: @escaping (Int32) -> Void) throws {
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = input
        process.standardOutput = output
        process.terminationHandler = { p in DispatchQueue.main.async { onExit(p.terminationStatus) } }
        fd = input.fileHandleForWriting.fileDescriptor
        try process.run()
        let out = output.fileHandleForReading.fileDescriptor
        let reader = Thread {
            while let head = readExactly(out, 5) {
                let len = Int(head[1]) | Int(head[2]) << 8 | Int(head[3]) << 16 | Int(head[4]) << 24
                guard len < 1 << 26, let body = readExactly(out, len) else { break }
                onMessage(head[0], body)
            }
        }
        reader.qualityOfService = .userInteractive
        reader.start()
    }

    /// Sends one command with write(2): no buffering, so the helper can read it at once.
    func send(_ command: String) {
        guard !stopped else { return }
        let bytes = Array((command + "\n").utf8)
        _ = bytes.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    }

    /// Closes the helper's stdin: it lifts all fingers and exits. It is killed if it still runs after 3 s.
    func stop() {
        stopped = true
        try? input.fileHandleForWriting.close()
        let p = process
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if p.isRunning { p.terminate() } }
    }
}

/// Reads exactly n bytes. Returns nil at end of file.
func readExactly(_ fd: Int32, _ n: Int) -> [UInt8]? {
    var buf = [UInt8](repeating: 0, count: n)
    var got = 0
    while got < n {
        let r = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress! + got, n - got) }
        if r < 0 && errno == EINTR { continue }
        if r <= 0 { return nil }
        got += r
    }
    return buf
}

/// --selftest: checks the logic that has no UI. Prints "ok" or the failures.
func selfTest() -> Bool {
    var failures: [String] = []
    func check(_ ok: Bool, _ what: String) { if !ok { failures.append(what) } }
    for rot in [0, 90, 180, 270] {
        let (x, y) = toNative(0.2, 0.7, rot)
        let (u, v) = toShown(x, y, rot)
        check(abs(u - 0.2) < 1e-9 && abs(v - 0.7) < 1e-9, "rotation \(rot) round trip")
    }
    check(toNative(0, 1, 90) == (0, 0), "at 90 degrees the picture's bottom-left is the native top-left")
    var f = Fingers()
    check((0..<5).map { f.take($0) } == [0, 1, 2, 3, 4], "five fingers")
    check(f.take(9) == nil, "no sixth finger")
    check(f.take(0) == nil, "one finger per source")
    check(f.drop(1) == 1 && f.drop(1) == nil, "drop returns the finger once")
    var g = Fingers()
    _ = g.take(10)
    _ = g.drop(10)
    check(g.take(11) == 1, "a just-lifted id is not reused first")
    func near(_ a: (Double, Double), _ b: (Double, Double)) -> Bool { abs(a.0 - b.0) < 1e-9 && abs(a.1 - b.1) < 1e-9 }
    let s = Binding(key: .max, label: "WASD", x: 0.5, y: 0.5, stick: Stick(keys: [13, 0, 1, 2], radius: 0.1))
    check(near(stickPoint(s, [2], rotation: 0, aspect: 0.5), (0.6, 0.5)), "stick: D moves right")
    check(near(stickPoint(s, [13], rotation: 0, aspect: 0.5), (0.5, 0.45)), "stick: W moves up, scaled to stay round")
    check(near(stickPoint(s, [13, 2], rotation: 0, aspect: 1), (0.5 + 0.1 / 2.0.squareRoot(), 0.5 - 0.1 / 2.0.squareRoot())),
          "stick: W+D is a diagonal of the same length")
    check(near(stickPoint(s, [13, 1], rotation: 0, aspect: 1), (0.5, 0.5)), "stick: opposite keys cancel")
    check(near(stickPoint(s, [13], rotation: 90, aspect: 1), (0.6, 0.5)), "stick: at 90 degrees, screen up is native +x")
    let aim = Aim(radius: 0.25, speed: 1)
    let pts = (400.0, 800.0)
    let a1 = aimStep(from: (0.5, 0.5), center: (0.5, 0.5), delta: (10, 0), aim: aim, rotation: 0, phonePoints: pts)
    check(a1.map { near($0, (0.525, 0.5)) } == true, "aim: 10 mouse points right move the finger 10 phone points right")
    let a2 = aimStep(from: (0.5, 0.5), center: (0.5, 0.5), delta: (10, 0), aim: aim, rotation: 90, phonePoints: pts)
    check(a2.map { near($0, (0.5, 0.5125)) } == true, "aim: at 90 degrees, mouse right is native +y")
    check(aimStep(from: (0.7, 0.5), center: (0.5, 0.5), delta: (30, 0), aim: aim, rotation: 0, phonePoints: pts) == nil,
          "aim: leaving the circle returns nil (lift and land again)")
    check(mouseLabel(1001) == "RMB" && mouseLabel(1003) == "M4", "mouse button labels")
    check(uniqueName("BGMI", taken: ["BGMI", "BGMI 2"]) == "BGMI 3" && uniqueName("X", taken: []) == "X", "unique profile names")
    let layout = Layout(bindings: [s, Binding(key: 38, label: "J", x: 0.1, y: 0.2, tap: true)], rotation: 90, spread: 4)
    let back = try? decodeLayout(encodeLayout(layout))
    check(back?.bindings == layout.bindings && back?.rotation == 90 && back?.spread == 4, "profile layout round trip")
    check((try? decodeLayout(Data(#"{"bindings": [{"key": 1, "label": "S", "x": 0.5, "y": 0.5}]}"#.utf8)))?.rotation == 0,
          "a shared layout file without rotation or spread still imports")
    check(gaussianOffset(0) == (0, 0), "spread 0 is exact")
    check((0..<1000).allSatisfy { _ in let o = gaussianOffset(3); return (o.0 * o.0 + o.1 * o.1).squareRoot() <= 7.5 + 1e-9 },
          "spread stays within 2.5 standard deviations")
    let units = annexBUnits([0, 0, 0, 1, 0x40, 1, 0, 0, 1, 0x42, 1, 0, 0, 0, 0, 1, 0x26, 1, 0xAA])
    check(units == [[0x40, 1], [0x42, 1], [0x26, 1, 0xAA]], "Annex-B split")
    print(failures.isEmpty ? "ok" : failures.map { "FAIL: " + $0 }.joined(separator: "\n"))
    return failures.isEmpty
}
