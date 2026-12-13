import AppKit
import SwiftUI

// Small pieces of the pill: command tag, glass background, thinking dots.

// MARK: - Command tag

struct CommandChip: View {
    let name: String
    var body: some View {
        Text("/" + name)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Color(red: 1.0, green: 0.84, blue: 0.70))
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white.opacity(0.13)))
            .fixedSize()
            .offset(y: -0.5)
    }
}

// MARK: - Background

struct PillBackground: View {
    var glow = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous)
        ZStack {
            VisualEffect()
            Color(red: 0.20, green: 0.18, blue: 0.16).opacity(0.45)   // warm dark tint
        }
        .clipShape(shape)
        .shadow(color: .black.opacity(0.35), radius: 16, x: 0, y: 8)
        .overlay(
            shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.07)],
                               startPoint: .top, endPoint: .bottom),
                lineWidth: 1)
        )
        .overlay {
            if glow {
                // A soft highlight that travels around the edge while Claude is thinking.
                TimelineView(.animation) { ctx in
                    let t = ctx.date.timeIntervalSinceReferenceDate
                    let angle = (t.truncatingRemainder(dividingBy: 2.2) / 2.2) * 360
                    shape.strokeBorder(
                        AngularGradient(
                            colors: [.clear, .clear,
                                     Color(red: 1.0, green: 0.82, blue: 0.66).opacity(0.55),
                                     .white.opacity(0.75), .clear],
                            center: .center,
                            angle: .degrees(angle)),
                        lineWidth: 1.5)
                }
                .transition(.opacity.animation(.easeInOut(duration: 0.3)))
            }
        }
    }
}

struct VisualEffect: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .hudWindow
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

// MARK: - Thinking indicator

struct ThinkingDots: View {
    var body: some View {
        TimelineView(.animation) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    let wave = (sin(t * 5 - Double(i) * 0.8) + 1) / 2      // 0...1
                    Circle()
                        .fill(Color.white)
                        .frame(width: 6, height: 6)
                        .opacity(0.25 + 0.6 * wave)
                        .offset(y: -2.5 * wave)
                }
            }
        }
    }
}

// MARK: - Agent prompt (approval or question)

/// "Claude wants to click “Export” in Keynote", why, and the keys. Amber, and it says so in words.
struct AgentPromptRow: View {
    let prompt: AgentPrompt
    let width: CGFloat

    static let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let smallFont = NSFont.systemFont(ofSize: 11)

    var body: some View {
        let amber = Color(red: 0.96, green: 0.72, blue: 0.32)
        VStack(alignment: .leading, spacing: 4) {
            switch prompt {
            case .approval(let title, let reason, let risk, let alwaysable):
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                Text((risk == .high ? "Check this · " : "") + reason)
                    .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.65))
                Text("↩ Allow   ⎋ Deny" + (alwaysable ? "   ⌥↩ Always here" : ""))
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(amber)
            case .question(let q):
                Text("Claude asks: " + q).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                Text("Type your answer · ↩ send · ⎋ skip")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(amber)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: width - 20, alignment: .leading)
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(amber.opacity(0.14))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(amber.opacity(0.55), lineWidth: 1))
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Claude needs your answer"))
    }

    /// Width the row would like, so the pill grows to fit it.
    static func idealWidth(_ p: AgentPrompt) -> CGFloat {
        switch p {
        case .approval(let title, let reason, _, _):
            max(Metrics.width(title, font: titleFont), Metrics.width(reason, font: smallFont) + 70, 230) + 22
        case .question(let q):
            max(Metrics.width("Claude asks: " + q, font: titleFont), 230) + 22
        }
    }
}
