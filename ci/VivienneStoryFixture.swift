import SwiftUI
import ChatXCore

/// Entry point used only by the disposable simulator copy.
@main
struct VivienneStoryFixture: App {
    private let screen = ProcessInfo.processInfo.arguments.last ?? ""

    private var story: VivienneStory {
        var story = VivienneStory()
        story.start(at: .now)
        if screen != "-Opening" {
            story.chooseSignal(at: .now)
            story.choose(screen == "-Private" ? .afterClosing : .duringService)
        }
        return story
    }

    var body: some Scene {
        WindowGroup {
            VivienneStoryView(story: story, savedSignal: screen == "-Opening" ? nil : "I miss you",
                              saveSignal: { _, _ in }, choose: { _ in }, finish: { _ in })
        }
    }
}
