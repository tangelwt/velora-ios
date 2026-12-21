import CryptoKit
import SwiftData
import SwiftUI
import ChatXCore
import ChatXStorage

@MainActor
@Observable
final class VivienneStoryPilot {
    static let shared = VivienneStoryPilot()

    private struct State: Codable {
        var story: VivienneStory
        var visit: VivienneStoryVisit?
    }

    enum Entry: String {
        case profile
        case chat
        case proactive
    }

    private let stateKey = "velora.vivienne.217.v1"
    private var revision = 0
    private var context: ModelContext { PersistenceController.shared.mainContext }

    func matches(_ companion: CompanionProfile) -> Bool {
        companion.isOfficial && !companion.isUserCreated && companion.id == VivienneStory.companionID
    }

    func treatment(for account: String) -> Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-VivienneStoryPilot") { return true }
        #endif
        // Full rollout (owner decision 2026-12-21): sample too small for A/B.
        // Threshold kept as a switch: 256 = everyone, 128 = 50% cohort.
        return Int(Array(digest("cohort", account: account))[0]) < 256
    }

    func canPlay(_ companion: CompanionProfile, account: String?) -> Bool {
        guard matches(companion), let account, AccountLocalCache.isStillCurrent(account) else { return false }
        return treatment(for: account)
    }

    func story(for account: String) -> VivienneStory {
        state(for: account).story
    }

    func observe(_ companion: CompanionProfile, account: String?) {
        guard matches(companion), let account, AccountLocalCache.isStillCurrent(account) else { return }
        var state = state(for: account)
        if state.visit == nil {
            state.visit = VivienneStoryVisit(exposedAt: .now)
            save(state)
            VeloraAnalytics.viviennePilotExposure(treatment: treatment(for: account))
        } else if state.visit?.recordReturn(at: .now) == true {
            save(state)
            VeloraAnalytics.viviennePilotReturn(treatment: treatment(for: account), played: state.story.completedAt != nil)
        }
    }

    func open(_ companion: CompanionProfile, account: String, entry: Entry) {
        guard canPlay(companion, account: account) else { return }
        observe(companion, account: account)
        var state = state(for: account)
        guard state.story.startedAt == nil else { return }
        state.story.start(at: .now)
        save(state)
        VeloraAnalytics.vivienneStoryStarted(entry: entry.rawValue)
    }

    func saveSignal(_ value: String, option: VivienneStory.SignalOption, companion: CompanionProfile, account: String) throws {
        guard canPlay(companion, account: account),
              let signal = VivienneStory.signal(value) else { throw SaveError.unavailable }
        var state = state(for: account)
        guard state.story.startedAt != nil, state.story.branch == nil,
              let scope = AccountLocalCache.memoryNamespace(for: companion),
              !CompanionMemorySync.shared.wasDeleted(state.story.signalID, namespace: scope)
        else { throw SaveError.unavailable }
        let firstChoice = state.story.signalChosenAt == nil
        try storeMemories([(state.story.signalID, signal)], companion: companion)
        state.story.chooseSignal(at: .now)
        save(state)
        if firstChoice { VeloraAnalytics.vivienneStorySignal(option: option.rawValue) }
    }

    func choose(_ branch: VivienneStory.Branch, companion: CompanionProfile, account: String) {
        guard canPlay(companion, account: account) else { return }
        var state = state(for: account)
        guard state.story.choose(branch) else { return }
        save(state)
        VeloraAnalytics.vivienneStoryBranch(branch.rawValue)
    }

    func finish(_ boundary: VivienneStory.Boundary, companion: CompanionProfile, account: String) throws {
        guard canPlay(companion, account: account) else { throw SaveError.unavailable }
        var state = state(for: account)
        let now = Date.now
        guard let branch = state.story.branch, state.story.finish(at: now),
              let choice = CompanionMemory(kind: .choice,
                  subject: branch == .duringService ? "Vivienne’s return to the stage" : "Vivienne’s first private performance",
                  value: boundary.memoryValue),
              let date = CompanionMemory(kind: .date, subject: "The second glass", value: Self.day(state.story.startedAt ?? now))
        else { throw SaveError.unavailable }

        // Do not recreate a secret or choice erased in the memory center.
        try storeMemories([(state.story.choiceID, choice), (state.story.dateID, date)], companion: companion)
        save(state)
        VeloraAnalytics.vivienneStoryCompleted(branch: branch.rawValue, boundary: boundary.rawValue)
    }

    func signal(for account: String, companion: CompanionProfile) -> CompanionMemory? {
        let id = state(for: account).story.signalID
        return memoryRow(id, companion: companion).map { CompanionMemory(storedText: $0.text) }
    }

    func takeEcho(for text: String, expected: VivienneStory.Echo, companion: CompanionProfile, account: String?) -> String? {
        guard let account, canPlay(companion, account: account) else { return nil }
        var state = state(for: account)
        let memories = state.story.memoryIDs.reduce(into: [UUID: CompanionMemory]()) { result, id in
            if let row = memoryRow(id, companion: companion) { result[id] = CompanionMemory(storedText: row.text) }
        }
        let now = Date.now
        guard let echo = state.story.echo(for: text, memories: memories, now: now,
                                         localHour: Calendar.current.component(.hour, from: now)),
              echo == expected, let signal = memories[state.story.signalID] else { return nil }
        state.story.recordEcho(echo, at: now)
        save(state)
        VeloraAnalytics.vivienneStoryEcho(kind: echo.rawValue, branch: state.story.branch?.rawValue)
        switch echo {
        case .knock:
            let meaning = String(signal.value.prefix(80))
            return String(localized: "Three taps, right back at you. “\(meaning).” I remember. Same seat?")
        case .callback:
            return String(localized: "I poured your second glass. Tap, tap, tap. Take a breath. Your seat’s still here.")
        }
    }

    func normalChatCompleted(companion: CompanionProfile, account: String?, at now: Date = .now) {
        guard matches(companion), let account, AccountLocalCache.isStillCurrent(account) else { return }
        var state = state(for: account)
        if state.story.recordFollowUp(at: now) {
            save(state)
            VeloraAnalytics.vivienneStoryFollowUp()
        }
    }

    func storyMemoryIDs(companion: CompanionProfile) -> Set<UUID> {
        guard matches(companion), let account = AccountLocalCache.accountID else { return [] }
        return state(for: account).story.memoryIDs
    }

    private func state(for account: String) -> State {
        _ = revision
        if let data = AccountLocalCache.data(forLegacyKey: stateKey),
           let stored = try? JSONDecoder().decode(State.self, from: data) { return stored }
        return State(story: newStory(account: account))
    }

    private func save(_ state: State) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        AccountLocalCache.set(data, forLegacyKey: stateKey)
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

    private func newStory(account: String) -> VivienneStory {
        VivienneStory(signalID: memoryID("signal", account: account), choiceID: memoryID("choice", account: account),
                      dateID: memoryID("date", account: account))
    }

    private func memoryID(_ kind: String, account: String) -> UUID {
        let b = Array(digest(kind, account: account).prefix(16))
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], (b[6] & 0x0f) | 0x80, b[7],
                           (b[8] & 0x3f) | 0x80, b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }

    private func digest(_ purpose: String, account: String) -> SHA256.Digest {
        SHA256.hash(data: Data("velora:vivienne_217:v1:\(purpose):\(account.lowercased())".utf8))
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
