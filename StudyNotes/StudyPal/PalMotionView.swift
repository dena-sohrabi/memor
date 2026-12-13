import PencilKit
import UIKit

/// A temporary demonstration in the same coordinate space as PencilKit.
/// Saves and Undo only see the underlying drawing and written conclusions.
@MainActor
final class PalMotionView: UIView {
    enum Kind: String { case point, tangent, arrow, particles, highlight, transform }
    private let kind: Kind
    private let route: PalMotionPath
    private let color: UIColor
    private let unit: CGFloat
    private let focus: CGRect
    private let count: Int
    private let accelerated: Bool
    private var progress: CGFloat = 0
    private var stopped = false

    init?(input: [String: Any], origin: CGPoint, unit: CGFloat, frame: CGRect) {
        guard let kind = Kind(rawValue: input["kind"] as? String ?? ""),
              unit.isFinite, unit > 0, frame.width > 0, frame.height > 0 else { return nil }
        let text = kind == .highlight || kind == .transform
        guard let points = text ? [0.0,0,0,0] : input["path"] as? [Double],
              let route = PalMotionPath(points: points) else { return nil }
        self.route = route
        self.kind = kind
        self.unit = unit
        color = PalColor.parse(input["color"] as? String) ?? (kind == .highlight ? .systemYellow : .systemPink)
        count = max(1, min(12, (input["count"] as? NSNumber)?.intValue ?? 5))
        accelerated = input["accelerate"] as? Bool == true
        let from = min(0.98, max(0, (input["from"] as? Double ?? 0)/100))
        let to = max(from+0.02, min(1, (input["to"] as? Double ?? 100)/100))
        focus = CGRect(x: frame.minX-origin.x+from*frame.width, y: frame.minY-origin.y,
                       width: frame.width*(to-from), height: frame.height)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true
        backgroundColor = .clear
        isOpaque = false
        layer.anchorPoint = .zero
        // Use vector layers, never a backing image the size of the notebook.
        bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        layer.position = origin
    }
    required init?(coder: NSCoder) { nil }

    func play(on canvas: PKCanvasView, duration: Double) async {
        let origin = layer.position
        let reduced = UIAccessibility.isReduceMotionEnabled
        canvas.addSubview(self)
        defer { stop() }
        let start = CACurrentMediaTime()
        while !stopped, !Task.isCancelled, canvas.window != nil {
            let t = min(1, (CACurrentMediaTime()-start)/duration)
            let zoom = canvas.zoomScale
            transform = CGAffineTransform(scaleX: zoom, y: zoom)
            layer.position = CGPoint(x: origin.x*zoom, y: origin.y*zoom)
            progress = reduced ? 1 : min(1, t / 0.88)
            render()
            if t >= 1 { break }
            try? await Task.sleep(for: .milliseconds(reduced ? 90 : 17))
        }
    }

    func stop() { stopped = true; removeFromSuperview() }
    private let accent = CAShapeLayer()
    private let fill = CAShapeLayer()
    private func render() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if accent.superlayer == nil {
            layer.addSublayer(accent)
            layer.addSublayer(fill)
            accent.lineCap = .round
            accent.lineJoin = .round
            accent.fillColor = UIColor.clear.cgColor
            accent.strokeColor = color.cgColor
            accent.lineWidth = max(1.8, 0.85*unit)
            fill.fillColor = color.cgColor
        }
        let lines = UIBezierPath(), dots = UIBezierPath()
        let t = accelerated ? progress*progress : progress
        func scaled(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x*unit, y: point.y*unit)
        }
        let sample = route.sample(t)
        let p = scaled(sample.point)
        let dx = cos(sample.angle)*unit, dy = sin(sample.angle)*unit
        func dot(_ point: CGPoint, _ radius: CGFloat) {
            dots.append(UIBezierPath(ovalIn: CGRect(origin: point, size: .zero).insetBy(dx: -radius, dy: -radius)))
        }
        switch kind {
        case .point, .tangent:
            if kind == .tangent {
                lines.move(to: CGPoint(x: p.x-16*dx, y: p.y-16*dy))
                lines.addLine(to: CGPoint(x: p.x+16*dx, y: p.y+16*dy))
            }
            dot(p, 1.85*unit)
        case .arrow:
            lines.move(to: scaled(route.a))
            let control = CGPoint(x: route.a.x+t*(route.b.x-route.a.x), y: route.a.y+t*(route.b.y-route.a.y))
            lines.addQuadCurve(to: p, controlPoint: scaled(control))
            lines.move(to: CGPoint(x: p.x-4*dx+2*dy, y: p.y-4*dy-2*dx))
            lines.addLine(to: p)
            lines.addLine(to: CGPoint(x: p.x-4*dx-2*dy, y: p.y-4*dy+2*dx))
        case .particles:
            for i in 0..<count {
                let delay = CGFloat(i)/CGFloat(count)
                let f = min(1, max(0, t*1.46-delay*0.46))
                let loc = scaled(route.sample(f).point)
                let shift = (CGFloat(i)-CGFloat(count-1)/2)*3.7
                dot(CGPoint(x: loc.x-shift*dy, y: loc.y+shift*dx), 1.35*unit)
            }
        case .highlight, .transform:
            var box = focus.insetBy(dx: -2, dy: -2)
            if kind == .highlight { box.size.width *= progress }
            else { box.origin.y += progress * focus.height * 0.32 }
            dots.append(UIBezierPath(roundedRect: box, cornerRadius: 4))
            fill.opacity = kind == .highlight ? 0.32 : Float(0.26 * (1-progress))
        }
        accent.path = lines.cgPath
        fill.path = dots.cgPath
    }
}
