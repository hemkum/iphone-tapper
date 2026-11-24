// TouchLab: a test pad for Tapper. Four game buttons (A B X Y) and a joystick show every tap, hold,
// multi-finger press and drag, with the same numbers for a finger and for a touch from the Mac.
// For each new touch it shows the iOS delivery delay: touch timestamp (the HID event) -> this app.
// Mac link: TCP port 7777 on loopback, which the Mac reaches over USB through usbmuxd.
//   Mac -> phone: "p <mac ns>"   phone -> Mac: "p <mac ns> <phone ns>"   (clock sync)
//   phone -> Mac, every touch phase: "e <b|m|e|c> <id> <x> <y> <hid ns> <delivered ns> <radius> <force> <vx> <vy>".
//     x, y: 0...1 of the screen in its native portrait orientation (what the Mac sends). vx, vy: 0...1 of the view
//     as the user sees it (landscape when the app is in landscape).
//   Mac -> phone: "o p" | "o l" | "o r" turns the app to portrait, landscape left or landscape right.
import Network
import QuartzCore
import SwiftUI
import UIKit

@main
struct TouchLabApp: App {
    var body: some Scene {
        WindowGroup {
            Pad()
                .ignoresSafeArea()
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
                .defersSystemGestures(on: .all)
        }
    }
}

struct Pad: UIViewRepresentable {
    func makeUIView(context: Context) -> PadView { PadView() }
    func updateUIView(_ view: PadView, context: Context) {}
}

final class PadView: UIView {
    private struct GameButton {
        let name: String
        let center: CGPoint  // 0...1 of the view
        var taps = 0
        var downSince: CFTimeInterval?
        var lastHold = 0.0
    }

    // Positions in 0...1 of the screen. The Mac probe uses the same numbers.
    private var buttons = [
        GameButton(name: "A", center: CGPoint(x: 0.78, y: 0.82)),
        GameButton(name: "B", center: CGPoint(x: 0.92, y: 0.72)),
        GameButton(name: "X", center: CGPoint(x: 0.64, y: 0.72)),
        GameButton(name: "Y", center: CGPoint(x: 0.78, y: 0.62)),
    ]
    private let stick = CGPoint(x: 0.27, y: 0.75)
    private var knob = CGVector.zero  // joystick deflection, -1...1
    private var owner: [ObjectIdentifier: Int] = [:]  // touch -> button index, or -1 for the joystick
    private var live: [ObjectIdentifier: (id: Int, at: CGPoint)] = [:]
    private var nextID = 0
    private var lags: [Double] = []  // ms, touch timestamp -> delivered, newest 30 touch-downs
    private var last = "Touch a button or the stick"
    private let link = MacLink()
    private var ticker: CADisplayLink?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .black
        contentMode = .redraw
        link.onChange = { [weak self] in self?.setNeedsDisplay() }
        link.onCommand = { [weak self] in self?.orient($0) }
        link.start()
        ticker = CADisplayLink(target: self, selector: #selector(tick))
        ticker?.add(to: .main, forMode: .common)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// "o p" / "o l" / "o r" from the Mac: portrait, landscape left, landscape right.
    private func orient(_ line: String) {
        let mask: UIInterfaceOrientationMask = line.hasSuffix("r") ? .landscapeRight : line.hasSuffix("l") ? .landscapeLeft : .portrait
        window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }

    @objc private func tick() {
        if buttons.contains(where: { $0.downSince != nil }) { setNeedsDisplay() }  // live hold timers
    }

    private var buttonRadius: CGFloat { bounds.width * 0.085 }
    private var stickRadius: CGFloat { bounds.width * 0.17 }
    private func point(_ n: CGPoint) -> CGPoint { CGPoint(x: n.x * bounds.width, y: n.y * bounds.height) }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { handle(touches, "b") }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { handle(touches, "m") }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { handle(touches, "e") }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { handle(touches, "c") }

    private func handle(_ touches: Set<UITouch>, _ phase: String) {
        let now = CACurrentMediaTime()
        for t in touches {
            let key = ObjectIdentifier(t)
            let p = t.location(in: self)
            if phase == "b" {
                live[key] = (nextID, p)
                nextID += 1
            }
            guard let id = live[key]?.id else { continue }
            let lag = (now - t.timestamp) * 1000
            let space = window?.windowScene?.screen.fixedCoordinateSpace
            let fixed = space.map { convert(p, to: $0) } ?? p
            let size = space?.bounds.size ?? bounds.size
            link.send(String(format: "e %@ %d %.5f %.5f %.0f %.0f %.2f %.3f %.5f %.5f\n", phase, id, fixed.x / size.width,
                             fixed.y / size.height, t.timestamp * 1e9, now * 1e9, t.majorRadius, t.force,
                             p.x / bounds.width, p.y / bounds.height))
            switch phase {
            case "b":
                lags.append(lag)
                if lags.count > 30 { lags.removeFirst() }
                if let i = buttons.indices.first(where: { distance(point(buttons[$0].center), p) <= buttonRadius * 1.2 }) {
                    owner[key] = i
                    buttons[i].taps += 1
                    buttons[i].downSince = now
                } else if distance(point(stick), p) <= stickRadius * 1.4 {
                    owner[key] = -1
                    moveStick(to: p)
                }
                last = String(format: "touch %d down at %.0f,%.0f pt · iOS %.1f ms · radius %.1f", id, p.x, p.y, lag, t.majorRadius)
            case "m":
                live[key]?.at = p
                if owner[key] == -1 { moveStick(to: p) }
            default:
                if let i = owner[key] {
                    if i >= 0, let since = buttons[i].downSince {
                        buttons[i].lastHold = now - since
                        buttons[i].downSince = nil
                    } else if i == -1 {
                        knob = .zero
                    }
                }
                owner[key] = nil
                live[key] = nil
                last = "touch \(id) " + (phase == "c" ? "cancelled" : "up")
            }
        }
        setNeedsDisplay()
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    private func moveStick(to p: CGPoint) {
        let c = point(stick)
        var v = CGVector(dx: (p.x - c.x) / stickRadius, dy: (p.y - c.y) / stickRadius)
        let len = hypot(v.dx, v.dy)
        if len > 1 { v = CGVector(dx: v.dx / len, dy: v.dy / len) }
        knob = v
    }

    private func circle(_ c: CGPoint, _ r: CGFloat) -> UIBezierPath {
        UIBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
    }

    private func text(_ s: String, _ p: CGPoint, size: CGFloat = 15, color: UIColor = .white, centered: Bool = false) {
        let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold),
                                                    .foregroundColor: color]
        let s = s as NSString
        let size = s.size(withAttributes: attrs)
        s.draw(at: centered ? CGPoint(x: p.x - size.width / 2, y: p.y - size.height / 2) : p, withAttributes: attrs)
    }

