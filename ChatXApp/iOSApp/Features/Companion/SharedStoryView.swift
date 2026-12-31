import SwiftUI
import UIKit
import ChatXCore

struct StoryLine: Identifiable, Sendable {
    let id = UUID()
    let user: Bool
    let text: String
}

/// The host owns persistence and chat calls. A typed conversation never selects a branch.
struct SharedStoryView: View {
    typealias Node = StorySpaceAct.Node
    typealias Option = StorySpaceAct.Option
    let role: FlagshipRole
    let act: StorySpaceAct
    let initial: Node
    let artwork: StoryArtwork
    let stayedInitially: Bool
    let commit: (Option, String, Bool) throws -> Void
    let advanceScene: (Node, Bool) throws -> Void
    let reply: @MainActor (String, [StoryLine], String, [String]) async -> String?
    var speak: @MainActor (String, Bool) async -> Bool = { _, _ in false }
    var prefetch: @MainActor (String) async -> Void = { _ in }
    /// Remote episode layout switches. Defaults reproduce the bundled
    /// acts exactly; a published package may hide pieces of the chrome.
    /// Visibility only: a package whose layout.options style is "list"
    /// still plays in this existing swipe player — the style is data,
    /// the screen does not change (UI freeze).
    var showsOptions = true
    var showsComposer = true
    var showsCall = true
    var sfxEnabled = true
    /// Package sound effects by moment ("enter"/"choice"/"tap"/
    /// "knock") as local file paths; absent moments keep the bundled
    /// sounds. All of them obey `sfxEnabled`.
    var sfxReferences: [String: String] = [:]
    /// The bundled acts replace the ending with their stay lines,
    /// place and boudoir shot when she was asked to stay. A remote
    /// episode authors its own endings, so the host turns this off:
    /// selectedStay still follows the stay option, but the package's
    /// ending lines, place and background stay as published.
    var usesBundledStayEnding = true
    /// `nil` keeps the built-in ending suggestions, `[]` hides them.
    var endingSuggestions: [String]? = nil
    /// Per-option tone tags from the package, keyed by "nodeId/optionId".
    var optionTags: [String: String] = [:]
    /// Music reference for remote episodes; `respectActMusic` stops the
    /// per-role bundled bed from overriding the package mix.
    var bgmOverride: String? = nil
    var respectActMusic = false
    var voiceTimeoutSeconds: Double = 25
    /// Published remote episode: its own scene pictures always win
    /// over the bundled acts' legacy shots, free-input replies never
    /// switch the picture, and a line with no ready voice is a silent
    /// subtitle (readable dwell, no missing-voice notice) instead of
    /// an error. Layout and controls are identical either way.
    var remoteEpisode = false
    var playFixed: (@MainActor @Sendable (String, String?) async -> Bool)? = nil
    var preparePicture: (@MainActor (String) async -> Void)? = nil
    var seriesLink: SpaceSeriesLink? = nil
    @State private var directory = SpaceDirectory()
    @State private var endingSaved = false
    @Binding var callPresented: Bool

    let close: () -> Void
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduced
    @StateObject private var media = StorySpaceMedia()
    @State private var selected: Node?
    @State private var bubbles: [StoryLine] = []
    /// What the card text box shows right now: the node's question lines,
    /// replaced (not appended to) by her reply when it arrives.
    @State private var shownLines: [String] = []
    @State private var ready = false
    @State private var draft = ""
    @State private var pending: StoryLine?
    @State private var notice: String?
    @State private var shot: String?
    @State private var frame = StoryFrameGate()
    @State private var picked: Option?
    @State private var previousReply: String?
    @State private var selectedStay: Bool?
    private var stayed: Bool { selectedStay ?? stayedInitially }
    @State private var speaking = false
    @State private var stepping = false
    @State private var choiceIndex: Int? = 0
    @State private var swayOffset: CGFloat = 0
    /// Resumed by a tap on the card (or the dwell timeout) so a
    /// silent subtitle can be read, then dismissed early.
    @State private var dwellContinuation: CheckedContinuation<Void, Never>?
    @State private var freeRound = 0
    private let selectionHaptic = UISelectionFeedbackGenerator()
    private let confirmHaptic = UIImpactFeedbackGenerator(style: .light)
    @FocusState private var focused: Bool

