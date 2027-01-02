import AppKit
import SwiftUI

/// Controls and state exposed to the overlay view from `AppCore`.
@MainActor @Observable
final class OverlayPresentation {
    var visible = false
    var typing = false
    var draft = ""
    var tookOver = false
    /// Preferred capsule width and calculated height so the NSPanel hugs the visible shape tightly.
    static let compactWidth: CGFloat = 352
    static let expandedWidth: CGFloat = 384
    static let topBarHeight: CGFloat = 62
}

/// The floating capsule of sky, the real Metal kestrel, one active line/block of copy, and real buttons.
struct OverlayView: View {
    let state: CallState
    let presentation: OverlayPresentation
    let onToggleMute: () -> Void
    let onTogglePause: () -> Void
    let onEnd: () -> Void
    let onToggleTyping: () -> Void
    let onSendDraft: (String) -> Void
    let onSizeChange: (CGSize) -> Void

    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @Environment(\.accessibilityReduceTransparency) private var reducedTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private var mood: BirdMood {
        switch state.phase {
        case .idle: .ready
        case .starting, .listening: .listening
        case .thinking, .acting: .working
        case .paused: .ready
        case .speaking: .done
        case .failed: .low
        }
    }

    private var phaseLabel: String {
        switch state.phase {
        case .thinking, .acting: presentation.typing ? "Waiting for you" : state.phase == .acting ? "Working" : "Thinking"
        case .idle: "Ready"
        case .starting: "Starting"
        case .listening: state.muted ? "Muted" : "Listening"
        case .paused: "Paused"
        case .speaking: "Speaking"
        case .failed: "Stopped"
        }
    }

    /// Shows ONE thing at a time in the expandable body, matching Skydive's clarity and Kestrel's voice.
    private enum BodyContent: Equatable {
        case none
        case heard(String)
        case step(String)
        case paused(String)
        case reply(String)
        case failed(String)
    }

    private var bodyContent: BodyContent {
        switch state.phase {
        case .failed(let message):
            return .failed(message.isEmpty ? "Something went wrong." : message)
        case .paused:
            return .paused(presentation.tookOver ? "Paused. You have the mouse." : "Paused.")
        case .thinking, .acting:
            let step = state.step.trimmingCharacters(in: .whitespacesAndNewlines)
            if !step.isEmpty { return .step(step) }
            // Until the first step, what is being worked on.
            let heard = state.heard.trimmingCharacters(in: .whitespacesAndNewlines)
            return heard.isEmpty ? .none : .heard(heard)
        case .listening:
            let heard = state.heard.trimmingCharacters(in: .whitespacesAndNewlines)
            if !heard.isEmpty { return .heard(heard) }
            let reply = state.reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reply.isEmpty { return .reply(reply) }
            return .none
        case .speaking:
            let reply = state.reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reply.isEmpty { return .reply(reply) }
            return .none
        case .idle, .starting:
            return .none
        }
    }

    private var isFailed: Bool {
        if case .failed = state.phase { return true }
        return false
    }

    private var isExpanded: Bool {
        bodyContent != .none || presentation.typing
    }

    private var capsuleWidth: CGFloat {
        isExpanded ? OverlayPresentation.expandedWidth : OverlayPresentation.compactWidth
    }

    private var cornerRadius: CGFloat {
        isExpanded ? 24 : 30
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            topBar
            if bodyContent != .none {
                bodyBlock
                    .transition(reducedMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
            if presentation.typing {
                typingBar
                    .transition(reducedMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .frame(width: capsuleWidth)
        .background {
            KestrelSkyMac(
                mood: mood,
                level: state.muted ? 0 : state.level,
                steps: state.steps,
                paused: !presentation.visible,
                birdCenter: CGPoint(x: 58, y: OverlayPresentation.topBarHeight / 2 + 4),
                birdStage: CGSize(width: 86, height: 48),
                reading: isExpanded
            )
        }
        .clipShape(shape)
        .overlay {
            // Crisp dual rim keeps the capsule legible against both light white and pure black windows.
            shape
                .strokeBorder(
                    Color.white.opacity(contrast == .increased ? 0.65 : (reducedTransparency ? 0.36 : 0.28)),
                    lineWidth: contrast == .increased ? 1.5 : 1
                )
        }
        .overlay {
            shape
                .stroke(MacFlightPalette.ink.opacity(contrast == .increased ? 0.72 : 0.42), lineWidth: 0.75)
        }
        .animation(reducedMotion ? nil : .smooth(duration: 0.24), value: bodyContent)
        .animation(reducedMotion ? nil : .smooth(duration: 0.22), value: presentation.typing)
        .fixedSize(horizontal: true, vertical: true)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { onSizeChange(proxy.size) }
                    .onChange(of: proxy.size) { _, newSize in onSizeChange(newSize) }
            }
        )
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            // Transparent spacer over the Metal bird stage on the left.
            Color.clear
                .frame(width: 100, height: OverlayPresentation.topBarHeight)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(phaseLabel)
                    .font(MacFlightFont.button(13))
                    .foregroundStyle(.white)
                    .shadow(color: MacFlightPalette.ink.opacity(0.45), radius: 2, y: 1)
                    .lineLimit(1)
                if state.phase == .listening && !state.muted && !isExpanded {
                    Text("Speak or type")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.white.opacity(0.80))
                        .lineLimit(1)
                } else if state.phase == .starting {
                    Text("Getting ready")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.white.opacity(0.80))
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Kestrel status: \(phaseLabel)")

            HStack(spacing: 6) {
                OverlayIconButton(
                    systemImage: state.muted ? "mic.slash.fill" : "mic.fill",
                    label: state.muted ? "Unmute microphone" : "Mute microphone",
                    active: state.muted,
                    disabled: isFailed,
                    action: onToggleMute
                )
                OverlayIconButton(
                    systemImage: state.phase == .paused ? "play.fill" : "pause.fill",
                    label: state.phase == .paused ? "Continue" : "Pause",
                    active: state.phase == .paused,
                    disabled: isFailed,
                    action: onTogglePause
                )
                OverlayIconButton(
                    systemImage: "keyboard",
                    label: presentation.typing ? "Close text field" : "Type a request",
                    active: presentation.typing,
                    action: onToggleTyping
                )
                OverlayIconButton(
                    systemImage: "xmark",
                    label: "End call",
                    destructive: true,
                    action: onEnd
                )
            }
            .padding(.trailing, 12)
        }
        .frame(height: OverlayPresentation.topBarHeight)
    }

