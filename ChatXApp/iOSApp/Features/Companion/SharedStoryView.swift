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
    @Binding var callPresented: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduced
    @StateObject private var media = StorySpaceMedia()
    @State private var selected: Node?
    @State private var bubbles: [StoryLine] = []
    /// What the card text box shows right now: the node's question lines,
    /// replaced (not appended to) by her reply when it arrives.
    @State private var shownLines: [String] = []
    @State private var quoteHeight: CGFloat = 0
    /// Fixed reply chosen on the previous node. Shown alone, and its voice
    /// was prepared in the background while the choices were on screen.
    @State private var fixedReply: String?
    @State private var upcoming: [String]?
    @State private var ready = false
    @State private var draft = ""
    @State private var writingSignal = false
    @State private var pending: StoryLine?
    @State private var notice: String?
    @State private var shot: String?
    @State private var stayed = false
    @State private var speaking = false
    @State private var choiceToAnswer: String?
    @State private var choiceIndex = 0
    @State private var freeRound = 0
    @State private var nudgeOffset: CGFloat = 0
    private let selectionHaptic = UISelectionFeedbackGenerator()
    private let confirmHaptic = UIImpactFeedbackGenerator(style: .light)
    @FocusState private var focused: Bool

    private var node: Node { selected ?? initial }
    private var zh: Bool { locale.language.languageCode?.identifier == "zh" }
    private var animation: Animation? { reduced ? nil : .easeOut(duration: 0.2) }
    private var allowedShots: [String] { StoryShot.allowed(role: role, stage: node.stage, stayed: stayed) }
    private var portraitReference: String? {
        if let shot, let reference = StoryShot.reference(role: role, shot: shot) { return reference }
        if stayed, node.stage == .ending, let reference = StoryShot.reference(role: role, shot: "boudoir") { return reference }
        return node.background
    }
    private var quote: String {
        // Owner 2026-12-26: no flowing text, shown all at once. Only the
        // current question OR her latest reply — a reply clears the
        // question instead of stacking under it, and a repeated fallback
        // line never shows twice.
        if !shownLines.isEmpty { return shownLines.joined(separator: "\n") }
        return node.lines.map { $0.text(chinese: zh) }.joined(separator: "\n")
    }

    private var quoteEstimate: CGFloat {
        let lines = max(quote.split(separator: "\n", omittingEmptySubsequences: false).count, 1)
        return CGFloat(lines) * 20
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

    /// A choice with written lines is a fixed reply. Free chat and typed
    /// messages have no script, so those replies come from the model.
    private func scriptedReply(for option: Option, custom: String?, target: Node, signal: String?) -> String? {
        guard custom == nil else { return nil }
        if let reply = option.reply?.text(chinese: zh), !reply.isEmpty { return reply }
        let lines = target.spokenLines(chinese: zh, immediateSignal: signal)
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : joined
    }

    private func prefetchFixedVoices() {
        var lines = node.lines.map { $0.text(chinese: zh) }
        for option in node.options {
            if let next = act.node(option.next),
               let reply = scriptedReply(for: option, custom: nil, target: next, signal: nil) {
                lines.append(reply)
            }
        }
        if stayed, node.stage == .ending {
            lines.append(role == .vivienne
                ? (zh ? "上来吧。灯我留着。\n今晚不用再隔着吧台说话。" : "Come up. I left the lamp on.\nNo more talking across the bar tonight.")
                : (zh ? "门锁了。秒表在你手里。\n这一分钟，你说了算。" : "Door's locked. The watch is in your hand.\nThis minute, you call it."))
        }
        let unique = Array(Set(lines.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }))
        let prefetch = self.prefetch
        Task { @MainActor in
            for line in unique { await prefetch(line) }
        }
    }
    private var place: String {
        if stayed, node.stage == .ending, role == .vivienne {
            return zh ? "楼上 · 她把灯留给你" : "Upstairs · she left the lamp on"
        }
        if stayed, node.stage == .ending, role == .odette {
            return zh ? "锁了门的健身房 · 这一分钟归你" : "Locked gym · this minute is yours"
        }
        return node.scene.text(chinese: zh)
    }

    private var timedSceneID: String? {
        guard ready, !voiceOver, !focused, draft.isEmpty, pending == nil, notice == nil,
              phase == .active, node.options.isEmpty, node.stage != .ending, !speaking else { return nil }
        return node.id
    }

    var body: some View {
        VStack(spacing: 10) {
            header
            card
            choices
            if let notice {
                Text(notice).font(.footnote).multilineTextAlignment(.center)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .modifier(VeloraControlGlass(cornerRadius: 16))
            }
            composer
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                // Backdrop is blurred anyway: thumbnail decode only, so entry
                // does not decode the full portrait twice (memory/jank).
                StoryCardPortrait(reference: portraitReference, fallbackAsset: node.fallbackAsset, art: artwork, detail: false)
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
        .task(id: node.id) {
            prefetchFixedVoices()
            await present(node)
        }
        .task(id: timedSceneID) {
            guard let id = timedSceneID else { return }
            do { try await Task.sleep(for: .milliseconds(node.stage == .ending ? 2700 : 2050)) }
            catch { return }
            guard !Task.isCancelled, timedSceneID == id else { return }
            followScene()
        }
        .task(id: pending?.id) { if let pending { await respond(to: pending) } }
        .onAppear { stayed = stayedInitially }
        .onChange(of: phase, initial: true) { _, state in
            guard state == .active else { media.stop(); return }
            startMedia()
        }
        .onChange(of: callPresented) { _, presented in
            if !presented, phase == .active { startMedia() }
        }
        .onDisappear { media.stop() }
    }

    private func startMedia() {
        let bgmOverride = switch role {
        case .sua: "bundle:space-kpop.m4a"
        case .vivienne: "bundle:space-jazz.m4a"
        case .odette: "bundle:space-gym.m4a"
        }
        media.start(act.mix, bgmOverride: bgmOverride)
        media.enter(node, playVoice: false)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { media.playTap(); dismiss() } label: {
                Image(systemName: "chevron.backward").glassCircleButton()
            }
            .accessibilityLabel("Back")
            VStack(alignment: .leading, spacing: 3) {
                Text(act.title.text(chinese: zh)).font(.headline).lineLimit(1)
                Text(place).font(.caption).lineLimit(1).minimumScaleFactor(0.75)
                    .foregroundStyle(.white.opacity(0.72))
            }
            Spacer(minLength: 0)
            Button { media.playTap(); media.stop(); callPresented = true } label: {
                Image(systemName: "phone.fill").glassCircleButton()
            }
            .accessibilityLabel(zh ? "通话" : "Voice call")
        }
        .buttonStyle(.plain)
    }

    private var quoteText: some View {
        Text(quote)
            .font(.subheadline)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GeometryReader { proxy in
                Color.clear.preference(key: QuoteHeightKey.self, value: proxy.size.height)
            })
    }

    private var card: some View {
        ZStack(alignment: .bottom) {
            StoryCardPortrait(reference: portraitReference, fallbackAsset: node.fallbackAsset, art: artwork)
            LinearGradient(colors: [.clear, .black.opacity(0.78)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(role == .sua ? act.title.text(chinese: zh) : role.rawValue.capitalized)
                        .font(.title3.weight(.semibold))
                    Spacer()
                    Text(speaking ? (zh ? "她在说" : "Speaking") : (zh ? "在场" : "Here"))
                        .font(.caption)
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .modifier(VeloraControlGlass(cornerRadius: 14))
                }
                Text(place).font(.caption).foregroundStyle(.white.opacity(0.72))
                if !quote.isEmpty {
                    // Box hugs the text: two lines at rest, grows with the
                    // words, scrolls only past the cap. A bare ScrollView
                    // always stretched to the cap, leaving a tall empty box
                    // under a two-line question (owner 2026-12-26).
                    // Hug the words. Measure the text itself: a ScrollView
                    // stretches to its cap and leaves an empty tall box.
                    let textHeight = quoteHeight > 0 ? quoteHeight : quoteEstimate
                    Group {
                        if textHeight > 168 {
                            ScrollView(.vertical, showsIndicators: false) { quoteText }
                        } else {
                            quoteText
                        }
                    }
                    .frame(height: min(max(textHeight, quoteEstimate), 168), alignment: .top)
                    .onPreferenceChange(QuoteHeightKey.self) { quoteHeight = $0 }
                    .onChange(of: quote) { _, _ in quoteHeight = 0 }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(.white.opacity(0.22), lineWidth: 1))
                    .accessibilityLabel(quote)
                }
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: focused ? 220 : 380, idealHeight: 560, maxHeight: .infinity)
        .layoutPriority(1)
        .clipShape(RoundedRectangle(cornerRadius: 42, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 42, style: .continuous))
        .onTapGesture { if focused { focused = false } }
        .gesture(DragGesture(minimumDistance: 36).onEnded { value in
            if value.translation.height > 56 { focused = false }
        })
        .overlay { PurpleLiquidGlassFrame(cornerRadius: 42) }
        .shadow(color: Color(red: 0.62, green: 0.36, blue: 1).opacity(0.35), radius: 24, y: 8)
    }

    private var observation: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(zh ? "观察" : "Look").font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.8))
            Text(observationText).font(.subheadline).foregroundStyle(.white.opacity(0.78)).fixedSize(horizontal: false, vertical: true)
            if pending != nil {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .modifier(VeloraControlGlass(cornerRadius: 22))
    }

    private var observationText: String {
        if stayed, node.stage == .ending, role == .vivienne {
            return zh ? "她换了一身，坐在床沿看着你。这一晚停在这里。" : "She changed and is waiting on the edge of the bed. The night stops here."
        }
        if let user = bubbles.last(where: \.user)?.text, pending != nil {
            return user
        }
        return node.lines.first?.text(chinese: zh) ?? node.scene.text(chinese: zh)
    }

    /// Story nodes carry 2-3 scripted options; once they run out the space
    /// stays open as free chat and this row keeps offering fresh tone lines.
    private var freeOptions: [String] {
        let sets: [[String]] = zh ? [
            ["再陪我一会儿。", "你今天有点不一样。", "刚才那句，再说一遍。"],
            ["靠近一点，我听不清。", "你笑起来真好看。", "今晚别太早走。"],
            ["说说你今天的事。", "你是不是想我了？", "下次还在这里见。"]
        ] : [
            ["Stay a little longer.", "You seem different tonight.", "Say that again."],
            ["Come closer, I can't hear you.", "Your smile is unfair.", "Don't leave too early tonight."],
            ["Tell me about your day.", "Did you miss me?", "Same place next time."]
        ]
        return sets[freeRound % sets.count]
    }

    private var choices: some View {
        VStack(spacing: 4) {
            // Owner 2026-12-26: the swipe hint shows on every page.
            Text(zh ? "← 左右滑换答案 →" : "← Swipe to change answer →")
                .font(.caption2).foregroundStyle(.white.opacity(0.65))
            TabView(selection: Binding(
                get: { min(max(choiceIndex, 0), max(choiceCount - 1, 0)) },
                set: { choiceIndex = $0 }
            )) {
                if node.options.isEmpty {
                    ForEach(Array(freeOptions.enumerated()), id: \.offset) { index, text in
                        optionRow(tag: toneTag(index), text: text) {
                            confirmHaptic.impactOccurred(); sendFree(text)
                        }
                        .tag(index)
                    }
                } else {
                    ForEach(Array(node.options.enumerated()), id: \.element.id) { index, option in
                        optionRow(tag: toneTag(index), text: option.text.text(chinese: zh)) {
                            confirmHaptic.impactOccurred(); advance(option)
                        }
                        .accessibilityIdentifier(role.screenID + "." + node.id + "." + option.id)
                        .tag(index)
                    }
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            // A fresh pager per node: carrying a 3-page TabView into a
            // 2-option node left selection out of range, which wedged or
            // crashed the space and made the choice box vanish.
            .id(node.id + "-\(choiceCount)")
            .frame(height: 60)
            .offset(x: nudgeOffset)
            .onChange(of: choiceIndex) { _, index in
                if index < 0 || index >= choiceCount { choiceIndex = 0; return }
                selectionHaptic.selectionChanged()
            }
            HStack(spacing: 7) {
                ForEach(0..<choiceCount, id: \.self) { index in
                    Circle()
                        .fill(index == choiceIndex ? Color(red: 0.78, green: 0.55, blue: 1) : .white.opacity(0.35))
                        .frame(width: 7, height: 7)
                }
            }
        }
        .buttonStyle(.plain)
        .onChange(of: node.id) { _, _ in
            choiceIndex = 0
            nudgeChoices()
        }
        .onAppear { nudgeChoices() }
    }

    private var choiceCount: Int { node.options.isEmpty ? freeOptions.count : node.options.count }

    private func nudgeChoices() {
        guard !reduced else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            withAnimation(.easeInOut(duration: 0.35)) { nudgeOffset = -26 }
            try? await Task.sleep(for: .milliseconds(380))
            withAnimation(.easeInOut(duration: 0.35)) { nudgeOffset = 14 }
            try? await Task.sleep(for: .milliseconds(380))
            withAnimation(.easeInOut(duration: 0.3)) { nudgeOffset = 0 }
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
        .disabled(!ready || pending != nil)
    }

    private func sendFree(_ text: String) {
        guard ready, pending == nil else { return }
        media.playChoice()
        notice = nil
        focused = false
        let line = StoryLine(user: true, text: text)
        bubbles.append(line)
        pending = line
        freeRound += 1
        choiceIndex = 0
    }

    private func toneTag(_ index: Int) -> String {
        let zhTags = ["坐下", "调皮", "靠近", "认真"]
        let enTags = ["Stay", "Tease", "Closer", "Honest"]
        return (zh ? zhTags : enTags)[min(index, 3)]
    }

    private var composer: some View {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let enabled = ready && pending == nil && !speaking && (writingSignal
            ? StorySpaceAct.shortSignal(draft) != nil : !trimmed.isEmpty)
        return VStack(alignment: .trailing, spacing: 5) {
            HStack(spacing: 8) {
                TextField(zh ? "说点什么…" : "Say something…",
                          text: $draft, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...4).focused($focused)
                    .disabled(pending != nil || speaking)
                Button { media.playTap(); send() } label: {
                    Image(systemName: "arrow.up").font(.headline).foregroundStyle(.white)
                        .frame(width: 36, height: 36).background(Color(red: 0.62, green: 0.36, blue: 1), in: Circle())
                        .frame(width: 44, height: 44).contentShape(Circle())
                }
                .accessibilityLabel("Send")
                .disabled(!enabled).opacity(enabled ? 1 : 0.42)
            }
            .padding(.leading, 16).padding(.trailing, 3)
            .overlay { PurpleLiquidGlassFrame(cornerRadius: 26) }
        }
        .buttonStyle(.plain)
    }

    private func followScene() {
        guard ready, pending == nil, node.options.isEmpty else { return }
        let current = node
        ready = false
        do { try advanceScene(current, zh) }
        catch {
            ready = true
            notice = zh ? "进度暂时保存失败，请重试。" : "Couldn’t save this moment. Please try again."
            return
        }
        notice = nil
        guard let next = current.autoNext, let target = act.node(next) else {
            dismiss()
            return
        }
        withAnimation(animation) {
            bubbles = []
            shownLines = []
            selected = target
            shot = StoryShot.fallback(role: role, nodeID: target.id, stayed: stayed)
        }
        if phase == .active {
            media.enter(target, playVoice: true)
            if target.id == "knocks" || target.stage == .echo { media.playKnock() }
        }
    }

    private func advance(_ option: Option, custom: String? = nil) {
        guard ready, node.options.contains(where: { $0.id == option.id }),
              let target = act.node(option.next) else { return }
        media.playChoice()
        let text = custom ?? option.text.text(chinese: zh)
        do { try commit(option, text, custom != nil) }
        catch {
            notice = zh ? "没有保存成功，请重试。" : "Couldn’t save that. Please try again."
            return
        }
        if option.action == .stay || text == "今晚别走" || text == "Stay tonight." { stayed = true }
        focused = false
        notice = nil
        writingSignal = false
        draft = ""
        ready = false
        let signal = node.isSignal ? text : nil
        let scripted = scriptedReply(for: option, custom: custom, target: target, signal: signal)
        var lines = target.spokenLines(chinese: zh, immediateSignal: signal)
        if let reply = option.reply?.text(chinese: zh), custom == nil {
            lines.insert(reply, at: signal == nil ? 0 : min(1, lines.count))
        }
        upcoming = lines
        // A written choice reply is fixed, so the model is not asked again.
        // Custom typed signals and later free chat still go to the model.
        fixedReply = scripted
        withAnimation(animation) {
            bubbles = [StoryLine(user: true, text: text)]
            shownLines = scripted.map { [$0] } ?? []
            selected = target
            shot = StoryShot.fallback(role: role, nodeID: target.id, stayed: stayed)
        }
        if phase == .active {
            media.enter(target, playVoice: true)
            if target.id == "knocks" || node.isSignal { media.playKnock() }
        }
        choiceToAnswer = scripted == nil ? text : nil
    }

    private func present(_ scene: Node) async {
        shot = StoryShot.fallback(role: role, nodeID: scene.id, stayed: stayed) ?? shot
        var lines = upcoming ?? scene.spokenLines(chinese: zh)
        if stayed, scene.stage == .ending, role == .vivienne {
            lines = zh
                ? ["上来吧。灯我留着。", "今晚不用再隔着吧台说话。"]
                : ["Come up. I left the lamp on.", "No more talking across the bar tonight."]
        }
        if stayed, scene.stage == .ending, role == .odette {
            lines = zh
                ? ["门锁了。秒表在你手里。", "这一分钟，你说了算。"]
                : ["Door's locked. The watch is in your hand.", "This minute, you call it."]
        }
        if stayed, scene.stage == .ending {
            fixedReply = lines.joined(separator: "\n")
        }
        upcoming = nil
        guard scene.id == node.id else { return }
        // All lines at once (owner 2026-12-26), and choices unlock before
        // the reply/TTS waits below. Gating `ready` on voice (up to 25s)
        // plus reply (up to 35s) is what made the choice box vanish.
        withAnimation(animation) {
            for line in lines { bubbles.append(StoryLine(user: false, text: line)) }
            ready = true
        }
        if let fixed = fixedReply {
            fixedReply = nil
            choiceToAnswer = nil
            // Fixed reply clears the question and stands alone. Its audio
            // was synthesized in the background while the choices were up.
            _ = showReply(fixed)
            await voice(fixed, sceneID: scene.id, live: false)
        } else if let choice = choiceToAnswer {
            choiceToAnswer = nil
            shownLines = lines
            await answerChoice(choice, sceneID: scene.id)
        } else {
            shownLines = lines
            if let last = lines.last {
                await voice(last, sceneID: scene.id, live: false)
            }
        }
    }

    private func answerChoice(_ choice: String, sceneID: String) async {
        let history = Array(bubbles.suffix(12))
        let raw = await replyWithTimeout(choice, history)
        // The user may already have moved on; never overwrite the new
        // node's lines with the previous node's late reply.
        guard !Task.isCancelled, node.id == sceneID else { return }
        let parsed = StoryShot.parse(raw ?? "")
        guard !parsed.text.isEmpty else {
            if let last = bubbles.last(where: { !$0.user })?.text { await voice(last, sceneID: sceneID, live: false) }
            return
        }
        if let next = StoryShot.accepted(parsed.shot, allowed: allowedShots) {
            withAnimation(animation) { shot = next }
        }
        // Reply clears the question and stands alone, then she speaks it.
        if showReply(parsed.text) {
            withAnimation(animation) {
                if let index = bubbles.lastIndex(where: { !$0.user }) {
                    bubbles[index] = StoryLine(user: false, text: parsed.text)
                } else {
                    bubbles.append(StoryLine(user: false, text: parsed.text))
                }
            }
        }
        // Model replies change every time, so this one is synthesized live.
        await voice(parsed.text, sceneID: sceneID, live: true)
    }

    private func send() {
        guard ready, pending == nil else { return }
        if writingSignal {
            if let text = StorySpaceAct.shortSignal(draft), let option = node.options.first {
                advance(option, custom: text)
            }
            return
        }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        notice = nil
        focused = false
        draft = ""
        let line = StoryLine(user: true, text: text)
        bubbles.append(line)
        pending = line
    }

    private func respond(to sent: StoryLine) async {
        let history = Array(bubbles.dropLast().suffix(12))
        let raw = await replyWithTimeout(sent.text, history)
        guard !Task.isCancelled, pending?.id == sent.id else { return }
        pending = nil
        let parsed = StoryShot.parse(raw ?? "")
        let spoken = parsed.text
        if spoken.isEmpty {
            if bubbles.last?.user == true { bubbles.removeAll { $0.id == sent.id } }
            // A scripted choice already moved the scene. Keep the written reply.
            if node.options.isEmpty || bubbles.contains(where: { !$0.user }) {
                ready = true
                return
            }
            draft = sent.text
            notice = zh ? "暂时没收到回复，可以重试或继续选台词。" : "No reply yet. Retry or pick a line to continue."
            ready = true
            return
        }
        if let next = StoryShot.accepted(parsed.shot, allowed: allowedShots) {
            withAnimation(animation) { shot = next }
        }
        // Reply clears the question and stands alone, then she speaks it.
        // A repeated fallback line is not appended a second time.
        if showReply(spoken) {
            withAnimation(animation) { bubbles.append(StoryLine(user: false, text: spoken)) }
        }
        ready = true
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

    private func voice(_ text: String, sceneID: String, live: Bool) async {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, phase == .active, node.id == sceneID else { return }
        speaking = true
        media.duckForVoice(true)
        let speak = self.speak
        let prefetch = self.prefetch
        var played = false
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                // Fixed lines should already be in the background cache.
                // A miss, and every model reply, synthesizes now.
                if !live { await prefetch(line) }
                return await speak(line, live)
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(25))
                return false
            }
            played = await group.next() ?? false
            group.cancelAll()
        }
        media.duckForVoice(false)
        speaking = false
        if !played, notice == nil {
            notice = zh ? "这句暂时没有声音，文字还在。" : "No voice for that line. The text is still here."
        }
    }
}

private struct QuoteHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 44
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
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