    private var node: Node { selected ?? initial }
    private var zh: Bool { locale.language.languageCode?.identifier == "zh" }
    private var animation: Animation? { reduced ? nil : .easeOut(duration: 0.2) }
    private var allowedShots: [String] {
        StoryShot.allowedShots(remoteEpisode: remoteEpisode, role: role,
                               stage: node.stage, stayed: stayed)
    }
    /// One picture per question (owner 2026-12-31): the node's own
    /// background, shown from the moment the question opens and held
    /// through her reply. A free-input reply may switch the shot
    /// within the question; entering the next node always restores
    /// that node's picture (see `advance`/`present`).
    private var portraitReference: String? {
        StoryShot.portraitReference(
            remoteEpisode: remoteEpisode,
            sceneBackground: node.background,
            shotReference: shot.flatMap { StoryShot.reference(role: role, shot: $0) },
            stayEndingReference: usesBundledStayEnding && stayed && node.stage == .ending
                ? StoryShot.reference(role: role, shot: "boudoir") : nil)
    }
    private var presentation: UUID? {
        frame.presentation(active: phase == .active, covered: callPresented || directory.showing)
    }

    private var quote: String {
        guard ready else { return "" }
        // Owner 2026-12-26: no flowing text, shown all at once. Only the
        // current question OR her latest reply — a reply clears the
        // question instead of stacking under it, and a repeated fallback
        // line never shows twice.
        if !shownLines.isEmpty { return shownLines.joined(separator: "\n") }
        return node.lines.map { $0.text(chinese: zh) }.joined(separator: "\n")
    }

    /// Replace the card text with her reply alone. Returns false when the
    /// reply is the same line already on screen (repeated fallback), so
    /// callers do not append a duplicate to the history.
    @discardableResult
    private func showReply(_ text: String) -> Bool {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty else { return false }
        let duplicate = shownLines == [line]
        withAnimation(animation) { shownLines = [line] }
        return !duplicate
    }

    /// Every fixed line of the whole act/episode, not just the current
    /// node's replies: by the time a choice is tapped its voice is
    /// already on the phone (owner 2026-12-31).
    private func prefetchFixedVoices() async {
        var seen = Set<String>()
        var lines: [String] = []
        for scene in act.nodes {
            lines += scene.lines.map { $0.text(chinese: zh) }
            lines += scene.options.compactMap { $0.reply?.text(chinese: zh) }
        }
        if usesBundledStayEnding {
            lines += StorySpaceAct.stayEnding(role: role, chinese: zh) ?? []
        }
        for line in lines where seen.insert(line).inserted {
            guard !Task.isCancelled else { return }
            await prefetch(line)
        }
    }

    private var place: String {
        if usesBundledStayEnding, stayed, node.stage == .ending, role == .vivienne {
            return zh ? "楼上 · 她把灯留给你" : "Upstairs · she left the lamp on"
        }
        if usesBundledStayEnding, stayed, node.stage == .ending, role == .odette {
            return zh ? "锁了门的健身房 · 这一分钟归你" : "Locked gym · this minute is yours"
        }
        return node.scene.text(chinese: zh)
    }

