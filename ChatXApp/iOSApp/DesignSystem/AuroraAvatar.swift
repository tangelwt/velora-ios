import SwiftUI

/// Composable AI avatar — radial Aurora gradient sphere with a soft highlight
/// and a centered ✨ sparkle. Used on the workshop-style video / image
/// generation top bars.
///
/// Renders crisply at any size (24pt → 128pt) since it's pure SwiftUI shapes
/// rather than a bitmap, so we don't need a 32×32 / 64×64 / 128×128 asset
/// set for it.
struct AuroraAvatar: View {

    var size: CGFloat = 36

    var body: some View {
        ZStack {
            // Outer halo — barely visible on small sizes, prominent on large
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            Color(red: 0.66, green: 0.45, blue: 1.00).opacity(0.45),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: size * 0.30,
                        endRadius: size * 0.60
                    )
                )
                .frame(width: size * 1.25, height: size * 1.25)
                .blur(radius: size * 0.10)

            // Core sphere — diagonal Aurora gradient
            Circle()
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.42, green: 0.23, blue: 0.98),
                            Color(red: 0.71, green: 0.42, blue: 1.00),
                            Color(red: 0.92, green: 0.55, blue: 0.95),
                            Color(red: 0.46, green: 0.79, blue: 1.00)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: size, height: size)

            // Specular highlight — small white blur in the upper-left
            Circle()
                .fill(Color.white.opacity(0.55))
                .frame(width: size * 0.30, height: size * 0.30)
                .offset(x: -size * 0.18, y: -size * 0.20)
                .blur(radius: size * 0.06)

            // Center sparkle glyph
            Image(systemName: "sparkles")
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.25), radius: size * 0.04, y: size * 0.02)
        }
        .frame(width: size, height: size)
    }
}

#Preview {
    HStack(spacing: 16) {
        AuroraAvatar(size: 24)
        AuroraAvatar(size: 36)
        AuroraAvatar(size: 64)
        AuroraAvatar(size: 96)
    }
    .padding()
    .background(Color.black)
}