    override func draw(_ rect: CGRect) {
        let p50 = lags.isEmpty ? 0 : lags.sorted()[lags.count / 2]
        text("TouchLab", CGPoint(x: 20, y: 64), size: 24)
        text("Touches down: \(live.count)", CGPoint(x: 20, y: 100))
        text(String(format: "iOS delivery p50: %.1f ms (last %d)", p50, lags.count), CGPoint(x: 20, y: 122))
        text(last, CGPoint(x: 20, y: 146), size: 12, color: .lightGray)
        text(link.connected ? "Mac link: connected" : "Mac link: waiting", CGPoint(x: 20, y: 166), size: 12,
             color: link.connected ? .systemGreen : .gray)

        let c = point(stick)
        UIColor(white: 0.18, alpha: 1).setFill()
        circle(c, stickRadius).fill()
        (owner.values.contains(-1) ? UIColor.systemTeal : UIColor(white: 0.55, alpha: 1)).setFill()
        circle(CGPoint(x: c.x + knob.dx * stickRadius, y: c.y + knob.dy * stickRadius), stickRadius * 0.42).fill()
        text(String(format: "stick %+.2f %+.2f", knob.dx, -knob.dy), CGPoint(x: c.x, y: c.y + stickRadius + 20),
             size: 12, color: .lightGray, centered: true)

        let now = CACurrentMediaTime()
        for b in buttons {
            let bc = point(b.center)
            (b.downSince != nil ? UIColor.systemGreen : UIColor(white: 0.25, alpha: 1)).setFill()
            circle(bc, buttonRadius).fill()
            text(b.name, bc, size: 26, centered: true)
            let hold = b.downSince.map { now - $0 } ?? b.lastHold
            text(String(format: "%d · %.2fs", b.taps, hold), CGPoint(x: bc.x, y: bc.y + buttonRadius + 11), size: 10,
                 color: .lightGray, centered: true)
        }

        for v in live.values {
            UIColor.systemYellow.setStroke()
            let ring = circle(v.at, 22)
            ring.lineWidth = 2
            ring.stroke()
            text("\(v.id)", CGPoint(x: v.at.x + 22, y: v.at.y - 34), size: 12, color: .systemYellow)
        }
    }
}

/// One Mac at a time, on loopback only: the Mac connects through usbmuxd, so no network permission is needed.
final class MacLink {
    var onChange: (() -> Void)?
    var onCommand: ((String) -> Void)?
    private(set) var connected = false
    private let queue = DispatchQueue(label: "touchlab.link")
    private var listener: NWListener?
    private var connection: NWConnection?

    func start() {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .loopback
        params.allowLocalEndpointReuse = true
        guard let l = try? NWListener(using: params, on: 7777) else { return }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.start(queue: queue)
        listener = l
    }

    func send(_ line: String) {
        queue.async { self.connection?.send(content: Data(line.utf8), completion: .idempotent) }
    }

    private func accept(_ c: NWConnection) {
        connection?.cancel()
        connection = c
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.set(true)
            case .failed, .cancelled: self?.set(false)
            default: break
            }
        }
        c.start(queue: queue)
        receive(c, Data())
    }

    private func set(_ on: Bool) {
        connected = on
        DispatchQueue.main.async { self.onChange?() }
    }

    private func receive(_ c: NWConnection, _ pending: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, done, error in
            var buf = pending
            if let data { buf.append(data) }
            while let nl = buf.firstIndex(of: 10) {
                let line = String(decoding: buf[buf.startIndex..<nl], as: UTF8.self)
                buf.removeSubrange(buf.startIndex...nl)
                if line.hasPrefix("p ") {
                    let reply = "\(line) \(UInt64(CACurrentMediaTime() * 1e9))\n"
                    c.send(content: Data(reply.utf8), completion: .idempotent)
                } else if line.hasPrefix("o ") {
                    DispatchQueue.main.async { self?.onCommand?(line) }
                }
            }
            if done || error != nil {
                c.cancel()
                return
            }
            self?.receive(c, buf)
        }
    }
}