    var body: some View {
        VStack(spacing: 10) {
            header
            card
            if endingSaved && ready && !speaking, let link = seriesLink {
                endingNavigation(link)
            }
            if showsOptions {
                choices
                    .opacity(ready && !stepping ? 1 : 0)
                    .accessibilityHidden(!ready || stepping)
                    .allowsHitTesting(canReply)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice {
                Text(notice).font(.footnote).multilineTextAlignment(.center)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .modifier(VeloraControlGlass(cornerRadius: 16))
            }
            if showsComposer {
                composer
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                // Backdrop is blurred anyway: thumbnail decode only, so entry
                // does not decode the full portrait twice (memory/jank).
                StoryCardPortrait(reference: portraitReference, fallbackAsset: node.fallbackAsset, art: artwork, ticket: frame.ticket, detail: false)
                    .blur(radius: 46)
                Color(red: 0.07, green: 0.04, blue: 0.12).opacity(0.62)
            }
            .ignoresSafeArea()
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(zh ? "完成" : "Done") { focused = false }
            }
        }
        .accessibilityIdentifier(role.screenID + ".story")
        .sheet(isPresented: $directory.showing, onDismiss: {
            if let link = seriesLink { directory.dismissed(link) }
        }) {
            if let link = seriesLink {
                SpaceDirectorySheet(directory: directory, role: role, link: link, inPlayer: true)
            }
        }
        .task(id: presentation) {
            guard let ticket = presentation, ticket == frame.ticket else { return }
            await present(node)
        }
        .task(id: picked?.id) {
            guard let option = picked else { return }
            defer { picked = nil }
            await advance(option)
        }
        .task(id: endingSaved) {
            if endingSaved, let link = seriesLink {
                await directory.load(role: role, account: link.account)
            }
        }
        .task(id: act.storyID) {
            // Remote packages already prefetch verified files by asset ID.
            if !remoteEpisode { await prefetchFixedVoices() }
        }
        .task(id: ready ? frame.ticket : nil) {
            if ready { await swayHint() }
        }
        .task(id: pending?.id) {
            if let pending { await respond(to: pending) }
        }
        .onChange(of: phase, initial: true) { _, state in
            guard state == .active, !callPresented else { media.stop(); resumeDwell(); return }
            startMedia()
        }
        .onChange(of: callPresented) { _, presented in
            if !presented, phase == .active { startMedia() }
        }
        .onDisappear { media.stop(); resumeDwell() }
    }

