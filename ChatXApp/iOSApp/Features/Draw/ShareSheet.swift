import SwiftUI
import UIKit

/// Tiny `Identifiable` wrapper so SwiftUI can drive the system share sheet via
/// `.sheet(item:)`. Used by the image message bubble's "分享" action.
struct ShareItem: Identifiable {
    let id = UUID()
    let items: [Any]
}

/// Bridges `UIActivityViewController` into SwiftUI so generated images can be
/// shared through the standard iOS share sheet.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}
