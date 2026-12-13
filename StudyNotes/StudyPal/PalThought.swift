import SwiftUI

/// What the study pal is doing with a tool ("Creating an image…"), as a
/// cartoon thought: a puffy cloud over her head, a little to one side,
/// with three dots growing from her head up to it. The dots pop out one
/// after another, then the cloud, and it all bobs gently while she works.
/// When she moves on to the next step, the words fade into the new ones
/// and the cloud grows or shrinks to fit. With Reduce Motion on, it only
/// fades in and keeps still.
struct PalThought: View {
    let activity: PalActivity
    let spot: PalThoughtSpot

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// How much of it has popped out: the dots one by one, then the cloud.
    @State private var popped = 0

    var body: some View {
        PalThoughtLayout(spot: spot) {
            ForEach(PalThoughtLayout.dotSizes.indices, id: \.self) { index in
                dot(index)
            }
            cloud
        }
        .task { await popOut() }
    }

    private func dot(_ index: Int) -> some View {
        let size = PalThoughtLayout.dotSizes[index]
        return Color.clear
            .frame(width: size, height: size)
            .glassEffect(.regular, in: .circle)
            .scaleEffect(popped > index ? 1 : 0.01)
            .opacity(popped > index ? 1 : 0)
            .modifier(PalBob(delay: Double(index) * 0.12))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var cloud: some View {
        HStack(spacing: 8) {
            PalStatusLine(activity: activity)
                .id(activity)
                .transition(.opacity)
                .allowsHitTesting(false)
            Button { Pal.shared.interrupt() } label: {
                Image(systemName: "stop.circle.fill")
                    .font(.title2)
                    .frame(width: 32, height: 32)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop answering")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 17)
        .glassEffect(.regular, in: PalCloud())
        .scaleEffect(popped > 3 ? 1 : 0.4, anchor: cloudAnchor)
        .opacity(popped > 3 ? 1 : 0)
        .modifier(PalBob(delay: 0.36))
    }

    /// It pops out of the corner nearest the dots.
    private var cloudAnchor: UnitPoint {
        let trailing = spot.side == .trailing
        return spot.isAbove
            ? UnitPoint(x: trailing ? 0.15 : 0.85, y: 1)
            : UnitPoint(x: trailing ? 0 : 1, y: 0.6)
    }

    private func popOut() async {
        guard !reduceMotion else {
            popped = 4
            return
        }
        for step in 1...4 {
            withAnimation(.spring(duration: 0.35, bounce: 0.45)) { popped = step }
            try? await Task.sleep(for: .milliseconds(90))
        }
    }
}

/// Where her thought goes, in the overlay's coordinates.
struct PalThoughtSpot: Equatable {
    /// The top middle of her head (or of the compose box, when that sits
    /// over her head).
    var head: CGPoint
    /// Half her head's width, for floating beside it.
    var headHalfWidth: CGFloat
    /// Which side of her head it floats to.
    var side: HorizontalEdge
    /// Over her head; otherwise beside it, when the top of the window is
    /// too close.
    var isAbove: Bool
    /// The highest the cloud's top can go.
    var top: CGFloat
    /// The lowest its bottom can go: the top of the compose box, when
    /// that's on the same side.
    var floor: CGFloat
}

/// Places the three dots (smallest first) and then the cloud: the dots
/// rise from her head, and the cloud sits past the biggest one. The cloud
/// stays on screen and clear of the compose box.
struct PalThoughtLayout: Layout {
    var spot: PalThoughtSpot

    static let dotSizes: [CGFloat] = [8, 12, 18]
    /// Room for the longest status, with the cloud's puffs around it.
    static let maxCloudWidth: CGFloat = 380
    /// From the top of her head to the cloud's bottom.
    static let rise: CGFloat = 74
    /// The cloud with one line in it, and the rise: how much room over her
    /// head it needs.
    static let roomNeeded: CGFloat = rise + 58
    private static let margin: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == Self.dotSizes.count + 1 else { return }
        let s: CGFloat = spot.side == .trailing ? 1 : -1
        let cloud = subviews[subviews.count - 1].sizeThatFits(
            ProposedViewSize(width: min(Self.maxCloudWidth, bounds.width - Self.margin * 2), height: nil)
        )

        // The dots' middles, from her head out, and the cloud's edge
        // nearest her.
        let dots: [CGPoint]
        let near: CGFloat
        var y: CGFloat
        if spot.isAbove {
            let head = spot.head
            let offsets: [(CGFloat, CGFloat)] = [(42, -16), (58, -38), (78, -62)]
            dots = offsets.map { CGPoint(x: head.x + s * $0.0, y: head.y + $0.1) }
            near = head.x + s * 46
            y = head.y - Self.rise - cloud.height
        } else {
            let start = CGPoint(x: spot.head.x + s * spot.headHalfWidth, y: spot.head.y + 14)
            let offsets: [(CGFloat, CGFloat)] = [(10, -2), (26, -8), (46, -16)]
            dots = offsets.map { CGPoint(x: start.x + s * $0.0, y: start.y + $0.1) }
            near = start.x + s * 59
            y = start.y - 22 - cloud.height / 2
        }
        var x = s > 0 ? near : near - cloud.width
        x = min(max(x, Self.margin), max(Self.margin, bounds.width - Self.margin - cloud.width))
        y = max(min(y, spot.floor - cloud.height), spot.top)

        for (index, point) in dots.enumerated() {
            let size = Self.dotSizes[index]
            subviews[index].place(
                at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                anchor: .center,
                proposal: ProposedViewSize(width: size, height: size)
            )
        }
        subviews[subviews.count - 1].place(
            at: CGPoint(x: bounds.minX + x, y: bounds.minY + y),
            anchor: .topLeading,
            proposal: ProposedViewSize(cloud)
        )
    }
}

/// A cartoon cloud filling its rectangle: a pill with round puffs all the
/// way around its edge.
struct PalCloud: Shape {
    /// How far the puffs stand out from the pill.
    var puff: CGFloat = 7
    /// About how far apart they are, along the edge.
    var spacing: CGFloat = 28

    func path(in rect: CGRect) -> Path {
        let pill = rect.insetBy(dx: puff, dy: puff)
        guard pill.width > 0, pill.height > 0 else { return Path() }
        let radius = pill.height / 2
        let straight = max(pill.width - pill.height, 0)
        let halfStraight = straight / 2
        let center = CGPoint(x: pill.midX, y: pill.midY)
        let perimeter = 2 * straight + 2 * .pi * radius
        let count = max(8, Int((perimeter / spacing).rounded()))
        let step = perimeter / CGFloat(count)
        // Not starting on a corner keeps the puffs from lining up too neatly.
        let shift = step * 0.3

        /// A point on the pill's edge, a distance along it clockwise from
        /// the top left, and which way is out there.
        func edge(_ distance: CGFloat) -> (point: CGPoint, out: CGVector) {
            var d = distance.truncatingRemainder(dividingBy: perimeter)
            if d < 0 { d += perimeter }
            if d < straight {
                return (CGPoint(x: center.x - halfStraight + d, y: center.y - radius), CGVector(dx: 0, dy: -1))
            }
            d -= straight
            if d < .pi * radius {
                let angle = -.pi / 2 + d / radius
                return (CGPoint(x: center.x + halfStraight + radius * cos(angle), y: center.y + radius * sin(angle)), CGVector(dx: cos(angle), dy: sin(angle)))
            }
            d -= .pi * radius
            if d < straight {
                return (CGPoint(x: center.x + halfStraight - d, y: center.y + radius), CGVector(dx: 0, dy: 1))
            }
            d -= straight
            let angle = .pi / 2 + d / radius
            return (CGPoint(x: center.x - halfStraight + radius * cos(angle), y: center.y + radius * sin(angle)), CGVector(dx: cos(angle), dy: sin(angle)))
        }

        var path = Path()
        path.move(to: edge(shift).point)
        for index in 1...count {
            let middle = edge(shift + (CGFloat(index) - 0.5) * step)
            let end = edge(shift + CGFloat(index) * step).point
            // Twice the puff out, so the curve's top reaches about one puff
            // past the pill: the rectangle's edge.
            let control = CGPoint(x: middle.point.x + middle.out.dx * puff * 2, y: middle.point.y + middle.out.dy * puff * 2)
            path.addQuadCurve(to: end, control: control)
        }
        path.closeSubpath()
        return path
    }
}

/// Floats up and down a little, over and over. Still with Reduce Motion on.
///
/// Worked out from the clock and drawn with `visualEffect`, not animated,
/// so it adds nothing to SwiftUI's running animations however long she
/// works. (Memor was stopped by the system with animations piled up on
/// the main thread; a loop that never finishes, under words that change
/// many times a second, is the kind of thing that does that.)
private struct PalBob: ViewModifier {
    /// Each piece of the thought keeps its own time.
    let delay: Double

    /// Up and back down, in seconds.
    private static let period: Double = 3.2
    private static let height: CGFloat = 3

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                let time = timeline.date.timeIntervalSinceReferenceDate - delay
                // Eases in and out at the top and bottom, like the curve it had.
                let lift = CGFloat((1 - cos(2 * Double.pi * time / Self.period)) / 2) * Self.height
                content.visualEffect { view, _ in view.offset(y: -lift) }
            }
        }
    }
}
