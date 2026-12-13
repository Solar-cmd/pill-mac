import AppKit
import SwiftUI

struct PillView: View {
    @ObservedObject var state: AppState
    @Namespace private var hintNS
    @State private var answerScroll = ScrollPosition(edge: .top)
    @State private var scrollY: CGFloat = 0
    @State private var maxScroll: CGFloat = 0
    var onSize: (CGSize) -> Void

    private var answerText: String {
        (state.error ?? state.answer).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hintLines: [String] { state.commandHints.map { "\($0.usage)   \($0.help)" } }
    private var chipW: CGFloat { Metrics.chipWidth(state.chip) }

    private var innerWidth: CGFloat {
        let iw = chipW + Metrics.width(state.input, font: Metrics.inputFont) + 12   // room for the caret
        let aw = answerText.isEmpty ? 0 : Metrics.answerWidth(answerText)
        let hw = hintLines.map { Metrics.width($0, font: Metrics.hintFont) + 8 }.max() ?? 0
        let pw = state.prompt.map(AgentPromptRow.idealWidth) ?? 0
        return min(max(iw, aw, hw, pw, Metrics.minInner), Metrics.maxInner)
    }

    private func layoutKey(_ w: CGFloat, _ inputH: CGFloat) -> String {
        "\(w)|\(inputH)|\(state.chip ?? "")|\(state.hintStart)|\(answerText.count)|\(state.isLoading)|\(state.commandHints.map(\.name))|\(state.footnote ?? "")|\(state.isComposingReply)|\(state.defaultableCommand != nil)|\(state.prompt.map { "\($0)" } ?? "")"
    }

    private var cornerAnchor: UnitPoint {
        switch (state.flipX, state.flipY) {
        case (false, false): .topLeading
        case (true, false): .topTrailing
        case (false, true): .bottomLeading
        case (true, true): .bottomTrailing
        }
    }

    var body: some View {
        let w = innerWidth
        let inputH = state.input.count > Metrics.surelyTallChars ? Metrics.maxInputHeight
            : min(Metrics.height(state.input, font: Metrics.inputFont, width: w - chipW), Metrics.maxInputHeight)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 0) {
                if let chip = state.chip {
                    CommandChip(name: chip)
                        .padding(.trailing, Metrics.chipGap)
                        .transition(.scale(scale: 0.8, anchor: .leading).combined(with: .opacity))
                }
                PillTextField(state: state)
                    .frame(width: w - chipW, height: inputH)
                    // The text box takes its new size at once; only the pill outline springs.
                    // Animating it made the last word wrap to a second line for a moment.
                    .transaction { $0.animation = nil }
            }

            if !hintLines.isEmpty {
                let selected = state.selectedHint?.name
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(state.shownHints, id: \.name) { c in
                        let isSel = c.name == selected
                        let isLastShown = c.name == state.shownHints.last?.name
                            && state.commandHints.count > state.shownHints.endIndex
                        HStack(spacing: 10) {
                            Text(c.usage).foregroundStyle(Color.white.opacity(isSel ? 1 : 0.75))
                            Text(c.help).foregroundStyle(Color.white.opacity(isSel ? 0.6 : 0.4))
                            Spacer(minLength: isLastShown ? 28 : 0)   // room for the "+N" count
                        }
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background {
                            if isSel {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Color.white.opacity(0.12))
                                    .matchedGeometryEffect(id: "hintSelection", in: hintNS)
                            }
                        }
                    }
                }
                .animation(.spring(response: 0.26, dampingFraction: 0.86), value: selected)
                .overlay(alignment: .bottomTrailing) {
                    let more = state.commandHints.count - state.shownHints.endIndex
                    if more > 0 {
                        Text("+\(more)").font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.35))
                            .padding(.trailing, 8).padding(.bottom, 4)
                    }
                }
                .frame(width: w + 16, alignment: .leading)
                .padding(.horizontal, -8)
                .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
            }

            if state.defaultableCommand != nil && !state.isLoading {
                Text(state.chip == nil ? "↩ this chat   ⇥ one message   ⇧↩ default"
                                       : "type a message, or ↩ this chat   ⇧↩ default")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.4))
                    .frame(width: w, alignment: .leading)
                    .transition(.opacity)
            }

            if state.isLoading && state.answer.isEmpty {
                ThinkingDots()
                    .frame(width: w, height: 16, alignment: .leading)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
            }

            if !answerText.isEmpty {
                let ah = Metrics.answerHeight(answerText, width: w)
                if ah > Metrics.maxAnswerHeight {
                    ScrollView(.vertical, showsIndicators: false) { answerLabel }
                        .scrollPosition($answerScroll)
                        .onScrollGeometryChange(for: CGFloat.self,
                                                of: { max(0, $0.contentSize.height - $0.containerSize.height) }) { _, v in
                            maxScroll = v
                            state.answerMaxScroll = v
                        }
                        .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentOffset.y }) { _, v in scrollY = v }
                        .mask(scrollFade)
                        .frame(width: w, height: Metrics.maxAnswerHeight)
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
                } else {
                    answerLabel.frame(width: w, alignment: .leading)
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
                }
            }

            if let prompt = state.prompt {
                AgentPromptRow(prompt: prompt, width: w)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .topLeading)))
            }

            let canScroll = !answerText.isEmpty && maxScroll > 1 && state.answerMaxScroll > 1
            let hasCode = !state.isLoading && !AnswerParts.code(in: answerText).isEmpty
                && state.footnote?.hasPrefix("Copied") != true
            let note = [state.footnote, hasCode ? "⌘C copies code" : nil, canScroll ? "↑↓ to scroll" : nil]
                .compactMap { $0 }.joined(separator: " · ")
            if !note.isEmpty, !answerText.isEmpty {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.4))
                    .frame(width: w, alignment: .leading)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, Metrics.hPad)
        .padding(.vertical, Metrics.vPad)
        // Text takes its new size at once while the outline springs; keep it inside the outline
        // so a big paste unrolls inside the pill instead of spilling out for a moment.
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cornerRadius, style: .continuous))
        .background(PillBackground(glow: state.isLoading))
        .fixedSize()
        .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { onSize($0) })
        // Open / close: grow out of the cursor corner, slightly blurred.
        .scaleEffect(state.isShown ? 1 : 0.86, anchor: cornerAnchor)
        .opacity(state.isShown ? 1 : 0)
        .blur(radius: state.isShown ? 0 : 5)
        // The window never resizes; only the pill springs between sizes.
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: layoutKey(w, inputH))
        .padding(Metrics.margin)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: state.answerScrollY) { _, y in
            withAnimation(.smooth(duration: 0.22)) { answerScroll.scrollTo(y: y) }
        }
    }

    /// Fades the top / bottom edge of a scrollable answer when there's more that way.
    private var scrollFade: some View {
        let moreAbove = scrollY > 1, moreBelow = scrollY < maxScroll - 1
        return LinearGradient(stops: [
            .init(color: moreAbove ? .clear : .black, location: 0),
            .init(color: .black, location: 0.12),
            .init(color: .black, location: 0.82),
            .init(color: moreBelow ? .clear : .black, location: 1),
        ], startPoint: .top, endPoint: .bottom)
    }

    private var answerLabel: some View {
        let opacity = state.error != nil ? 0.6 : state.isComposingReply ? 0.45 : 0.92
        return VStack(alignment: .leading, spacing: Metrics.partSpacing) {
            ForEach(Array(AnswerParts.split(answerText).enumerated()), id: \.offset) { _, part in
                switch part {
                case .text(let t):
                    Text(MarkdownCache.render(t))
                        .font(.system(size: 15))
                        .lineSpacing(Metrics.answerLineSpacing)
                        .foregroundStyle(Color.white.opacity(opacity))
                        .contentTransition(.identity)      // streamed words appear without crossfading
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                case .code(let c):
                    Text(c)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(Color(red: 1.0, green: 0.93, blue: 0.86).opacity(opacity))
                        .contentTransition(.identity)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Metrics.codeHPad)
                        .padding(.vertical, Metrics.codeVPad)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.black.opacity(0.28)))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
