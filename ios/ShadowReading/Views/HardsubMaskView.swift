import SwiftUI

/// 硬字幕遮挡贴片：可拖动、右下角缩放、透明度可调。
///
/// 对应 DashPlayer 的 hardsubMask 思路：用于盖住画面里烧死的字幕，练习听力时不必完全关字幕。
struct HardsubMaskView: View {
    @Binding var x: Double
    @Binding var y: Double
    @Binding var width: Double
    @Binding var height: Double
    var opacity: Double

    @State private var dragStart: MaskRect?
    @State private var resizeStart: MaskRect?
    @State private var canvasSize: CGSize = .zero

    private struct MaskRect {
        let x: Double
        let y: Double
        let width: Double
        let height: Double
    }

    private let minSize = 0.06

    var body: some View {
        GeometryReader { geometry in
            let canvas = geometry.size
            Color.clear
                .onAppear { canvasSize = canvas }
                .onChange(of: canvas) { _, newValue in canvasSize = newValue }
            let frame = CGRect(
                x: x * canvas.width,
                y: y * canvas.height,
                width: width * canvas.width,
                height: height * canvas.height
            )
            ZStack(alignment: .bottomTrailing) {
                Rectangle()
                    .fill(Color.black.opacity(opacity))
                Rectangle()
                    .strokeBorder(
                        Color.white.opacity(0.75),
                        style: StrokeStyle(lineWidth: 1, dash: [6, 4])
                    )
                resizeHandle
                    .offset(x: 12, y: 12)
            }
            .frame(width: max(12, frame.width), height: max(12, frame.height))
            .position(x: frame.midX, y: frame.midY)
            .contentShape(Rectangle())
            .gesture(moveGesture(canvas: canvas), including: .all)
        }
        .allowsHitTesting(true)
        .accessibilityLabel("硬字幕遮挡条")
    }

    private var resizeHandle: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(Color.black.opacity(0.65), in: Circle())
            .overlay(Circle().stroke(Color.white.opacity(0.7), lineWidth: 1))
            .gesture(resizeGesture())
            .contentShape(Circle())
    }

    private func moveGesture(canvas: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                guard canvas.width > 0, canvas.height > 0 else { return }
                if dragStart == nil {
                    dragStart = MaskRect(x: x, y: y, width: width, height: height)
                }
                guard let start = dragStart else { return }
                let dx = value.translation.width / canvas.width
                let dy = value.translation.height / canvas.height
                x = clamp(start.x + dx, 0, 1 - width)
                y = clamp(start.y + dy, 0, 1 - height)
            }
            .onEnded { _ in dragStart = nil }
    }

    private func resizeGesture() -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { value in
                if resizeStart == nil {
                    resizeStart = MaskRect(x: x, y: y, width: width, height: height)
                }
                guard let start = resizeStart, canvasSize.width > 0, canvasSize.height > 0 else { return }
                let canvas = canvasSize
                let dw = value.translation.width / canvas.width
                let dh = value.translation.height / canvas.height
                width = clamp(start.width + dw, minSize, 1 - x)
                height = clamp(start.height + dh, minSize, 1 - y)
            }
            .onEnded { _ in resizeStart = nil }
    }

    private func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(max(value, lower), max(lower, upper))
    }
}
