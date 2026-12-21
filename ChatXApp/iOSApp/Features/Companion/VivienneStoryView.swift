import SwiftUI
import ChatXCore

struct VivienneStoryView: View {
    let story: VivienneStory
    let savedSignal: String?
    let saveSignal: (String, VivienneStory.SignalOption) -> Void
    let choose: (VivienneStory.Branch) -> Void
    let finish: (VivienneStory.Boundary) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var writingSignal = false
    @State private var customSignal = ""

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if story.completedAt != nil {
                        ending
                    } else if let branch = story.branch {
                        secondAct(branch)
                    } else {
                        firstAct
                    }
                }
                .frame(maxWidth: 540, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .id(story.completedAt != nil ? "ending" : story.branch?.rawValue ?? "opening")
            .navigationTitle("The 2:17 A.M. Message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .preferredColorScheme(.dark)
        .accessibilityIdentifier("vivienne217.story")
    }

    private var firstAct: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("2:17 A.M. · After closing").font(.title2.bold())
            Image("vivienne_after_closing")
                .resizable()
                .scaledToFit()
                .clipShape(.rect(cornerRadius: 16))
                .accessibilityLabel(Text("Two glasses on the counter of a closed wine bar."))
            Text("The door’s locked. Your second glass is on the counter. Vivienne only pours it when she’s about to tell the truth.")
            Text("“I used to sing jazz. I told everyone the piano was broken.” She looks down at her hands. “It wasn’t. Tomorrow, I think I’d like to try again.”")
            if let savedSignal {
                Text("She taps the counter three times. “\(savedSignal). Good. I wanted to say it once while it was just us.”")
                    .fontWeight(.medium)
            }
            if savedSignal != nil || story.signalChosenAt == nil { signalChoices }
            if story.signalChosenAt != nil {
                Divider()
                Text("She asks how you’d like to be there tomorrow.").font(.headline)
                option("Hear you sing with the bar open", id: "vivienne217.branch.public") {
                    choose(.duringService)
                }
                option("I’ll stay after closing, if you want", id: "vivienne217.branch.private") {
                    choose(.afterClosing)
                }
            }
        }
    }

    @ViewBuilder
    private var signalChoices: some View {
        if savedSignal == nil {
            Text("What should three knocks mean?").font(.headline)
            signalInputs
        } else {
            DisclosureGroup("Change the meaning", isExpanded: $writingSignal) {
                signalInputs.padding(.top, 12)
            }
        }
    }

    private var signalInputs: some View {
        VStack(alignment: .leading, spacing: 10) {
            signalOption("I miss you", value: String(localized: "I miss you"), option: .miss)
            signalOption("Don’t go yet", value: String(localized: "Don’t go yet"), option: .stay)
            signalOption("Come back to this seat tomorrow", value: String(localized: "Come back to this seat tomorrow"), option: .tomorrow)
            TextField("Write your own meaning", text: $customSignal, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...3)
                .accessibilityIdentifier("vivienne217.signal.custom")
            Button("Set our signal") {
                saveSignal(customSignal, .custom)
                writingSignal = false
            }
            .disabled(VivienneStory.signal(customSignal) == nil)
            Text("80 characters or fewer.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func signalOption(_ label: LocalizedStringKey, value: String, option choice: VivienneStory.SignalOption) -> some View {
        option(label, id: "vivienne217.signal.\(choice.rawValue)") {
            saveSignal(value, choice)
            writingSignal = false
        }
    }

    private func secondAct(_ branch: VivienneStory.Branch) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if branch == .duringService {
                Text("The next evening · A full house").font(.title2.bold())
                Text("She walks past a room full of regulars, composed as ever. Three taps on the counter. To everyone else, she’s checking for an empty glass. You hear what she means.")
                Text("Vivienne takes her place at the piano. Her first note shakes. The second one holds. By the end of the song, a whole room has heard the voice she kept to herself for two years.")
            } else {
                Text("The next evening · The last chair").font(.title2.bold())
                Text("All evening she is the same unflappable owner. When a regular asks about the piano, she smiles and changes the subject. She waits until the last guest leaves to tap the counter three times.")
                Text("She sings softly and leaves the mistakes in. No crowd hears her return that night. You’re the first person in two years to hear the unfinished song she’s been writing.")
            }
            Divider()
            Text("Where should the signal belong?").font(.headline)
            option("Make it ours, even when the bar is open", id: "vivienne217.boundary.shared") {
                finish(.shared)
            }
            option("Keep it between us after closing", id: "vivienne217.boundary.private") {
                finish(.afterClosing)
            }
        }
    }

    private var ending: some View {
        VStack(alignment: .leading, spacing: 18) {
            if story.branch == .duringService {
                Text("One more song").font(.title2.bold())
                Text("The regulars ask whether she’ll sing again on Friday. “Maybe,” she tells them. When you’re the last one by the counter, she admits she’s already picked the song.")
            } else {
                Text("An audience of one").font(.title2.bold())
                Text("She writes a second verse in the margin of the drinks menu. It’s still untitled. The regulars can wait. The next time she wants someone to hear it, she knows which chair to leave down.")
            }
            Text("A few days later").font(.headline)
            Text("You can bring the signal back in an ordinary chat with “three knocks.” Manage what Vivienne remembers from the book icon in chat.")
                .foregroundStyle(.secondary)
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
        }
    }

    private func option(_ title: LocalizedStringKey, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 8)
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier(id)
    }
}

struct VivienneStorySheet: View {
    let account: String
    let companion: CompanionProfile
    @State private var pilot = VivienneStoryPilot.shared
    @State private var saveFailed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if pilot.canPlay(companion, account: account) {
            let story = pilot.story(for: account)
            let signal = pilot.signal(for: account, companion: companion)
            VivienneStoryView(story: story, savedSignal: signal?.value) { text, option in
                do { try pilot.saveSignal(text, option: option, companion: companion, account: account) }
                catch { saveFailed = true }
            } choose: { branch in
                pilot.choose(branch, companion: companion, account: account)
            } finish: { boundary in
                do { try pilot.finish(boundary, companion: companion, account: account) }
                catch { saveFailed = true }
            }
            .alert("Couldn't save changes on this device.", isPresented: $saveFailed) {
                Button("OK", role: .cancel) {}
            }
        } else {
            Color.clear.onAppear { dismiss() }
        }
    }
}
