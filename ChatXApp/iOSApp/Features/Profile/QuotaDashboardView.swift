import SwiftUI

/// 今日用量 — moved to a secondary page from the Profile main screen.
/// Shows the same quota rows that were previously inline on the Profile page.
struct QuotaDashboardView: View {

    let viewModel: ProfileViewModel
    @Environment(\.themePref) private var themePref

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ForEach(viewModel.quotas) { quota in
                    QuotaCard(quota: quota)
                }
                Spacer(minLength: 32)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .scrollIndicators(.hidden)
        .themedBackground()
        .navigationTitle("今日用量")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func QuotaCard(quota: ProfileViewModel.QuotaRow) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(quota.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AdaptiveColors.primaryText(themePref))
                if quota.isUnlimited {
                    Text("无限 · \(quota.resetWindow)")
                        .font(.caption)
                        .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
                } else if quota.limit == 0 {
                    Text("不可用 · 升级解锁")
                        .font(.caption)
                        .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
                } else {
                    Text("\(quota.used) / \(quota.limit) · \(quota.resetWindow)")
                        .font(.caption)
                        .foregroundStyle(AdaptiveColors.tertiaryText(themePref))
                }
            }
            Spacer()
            if !quota.isUnlimited && quota.limit > 0 {
                CircularProgressView(
                    progress: Double(quota.used) / Double(quota.limit),
                    lineWidth: 4,
                    size: 48
                )
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(AdaptiveColors.subtleCardFill(themePref))
                .overlay(RoundedRectangle(cornerRadius: 14)
                    .stroke(AdaptiveColors.subtleCardStroke(themePref), lineWidth: 1))
        )
    }
}

private struct CircularProgressView: View {
    let progress: Double
    let lineWidth: CGFloat
    let size: CGFloat
    @Environment(\.themePref) private var themePref

    private var isHigh: Bool { progress > 0.8 }

    var body: some View {
        ZStack {
            Circle()
                .stroke(AdaptiveColors.cardStroke(themePref), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: min(progress, 1.0))
                .stroke(
                    isHigh ? AnyShapeStyle(Color.red.opacity(0.85))
                           : AnyShapeStyle(ChatXColors.coolAccent),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
            Text("\(Int(progress * 100))%")
                .font(.system(size: size > 40 ? 12 : 10, weight: .semibold))
                .foregroundStyle(isHigh ? Color.red.opacity(0.85) : AdaptiveColors.primaryText(themePref))
        }
        .frame(width: size, height: size)
    }
}
