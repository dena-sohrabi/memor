import PencilKit
import SwiftUI
import UIKit

/// Where you write an answer by hand: a small white sheet with a black pen.
/// Fingers draw too unless your iPad is set to draw only with Apple Pencil,
/// as everywhere else in iPadOS.
struct PracticeInkField: UIViewRepresentable {
    /// `PKDrawing` data; nil when nothing's written.
    @Binding var ink: Data?
    var isErasing: Bool
    var isLocked: Bool

    func makeCoordinator() -> Coordinator { Coordinator(ink: $ink) }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        // The paper stays white, and the ink black, in dark mode.
        canvas.overrideUserInterfaceStyle = .light
        canvas.backgroundColor = .white
        canvas.isOpaque = true
        canvas.isScrollEnabled = false
        canvas.drawingPolicy = .default
        canvas.drawing = ink.flatMap { try? PKDrawing(data: $0) } ?? PKDrawing()
        canvas.delegate = context.coordinator
        apply(to: canvas)
        return canvas
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        context.coordinator.ink = $ink
        // Cleared from outside.
        if ink == nil, !canvas.drawing.strokes.isEmpty {
            canvas.drawing = PKDrawing()
        }
        apply(to: canvas)
    }

    private func apply(to canvas: PKCanvasView) {
        canvas.tool = isErasing ? PKEraserTool(.vector) : PKInkingTool(.pen, color: .black, width: 3)
        canvas.isUserInteractionEnabled = !isLocked
    }

    @MainActor
    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var ink: Binding<Data?>

        init(ink: Binding<Data?>) {
            self.ink = ink
        }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            let drawing = canvasView.drawing
            ink.wrappedValue = drawing.strokes.isEmpty ? nil : drawing.dataRepresentation()
        }
    }
}

enum PracticeInk {
    /// Your handwriting as a picture: black ink on white, trimmed to what's
    /// written with a small margin.
    @MainActor
    static func image(_ data: Data?, scale: CGFloat = 2) -> UIImage? {
        guard let data, let drawing = try? PKDrawing(data: data), !drawing.strokes.isEmpty else { return nil }
        let area = drawing.bounds.insetBy(dx: -16, dy: -16)
        var picture: UIImage?
        // Light, so black ink isn't drawn white for dark mode.
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            let ink = drawing.image(from: area, scale: scale)
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = true
            picture = UIGraphicsImageRenderer(size: area.size, format: format).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: area.size))
                ink.draw(at: .zero)
            }
        }
        return picture
    }

    /// The same, as JPEG, for her.
    @MainActor
    static func jpeg(_ data: Data?) -> Data? {
        image(data)?.jpegData(compressionQuality: 0.85)
    }
}
