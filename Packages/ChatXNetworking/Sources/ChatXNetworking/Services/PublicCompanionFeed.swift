/// Reconciles a server refresh without moving known cards when ranking changes.
public enum PublicCompanionFeed {
    public static func merge(
        cached: [PublicCompanionDTO], fetched: [PublicCompanionDTO], isComplete: Bool
    ) -> [PublicCompanionDTO] {
        let updates = Dictionary(fetched.map { ($0.id, $0) }, uniquingKeysWith: { _, latest in latest })
        var seen = Set<String>()
        var result: [PublicCompanionDTO] = []

        for item in cached where seen.insert(item.id).inserted {
            if let update = updates[item.id] {
                if update.status == "published" { result.append(update) }
            } else if !isComplete && item.status == "published" {
                result.append(item)
            }
        }

        for item in fetched where seen.insert(item.id).inserted {
            if let update = updates[item.id], update.status == "published" {
                result.append(update)
            }
        }
        return result
    }
}
