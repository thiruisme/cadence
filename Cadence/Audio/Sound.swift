// Sound — what Crescendo is set to: whether it is on, its curves, and the room left over them.
//
// Three things on top of each other. The headphone that is worn is taken out of the sound; another may be put in its place; and over that
// lies one's own curve, a ready one or one drawn by hand. The first belongs to the device the music goes to: a cable or a converter
// keeps the last one that was chosen, a loudspeaker or a car has none until it is given one.

import Foundation
import Observation

@MainActor @Observable
final class Sound {
    static let shared = Sound()
    enum Place: Int, Sendable { case worn, like }

    private(set) var on: Bool
    private(set) var worn = Sound.none
    private(set) var like: SoundCurve
    private(set) var own: SoundCurve
    private(set) var saved: [SoundCurve]
    /// The last one that was shaped by hand and has no name yet. It stays when a ready one is tried.
    private(set) var custom: SoundCurve?
    /// By how many decibels everything is turned down, so that a boost has somewhere to go.
    private(set) var room: Double
    static let rooms = 0.0...12.0
    static let none = SoundCurve(name: "None", bands: [])
    /// What is left of a headphone that is taken out: AutoEq's balance, close to Harman's.
    static let balanced = SoundCurve(name: "Balanced", bands: [])

    private struct Kept: Codable {
        var on = false, room = 4.0
        var like: SoundCurve? = Tuning.ready[0].curve(), own = SoundCurve.ready[0].on(5), saved: [SoundCurve] = [], custom: SoundCurve?          // Cadence's own sound, until another is chosen
        var worn: [String: SoundCurve] = [:], last: SoundCurve?
    }
    @ObservationIgnored private var byDevice: [String: SoundCurve]
    @ObservationIgnored private var last: SoundCurve?
    @ObservationIgnored private var saving: Task<Void, Never>?

    private init() {
        let d = UserDefaults.standard
        var k = d.data(forKey: "crescendo").flatMap { try? JSONDecoder().decode(Kept.self, from: $0) }
        if k == nil, let old = d.array(forKey: "equaliserBands") as? [Int], old.count == 8 {          // the eight bars there were before
            var n = Kept()
            n.on = d.bool(forKey: "equaliser"); n.like = nil
            if n.on {
                let at = [90.0, 150, 350, 800, 1800, 4000, 8000, 10_000]
                n.own = SoundCurve(name: "Custom", bands: old.indices.map { Band(kind: $0 == 0 ? .low : $0 == 7 ? .high : .bell, pitch: at[$0], gain: Double(old[$0]), q: $0 == 0 || $0 == 7 ? 0.7 : 1.1) }).on(5)
            }
            k = n
        }
        var it = k ?? Kept()
        if !it.own.edited, !(SoundCurve.ready + it.saved).contains(where: { $0.name == it.own.name }) { it.own.name = "Flat"; it.own.origin = [] }          // one with no name of its own is one shaped by hand
        on = it.on; room = it.room; like = it.like?.name == "Cadence" ? Tuning.ready[0].curve() : it.like.flatMap { $0.name == "None" && $0.bands.isEmpty ? nil : $0 } ?? Self.balanced;          // that was the name of it at first
        own = it.own; saved = it.saved; custom = it.custom ?? (it.own.edited ? it.own : nil)
        byDevice = it.worn; last = it.last
    }

    // ---------- Looking ----------

    func curve(_ p: Place) -> SoundCurve { p == .worn ? worn : like }
    /// No headphone is taken out: there is no balance then, and nothing to make flat.
    var bare: Bool { worn == Self.none }
    var plain: Bool { like == Self.balanced || like.name == Tuning.flat.name }
    var likeName: String { bare && plain ? Self.none.name : like.name }
    var all: [SoundCurve] { SoundCurve.ready + saved }
    /// The one that is chosen, as long as nobody has changed it.
    func isOn(_ c: SoundCurve) -> Bool { own.name == c.name && !own.edited }
    var title: String { own.isFlat && !plain ? like.name : own.title }
    func shape(_ d: Deck) {
        guard on else { d.shape([], level: 0); return }          // the deck is only there for songs of a server: they sound as they are
        let like = bare && plain ? Self.balanced : Tuning.named(like.name)?.curve(inEar: worn.inEar ?? true) ?? like          // a target is not the same for every kind of headphone
        d.shape(worn.bands + like.bands + own.bands, level: worn.level + like.level - room)
    }

