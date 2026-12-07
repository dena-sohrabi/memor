import SwiftUI

/// What the study pal is doing, as one line with no background, like the
/// step updates in ChatGPT or Claude: an icon, and words with a light
/// sweeping across them while it goes on ("Creating an image…"). It's
/// what's inside her thought bubble, and in her card.
struct PalStatusLine: View {
    let activity: PalActivity

    var body: some View {
        HStack(spacing: 7) {
            if let symbol = activity.symbol {
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
            }
            Text(activity.text)
                .lineLimit(1)
                .modifier(PalShimmer())
        }
        .font(.callout.weight(.medium))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}

/// A light sweeping across text, left to right, over and over, while
/// something's going on. With Reduce Motion on, the text stays still.
private struct PalShimmer: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// One sweep, in seconds.
    private static let cycle: TimeInterval = 1.8

    func body(content: Content) -> some View {
        content
            .foregroundStyle(.secondary)
            .overlay {
                if !reduceMotion {
                    // The light moves by where the gradient starts and ends,
                    // not by moving a view: nothing's laid out again each
                    // frame, and no animation around it (her bubble's, as
                    // her words stream in) catches it and piles up.
                    TimelineView(.animation) { timeline in
                        let time = timeline.date.timeIntervalSinceReferenceDate
                        let phase = time.truncatingRemainder(dividingBy: Self.cycle) / Self.cycle
                        // The band is 40% of the width and sweeps from just
                        // off the left edge to just off the right.
                        let start = -0.4 + 1.4 * phase
                        content
                            .foregroundStyle(.primary)
                            .mask {
                                LinearGradient(
                                    stops: [
                                        .init(color: .clear, location: 0),
                                        .init(color: .black, location: 0.5),
                                        .init(color: .clear, location: 1),
                                    ],
                                    startPoint: UnitPoint(x: start, y: 0.5),
                                    endPoint: UnitPoint(x: start + 0.4, y: 0.5)
                                )
                            }
                    }
                    .transaction { $0.animation = nil }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
    }
}
