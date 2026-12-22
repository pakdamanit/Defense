import SwiftUI

/// The round shield at the top. It moves only while Defense is changing and for a moment after it turns on.
struct Hero: View {
    let look: Look
    let size: CGFloat
    let busy: Bool
    let protectedAt: Date? // when Defense last turned on in this session
    @State private var start: Date?
    @Environment(\.accessibilityReduceMotion) private var still
    static let length = 1.3

    var body: some View {
        TimelineView(.animation(paused: still || !busy && start == nil)) { clock in
            HeroPicture(symbol: look.symbol, color: look.color, size: size,
                        spin: busy ? (still ? 0 : clock.date.timeIntervalSinceReferenceDate) : nil,
                        time: start.map { max(0, clock.date.timeIntervalSince($0)) } ?? Hero.length)
        }
        .accessibilityHidden(true)
        .onAppear(perform: play)
        .onChange(of: protectedAt) { play() }
    }
    /// Also runs when the panel opens again after the password window. An old moment is not played again.
    private func play() {
        guard let protectedAt else { start = nil; return }
        guard !still, start == nil, Date().timeIntervalSince(protectedAt) < 2 else { return }
        start = Date()
        Task { try? await Task.sleep(nanoseconds: UInt64(Hero.length * 1e9)); start = nil }
    }
}

/// One moment of the animation, so a test can draw any frame.
struct HeroPicture: View {
    let symbol: String
    let color: Color
    let size: CGFloat
    var spin: Double?
    var time = Hero.length

    private func part(_ from: Double, _ length: Double) -> Double { min(1, max(0, (time - from) / length)) }

    var body: some View {
        let done = time >= Hero.length
        let bounce = done || spin != nil ? 1 : 1 - 0.45 * exp(-6 * time) * cos(11 * time)
        ZStack {
            if !done && spin == nil {
                ForEach(0..<2, id: \.self) { n in
                    let p = part(0.12 + 0.2 * Double(n), 0.95)
                    Circle().stroke(color, lineWidth: 2).frame(width: size, height: size)
                        .scaleEffect(1 + 0.6 * (1 - pow(1 - p, 3))).opacity(p == 0 ? 0 : 0.6 * (1 - p))
                }
            }
            Circle().fill(LinearGradient(colors: [color.opacity(0.24), color.opacity(0.08)], startPoint: .top, endPoint: .bottom))
            Circle().stroke(color.opacity(0.18), lineWidth: 2.5)
            Circle().trim(from: 0, to: spin != nil ? 0.28 : part(0, 0.45))
                .stroke(color.opacity(spin != nil ? 1 : 0.55), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees((spin.map { $0.truncatingRemainder(dividingBy: 1.1) / 1.1 * 360 } ?? 0) - 90))
            Image(systemName: symbol).font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(color.gradient).scaleEffect(bounce)
        }.frame(width: size, height: size)
    }
}
