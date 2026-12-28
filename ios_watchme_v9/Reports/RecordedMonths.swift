/// Ask for one date at a time. The next query skips the entire month, regardless
/// of how many recordings it contains or how long the gaps between months are.
enum RecordedMonths {
    static func latest(fetchDayBefore: (String?) async throws -> String?) async throws -> [String] {
        var found: [String] = []
        while found.count < 3 {
            try Task.checkCancellation()
            let before = found.last.map { $0 + "-01" }
            guard let day = try await fetchDayBefore(before) else { break }
            found.append(String(day.prefix(7)))
        }
        return found
    }
}