    // Navigation across episodes always requires a tap. Saving a completion
    // only changes the recommendation on the companion carousel.
    private func endingNavigation(_ link: SpaceSeriesLink) -> some View {
        let next = directory.shelf?.next(excluding: link.current)
        return Button {
            focused = false
            if let next, AccountLocalCache.isStillCurrent(link.account) {
                link.select(next.summary)
            } else {
                directory.showing = true
            }
        } label: {
            HStack {
                Image(systemName: "list.bullet.rectangle")
                Text(next.map { (zh ? "下一篇 · " : "Next · ") + $0.summary.title.text(chinese: zh) }
                     ?? (zh ? "故事目录 · 持续更新" : "Stories · Ongoing"))
                    .lineLimit(1).minimumScaleFactor(0.82)
                Spacer()
                Image(systemName: "chevron.forward")
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 14).frame(minHeight: 44)
            .modifier(VeloraControlGlass(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .disabled(!canReply)
        .accessibilityIdentifier(role.screenID + ".ending.stories")
    }

    private func startMedia() {
        let bgmOverride = switch role {
        case .sua: "bundle:space-kpop.m4a"
        case .vivienne: "bundle:space-jazz.m4a"
        case .odette: "bundle:space-gym.m4a"
        }
        if respectActMusic {
            media.start(act.mix, bgmOverride: self.bgmOverride,
                        allowBundledFallback: false, respectMixVolume: true,
                        sfxEnabled: sfxEnabled, sfxReferences: sfxReferences)
        } else {
            media.start(act.mix, bgmOverride: bgmOverride,
                        sfxEnabled: sfxEnabled, sfxReferences: sfxReferences)
        }
        if ready { media.enter(node, playVoice: false) }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { tapSound(); close() } label: {
                Image(systemName: "chevron.backward").glassCircleButton()
            }
            .accessibilityLabel("Back")
            VStack(alignment: .leading, spacing: 3) {
                Text(act.title.text(chinese: zh)).font(.headline).lineLimit(1)
                Text(ready ? place : " ").font(.caption).lineLimit(1).minimumScaleFactor(0.75)
                    .foregroundStyle(.white.opacity(0.72))
            }
            Spacer(minLength: 0)
            if seriesLink != nil {
                Button { focused = false; directory.showing = true } label: {
                    Image(systemName: "list.bullet.rectangle").glassCircleButton()
                }
                .accessibilityLabel(zh ? "故事目录，持续更新" : "Stories, ongoing series")
                .accessibilityIdentifier(role.screenID + ".directory")
                .disabled(stepping || pending != nil)
            }
            if showsCall {
                Button { tapSound(); media.stop(); callPresented = true } label: {
                    Image(systemName: "phone.fill").glassCircleButton()
                }
                .accessibilityLabel(zh ? "通话" : "Voice call")
                .disabled(stepping)
            }
        }
        .buttonStyle(.plain)
    }

    private var quoteText: some View {
        Text(quote)
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var card: some View {
        ZStack(alignment: .bottom) {
            StoryCardPortrait(reference: portraitReference, fallbackAsset: node.fallbackAsset,
                              art: artwork, ticket: frame.ticket) { ticket in
                frame.didDisplay(ticket)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .center, endPoint: .bottom)
                .allowsHitTesting(false)
            VStack(alignment: .leading, spacing: 6) {
                Spacer(minLength: 0)
                HStack {
                    Text(role == .sua ? act.title.text(chinese: zh) : role.rawValue.capitalized)
                        .font(.title3.weight(.semibold))
                    Spacer()
                    Text(speaking ? (zh ? "她在说" : "Speaking") : (zh ? "在场" : "Here"))
                        .font(.caption)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .modifier(VeloraControlGlass(cornerRadius: 14))
                }
                Text(ready ? place : " ").font(.caption).foregroundStyle(.white.opacity(0.72))
                if !quote.isEmpty {
                    // Keep layout local to SwiftUI. Measuring the reply and
                    // writing its height back into state could relayout the
                    // card while the page and keyboard were changing.
                    ViewThatFits(in: .vertical) {
                        quoteText
                        ScrollView(.vertical, showsIndicators: false) { quoteText }
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(.white.opacity(0.22), lineWidth: 1))
                    // Hug the text up to the cap: a plain maxHeight frame
                    // expands to 188 and left an invisible gap that pushed
                    // the name/intro into the middle of the card, detached
                    // from the question box below it.
                    .frame(maxHeight: 188, alignment: .bottom)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(quote)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(14)
            .allowsHitTesting(ready)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 0, maxHeight: .infinity)
        .layoutPriority(-1)
        .clipShape(RoundedRectangle(cornerRadius: 42, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 42, style: .continuous))
        .onTapGesture {
            if dwellContinuation != nil { resumeDwell() }
            else if focused { focused = false }
        }
        .gesture(DragGesture(minimumDistance: 36).onEnded { value in
            if value.translation.height > 56 { focused = false }
        })
        .overlay { PurpleLiquidGlassFrame(cornerRadius: 42) }
        .shadow(color: Color(red: 0.62, green: 0.36, blue: 1).opacity(0.35), radius: 24, y: 8)
    }

    private var canReply: Bool {
        ready && presentation != nil && pending == nil && !stepping && !speaking && picked == nil
    }

    @ViewBuilder
    private var choices: some View {
        let items: [Node.Choice] = if node.stage == .ending, let endingSuggestions {
            endingSuggestions.map(Node.Choice.suggestion)
        } else {
            node.choices(chinese: zh, round: freeRound)
        }
        if !items.isEmpty {
        VStack(spacing: 4) {
            Text(zh ? "← 左右滑换答案 →" : "← Swipe to change answer →")
                .font(.caption2).foregroundStyle(.white.opacity(0.65))
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.offset) { index, choice in
                        choiceButton(choice, index: index)
                            .containerRelativeFrame(.horizontal)
                            .id(index)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.paging)
            .offset(x: swayOffset)
            .scrollPosition(id: $choiceIndex)
            .frame(height: 64)
            .id(node.id)
            .onChange(of: choiceIndex) { _, _ in selectionHaptic.selectionChanged() }
            HStack(spacing: 7) {
                ForEach(items.indices, id: \.self) { index in
                    Circle()
                        .fill(index == (choiceIndex ?? 0) ? Color(red: 0.78, green: 0.55, blue: 1) : .white.opacity(0.35))
                        .frame(width: 7, height: 7)
                }
            }
        }
        .buttonStyle(.plain)
        }
    }

    /// Every question sways its options twice so it is obvious they can
    /// be swiped sideways. Reduce Motion keeps the static hint text only.
    private func swayHint() async {
        swayOffset = 0
        guard showsOptions, !reduced else { return }
        do {
            try await Task.sleep(for: .milliseconds(450))
            for _ in 0..<2 {
                withAnimation(.easeInOut(duration: 0.32)) { swayOffset = -9 }
                try await Task.sleep(for: .milliseconds(320))
                withAnimation(.easeInOut(duration: 0.32)) { swayOffset = 9 }
                try await Task.sleep(for: .milliseconds(320))
            }
            withAnimation(.easeInOut(duration: 0.32)) { swayOffset = 0 }
        } catch {
            swayOffset = 0
        }
    }

    private func tapSound() { if sfxEnabled { media.playTap() } }
    private func choiceSound() { if sfxEnabled { media.playChoice() } }

    @ViewBuilder
    private func choiceButton(_ choice: Node.Choice, index: Int) -> some View {
        switch choice {
        case .scripted(let option):
            optionRow(tag: optionTags[node.id + "/" + option.id] ?? optionTags[option.id] ?? toneTag(index),
                      text: option.text.text(chinese: zh)) {
                confirmHaptic.impactOccurred()
                if canReply { picked = option }
            }
            .accessibilityIdentifier(role.screenID + "." + node.id + "." + option.id)
        case .suggestion(let text):
            optionRow(tag: toneTag(index), text: text) {
                confirmHaptic.impactOccurred()
                send(text, suggestion: true)
            }
            .accessibilityIdentifier(role.screenID + ".suggestion.\(index)")
        }
    }

    private func optionRow(tag: String, text: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Text(tag)
                    .font(.caption.bold()).foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color(red: 0.62, green: 0.36, blue: 1).opacity(0.85), in: Capsule())
                Text(text)
                    .font(.subheadline.weight(.semibold)).lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .overlay { PurpleLiquidGlassFrame(cornerRadius: 27) }
            .padding(.horizontal, 28)
        }
        .disabled(!canReply)
    }

    private func toneTag(_ index: Int) -> String {
        let zhTags = ["坐下", "调皮", "靠近", "认真"]
        let enTags = ["Stay", "Tease", "Closer", "Honest"]
        return (zh ? zhTags : enTags)[min(index, 3)]
    }

    private var composer: some View {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let enabled = canReply && !trimmed.isEmpty
        return VStack(alignment: .trailing, spacing: 5) {
            HStack(spacing: 8) {
                TextField(zh ? "说点什么…" : "Say something…",
                          text: $draft, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...4).focused($focused)
                    .accessibilityIdentifier(role.screenID + ".composer")
                    .disabled(pending != nil || stepping)
                Button { send(trimmed, suggestion: false) } label: {
                    if pending != nil {
                        ProgressView().tint(.white).frame(width: 44, height: 44)
                    } else {
                        Image(systemName: "arrow.up").font(.headline).foregroundStyle(.white)
                            .frame(width: 36, height: 36).background(Color(red: 0.62, green: 0.36, blue: 1), in: Circle())
                            .frame(width: 44, height: 44).contentShape(Circle())
                    }
                }
                .accessibilityLabel("Send")
                .accessibilityIdentifier(role.screenID + ".send")
                .disabled(!enabled).opacity(enabled ? 1 : 0.42)
            }
            .padding(.leading, 16).padding(.trailing, 3)
            .overlay { PurpleLiquidGlassFrame(cornerRadius: 26) }
        }
        .buttonStyle(.plain)
    }

    /// One step for every character: show her fixed reply, play it, then
    /// open the next question. The space stays open at the ending.
    private func advance(_ option: Option) async {
        guard ready, !stepping, !speaking, pending == nil, presentation != nil,
              node.options.contains(where: { $0.id == option.id }),
              let target = act.node(option.next) else { return }
        stepping = true
        choiceSound()
        let text = option.text.text(chinese: zh)
        do { try commit(option, text, false) }
        catch {
            stepping = false
            notice = zh ? "没有保存成功，请重试。" : "Couldn’t save that. Please try again."
            return
        }
        if node.isSignal { selectedStay = option.action == .stay }
        focused = false
        notice = nil
        let reply = option.reply?.text(chinese: zh) ?? ""
        withAnimation(animation) {
            bubbles = [StoryLine(user: true, text: text)]
            shownLines = reply.isEmpty ? [] : [reply]
        }
        // Overlap the next image with this reply, never its audio.
        let warm = Task { @MainActor in
            if let preparePicture { await preparePicture(target.id) }
            guard !Task.isCancelled else { return }
            let shot = remoteEpisode ? nil : StoryShot.fallback(role: role, nodeID: target.id, stayed: stayed)
            let reference = shot.flatMap { StoryShot.reference(role: role, shot: $0) } ?? target.background
            if let url = artwork.imageURL(reference) {
                _ = await StoryCardPortrait.load(url, detail: true)
            }
        }
        defer { warm.cancel(); stepping = false }
        if !reply.isEmpty {
            await voice(reply, sceneID: node.id, live: false, optionID: option.id)
        }
        do { try await Task.sleep(for: StoryFrameGate.replyPause) } catch { return }
        guard !Task.isCancelled else { return }
        previousReply = reply
        withAnimation(animation) {
            frame = StoryFrameGate()
            bubbles = []
            shownLines = []
            ready = false
            selected = target
            shot = remoteEpisode ? nil
                : StoryShot.fallback(role: role, nodeID: target.id, stayed: stayed)
            choiceIndex = 0
        }
    }

    private func present(_ scene: Node) async {
        guard !ready, !Task.isCancelled, scene.id == node.id else { return }
        guard presentation == frame.ticket else { return }
        media.enter(scene, playVoice: false)
        var lines = scene.lines.map { $0.text(chinese: zh) }
        let special = usesBundledStayEnding && stayed && scene.stage == .ending
            ? StorySpaceAct.stayEnding(role: role, chinese: zh) : nil
        // Package knock at the signal question, when the package
        // ships one; the bundled acts keep their current silence here.
        if scene.isSignal, sfxEnabled, sfxReferences["knock"] != nil {
            media.playKnock()
        }
        if let special { lines = special }
        // A few bundled scripts reuse an answer as a line in the next
        // question. Keep the actual question, without repeating the answer.
        if !remoteEpisode, special == nil, let previousReply, lines.count > 1 {
            let unique = lines.filter { $0 != previousReply }
            if !unique.isEmpty { lines = unique }
        }
        if scene.stage == .ending {
            do {
                try advanceScene(scene, zh)
                endingSaved = true
            }
            catch {
                notice = zh ? "进度暂时保存失败，请重试。" : "Couldn’t save this moment. Please try again."
            }
        }
        withAnimation(animation) {
            shownLines = lines
            bubbles = lines.map { StoryLine(user: false, text: $0) }
            ready = true
        }
        if let spoken = special?.joined(separator: "\n") ?? lines.last {
            await voice(spoken, sceneID: scene.id, live: false)
        }
    }

    private func send(_ text: String, suggestion: Bool) {
        guard canReply, !text.isEmpty else { return }
        if suggestion {
            choiceSound()
            freeRound += 1
            choiceIndex = 0
        } else {
            tapSound()
            draft = ""
        }
        notice = nil
        focused = false
        let line = StoryLine(user: true, text: text)
        bubbles.append(line)
        pending = line
    }

    private func respond(to sent: StoryLine) async {
        let sceneID = node.id
        let history = Array(bubbles.dropLast().suffix(12))
        // Clearing pending cancels the view task. Keep it until playback
        // finishes and do not replay a cancelled request after a call.
        defer { if pending?.id == sent.id { pending = nil } }
        let raw = await replyWithTimeout(sent.text, history)
        guard pending?.id == sent.id, node.id == sceneID else { return }
        let parsed = StoryShot.parse(raw ?? "")
        let spoken = parsed.text
        if Task.isCancelled || spoken.isEmpty {
            bubbles.removeAll { $0.id == sent.id }
            if draft.isEmpty { draft = sent.text }
            notice = zh ? "暂时没收到回复，可以重试或继续选台词。" : "No reply yet. Retry or pick a line to continue."
            return
        }
        if !remoteEpisode, let next = StoryShot.accepted(parsed.shot, allowed: allowedShots) {
            withAnimation(animation) { shot = next }
        }
        // Reply clears the question and stands alone, then she speaks it.
        // A repeated fallback line is not appended a second time.
        if showReply(spoken) {
            withAnimation(animation) { bubbles.append(StoryLine(user: false, text: spoken)) }
        }
        // Model replies change every time, so this one is synthesized live.
        await voice(spoken, sceneID: node.id, live: true)
    }

    /// A hung reply/TTS must never wedge the space (owner: 卡死嫌疑).
    /// Race the work against a deadline and always hand control back.
    private func replyWithTimeout(_ text: String, _ history: [StoryLine]) async -> String? {
        let reply = self.reply
        let scene = node.scene.text(chinese: zh)
        let shots = allowedShots
        return await withTaskGroup(of: String?.self) { group in
            group.addTask {
                await reply(text, history, scene, shots)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(35))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func voice(_ text: String, sceneID: String, live: Bool, optionID: String? = nil) async {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, phase == .active, node.id == sceneID else { return }
        speaking = true
        media.duckForVoice(true)
        let speak = self.speak
        let fixed = playFixed
        var played = false
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                guard !Task.isCancelled else { return false }
                if !live, let fixed { return await fixed(sceneID, optionID) }
                return await speak(line, live)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(voiceTimeoutSeconds))
                return false
            }
            played = await group.next() ?? false
            group.cancelAll()
        }
        media.duckForVoice(false)
        if !played, !live, !Task.isCancelled, phase == .active {
            // No audible voice (pending clip, failed download or
            // playback): keep the subtitle up long enough to read
            // before the scene moves on. A tap on the card continues
            // sooner. `speaking` stays true so choices wait with it.
            await waitDwell(seconds: SubtitleDwell.seconds(for: line))
        }
        speaking = false
        if !Task.isCancelled, !played, notice == nil, !(remoteEpisode && !live) {
            notice = zh ? "这句暂时没有声音，文字还在。" : "No voice for that line. The text is still here."
        }
    }

    private func waitDwell(seconds: Double) async {
        guard seconds > 0, dwellContinuation == nil else { return }
        let timeout = Task { @MainActor in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            resumeDwell()
        }
        await withCheckedContinuation { dwellContinuation = $0 }
        timeout.cancel()
    }

    private func resumeDwell() {
        let continuation = dwellContinuation
        dwellContinuation = nil
        continuation?.resume()
    }
}

/// Purple liquid-glass frame: translucent layered strokes, top specular line,
/// diagonal sheen. Border only — never a solid fill (owner decision 2026-12-24).
struct PurpleLiquidGlassFrame: View {
    let cornerRadius: CGFloat
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius + 8, style: .continuous)
                .stroke(Color(red: 0.65, green: 0.43, blue: 1).opacity(0.28), lineWidth: 10)
                .blur(radius: 6)
            RoundedRectangle(cornerRadius: cornerRadius + 4, style: .continuous)
                .stroke(LinearGradient(colors: [
                    Color(red: 0.92, green: 0.86, blue: 1).opacity(0.95),
                    Color(red: 0.62, green: 0.36, blue: 1).opacity(0.75),
                    Color(red: 0.85, green: 0.70, blue: 1).opacity(0.9)
                ], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 2.5)
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(.white.opacity(0.35), lineWidth: 1)
            VStack {
                Capsule()
                    .fill(LinearGradient(colors: [.clear, .white.opacity(0.9), .clear],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(height: 2.5)
                    .padding(.horizontal, 56)
                Spacer()
            }
            .padding(.top, -5)
        }
        .allowsHitTesting(false)
    }
}
