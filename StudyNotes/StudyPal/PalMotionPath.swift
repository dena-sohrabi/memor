import Foundation

/// Zero to one along a line or quadratic Bézier. Points and control points
/// use PalInk's drawing coordinates. A constant acceleration starts at rest.
struct PalMotionPath {
    let a: CGPoint
    let b: CGPoint
    let c: CGPoint

    init?(points: [Double]) {
        guard [4, 6].contains(points.count), points.allSatisfy({ $0.isFinite && (-100...200).contains($0) }) else { return nil }
        a = CGPoint(x: points[0], y: points[1])
        c = CGPoint(x: points[points.count-2], y: points[points.count-1])
        b = points.count == 6 ? CGPoint(x: points[2], y: points[3]) : CGPoint(x: (a.x+c.x)/2, y: (a.y+c.y)/2)
    }

    func sample(_ t: CGFloat) -> (point: CGPoint, angle: CGFloat) {
        let u = min(1, max(0, t)), v = 1-u
        let p = CGPoint(x: v*v*a.x + 2*u*v*b.x + u*u*c.x, y: v*v*a.y + 2*u*v*b.y + u*u*c.y)
        let dx = v*(b.x-a.x) + u*(c.x-b.x)
        let dy = v*(b.y-a.y) + u*(c.y-b.y)
        return (p, atan2(dy, dx))
    }
}
