import SwiftUI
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
    let commit: (Option, String, Bool) throws -> Void
    let advanceScene: (Node, Bool) throws -> Void
    let reply: @MainActor (String, [StoryLine], String) async -> String?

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
    @FocusState private var focused: Bool

    private var node: Node { selected ?? initial }
    private var zh: Bool { locale.language.languageCode?.identifier == "zh" }
    private var animation: Animation? { reduced ? nil : .easeOut(duration: 0.2) }

    private var timedSceneID: String? {
        guard ready, !voiceOver, !focused, draft.isEmpty, pending == nil, notice == nil,
              phase == .active, node.options.isEmpty else { return nil }
        return node.id
    }

    var body: some View {
        VStack(spacing: 10) {
            header
            transcript
            if ready && !focused && !writingSignal { choices }
            if let notice {
                Text(notice).font(.footnote).multilineTextAlignment(.center)
                    .padding(6).background(.black.opacity(0.5), in: Capsule())
            }
            composer
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            StorySpaceBackdrop(node: node, art: artwork, video: media.video,
                               moving: cameraMotion && phase == .active)
                .ignoresSafeArea(.keyboard)
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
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
        .onChange(of: phase, initial: true) { _, state in
            guard state == .active else { media.stop(); return }
            media.start(act.mix)
            media.enter(node, playVoice: false)
        }
        .onDisappear { media.stop() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.backward").glassCircleButton()
            }
            .accessibilityLabel("Back")
            VStack(alignment: .leading, spacing: 3) {
                Text(act.title.text(chinese: zh)).font(.headline).lineLimit(1)
                Text(node.scene.text(chinese: zh)).font(.caption).lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .shadow(radius: 4)
            Spacer(minLength: 0)
            Button { cameraMotion.toggle() } label: {
                Image(systemName: cameraMotion && !reduced ? "video" : "video.slash").glassCircleButton()
            }
            .accessibilityLabel(zh ? "运镜和视差" : "Camera movement and parallax")
            .accessibilityValue(cameraMotion && !reduced ? (zh ? "开" : "On") : (zh ? "关" : "Off"))
            .disabled(reduced)
        }
        .buttonStyle(.plain)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(spacing: 9) {
                    ForEach(bubbles) { line in
                        Text(verbatim: line.text)
                            .font(.body)
                            .padding(.horizontal, 15).padding(.vertical, 10)
                            .background(line.user ? Color.pink.opacity(0.60) : Color.black.opacity(0.52),
                                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .frame(maxWidth: 340, alignment: line.user ? .trailing : .leading)
                            .padding(line.user ? .leading : .trailing, 36)
                            .frame(maxWidth: .infinity, alignment: line.user ? .trailing : .leading)
                            .transition(.opacity.combined(with: .offset(y: reduced ? 0 : 6)))
                    }
                    if pending != nil {
                        ProgressView().tint(.white).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Color.clear.frame(height: 1).id("tail")
                }
                .padding(.vertical, 5)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .contentShape(Rectangle())
            .onTapGesture { focused = false }
            .onChange(of: bubbles.last?.id) { _, _ in
                withAnimation(animation) { proxy.scrollTo("tail", anchor: .bottom) }
            }
        }
    }

    private var choices: some View {
        VStack(spacing: 7) {
            ForEach(node.options) { option in
                Button { advance(option) } label: {
                    Text(option.text.text(chinese: zh))
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(.black.opacity(0.46), in: Capsule())
                        .overlay(Capsule().stroke(.white.opacity(0.38), lineWidth: 1))
                }
                .accessibilityIdentifier(role.screenID + "." + node.id + "." + option.id)
            }
            if node.options.isEmpty && (voiceOver || notice != nil || !draft.isEmpty) {
                Button(node.stage == .ending ? (zh ? "继续聊天" : "Continue chatting") : (zh ? "继续" : "Continue")) {
                    followScene()
                }
                .font(.subheadline.bold()).frame(minHeight: 44)
            }
        }
        .buttonStyle(.plain)
        .transition(.opacity)
    }

    private var composer: some View {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let enabled = ready && pending == nil && (writingSignal
            ? StorySpaceAct.shortSignal(draft) != nil : !trimmed.isEmpty)
        return VStack(alignment: .trailing, spacing: 5) {
            if node.isSignal && ready {
                Button {
                    writingSignal.toggle()
                    focused = writingSignal
                    notice = nil
                } label: {
                    Label(writingSignal ? (zh ? "取消暗号" : "Cancel signal") : (zh ? "自定暗号" : "Set a signal"),
                          systemImage: writingSignal ? "xmark" : "pencil")
                        .font(.subheadline.bold()).padding(.horizontal, 12).frame(minHeight: 40)
                        .background(.black.opacity(0.38), in: Capsule())
                }
                .disabled(pending != nil)
            }
            HStack(spacing: 8) {
                TextField(writingSignal ? (zh ? "暗号的含义" : "Signal meaning") : (zh ? "说点什么…" : "Say something…"),
                          text: $draft, axis: .vertical)
                    .textFieldStyle(.plain).lineLimit(1...4).focused($focused)
                    .disabled(pending != nil)
                if writingSignal {
                    Text("\(trimmed.count)/20").font(.caption)
                        .foregroundStyle(trimmed.count > 20 ? Color.red : Color.white)
                }
                Button { send() } label: {
                    Image(systemName: "arrow.up").font(.headline).foregroundStyle(.black)
                        .frame(width: 36, height: 36).background(.white, in: Circle())
                        .frame(width: 44, height: 44).contentShape(Circle())
                }
                .accessibilityLabel("Send")
                .disabled(!enabled).opacity(enabled ? 1 : 0.42)
            }
            .padding(.leading, 16).padding(.trailing, 3)
            .modifier(VeloraControlGlass(cornerRadius: 22))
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
        }
        if phase == .active { media.enter(target, playVoice: true) }
    }

    private func advance(_ option: Option, custom: String? = nil) {
        guard ready, node.options.contains(where: { $0.id == option.id }),
              let target = act.node(option.next) else { return }
        let text = custom ?? option.text.text(chinese: zh)
        do { try commit(option, text, custom != nil) }
        catch {
            notice = zh ? "没有保存成功，请重试。" : "Couldn’t save that. Please try again."
            return
        }
        focused = false
        notice = nil
        pending = nil
        writingSignal = false
        draft = ""
        ready = false
        let signal = node.isSignal ? text : nil
        let reply = custom == nil ? option.reply?.text(chinese: zh) : nil
        var lines = target.spokenLines(chinese: zh, immediateSignal: signal)
        if let reply { lines.insert(reply, at: signal == nil ? 0 : min(1, lines.count)) }
        upcoming = lines
        withAnimation(animation) {
            bubbles = [StoryLine(user: true, text: text)]
            selected = target
        }
        if phase == .active { media.enter(target, playVoice: true) }
    }

    private func present(_ scene: Node) async {
        let lines = upcoming ?? scene.spokenLines(chinese: zh)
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
        withAnimation(animation) { ready = true }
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
        let result = await reply(sent.text, history, node.scene.text(chinese: zh))
        guard !Task.isCancelled, pending?.id == sent.id else { return }
        pending = nil
        guard let result, !result.isEmpty else {
            bubbles.removeAll { $0.id == sent.id }
            draft = sent.text
            notice = zh ? "暂时没收到回复，可以重试或继续选台词。" : "No reply yet. Retry or pick a line to continue."
            return
        }
        withAnimation(animation) { bubbles.append(StoryLine(user: false, text: result)) }
    }
}