    // ---------- Setting ----------

    func turn(_ o: Bool) {
        guard o != on else { return }
        on = o; save()
        Player.shared.switched()
    }
    func set(_ p: Place, _ c: SoundCurve) {
        guard c != curve(p) else { return }
        step()
        if p == .worn { worn = c; byDevice[Output.shared.name] = c; last = c } else { like = c }
        changed()
    }
    /// A ready one, or one of one's own, on as many bands as there are.
    func choose(_ c: SoundCurve) {
        let new = saved.contains(c) || c == custom ? c : c.on(max(3, own.bands.count))
        guard new != own else { return }
        step(); own = new; changed()
    }
    /// All that is done in one hold of a finger is one step to undo.
    func hold() -> Int { holds += 1; return holds }
    func edit(in hold: Int? = nil, _ change: (inout [Band]) -> Void) {
        var c = own
        if c.origin == nil { c.origin = c.bands }
        change(&c.bands)
        guard c.bands != own.bands else { return }
        if hold == nil || hold != held { step() }
        held = hold
        own = c; if c.edited { custom = c }
        changed()
    }
    func leave(room r: Double) { room = max(Self.rooms.lowerBound, min(Self.rooms.upperBound, r)); if on { Player.shared.reshape() }; save() }

    func keep(as wish: String) {
        var c = own, name = wish.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if SoundCurve.ready.contains(where: { $0.name.lowercased() == name.lowercased() }) { name = "My " + name.lowercased() }          // the ready ones keep their names
        step()
        c.name = name; c.origin = nil; custom = nil
        saved.removeAll { $0.name.lowercased() == name.lowercased() }
        saved.append(c)
        own = c; changed()
    }
    func forget(_ c: SoundCurve) { step(); saved.removeAll { $0.name == c.name }; own = SoundCurve.ready[0].on(max(3, own.bands.count)); changed() }

    // ---------- Back and forth ----------

    private struct Step { var worn: [String: SoundCurve], last: SoundCurve?, like: SoundCurve, own: SoundCurve, saved: [SoundCurve], custom: SoundCurve? }
    private var past: [Step] = []
    private var ahead: [Step] = []
    @ObservationIgnored private var held: Int?
    @ObservationIgnored private var holds = 0
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !ahead.isEmpty }
    private var now: Step { Step(worn: byDevice, last: last, like: like, own: own, saved: saved, custom: custom) }
    private func step() { past.append(now); if past.count > 200 { past.removeFirst() }; ahead = []; held = nil }
    func undo() { guard let s = past.popLast() else { return }; ahead.append(now); go(s) }
    func redo() { guard let s = ahead.popLast() else { return }; past.append(now); go(s) }
    private func go(_ s: Step) {
        byDevice = s.worn; last = s.last; like = s.like; own = s.own; saved = s.saved; custom = s.custom; held = nil
        worn = wornHere
        if on { Player.shared.reshape() }
        save()
    }

    private var wornHere: SoundCurve { let o = Output.shared; return byDevice[o.name] ?? (o.wired ? last : nil) ?? Self.none }
    /// The music goes to another device now.
    func moved() {
        let c = wornHere
        guard c != worn else { return }
        worn = c
        Player.shared.reshape()
    }

    private func changed() {
        if on { Player.shared.reshape() } else { turn(true) }
        save()
    }
    /// A band that is pulled along is another curve sixty times a second. Only where it stays is written down.
    private func save() {
        saving?.cancel()
        guard !Trial.on else { return }
        saving = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let k = Kept(on: on, room: room, like: like, own: own, saved: saved, custom: custom, worn: byDevice, last: last)
            if let d = try? JSONEncoder().encode(k) { UserDefaults.standard.set(d, forKey: "crescendo") }
        }
    }
}
