import SwiftUI
import AppKit

private let fastLimit = Health.fast, slowLimit = Health.slow

/// Darker in light mode, because the same colors are used for text.
func latencyColor(_ n: Int) -> NSColor {
    if n < 0 { return .tertiaryLabelColor }
    if n == 0 { return failedColor }
    return n < fastLimit ? fastColor : n < slowLimit ? middleColor : slowColor
}
private let failedColor = adaptive(0xC4001A, 0xFF453A), fastColor = adaptive(0x1B7F3B, 0x30D158)
private let middleColor = adaptive(0x8F6400, 0xFFD60A), slowColor = adaptive(0xC24A00, 0xFF8A1F)
private func adaptive(_ light: Int, _ dark: Int) -> NSColor {
    NSColor(name: nil) { look in
        let hex = look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        return NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

/// Part of the full height. A log scale keeps 100 and 200 ms apart and still has room for 2000 ms.
/// Even the slowest answer stays below a failure, which is always full height.
private func level(_ ms: Int) -> CGFloat { 0.82 * min(1, max(0.12, log(CGFloat(ms) / 20) / log(100))) }

/// Whole-point sizes keep the bars sharp on every screen. The newest bar touches the right edge.
/// A failure looks like "!", so it is not only the color that tells it from a slow answer.
/// With `focus` (counted from the newest, 0) the other bars are paler, and a thin line marks where "fast" ends.
func drawBars(_ history: [Int], _ slots: Int, _ rect: CGRect, _ gap: CGFloat, focus: Int? = nil) {
    let gap = max(1, gap.rounded()), values = Array(history.suffix(slots).reversed())
    let width = max(1, ((rect.width + gap) / CGFloat(max(1, slots)) - gap).rounded(.down))
    func fill(_ x: CGFloat, _ y: CGFloat, _ height: CGFloat) {
        let radius: CGFloat = width < 4 ? 0 : min(1.5, height / 2)
        NSBezierPath(roundedRect: NSRect(x: x, y: rect.minY + y, width: width, height: height), xRadius: radius, yRadius: radius).fill()
    }
    for age in 0..<slots {
        let n = age < values.count ? values[age] : -1
        let x = rect.maxX.rounded(.down) - CGFloat(age + 1) * width - CGFloat(age) * gap
        if focus != nil && n != 0 && n < fastLimit {
            NSColor.tertiaryLabelColor.setFill()
            NSRect(x: x, y: rect.minY + (level(fastLimit) * rect.height).rounded(), width: width, height: 1).fill(using: .sourceOver)
        }
        latencyColor(n).withAlphaComponent(n < 0 ? 0.25 : focus == nil || focus == age ? 1 : 0.65).setFill()
        if n > 0 { fill(x, 0, max(2, (level(n) * rect.height).rounded())) }
        else if n < 0 { fill(x, 0, 2) }
        else {
            let dot = max(2, (rect.height / 7).rounded())
            fill(x, 0, dot)
            fill(x, dot + 2, rect.height - dot - 2)
        }
    }
}

/// A line of text and the graph under it. Point at a bar to read its value.
struct Bars: View {
    let samples: [Int]
    @State private var hover: Int? // counted from the newest bar

    var body: some View {
        GeometryReader { space in content(width: space.size.width) }
    }
    private func content(width: CGFloat) -> some View {
        let slots = max(1, Int((width + 2) / 8)) // 6 pt bar, 2 pt gap
        let shown = Array(samples.suffix(slots)), empty = shown.isEmpty
        let pointed: Int? = hover.flatMap { $0 < shown.count ? $0 : nil }
        let focus: Int? = empty ? nil : pointed ?? 0
        let summary = Self.summary(shown)
        return VStack(spacing: 4) {
            caption(pointed.map { Self.describe(shown, $0) } ?? summary, key: !empty)
            Graph(samples: shown, slots: slots, focus: focus)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    var next: Int?
                    if case .active(let point) = phase { next = max(0, Int((width - point.x + 1) / 8)) }
                    if hover != next { hover = next }
                }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityValue(empty ? summary : Self.describe(shown, 0) + ". " + summary)
    }
    private func caption(_ text: String, key: Bool) -> some View {
        HStack(spacing: 5) {
            Text(text)
            Spacer()
            if key {
                HStack(spacing: 2) { Rectangle().frame(width: 6, height: 1); Rectangle().frame(width: 6, height: 1) }
                Text("Fast is under \(fastLimit) ms")
            }
        }.font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
    }

    static func summary(_ shown: [Int]) -> String {
        let checks = shown.filter { $0 >= 0 }.count, failed = shown.filter { $0 == 0 }.count, slow = shown.filter { $0 >= slowLimit }.count
        if checks == 0 { return "Waiting for the first check" }
        let total = checks == 1 ? "1 check" : "\(checks) checks"
        if failed > 0 { return "\(failed) of \(total) failed" }
        return slow > 0 ? "\(slow) of \(total) slow" : "No failures in \(total)"
    }
    /// Checks have no exact time, so count checks and not minutes.
    static func describe(_ shown: [Int], _ age: Int) -> String {
        let n = shown[shown.count - 1 - age]
        return (n > 0 ? "\(n) ms" : n == 0 ? "No answer" : "No data") + ", " + (age == 0 ? "latest check" : age == 1 ? "1 check ago" : "\(age) checks ago")
    }

    private struct Graph: NSViewRepresentable {
        let samples: [Int], slots: Int, focus: Int?
        func makeNSView(context: Context) -> Canvas { Canvas() }
        func updateNSView(_ view: Canvas, context: Context) {
            if view.graph?.samples == samples && view.graph?.slots == slots && view.graph?.focus == focus { return }
            view.graph = self
            view.needsDisplay = true
        }
    }
    private final class Canvas: NSView {
        var graph: Graph?
        override func draw(_ dirtyRect: NSRect) {
            if let graph { drawBars(graph.samples, graph.slots, bounds, 2, focus: graph.focus) }
        }
    }
}
