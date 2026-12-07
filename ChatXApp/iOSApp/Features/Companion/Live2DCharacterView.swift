import SwiftUI
import WebKit

/// A SwiftUI view that renders a Live2D model via WKWebView + pixi-live2d-display.
struct Live2DCharacterView: UIViewRepresentable {

    let modelName: String
    /// Bundle subdirectory holding the model files. Ivy's model ships under
    /// `Ibuki/`, so a root-only lookup finds nothing and the character never
    /// appears.
    let modelSubdirectory: String?
    let mouthOpenValue: Float
    let expression: String
    /// Motion played once the model finishes loading — "login" for the
    /// first-ever entry, "none" afterwards.
    let initialMotion: String
    let onInitialMotionPlayed: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            modelName: modelName,
            modelSubdirectory: modelSubdirectory,
            initialMotion: initialMotion,
            onInitialMotionPlayed: onInitialMotionPlayed
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.preferences.setValue(true, forKey: "allowFileAccessFromFileURLs")

        let handler = context.coordinator
        config.userContentController.add(handler, name: "live2d")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.navigationDelegate = context.coordinator

        context.coordinator.webView = webView

        if let htmlURL = Bundle.main.url(forResource: "live2d", withExtension: "html") {
            webView.loadFileURL(htmlURL, allowingReadAccessTo: Bundle.main.bundleURL)
            NSLog("[Live2D] Loading HTML from: %@", htmlURL.absoluteString)
        } else {
            NSLog("[Live2D] ERROR: live2d.html not found in bundle")
        }

        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.modelLoaded else { return }
        webView.evaluateJavaScript("window.setMouthOpen(\(mouthOpenValue));", completionHandler: nil)

        if context.coordinator.lastExpression != expression {
            context.coordinator.lastExpression = expression
            // setEmotion, not setExpression: the latter is a legacy 4-name
            // mapper that collapses surprised/annoyed/teasing into "calm".
            webView.evaluateJavaScript("window.setEmotion('\(expression)');", completionHandler: nil)
        }
    }

    @MainActor
    class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var webView: WKWebView?
        let modelName: String
        let modelSubdirectory: String?
        var modelLoaded = false
        var lastExpression = ""
        let initialMotion: String
        let onInitialMotionPlayed: () -> Void

        init(
            modelName: String,
            modelSubdirectory: String?,
            initialMotion: String,
            onInitialMotionPlayed: @escaping () -> Void
        ) {
            self.modelName = modelName
            self.modelSubdirectory = modelSubdirectory
            self.initialMotion = initialMotion
            self.onInitialMotionPlayed = onInitialMotionPlayed
            super.init()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            NSLog("[Live2D] HTML page loaded, loading model...")

            if let modelURL = Bundle.main.url(
                forResource: "\(modelName).model3",
                withExtension: "json",
                subdirectory: modelSubdirectory
            ) {
                let path = modelURL.absoluteString
                NSLog("[Live2D] Model path: %@", path)
                webView.evaluateJavaScript("loadModel('\(path)', '\(self.initialMotion)');") { _, error in
                    if let error = error {
                        NSLog("[Live2D] JS eval error: %@", error.localizedDescription)
                    }
                }
            } else {
                NSLog("[Live2D] ERROR: %@.model3.json not found", self.modelName)
            }

            // Listen for JS eval requests (e.g. preset switch)
            NotificationCenter.default.addObserver(
                forName: Notification.Name("live2dEvalJS"),
                object: nil,
                queue: .main
            ) { [weak self] note in
                guard let js = note.object as? String else { return }
                Task { @MainActor [weak self] in
                    _ = try? await self?.webView?.evaluateJavaScript(js)
                }
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            NSLog("[Live2D] Navigation failed: %@", error.localizedDescription)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            NSLog("[Live2D] Provisional nav failed: %@", error.localizedDescription)
        }

        /// The page runs in its own OS process, which iOS can kill under
        /// memory pressure. Without this the view keeps showing the last
        /// frame forever — indistinguishable from a frozen animation.
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            NSLog("[Live2D] WebContent process terminated — reloading")
            modelLoaded = false
            webView.reload()
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let event = body["event"] as? String else { return }

            switch event {
            case "modelReady":
                NSLog("[Live2D] Model ready!")
                modelLoaded = true
                onInitialMotionPlayed()
            case "appReady":
                NSLog("[Live2D] WebView app ready")
            case "contextLost":
                // Velora's live2d.html reports a lost WebGL context; ChatX's
                // never sends this event, so ChatX's handler — which this file
                // was copied from — has no case for it. The page was calling
                // out and nothing answered, leaving the model frozen on
                // whatever frame it died on (owner report 2026-07-27).
                NSLog("[Live2D] WebGL context lost — reloading")
                modelLoaded = false
                webView?.reload()
            case "error":
                let msg = body["message"] as? String ?? "unknown"
                NSLog("[Live2D] JS error: %@", msg)
            default:
                break
            }
        }
    }
}