    @ViewBuilder
    private var bodyBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Rectangle()
                .fill(Color.white.opacity(contrast == .increased ? 0.30 : 0.16))
                .frame(height: 1)

            switch bodyContent {
            case .none:
                EmptyView()
            case .heard(let text):
                scrollingCopy(text, font: MacFlightFont.serif(16), italic: false)
                    .accessibilityLabel("Heard: \(text)")
            case .step(let text):
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Circle()
                        .fill(MacFlightPalette.paper)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    scrollingCopy(text, font: .system(size: 13.5, weight: .medium), italic: false)
                }
                .accessibilityLabel("Current step: \(text)")
            case .paused(let text):
                HStack(spacing: 10) {
                    Text(verbatim: text)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Continue", action: onTogglePause)
                        .buttonStyle(OverlayPillButtonStyle())
                        .accessibilityLabel("Continue")
                }
            case .reply(let text):
                scrollingCopy(text, font: MacFlightFont.serif(16), italic: false)
                    .accessibilityLabel("Kestrel says: \(text)")
            case .failed(let text):
                Text(verbatim: text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Error: \(text)")
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, presentation.typing ? 8 : 13)
    }

    /// Wraps text up to about 4 lines, then scrolls smoothly with a soft bottom fade instead of hard clipping.
    private func scrollingCopy(_ text: String, font: Font, italic: Bool) -> some View {
        let label = Text(verbatim: text)
            .font(font)
            .italic(italic)
            .foregroundStyle(.white)
            .shadow(color: MacFlightPalette.ink.opacity(0.45), radius: 2, y: 1)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)

        return ViewThatFits(in: .vertical) {
            label
            ScrollView(.vertical) {
                label
                    .padding(.bottom, 18)
            }
            .scrollIndicators(.never)
            .frame(height: 98)
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 22)
                }
            }
        }
        .frame(maxHeight: 98)
    }

    private var typingBar: some View {
        HStack(spacing: 8) {
            OverlayTextField(
                text: Binding(
                    get: { presentation.draft },
                    set: { presentation.draft = $0 }
                ),
                placeholder: "Type a request…",
                onSubmit: submitDraft,
                onCancel: onToggleTyping
            )
            .frame(height: 24)

            Button(action: submitDraft) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(MacFlightPalette.paper)
                    .frame(width: 26, height: 26)
                    .background(MacFlightPalette.ink, in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(presentation.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .opacity(presentation.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
            .accessibilityLabel("Send request")
        }
        .padding(.leading, 13)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(MacFlightPalette.paper, in: Capsule(style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }

    private func submitDraft() {
        let trimmed = presentation.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        presentation.draft = ""
        onSendDraft(trimmed)
    }
}

private struct OverlayIconButton: View {
    let systemImage: String
    let label: String
    var active = false
    var destructive = false
    var disabled = false
    let action: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(foregroundColor)
                .frame(width: 28, height: 28)
                .background(backgroundColor, in: Circle())
                .overlay {
                    if contrast == .increased {
                        Circle().strokeBorder(Color.white.opacity(0.65), lineWidth: 1)
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .help(label)
        .accessibilityLabel(label)
    }

    private var foregroundColor: Color {
        if active { return MacFlightPalette.ink }
        return .white
    }

    private var backgroundColor: Color {
        if destructive { return MacFlightPalette.danger.opacity(0.88) }
        if active { return MacFlightPalette.paper }
        return MacFlightPalette.ink.opacity(0.56)
    }
}

private struct OverlayPillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(MacFlightFont.button(12.5))
            .foregroundStyle(MacFlightPalette.ink)
            .padding(.horizontal, 13)
            .padding(.vertical, 6)
            .background(MacFlightPalette.paper, in: Capsule(style: .continuous))
            .opacity(configuration.isPressed ? 0.78 : 1)
    }
}

/// Native NSTextField bridge so keyboard input works reliably inside a non-activating NSPanel.
private struct OverlayTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let onSubmit: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13.5)
        field.textColor = NSColor(srgbRed: 0.078, green: 0.149, blue: 0.212, alpha: 1)
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder,
            attributes: [
                .foregroundColor: NSColor(srgbRed: 0.290, green: 0.345, blue: 0.392, alpha: 0.8),
                .font: NSFont.systemFont(ofSize: 13.5),
            ]
        )
        field.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Request text")
        DispatchQueue.main.async { [weak field] in
            guard let field, let window = field.window else { return }
            window.makeFirstResponder(field)
        }
        return field
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: OverlayTextField
        init(_ parent: OverlayTextField) { self.parent = parent }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onCancel()
                return true
            }
            return false
        }
    }
}
