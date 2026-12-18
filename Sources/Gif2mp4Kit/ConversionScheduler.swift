import Foundation

/// Each window runs a single loop and rejoins the FIFO after each scan or GIF.
@MainActor
final class ConversionScheduler {
    static let shared = ConversionScheduler(limit: 3)

    private let limit: Int
    private var active = Set<UUID>()
    private var waiting: [(owner: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    private var roots: [UUID: Set<String>] = [:]
    private var reservations: [UUID: Set<String>] = [:]

    var waitingCount: Int { waiting.count }
    var activeCount: Int { active.count }

    init(limit: Int) {
        precondition(limit > 0)
        self.limit = limit
    }

    func run(owner: UUID, work: @MainActor () async -> Void) async {
        guard !Task.isCancelled else { return }
        if active.count == limit {
            let admitted = await withCheckedContinuation { continuation in
                waiting.append((owner, continuation))
            }
            guard admitted else { return }
        } else {
            active.insert(owner)
        }
        defer {
            active.remove(owner)
            if !waiting.isEmpty {
                let next = waiting.removeFirst()
                active.insert(next.owner)
                next.continuation.resume(returning: true)
            }
        }
        if !Task.isCancelled { await work() }
    }

    func cancelWaiting(owner: UUID) {
        guard let index = waiting.firstIndex(where: { $0.owner == owner }) else { return }
        waiting.remove(at: index).continuation.resume(returning: false)
    }

    // Check dropped paths before waiting for a scan. No filesystem access here.
    func claimRoots(_ urls: [URL], owner: UUID) -> Bool {
        let paths = Set(urls.map { $0.path.lowercased() })
        for activePaths in roots.values {
            if overlaps(paths, activePaths) || overlaps(activePaths, paths) { return false }
        }
        roots[owner, default: []].formUnion(paths)
        return true
    }

    private func overlaps(_ paths: Set<String>, _ other: Set<String>) -> Bool {
        paths.contains { path in
            var current = path
            while !current.isEmpty {
                if other.contains(current) { return true }
                if current == "/" { break }
                current = (current as NSString).deletingLastPathComponent
            }
            return false
        }
    }

    func discardRoots(_ urls: [URL], owner: UUID) {
        roots[owner]?.subtract(urls.map { $0.path.lowercased() })
    }

    // Reserve the whole drop together, including queued inputs and hard links.
    func reserve(_ keys: Set<String>, owner: UUID) -> Bool {
        guard reservations.values.allSatisfy({ $0.isDisjoint(with: keys) }) else { return false }
        reservations[owner, default: []].formUnion(keys)
        return true
    }

    func release(owner: UUID) {
        roots[owner] = nil
        reservations[owner] = nil
    }
}
