import CryptoKit
import SwiftData
import SwiftUI
import ChatXCore
import ChatXStorage

@MainActor
@Observable
final class SharedStoryPilot {
    static let shared = SharedStoryPilot()

    private typealias State = StorySave

    enum Entry: String {
        case profile
        case chat
        case proactive
    }

    private var revision = 0
    private var context: ModelContext { PersistenceController.shared.mainContext }

    // Full rollout for every active account, independent of subscription or trial.
    func canPlay(_ companion: CompanionProfile, account: String?) -> Bool {
        guard companion.flagship != nil, let account else { return false }
        return AccountLocalCache.isStillCurrent(account)
    }

    func story(for account: String, role: FlagshipRole) -> SharedStory {
        state(for: account, role: role).story
    }

    func observe(_ companion: CompanionProfile, account: String?) {
        guard let role = companion.flagship, let account, AccountLocalCache.isStillCurrent(account) else { return }
        var state = state(for: account, role: role)
        if state.visit == nil {
            state.visit = SharedStoryVisit(exposedAt: .now)
            save(state, role: role)
            VeloraAnalytics.story(role, .exposed, ["cohort": "story"])
        } else if state.visit?.recordReturn(at: .now) == true {
            save(state, role: role)
            VeloraAnalytics.story(role, .returned, ["cohort": "story", "completed": state.story.completedAt != nil ? 1 : 0])
        }
    }

    func hasFinished(_ role: FlagshipRole, account: String) -> Bool {
        let state = state(for: account, role: role)
        return state.spaceVersion == StorySpaceAct.currentVersion && state.story.completedAt != nil
    }

    func openingStarted(_ role: FlagshipRole, account: String) -> Bool {
        let current = state(for: account, role: role)
        return current.spaceVersion == StorySpaceAct.currentVersion && current.story.startedAt != nil
    }

    func series(role: FlagshipRole, account: String, published: [SpaceEpisodeSummary],
                anticipatingOpening: Bool = false) -> SpaceSeries {
        let current = state(for: account, role: role)
        let finished = current.spaceVersion == StorySpaceAct.currentVersion && current.story.completedAt != nil
        // The download planner may look one episode beyond the bundled opening.
        // This projection never writes progress or unlocks the visible shelf.
        return SpaceSeries(role: role, openingFinished: finished || anticipatingOpening, line: current.relationship ?? .init(),
                           published: published) { summary in
            guard let progress = RemoteSpaceEpisodeProgressStore.load(
                account: account, role: role, summary: summary) else { return .unread }
            if progress.isCompleted { return .finished }
            return summary.layout.resume ? .reading(progress.updatedAt) : .unread
        }
    }

    func open(_ companion: CompanionProfile, account: String, entry: Entry) {
        guard let role = companion.flagship, canPlay(companion, account: account) else { return }
        observe(companion, account: account)
        var state = state(for: account, role: role)
        // Old concert/bar/finals outcomes are not answers to the new questions.
        // Keep that save and its memories intact, and start the new act on explicit entry.
        if state.spaceVersion != StorySpaceAct.currentVersion {
            state = State(story: newStory(account: account, role: role, revision: "space2"),
                          visit: state.visit, spaceVersion: StorySpaceAct.currentVersion)
        }
        guard state.story.startedAt == nil else { return }
        state.story.start(at: .now)
        save(state, role: role)
        VeloraAnalytics.story(role, .started, ["entry": entry.rawValue])
    }

    func currentNode(in act: StorySpaceAct, account: String, role: FlagshipRole) -> StorySpaceAct.Node? {
        guard AccountLocalCache.isStillCurrent(account), act.storyID == role.storyID else { return nil }
        let current = state(for: account, role: role)
        guard current.spaceVersion == act.version else { return nil }
        return act.resume(current.story, position: current.spaceNode, replyID: current.replyID)
    }

