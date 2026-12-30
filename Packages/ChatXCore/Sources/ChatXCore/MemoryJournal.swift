import Foundation

/// A segment stores references only. Resolve against the *current* account's
/// live memory rows at read time. Recaps never become inputs to future recaps.
public struct MemoryJournal: Codable, Sendable {
    public static let interval = 20
    private struct Segment: Codable, Sendable {
        let number: Int
        var ids: [UUID]
    }
    private var segments: [Segment] = []
    public private(set) var turns = 0
    public init() {}

    /// Count completed user turns, not the number of facts found. Keep the
    /// original number for asynchronous extraction crossing a segment boundary.
    public mutating func completeTurn() -> Int {
        let number = turns / Self.interval
        turns += 1
        segments.removeAll { $0.number <= number - 120 }
        return number
    }

    public mutating func record(_ id: UUID, in number: Int) {
        guard turns > 0, number >= 0, number <= (turns - 1) / Self.interval,
              number > (turns - 1) / Self.interval - 120 else { return }
        if segments.contains(where: { $0.number > number && $0.ids.contains(id) }) { return }
        forget([id])
        if let i = segments.firstIndex(where: { $0.number == number }) {
            segments[i].ids.append(id)
            segments[i].ids = Array(segments[i].ids.suffix(60))
        } else {
            segments.append(Segment(number: number, ids: [id]))
        }
    }

    public mutating func forget(_ ids: Set<UUID>) {
        for i in segments.indices { segments[i].ids.removeAll { ids.contains($0) } }
        segments.removeAll { $0.ids.isEmpty }
    }

    /// At most two extra prompt lines. A relevant older memory takes
    /// priority over an unrelated recap. The original 20-line ceiling holds.
    public func prompt(items: [MemoryItem], layered: Bool, query: String,
                       now: Date = Date(), calendar: Calendar = .current) -> [MemoryItem] {
        let live = items.filter { MemoryLayer.parse($0.text)?.kind != .story }
        let base = layered ? MemoryLayer.select(live) : MemoryInjection.mostRecent(live, limit: 20)
        let existing = Set(base.map(\.id))
        let candidates = live.filter { !existing.contains($0.id) }
        guard !candidates.isEmpty else { return base }
        let words = Self.tokens(query)
        let lower = query.lowercased()
        let anniversary = ["去年今天", "去年这个时候", "this day last year", "a year ago today"].contains { lower.contains($0) }
        let lastYear = calendar.date(byAdding: .year, value: -1, to: now)
        let lastMonth = ["上个月聊", "上月聊", "上个月我们", "we talked about last month", "we discuss last month"].contains { lower.contains($0) }
        let month = calendar.date(byAdding: .month, value: -1, to: now)
        let period: String = anniversary ? "saved this day last year" : lastMonth ? "saved last month" : "not a current fact"
        let then = ["上次聊", "上回说", "上一次聊", "last time we talked", "where did we leave"].contains { lower.contains($0) }
        let byID = Dictionary(candidates.map { ($0.id,$0) }, uniquingKeysWith: { a,_ in a })
        var scores: [UUID:Int] = [:]
        for item in candidates {
            guard let parsed = MemoryLayer.parse(item.text) else { continue }
            if anniversary {
                // This is the date the memory was saved, not a claim that
                // a personal anniversary or relationship milestone occurred.
                if let lastYear, calendar.isDate(item.createdAt, inSameDayAs: lastYear) {
                    scores[item.id] = 10
                }
            } else if lastMonth {
                if let month, calendar.isDate(item.createdAt, equalTo: month, toGranularity: .month) {
                    scores[item.id] = 1 + words.intersection(Self.tokens(parsed.text)).count
                }
            } else if !words.isEmpty {
                let overlap = words.intersection(Self.tokens(parsed.text))
                if !overlap.isEmpty { scores[item.id] = overlap.count }
            }
        }
        let order: (MemoryItem, MemoryItem) -> Bool = { a,b in
            let left = scores[a.id, default: 0], right = scores[b.id, default: 0]
            if left != right { return left > right }
            if a.source != b.source { return a.source == .user }
            if a.updatedAt != b.updatedAt { return a.updatedAt > b.updatedAt }
            return a.id.uuidString < b.id.uuidString
        }
        var selected: [MemoryItem] = []
        let closed = segments.filter { $0.number < turns / Self.interval }.sorted { $0.number > $1.number }
        let groups = closed.map { $0.ids.compactMap { byID[$0] } }
        let ranked = groups.filter { !$0.isEmpty }.max { lhs, rhs in
            lhs.map { scores[$0.id, default: 0] }.max() ?? 0 < rhs.map { scores[$0.id, default: 0] }.max() ?? 0
        }
        if let group = ranked {
            let matching = group.filter { scores[$0.id] != nil }
            let lines = (then && matching.isEmpty && !anniversary && !lastMonth ? group : matching).sorted(by: order).prefix(3)
            if var recap = lines.first {
                let snippets = lines.map { item in
                    let value = MemoryLayer.parse(item.text)?.text ?? item.text
                    return String(value.prefix(140))
                }
                recap.text = "[Earlier conversation, \(period)] " + snippets.joined(separator: " · ")
                selected.append(recap)
                for line in lines { scores.removeValue(forKey: line.id) }
            }
        }
        // Also works after a device change, with no local segment index.
        for item in candidates.filter({ scores[$0.id] != nil }).sorted(by: order).prefix(2 - selected.count) {
            var historical = item
            historical.text = "[Earlier note, \(period)] " + String(item.text.prefix(200))
            selected.append(historical)
        }
        return Array(base.prefix(20 - selected.count)) + selected
    }

    private static func tokens(_ text: String) -> Set<String> {
        let value = String(text.prefix(512)).lowercased()
        let common: Set<String> = ["the","and","that","what","when","how","you","was","for","her","this","got","can","remember","about","again","your","with","last","time","tell","have","our","from","我的","今天","之前","我们","你还","记得","还记","那个","以前","时候","昨天","最近","什么","就是","用户"]
        var result = Set<String>()
        for part in value.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            if part.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }) {
                for (a,b) in zip(part,part.dropFirst()) { result.insert(String(a)+String(b)) }
            } else if part.count >= 3 { result.insert(String(part)) }
        }
        let topics = [["interview","probation","job offer","new job","面试","转正","试用期","入职"],
                      ["exam","graduation","考试","毕业"],["moving house","new apartment","搬家","新家"]]
        for group in topics where group.contains(where: { value.contains($0) }) {
            result.insert("topic:" + group[0])
        }
        return result.subtracting(common)
    }
}
