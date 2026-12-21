import SwiftUI
import UIKit

extension View {
    @ViewBuilder
    func legacyButtonDecoration<Decorated: View>(
        @ViewBuilder _ decorate: (Self) -> Decorated
    ) -> some View {
        if #available(iOS 26.0, *) {
            self
        } else {
            decorate(self)
        }
    }

    @ViewBuilder
    func nativeGlassButton<Legacy: PrimitiveButtonStyle>(
        circular: Bool = false,
        tint: Color? = nil,
        legacy: Legacy
    ) -> some View {
        if #available(iOS 26.0, *) {
            let material = tint.map { Glass.regular.tint($0) } ?? .regular
            self.buttonStyle(.glass(material))
                .buttonBorderShape(circular ? .circle : .capsule)
        } else {
            self.buttonStyle(legacy)
        }
    }

    @ViewBuilder
    func nativeGlassButton<Legacy: ButtonStyle>(
        circular: Bool = false,
        tint: Color? = nil,
        legacy: Legacy
    ) -> some View {
        if #available(iOS 26.0, *) {
            let material = tint.map { Glass.regular.tint($0) } ?? .regular
            self.buttonStyle(.glass(material))
                .buttonBorderShape(circular ? .circle : .capsule)
        } else {
            self.buttonStyle(legacy)
        }
    }

    @ViewBuilder
    func nativeProminentGlassButton<Legacy: PrimitiveButtonStyle>(
        tint: Color,
        circular: Bool = false,
        legacy: Legacy
    ) -> some View {
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glassProminent)
                .buttonBorderShape(circular ? .circle : .capsule)
                .tint(tint)
        } else {
            self.buttonStyle(legacy)
        }
    }

    @ViewBuilder
    func nativeProminentGlassButton<Legacy: ButtonStyle>(
        tint: Color,
        circular: Bool = false,
        legacy: Legacy
    ) -> some View {
        if #available(iOS 26.0, *) {
            self.buttonStyle(.glassProminent)
                .buttonBorderShape(circular ? .circle : .capsule)
                .tint(tint)
        } else {
            self.buttonStyle(legacy)
        }
    }

    @ViewBuilder
    func nativeSheetBackground<Background: ShapeStyle>(legacy: Background) -> some View {
        if #available(iOS 26.0, *) {
            self
        } else {
            presentationBackground(legacy)
        }
    }
}

/// An inline system search bar so the existing header, live filtering and
/// cancel action can stay in place.
struct VeloraNativeSearchBar: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let tint: Color
    var isVisible = true
    var focusOnMount = false
    var onSubmit: (() -> Void)? = nil
    var onCancel: (() -> Void)? = nil

    func makeUIView(context: Context) -> UISearchBar {
        let bar = InlineSearchBar()
        bar.searchBarStyle = .minimal
        bar.keyboardAppearance = .dark
        bar.searchTextField.keyboardAppearance = .dark
        bar.autocapitalizationType = .none
        bar.autocorrectionType = .no
        bar.focusOnMount = focusOnMount
        bar.wantsFocus = focusOnMount
        bar.isSearchVisible = isVisible
        bar.delegate = context.coordinator
        return bar
    }

    func updateUIView(_ bar: UISearchBar, context: Context) {
        context.coordinator.parent = self
        if bar.placeholder != placeholder { bar.placeholder = placeholder }
        let color = UIColor(tint)
        if bar.tintColor != color { bar.tintColor = color }
        if bar.showsCancelButton != (onCancel != nil) { bar.showsCancelButton = onCancel != nil }
        if bar.text != text { bar.text = text }
        if let inline = bar as? InlineSearchBar {
            let focusRequested = focusOnMount && !inline.wantsFocus
            inline.wantsFocus = focusOnMount
            inline.isSearchVisible = isVisible
            if isVisible, focusRequested, bar.window != nil {
                // Pre-mounted search bars focus on becoming visible;
                // async so the expanding layout lands first.
                DispatchQueue.main.async { [weak bar] in
                    guard let bar, bar.window != nil,
                          (bar as? InlineSearchBar)?.isSearchVisible == true else { return }
                    bar.searchTextField.becomeFirstResponder()
                }
            }
        }
        if !isVisible, bar.searchTextField.isFirstResponder {
            bar.searchTextField.resignFirstResponder()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    final class Coordinator: NSObject, UISearchBarDelegate {
        var parent: VeloraNativeSearchBar

        init(parent: VeloraNativeSearchBar) { self.parent = parent }

        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            if parent.text != searchText { parent.text = searchText }
        }

        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            parent.onSubmit?()
            searchBar.searchTextField.resignFirstResponder()
        }

        func searchBarCancelButtonClicked(_ searchBar: UISearchBar) {
            searchBar.searchTextField.resignFirstResponder()
            parent.onCancel?()
        }
    }

    private final class InlineSearchBar: UISearchBar {
        var focusOnMount = false
        var wantsFocus = false
        var isSearchVisible = true

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil, focusOnMount, isSearchVisible else { return }
            focusOnMount = false
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, self.isSearchVisible else { return }
                self.searchTextField.becomeFirstResponder()
            }
        }
    }
}