    func advance(in act: StorySpaceAct, option: StorySpaceAct.Option, text: String, custom: Bool,
                 companion: CompanionProfile, account: String) throws {
        guard let role = companion.flagship,
              let node = currentNode(in: act, account: account, role: role),
              let actual = act.option(option.id, at: node.id), actual.next == option.next else { throw SaveError.unavailable }
        var current = state(for: account, role: role)
        if node.isSignal {
            // A sentence can answer the signal question. Only a short answer
            // becomes the shared signal; otherwise use the matched cue.
            let cue = StorySpaceAct.shortSignal(text) ?? (custom ? actual.text.text(chinese: current.replyChinese ?? false) : nil)
            guard let value = cue, let preset = actual.action.preset,
                  let signal = SharedStory.signal(value, role: role),
                  let scope = AccountLocalCache.memoryNamespace(for: companion),
                  !CompanionMemorySync.shared.wasDeleted(current.story.signalID, namespace: scope),
                  let choiceID = current.replyID,
                  let response = act.nodes.first(where: { $0.stage == .confession })?.options.first(where: { $0.id == choiceID })
            else { throw SaveError.unavailable }
            let zh = current.replyChinese ?? false
            guard let choice = CompanionMemory(kind: .choice, subject: act.choiceSubject.text(chinese: zh),
                                                value: current.typedChoice ?? response.text.text(chinese: zh)),
                  let date = CompanionMemory(kind: .date, subject: act.title.text(chinese: zh),
                                             value: Self.day(current.story.startedAt ?? .now)) else { throw SaveError.unavailable }
            try storeMemories([(current.story.choiceID, choice), (current.story.dateID, date),
                               (current.story.signalID, signal)], companion: companion)
            current.signalAction = actual.action
            current.story.chooseSignal(at: .now)
            VeloraAnalytics.story(role, .signal, ["option": custom ? "custom" : preset.preset])
        } else if node.stage == .confession {
            current.replyID = actual.id
            current.typedChoice = custom ? text : nil
            current.replyChinese = custom ? text.range(of: #"\p{Han}"#, options: .regularExpression) != nil : text == actual.text.zh
            VeloraAnalytics.story(role, .branch, ["branch": actual.id])
        }
        current.spaceNode = actual.next
        save(current, role: role)
    }

    /// Timed cuts only follow configured edges. An interrupted closing line
    /// stays pending until the chat history accepts it.
    func advanceScene(in act: StorySpaceAct, from id: String, companion: CompanionProfile,
                      account: String, deliver: () throws -> Void) throws {
        guard let role = companion.flagship,
              let node = currentNode(in: act, account: account, role: role), node.id == id else {
            throw SaveError.unavailable
        }
        var current = state(for: account, role: role)
        if let next = node.autoNext {
            current.spaceNode = next
        } else if node.stage == .ending {
            guard current.story.completedAt == nil else { return }
            guard current.story.finishSpace(at: .now) else { throw SaveError.unavailable }
            try deliver()
            if role == .vivienne {
                var line = current.relationship ?? SpaceRelationship()
                VeloraAnalytics.relationship(line.finishOpening(at: .now))
                current.relationship = line
            }
            VeloraAnalytics.story(role, .completed, ["branch": current.replyID ?? "unknown"])
        } else { throw SaveError.unavailable }
        save(current, role: role)
    }


    func stayed(in act: StorySpaceAct, account: String, companion: CompanionProfile) -> Bool {
        guard let role = companion.flagship, canPlay(companion, account: account) else { return false }
        let state = state(for: account, role: role)
        if let action = state.signalAction { return action == .stay }
        guard let old = signal(for: account, companion: companion)?.value else { return false }
        return act.legacySignalAction(old) == .stay
    }

    func signal(for account: String, companion: CompanionProfile) -> CompanionMemory? {
        guard let role = companion.flagship, canPlay(companion, account: account) else { return nil }
        let id = state(for: account, role: role).story.signalID
        return memoryRow(id, companion: companion).map { CompanionMemory(storedText: $0.text) }
    }

    func visible(_ chapter: SpaceRelationship.Chapter, account: String, chat: Bool) -> Bool {
        guard AccountLocalCache.isStillCurrent(account) else { return false }
        let current = state(for: account, role: .vivienne)
        return (current.relationship ?? SpaceRelationship()).available(
            chapter, openingComplete: current.spaceVersion == StorySpaceAct.currentVersion &&
                current.story.completedAt != nil, chat: chat)
    }

    func updateLine(account: String, _ change: (inout SpaceRelationship) -> SpaceRelationship.Event?) {
        guard AccountLocalCache.isStillCurrent(account) else { return }
        var current = state(for: account, role: .vivienne)
        guard current.spaceVersion == StorySpaceAct.currentVersion, current.story.completedAt != nil else { return }
        var line = current.relationship ?? SpaceRelationship()
        let event = change(&line)
        guard current.relationship != line else { return }
        current.relationship = line
        save(current, role: .vivienne)
        VeloraAnalytics.relationship(event)
    }

    private func keyMemory(_ id: UUID?, companion: CompanionProfile) -> CompanionMemory? {
        guard let id, companion.flagship == .vivienne,
              let namespace = AccountLocalCache.memoryNamespace(for: companion),
              !CompanionMemorySync.shared.wasDeleted(id, namespace: namespace),
              let row = memoryRow(id, companion: companion) else { return nil }
        return CompanionMemory(storedText: row.text)
    }

    func keyID(_ account: String) -> UUID {
        memoryID("space2.oldKey", account: account, role: .vivienne)
    }

    func invitation(_ chapter: SpaceRelationship.Chapter?, companion: CompanionProfile,
                    account: String, zh: Bool) -> String? {
        guard let chapter, AccountLocalCache.isStillCurrent(account), companion.flagship == .vivienne,
              let namespace = AccountLocalCache.memoryNamespace(for: companion) else { return nil }
        _ = CompanionMemorySync.shared.revision(namespace)
        let current = state(for: account, role: .vivienne)
        switch chapter {
        case .key:
            guard !CompanionMemorySync.shared.wasDeleted(current.story.signalID, namespace: namespace),
                  let signal = signal(for: account, companion: companion), signal.kind == .signal else { return nil }
            let action = FlagshipRole.vivienne.spaceAct?.legacySignalAction(signal.value)
            return SpaceRelationship.keyInvitation(signal: action, zh: zh)
        case .monday:
            guard let memory = keyMemory(current.relationship?.keyMemoryID, companion: companion),
                  memory.kind == .choice else { return nil }
            return SpaceRelationship.Place(value: memory.value)?.invitation(zh: zh)
        }
    }

    func takeEcho(for text: String, companion: CompanionProfile, account: String?) -> String? {
        guard let role = companion.flagship, let account, canPlay(companion, account: account) else { return nil }
        var state = state(for: account, role: role)
        guard state.story.completedAt != nil else { return nil }
        if role == .vivienne, var line = state.relationship,
           let (event, answer) = line.echo(text, memory: keyMemory(line.keyMemoryID, companion: companion), at: .now) {
            state.relationship = line
            save(state, role: role)
            VeloraAnalytics.relationship(event)
            return answer
        }
        let memories = state.story.memoryIDs.reduce(into: [UUID: CompanionMemory]()) { result, id in
            if let row = memoryRow(id, companion: companion) { result[id] = CompanionMemory(storedText: row.text) }
        }
        let now = Date.now
        guard let echo = state.story.echo(for: text, memories: memories, now: now,
                                         localHour: Calendar.current.component(.hour, from: now), role: role),
              let signal = memories[state.story.signalID] else { return nil }
        state.story.recordEcho(echo, at: now)
        save(state, role: role)
        VeloraAnalytics.story(role, .echo, ["kind": echo.rawValue, "branch": state.story.branch?.rawValue ?? "unknown"])
        return role.reply(to: echo, meaning: String(signal.value.prefix(80)), branch: state.story.branch)
    }

    func normalChatCompleted(companion: CompanionProfile, account: String?, at now: Date = .now) {
        guard let role = companion.flagship, let account, AccountLocalCache.isStillCurrent(account) else { return }
        var state = state(for: account, role: role)
        if state.story.recordFollowUp(at: now) {
            save(state, role: role)
            VeloraAnalytics.story(role, .followUp)
        }
    }

    func storyMemoryIDs(companion: CompanionProfile) -> Set<UUID> {
        guard let role = companion.flagship else { return [] }
        let account = AccountLocalCache.localNamespaceID
        let current = state(for: account, role: role)
        var ids = current.story.memoryIDs.union(newStory(account: account, role: role).memoryIDs)
        // The exact key choice belongs to a controlled callback, not every LLM prompt.
        if role == .vivienne { ids.insert(keyID(account)) }
        return ids
    }

    private func state(for account: String, role: FlagshipRole) -> State {
        _ = revision
        if let data = AccountLocalCache.data(forLegacyKey: role.cacheKey + ".space2")
            ?? AccountLocalCache.data(forLegacyKey: role.cacheKey),
           let stored = try? JSONDecoder().decode(State.self, from: data) { return stored }
        return State(story: newStory(account: account, role: role))
    }

    private func save(_ state: State, role: FlagshipRole) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        AccountLocalCache.set(data, forLegacyKey: state.spaceVersion == nil ? role.cacheKey : role.cacheKey + ".space2")
        revision += 1
    }

