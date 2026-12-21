import SwiftUI
import ChatXCore

struct SharedStoryView: View {
    let role: FlagshipRole
    let story: SharedStory
    private var script: FlagshipScript { role.script }
    let savedSignal: String?
    let saveSignal: (String, SharedStory.SignalOption) -> Void
    let choose: (SharedStory.Branch) -> Void
    let finish: (SharedStory.Boundary) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var pendingEnding: SharedStory.Boundary?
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
            .navigationTitle(script.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .preferredColorScheme(.dark)
        .accessibilityIdentifier(role.screenID + ".story")
    }

    private var firstAct: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(script.opening).font(.title2.bold())
            if role == .vivienne {
                Image("vivienne_after_closing")
                    .resizable()
                    .scaledToFit()
                    .clipShape(.rect(cornerRadius: 16))
                    .accessibilityLabel(Text("Two glasses on the counter of a closed wine bar."))
            }
            Text(script.setup)
            Text(script.secret)
            if let savedSignal {
                Text(role.payoff(savedSignal)).fontWeight(.medium)
            }
            if savedSignal != nil || story.signalChosenAt == nil { signalChoices }
            if story.signalChosenAt != nil {
                Divider()
                Text(script.question).font(.headline)
                option(script.publicChoice, id: role.screenID + ".branch.public") {
                    choose(.duringService)
                }
                option(script.privateChoice, id: role.screenID + ".branch.private") {
                    choose(.afterClosing)
                }
            }
        }
    }

    @ViewBuilder
    private var signalChoices: some View {
        if savedSignal == nil {
            Text(script.prompt).font(.headline)
            signalInputs
        } else {
            DisclosureGroup("Change the meaning", isExpanded: $writingSignal) {
                signalInputs.padding(.top, 12)
            }
        }
    }

    private var signalInputs: some View {
        VStack(alignment: .leading, spacing: 10) {
            signalOption(script.first, option: .miss)
            signalOption(script.second, option: .stay)
            signalOption(script.third, option: .tomorrow)
            TextField("Write your own meaning", text: $customSignal, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...3)
                .accessibilityIdentifier(role.screenID + ".signal.custom")
            Button("Set our signal") {
                saveSignal(customSignal, .custom)
                writingSignal = false
            }
            .disabled(SharedStory.signal(customSignal, role: role) == nil)
            Text("80 characters or fewer.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func signalOption(_ label: String, option choice: SharedStory.SignalOption) -> some View {
        option(label, id: role.screenID + ".signal.\(choice.rawValue)") {
            saveSignal(label, choice)
            writingSignal = false
        }
    }

    private func secondAct(_ branch: SharedStory.Branch) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            let inPublic = branch == .duringService
            Text(inPublic ? script.publicTitle : script.privateTitle).font(.title2.bold())
            Text(inPublic ? script.publicScene : script.privateScene)
            Text(inPublic ? script.publicChange : script.privateChange)
            Divider()
            Text("Where should the signal belong?").font(.headline)
            option(script.shared, id: role.screenID + ".boundary.shared", busy: pendingEnding == .shared) {
                selectEnding(.shared)
            }
            option(script.quiet, id: role.screenID + ".boundary.private", busy: pendingEnding == .afterClosing) {
                selectEnding(.afterClosing)
            }
        }
    }

    private func selectEnding(_ boundary: SharedStory.Boundary) {
        guard pendingEnding == nil else { return }
        pendingEnding = boundary
        // End the tap handler before entering the existing main-context save.
        Task { @MainActor in
            defer { pendingEnding = nil }
            finish(boundary)
        }
    }

    private var ending: some View {
        VStack(alignment: .leading, spacing: 18) {
            let inPublic = story.branch == .duringService
            Text(inPublic ? script.publicEnd : script.privateEnd).font(.title2.bold())
            Text(inPublic ? script.publicResult : script.privateResult)
            if savedSignal != nil {
                Text("A few days later").font(.headline)
                Text(script.hint).foregroundStyle(.secondary)
            }
            Button("Done") { dismiss() }
                .buttonStyle(.borderedProminent)
        }
    }

    private func option(_ title: String, id: String, busy: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "chevron.right").font(.caption)
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 8)
        }
        .buttonStyle(.bordered)
        .disabled(pendingEnding != nil)
        .accessibilityIdentifier(id)
    }
}

struct SharedStorySheet: View {
    let account: String
    let companion: CompanionProfile
    @State private var pilot = SharedStoryPilot.shared
    @State private var saveFailed = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let role = companion.flagship, pilot.canPlay(companion, account: account) {
            let story = pilot.story(for: account, role: role)
            let signal = pilot.signal(for: account, companion: companion)
            SharedStoryView(role: role, story: story, savedSignal: signal?.value) { text, option in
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
