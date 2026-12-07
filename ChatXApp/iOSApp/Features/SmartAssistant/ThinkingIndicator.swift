import SwiftUI

/// Aurora three-dot pulse used while the AI is "thinking" (Requirement 3.4.2 + 3.14).
///
/// The label changes based on the streaming state — "正在思考" / "正在阅读资料" /
/// "正在形成答案" — and the dots' gradient flavor changes to match (violet / cyan / pink).
struct ThinkingIndicator: View {

    let state: ChatViewModel.ThinkingState
    @State private var phase: Int = 0

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    Circle()
                        .fill(gradient)
                        .frame(width: 7, height: 7)
                        .scaleEffect(phase == i ? 1.0 : 0.55)
                        .opacity(phase == i ? 1.0 : 0.5)
                        .animation(.easeInOut(duration: 0.45), value: phase)
                }
            }
            Text(label)
                .font(ChatXTypography.pill)
                .foregroundStyle(.white.opacity(0.55))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.white.opacity(0.04))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.06), lineWidth: 1))
        )
        .onAppear { animate() }
        .accessibilityLabel(label)
    }

    private var gradient: LinearGradient {
        switch state {
        case .thinking:      return AuroraGradient.thinking
        case .reading:       return AuroraGradient.reading
        case .formingAnswer: return AuroraGradient.forming
        }
    }

    private var label: String {
        switch state {
        case .thinking:      return "正在思考"
        case .reading:       return "正在阅读资料"
        case .formingAnswer: return "正在形成答案"
        }
    }

    private func animate() {
        Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 350_000_000)
                phase = (phase + 1) % 3
            }
        }
    }
}

#Preview {
    VStack(spacing: 16) {
        ThinkingIndicator(state: .thinking)
        ThinkingIndicator(state: .reading)
        ThinkingIndicator(state: .formingAnswer)
    }
    .padding()
    .background(Color.chatxMidnightInk)
}
