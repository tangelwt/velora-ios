import Foundation

public struct LocalNameSuggestionService: NameSuggestionService {

    private struct NamePool: Decodable {
        let female: [String]
        let male: [String]
        let neutral: [String]
    }

    private let pool: NamePool

    public init() {
        guard let url = Bundle.module.url(forResource: "companion_names", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(NamePool.self, from: data) else {
            pool = NamePool(female: ["Luna", "Aria", "Nova"],
                            male: ["Leo", "Kai", "Ash"],
                            neutral: ["River", "Sky", "Sage"])
            return
        }
        pool = decoded
    }

    public func suggestNames(for parameters: CompanionCreationParameters) async throws -> [String] {
        let candidates: [String]
        switch parameters.identity {
        case "Female":
            candidates = pool.female
        case "Male":
            candidates = pool.male
        default:
            candidates = pool.neutral
        }
        guard candidates.count >= 3 else { return Array(candidates) }
        var picked: [String] = []
        var used: Set<Int> = []
        while picked.count < 3 {
            let idx = Int.random(in: 0..<candidates.count)
            if used.insert(idx).inserted {
                picked.append(candidates[idx])
            }
        }
        return picked
    }
}
