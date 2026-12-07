import SwiftUI

/// Typography tokens (design §3.1).
///
/// SF Pro for English, PingFang SC for Chinese. SwiftUI auto-selects the correct
/// font for the script, so we just specify weights and sizes.
public enum ChatXTypography {

    /// 大屏问候，32-40pt semibold (design §B Hero text).
    public static let hero = Font.system(size: 36, weight: .semibold, design: .default)

    /// Section title, 28pt semibold.
    public static let title = Font.system(size: 28, weight: .semibold, design: .default)

    /// Top bar title, 17pt medium.
    public static let topBarTitle = Font.system(size: 17, weight: .medium, design: .default)

    /// Body text, 16pt regular with generous line-height (design §3.1).
    public static let body = Font.system(size: 16, weight: .regular, design: .default)

    /// Suggestion chip text, 14pt medium.
    public static let chipText = Font.system(size: 14, weight: .medium, design: .default)

    /// Small labels (model badge, mood pill).
    public static let pill = Font.system(size: 11, weight: .medium, design: .default)

    /// Monospace for code blocks. SF Mono is system default monospace.
    public static let codeBlock = Font.system(size: 13, weight: .regular, design: .monospaced)
}
