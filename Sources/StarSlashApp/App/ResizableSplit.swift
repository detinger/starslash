import AppKit
import SwiftUI

/// Two views side by side with a handle between them that is easy to see and to grab: the
/// editor and the preview, and the two panes of the split editor. (HSplitView's divider is a
/// 1-pt line, as thin to grab, and hard to see on the dark theme.) The handle is a strip with a
/// thin line, and a grip that appears when the pointer reaches the strip and while dragging; a
/// double-click shares the width as it was at first. The trailing view can be hidden without the leading one losing its identity, so
/// an editor keeps its text view when the preview is turned off.
struct ResizableSplit<Leading: View, Trailing: View>: View {
    /// The leading view's share of the width the two views have (without the handle).
    @Binding var fraction: Double
    /// What a double-click on the handle goes back to.
    var defaultFraction = 0.5
    var minLeading: CGFloat
    var minTrailing: CGFloat
    var showsTrailing = true
    /// What VoiceOver calls the handle.
    var label: String
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        GeometryReader { geometry in
            let available = max(0, geometry.size.width - SplitWidth.handle)
            let range = SplitWidth.range(available: available, minLeading: minLeading, minTrailing: minTrailing)
            HStack(spacing: 0) {
                leading
                    .frame(width: showsTrailing ? SplitWidth.clamp(fraction * available, to: range) : geometry.size.width)
                    .frame(maxHeight: .infinity)
                if showsTrailing {
                    SplitHandle(fraction: $fraction, defaultFraction: defaultFraction, available: available,
                                range: range, label: label)
                    trailing
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
}

/// The handle of a ResizableSplit: a strip as wide as it is to grab, with a 1-pt line down the
/// middle; on hover and while dragging, the line takes the accent colour and a grip shows at
/// half height. Its layout width is its hit area, so the views beside it (a text
/// view, a web view) never cover it.
private struct SplitHandle: View {
    @Binding var fraction: Double
    let defaultFraction: Double
    let available: CGFloat
    let range: ClosedRange<CGFloat>
    let label: String
    @State private var hovering = false
    @State private var start: CGFloat?

    var body: some View {
        let active = hovering || start != nil
        ZStack {
            Color.themeBackground
            Rectangle()
                .fill(active ? Color.themeAccent.opacity(0.6) : Color.themePaneBorder)
                .frame(width: 1)
            Capsule()
                .fill(Color.themeAccent)
                .frame(width: 5, height: 36)
                .opacity(active ? 1 : 0)
        }
        .frame(width: SplitWidth.handle)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .animation(.easeOut(duration: 0.15), value: active)
        .pointerStyle(.columnResize)
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { fraction = defaultFraction }
        .gesture(
            // Global: the handle moves with the drag, and a local translation would follow it.
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let origin = start ?? SplitWidth.clamp(fraction * available, to: range)
                    start = origin
                    set(width: origin + drag.translation.width)
                }
                .onEnded { _ in start = nil }
        )
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue("\(Int((fraction * 100).rounded())) %")
        .accessibilityHint("Drag to resize, or double-click to reset")
        .accessibilityAdjustableAction { direction in
            let step = available * 0.05, width = SplitWidth.clamp(fraction * available, to: range)
            switch direction {
            case .increment: set(width: width + step)
            case .decrement: set(width: width - step)
            @unknown default: break
            }
        }
    }

    private func set(width: CGFloat) {
        guard available > 0 else { return }
        fraction = Double(SplitWidth.clamp(width, to: range) / available)
    }
}

/// The widths in a ResizableSplit.
enum SplitWidth {
    /// The handle's width, which is also the width to grab it by.
    static let handle: CGFloat = 9

    /// The widths the leading view may have. When the two minimums don't fit, they shrink in
    /// proportion (the window is narrow; neither view disappears).
    static func range(available: CGFloat, minLeading: CGFloat, minTrailing: CGFloat) -> ClosedRange<CGFloat> {
        guard available > 0 else { return 0...0 }
        guard minLeading + minTrailing > available else { return minLeading...(available - minTrailing) }
        let leading = available * minLeading / (minLeading + minTrailing)
        return leading...leading
    }

    static func clamp(_ width: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
        min(max(width, range.lowerBound), range.upperBound)
    }
}
