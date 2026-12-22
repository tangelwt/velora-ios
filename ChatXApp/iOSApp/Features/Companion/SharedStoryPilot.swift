import CryptoKit
import SwiftData
import SwiftUI
import ChatXCore
import ChatXStorage

@MainActor
@Observable
final class SharedStoryPilot {
    static let shared = SharedStoryPilot()

    private struct State: Codable {
        var story: SharedStory
        var visit: SharedStoryVisit?
        var spaceNode: String?
    }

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

    func open(_ companion: CompanionProfile, account: String, entry: Entry) {
        guard let role = companion.flagship, canPlay(companion, account: account) else { return }
        observe(companion, account: account)
        var state = state(for: account, role: role)
        guard state.story.startedAt == nil else { return }
        state.story.start(at: .now)
        save(state, role: role)
        VeloraAnalytics.story(role, .started, ["entry": entry.rawValue])
    }

    func currentNode(in act: StorySpaceAct, account: String, role: FlagshipRole) -> StorySpaceAct.Node? {
        guard AccountLocalCache.isStillCurrent(account), act.storyID == role.storyID else { return nil }
        let current = state(for: account, role: role)
        return act.resume(current.story, position: current.spaceNode)
    }

    func advance(in act: StorySpaceAct, option: StorySpaceAct.Option, text: String, custom: Bool,
                 companion: CompanionProfile, account: String) throws {
        guard let role = companion.flagship,
              let node = currentNode(in: act, account: account, role: role),
              node.options.contains(where: { $0.id == option.id && $0.next == option.next && $0.action == option.action }),
              !custom || node.isSignal else { throw SaveError.unavailable }
        switch option.action {
        case .say: break
        case .miss, .stay, .tomorrow:
            guard let value = StorySpaceAct.shortSignal(text), let preset = option.action.preset else {
                throw SaveError.unavailable
            }
            try saveSignal(value, option: custom ? .custom : preset, companion: companion, account: account)
        case .perform, .privateShow:
            choose(option.action == .perform ? .duringService : .afterClosing, companion: companion, account: account)
        case .share, .quiet:
            try finish(option.action == .share ? .shared : .afterClosing, companion: companion, account: account)
        }
        guard AccountLocalCache.isStillCurrent(account) else { throw SaveError.unavailable }
        var updated = state(for: account, role: role)
        updated.spaceNode = option.next
        save(updated, role: role)
    }


    func saveSignal(_ value: String, option: SharedStory.SignalOption, companion: CompanionProfile, account: String) throws {
        guard let role = companion.flagship, canPlay(companion, account: account),
              let signal = SharedStory.signal(value, role: role) else { throw SaveError.unavailable }
        var state = state(for: account, role: role)
        guard state.story.startedAt != nil, state.story.branch == nil,
              let scope = AccountLocalCache.memoryNamespace(for: companion),
              !CompanionMemorySync.shared.wasDeleted(state.story.signalID, namespace: scope)
        else { throw SaveError.unavailable }
        let firstChoice = state.story.signalChosenAt == nil
        try storeMemories([(state.story.signalID, signal)], companion: companion)
        state.story.chooseSignal(at: .now)
        save(state, role: role)
        if firstChoice {
            let label = role == .vivienne ? option.rawValue : option.preset
            VeloraAnalytics.story(role, .signal, ["option": label])
        }
    }

    func choose(_ branch: SharedStory.Branch, companion: CompanionProfile, account: String) {
        guard let role = companion.flagship, canPlay(companion, account: account) else { return }
        var state = state(for: account, role: role)
        guard state.story.choose(branch) else { return }
        save(state, role: role)
        VeloraAnalytics.story(role, .branch, ["branch": branch.rawValue])
    }

    func finish(_ boundary: SharedStory.Boundary, companion: CompanionProfile, account: String) throws {
        guard let role = companion.flagship, canPlay(companion, account: account) else { throw SaveError.unavailable }
        var state = state(for: account, role: role)
        let now = Date.now
        guard let branch = state.story.branch, state.story.finish(at: now),
              let choice = CompanionMemory(kind: .choice,
                  subject: role.choiceName(branch),
                  value: role.boundaryValue(boundary)),
              let date = CompanionMemory(kind: .date, subject: role.dateName, value: Self.day(state.story.startedAt ?? now))
        else { throw SaveError.unavailable }

        // Do not recreate a secret or choice erased in the memory center.
        try storeMemories([(state.story.choiceID, choice), (state.story.dateID, date)], companion: companion)
        save(state, role: role)
        VeloraAnalytics.story(role, .completed, ["branch": branch.rawValue, "boundary": boundary.rawValue])
    }

    func signal(for account: String, companion: CompanionProfile) -> CompanionMemory? {
        guard let role = companion.flagship, canPlay(companion, account: account) else { return nil }
        let id = state(for: account, role: role).story.signalID
        return memoryRow(id, companion: companion).map { CompanionMemory(storedText: $0.text) }
    }

    func takeEcho(for text: String, companion: CompanionProfile, account: String?) -> String? {
        guard let role = companion.flagship, let account, canPlay(companion, account: account) else { return nil }
        var state = state(for: account, role: role)
        guard state.story.completedAt != nil else { return nil }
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
        guard let role = companion.flagship, let account = AccountLocalCache.accountID else { return [] }
        return state(for: account, role: role).story.memoryIDs
    }

    private func state(for account: String, role: FlagshipRole) -> State {
        _ = revision
        if let data = AccountLocalCache.data(forLegacyKey: role.cacheKey),
           let stored = try? JSONDecoder().decode(State.self, from: data) { return stored }
        return State(story: newStory(account: account, role: role))
    }

    private func save(_ state: State, role: FlagshipRole) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        AccountLocalCache.set(data, forLegacyKey: role.cacheKey)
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

    private func newStory(account: String, role: FlagshipRole) -> SharedStory {
        SharedStory(signalID: memoryID("signal", account: account, role: role), choiceID: memoryID("choice", account: account, role: role),
                      dateID: memoryID("date", account: account, role: role))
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
