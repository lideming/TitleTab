import Foundation

struct Pin: Codable, Equatable {
    var app: String        // bundle id
    var title: String      // empty: pinned the app itself
    var windowID: UInt32
    var pid: Int32
}

struct PinCandidate {
    let id: UInt32, pid: Int32
    let app: String, title: String
}

struct PinMatch: Equatable {
    let id: UInt32
    let exact: Bool        // false: a guess that must not overwrite the saved pin
}

/// Drops unread counters and "modified" dots: "● (3) Inbox" -> "Inbox".
func normalizedTitle(_ s: String) -> String {
    s.replacingOccurrences(of: #"^[●•*\s]*([(\[]\d+\+?[)\]]\s*)?"#, with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespaces)
}

func titleSegments(_ s: String) -> Set<String> {
    let parts = normalizedTitle(s).replacingOccurrences(of: #"\s+[-–—|·]\s+"#, with: "\u{1}", options: .regularExpression)
    return Set(parts.split(separator: "\u{1}").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
}

/// `candidates` are most recently used first. Stricter rules run first for every slot,
/// so a guess never takes a window that another slot matches better.
func resolvePins(_ pins: [Int: Pin], _ candidates: [PinCandidate]) -> [Int: PinMatch] {
    var result: [Int: PinMatch] = [:]
    var taken = Set<UInt32>()
    let slots = pins.keys.sorted()

    func pass(exact: Bool, _ pick: (Pin, [PinCandidate]) -> PinCandidate?) {
        for slot in slots where result[slot] == nil {
            let pin = pins[slot]!
            if let c = pick(pin, candidates.filter { $0.app == pin.app && !taken.contains($0.id) }) {
                result[slot] = PinMatch(id: c.id, exact: exact)
                taken.insert(c.id)
            }
        }
    }

    // 1. The very same window, whatever its title is now.
    pass(exact: true) { pin, cs in cs.first { $0.id == pin.windowID && $0.pid == pin.pid } }
    // 2. Same app and title (window reopened, app or Mac restarted).
    pass(exact: true) { pin, cs in
        let t = normalizedTitle(pin.title)
        return t.isEmpty ? nil : cs.first { normalizedTitle($0.title) == t }
    }
    // 3. Shares a title part no other window of the app has, e.g. the project in "file — project".
    pass(exact: false) { pin, cs in
        var count: [String: Int] = [:]
        for c in candidates where c.app == pin.app { for s in titleSegments(c.title) { count[s, default: 0] += 1 } }
        let wanted = titleSegments(pin.title).filter { count[$0] == 1 }
        let scored = cs.map { ($0, titleSegments($0.title).intersection(wanted).reduce(0) { $0 + $1.count }) }
        guard let best = scored.map(\.1).max(), best > 0 else { return nil }
        return scored.first { $0.1 == best }?.0
    }
    // 4. The app's most recent window, or the app itself when it has none.
    pass(exact: false) { _, cs in cs.first }
    return result
}

final class PinStore {
    private(set) var pins: [Int: Pin] = [:]
    private(set) var matches: [Int: PinMatch] = [:]

    init() {
        if let d = UserDefaults.standard.data(forKey: "pins"),
           let p = try? JSONDecoder().decode([Int: Pin].self, from: d) { pins = p }
    }

    private func save(_ new: [Int: Pin]) {
        guard new != pins else { return }
        pins = new
        UserDefaults.standard.set(try? JSONEncoder().encode(new), forKey: "pins")
    }

    /// Re-match, and follow exact matches as their window id or title changes.
    func update(_ candidates: [PinCandidate]) {
        matches = resolvePins(pins, candidates)
        var new = pins
        for (slot, m) in matches where m.exact {
            guard let c = candidates.first(where: { $0.id == m.id }) else { continue }
            new[slot]!.windowID = c.id
            new[slot]!.pid = c.pid
            if !new[slot]!.title.isEmpty, !c.title.isEmpty { new[slot]!.title = c.title }
        }
        save(new)
    }

    /// Pin to a slot, moving it from any other slot; pinning again to the same slot unpins.
    func toggle(_ slot: Int, _ c: PinCandidate, _ candidates: [PinCandidate]) {
        var new = pins
        let already = matches[slot] == PinMatch(id: c.id, exact: true)
        for (s, m) in matches where m.id == c.id && m.exact { new[s] = nil }
        new[slot] = already ? nil : Pin(app: c.app, title: c.title, windowID: c.id, pid: c.pid)
        save(new)
        update(candidates)
    }

    func slot(of id: UInt32) -> (Int, PinMatch)? {
        matches.first { $0.value.id == id }.map { ($0.key, $0.value) }
    }
}
