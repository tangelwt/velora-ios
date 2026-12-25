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
    let speak: @MainActor (String) async -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilityReduceMotion) private var reduced
    @AppStorage("velora.storySpace.cameraMotion") private var cameraMotion = true
    @StateObject private var media = StorySpaceMedia()
    @State private var selected: Node?
    @State private var bubbles: [StoryLine] = []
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
    @State private var hintVisible = true
    @State private var nudgeOffset: CGFloat = 0
    @AppStorage("velora.storySpace.swipeHintSeen") private var swipeHintSeen = false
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
        bubbles.last(where: { !$0.user })?.text ?? node.lines.first?.text(chinese: zh) ?? ""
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
            if ready && !focused && !writingSignal { choices }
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
        .task(id: node.id) { await present(node) }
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
            let bgmOverride = switch role {
            case .sua: "bundle:space-rain.m4a"
            case .vivienne: "bundle:space-jazz.m4a"
            case .odette: "bundle:space-gym.m4a"
            }
            media.start(act.mix, bgmOverride: bgmOverride)
            media.enter(node, playVoice: false)
        }
        .onDisappear { media.stop() }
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
            Button { media.playTap(); cameraMotion.toggle() } label: {
                Image(systemName: cameraMotion && !reduced ? "video" : "video.slash").glassCircleButton()
            }
            .accessibilityLabel(zh ? "运镜和视差" : "Camera movement and parallax")
            .disabled(reduced)
        }
        .buttonStyle(.plain)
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
                    StoryFlowingQuote(text: quote, reduced: reduced || voiceOver)
                        .id(quote)
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.55)).frame(width: 2)
                        }
                }
            }
            .padding(14)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 380, idealHeight: 560, maxHeight: .infinity)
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
            if hintVisible {
                Text(zh ? "← 左右滑换一句 →" : "← Swipe to change →")
                    .font(.caption2).foregroundStyle(.white.opacity(0.65))
                    .transition(.opacity)
            }
            TabView(selection: $choiceIndex) {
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
            .frame(height: 60)
            .offset(x: nudgeOffset)
            .onChange(of: choiceIndex) { _, index in
                let count = node.options.isEmpty ? freeOptions.count : node.options.count
                if index < 0 || index >= count { choiceIndex = 0; return }
                selectionHaptic.selectionChanged()
                if hintVisible {
                    withAnimation(.easeOut(duration: 0.4)) { hintVisible = false }
                    swipeHintSeen = true
                }
            }
            HStack(spacing: 7) {
                ForEach(0..<(node.options.isEmpty ? freeOptions.count : node.options.count), id: \.self) { index in
                    Circle()
                        .fill(index == choiceIndex ? Color(red: 0.78, green: 0.55, blue: 1) : .white.opacity(0.35))
                        .frame(width: 7, height: 7)
                }
            }
        }
        .buttonStyle(.plain)
        .onChange(of: node.id) { _, _ in choiceIndex = 0 }
        .onAppear {
            hintVisible = !swipeHintSeen
            guard !swipeHintSeen, !reduced else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                withAnimation(.easeInOut(duration: 0.35)) { nudgeOffset = -26 }
                try? await Task.sleep(for: .milliseconds(380))
                withAnimation(.easeInOut(duration: 0.35)) { nudgeOffset = 14 }
                try? await Task.sleep(for: .milliseconds(380))
                withAnimation(.easeInOut(duration: 0.3)) { nudgeOffset = 0 }
            }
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
        .disabled(speaking || pending != nil)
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
        let scripted = custom == nil ? option.reply?.text(chinese: zh) : nil
        var lines = target.spokenLines(chinese: zh, immediateSignal: signal)
        if let scripted { lines.insert(scripted, at: signal == nil ? 0 : min(1, lines.count)) }
        upcoming = lines
        withAnimation(animation) {
            bubbles = [StoryLine(user: true, text: text)]
            selected = target
            shot = StoryShot.fallback(role: role, nodeID: target.id, stayed: stayed)
        }
        if phase == .active {
            media.enter(target, playVoice: true)
            if target.id == "knocks" || node.isSignal { media.playKnock() }
        }
        choiceToAnswer = text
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
        upcoming = nil
        for (index, line) in lines.enumerated() {
            if !reduced {
                let previousLength = index == 0 ? 0 : lines[index - 1].count
                let delay = index == 0 ? 180 : min(2400, 580 + previousLength * (zh ? 60 : 26))
                do { try await Task.sleep(for: .milliseconds(delay)) }
                catch { return }
            }
            guard !Task.isCancelled, scene.id == node.id else { return }
            withAnimation(animation) { bubbles.append(StoryLine(user: false, text: line)) }
        }
        if let choice = choiceToAnswer {
            choiceToAnswer = nil
            await answerChoice(choice)
        } else if let last = lines.last {
            await voice(last)
        }
        withAnimation(animation) { ready = true }
    }

    private func answerChoice(_ choice: String) async {
        let history = Array(bubbles.suffix(12))
        let raw = await replyWithTimeout(choice, history)
        guard !Task.isCancelled else { return }
        let parsed = StoryShot.parse(raw ?? "")
        guard !parsed.text.isEmpty else {
            if let last = bubbles.last(where: { !$0.user })?.text { await voice(last) }
            return
        }
        if let next = StoryShot.accepted(parsed.shot, allowed: allowedShots) {
            withAnimation(animation) { shot = next }
        }
        withAnimation(animation) {
            if let index = bubbles.lastIndex(where: { !$0.user }) {
                bubbles[index] = StoryLine(user: false, text: parsed.text)
            } else {
                bubbles.append(StoryLine(user: false, text: parsed.text))
            }
        }
        await voice(parsed.text)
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
        withAnimation(animation) { bubbles.append(StoryLine(user: false, text: spoken)) }
        await voice(spoken)
        ready = true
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

    private func voice(_ text: String) async {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, phase == .active else { return }
        speaking = true
        media.duckForVoice(true)
        let speak = self.speak
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await speak(line) }
            group.addTask { try? await Task.sleep(for: .seconds(25)) }
            _ = await group.next()
            group.cancelAll()
        }
        media.duckForVoice(false)
        speaking = false
    }
}

/// Her line flows in left-to-right like speech, sliding up as a new line
/// replaces the old one, instead of popping in a whole line at a time
/// (owner 2026-12-25). Height is reserved by the invisible full text so
/// the card never jumps while characters arrive.
struct StoryFlowingQuote: View {
    let text: String
    let reduced: Bool
    @State private var shown = 0

    var body: some View {
        ZStack(alignment: .topLeading) {
            Text("“\(text)”").opacity(0)
            Text("“\(String(text.prefix(shown)))”")
        }
        .font(.subheadline)
        .lineLimit(3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .task(id: text) {
            let total = text.count
            if reduced || total == 0 { shown = total; return }
            shown = 0
            // Whole line lands in ~0.7-2.2s regardless of length.
            let step = max(1, total / 48)
            while shown < total {
                do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
                if Task.isCancelled { return }
                shown = min(total, shown + step)
            }
        }
        .accessibilityLabel(text)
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
