import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

extension View {
    /// Counts touches anywhere in this view's window (fingers and Pencil:
    /// writing, scrolling, turning pages, tapping) as study in what
    /// `target` returns at that moment. The touches themselves aren't
    /// changed.
    func countsStudyTime(in target: @escaping @MainActor () -> OpenTarget?) -> some View {
        background(StudyActivityTracker(target: target).allowsHitTesting(false))
    }
}

private struct StudyActivityTracker: UIViewRepresentable {
    let target: @MainActor () -> OpenTarget?

    func makeUIView(context: Context) -> TrackerView {
        TrackerView(target: target)
    }

    func updateUIView(_ view: TrackerView, context: Context) {
        view.target = target
    }

    final class TrackerView: UIView {
        var target: @MainActor () -> OpenTarget?
        private let recognizer = TouchWatcher()

        init(target: @escaping @MainActor () -> OpenTarget?) {
            self.target = target
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            recognizer.onTouch = { [weak self] in
                guard let self else { return }
                // Not in a sheet (Settings, Study Time) over the notebook.
                guard self.window?.rootViewController?.presentedViewController == nil else { return }
                StudyClock.shared.activity(in: self.target())
            }
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if recognizer.view !== window {
                recognizer.view?.removeGestureRecognizer(recognizer)
                window?.addGestureRecognizer(recognizer)
            }
        }
    }
}

/// Sees every touch that starts in its window, then steps aside: it never
/// recognizes, so it can't take a touch from anything or delay one.
private final class TouchWatcher: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var onTouch: (@MainActor () -> Void)?

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        onTouch?()
        state = .failed
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }
}