    private func memoryRow(_ id: UUID, companion: CompanionProfile) -> StoredMemoryItem? {
        guard let namespace = AccountLocalCache.memoryNamespace(for: companion) else { return nil }
        let query = FetchDescriptor<StoredMemoryItem>(predicate: #Predicate {
            $0.id == id && $0.namespace == namespace && !$0.pendingDeletion
        })
        return (try? context.fetch(query))?.first
    }

    private func storeMemories(_ entries: [(UUID, CompanionMemory)], companion: CompanionProfile) throws {
        guard let scope = AccountLocalCache.memoryNamespace(for: companion) else { throw SaveError.unavailable }
        var items: [StoredMemoryItem] = []
        do {
            for (id, memory) in entries {
                guard !CompanionMemorySync.shared.wasDeleted(id, namespace: scope) else { continue }
                let query = FetchDescriptor<StoredMemoryItem>(predicate: #Predicate { $0.id == id })
                if let existing = try context.fetch(query).first {
                    guard existing.namespace == scope, !existing.pendingDeletion else { continue }
                    existing.text = memory.storedText
                    existing.updatedAt = .now
                    existing.source = "user"
                    items.append(existing)
                } else {
                    let item = StoredMemoryItem(id: id, text: memory.storedText, namespace: scope, source: "user")
                    context.insert(item)
                    items.append(item)
                }
            }
            try CompanionMemorySync.shared.stage(items, for: companion.id)
        } catch {
            context.rollback()
            throw error
        }
    }

    // The guest-local namespace is identical on every phone. Translate both
    // generations of story IDs before the first upload, including old saves.
    func guestMemoryMap(target: String) -> [UUID: UUID] {
        var map = [keyID(AccountLocalCache.guestLocalID): keyID(target)]
        for role in FlagshipRole.allCases {
            for version in ["", "space2"] {
                let old = newStory(account: AccountLocalCache.guestLocalID, role: role, revision: version)
                let new = newStory(account: target, role: role, revision: version)
                map[old.signalID] = new.signalID
                map[old.choiceID] = new.choiceID
                map[old.dateID] = new.dateID
            }
        }
        let seeds = SpaceEpisodeProgress.guestMemorySeeds(
            guest: AccountLocalCache.guestLocalID, target: target, defaults: .standard)
        for (old, new) in seeds {
            map[RemoteSpaceEpisodeMemory.memoryID(seed: old)] = RemoteSpaceEpisodeMemory.memoryID(seed: new)
        }
        return map
    }

    func rekeySaves(target: String, ids: [UUID: UUID]) {
        let defaults = UserDefaults.standard
        let prefix = "velora.account.\(target)."
        for role in FlagshipRole.allCases {
            for suffix in ["", ".space2"] {
                let key = prefix + String(role.cacheKey.dropFirst("velora.".count)) + suffix
                guard let data = defaults.data(forKey: key),
                      var save = try? JSONDecoder().decode(State.self, from: data),
                      (save.story.memoryIDs.contains(where: { ids[$0] != nil }) ||
                       save.relationship?.keyMemoryID.flatMap { ids[$0] } != nil) else { continue }
                save.story.rekeyMemories(ids)
                save.relationship?.rekey(ids)
                if let bytes = try? JSONEncoder().encode(save) {
                    defaults.set(bytes, forKey: key)
                    revision += 1
                }
            }
        }
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) && key.hasSuffix(".forgotten") {
            guard let deleted = defaults.stringArray(forKey: key) else { continue }
            let replacements = deleted.compactMap { UUID(uuidString: $0) }.compactMap { ids[$0]?.uuidString }
            if !replacements.isEmpty { defaults.set(Array(Set(deleted + replacements)), forKey: key) }
        }
    }

    private func newStory(account: String, role: FlagshipRole, revision: String = "") -> SharedStory {
        SharedStory(signalID: memoryID(revision + "signal", account: account, role: role), choiceID: memoryID(revision + "choice", account: account, role: role),
                      dateID: memoryID(revision + "date", account: account, role: role))
    }

    private func memoryID(_ kind: String, account: String, role: FlagshipRole) -> UUID {
        let b = Array(digest(kind, account: account, role: role).prefix(16))
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], (b[6] & 0x0f) | 0x80, b[7],
                           (b[8] & 0x3f) | 0x80, b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    private func digest(_ purpose: String, account: String, role: FlagshipRole) -> SHA256.Digest {
        SHA256.hash(data: Data("velora:\(role.storyID):v1:\(purpose):\(account.lowercased())".utf8))
    }

    private static func day(_ date: Date) -> String {
        let format = DateFormatter()
        format.calendar = Calendar(identifier: .gregorian)
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd"
        return format.string(from: date)
    }

    private enum SaveError: Error { case unavailable }
}
