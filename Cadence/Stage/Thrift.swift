// Thrift — what the app does to stay cool, and the test that measures it.

import QuartzCore
import UIKit

/// The app is running one of its own tests: -scroll, -load and -rest below, -demo in StageView, -rehearse in Rehearsal. Nothing that happens in one is remembered:
/// not the song, the queue, the page or the way a list is shown. None of them is in the app people get: build with TRIALS to have them.
enum Trial {
    #if DEBUG || TRIALS
    static let words = CommandLine.arguments
    static func has(_ w: String) -> Bool { words.contains(w) }
    static let on = ["-scroll", "-load", "-rest", "-demo", "-rehearse"].contains(where: has)
    #else
    static let on = false
    #endif
}

/// How often the player is drawn. Touch, transitions and everything else that travels gets all the display has. The
/// poster, while only the song moves it, gets 30, which also looks punchier; the ribbon of the waveform glides at 60.
/// The two display links have to ask for exact rates that go into each other: given loose ranges, the iPhone ran the
/// poster at 41 or at 120 depending on what the ribbon had asked for.
@MainActor
enum Thrift {
    #if DEBUG || TRIALS
    static var on = !Trial.has("-lavish")            // off: also draw what lies hidden under the cover
    #else
    static let on = true
    #endif
    static let motion = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    static var poster = only(30)
    static var ribbon: CAFrameRateRange {                                             // a hot phone is let off
        let s = ProcessInfo.processInfo.thermalState
        return only(s == .serious || s == .critical ? 30 : 60)
    }
    static func only(_ r: Float) -> CAFrameRateRange { CAFrameRateRange(minimum: r, maximum: r, preferred: r) }
}

/// Keeps the display at 120 for as long as a list moves. Left to itself iOS lets the rate sink while a scroll runs out.
/// And deals out the work of a scroll: a row of three posters takes SwiftUI more than a frame to put together, one poster does not.
@MainActor
final class Smooth: NSObject {
    static let shared = Smooth()
    private var link: CADisplayLink?
    private var holders = Set<ObjectIdentifier>(), away = false
    var moving: Bool { !holders.isEmpty }
    private var waiting: [(id: UUID, make: () -> Void)] = []

    func later(_ id: UUID, _ make: @escaping () -> Void) {
        guard moving else { make(); return }
        waiting.append((id, make))
    }
    func never(_ id: UUID) { waiting.removeAll { $0.id == id } }          // it has gone by already

    /// `who` moves, or has come to rest. Kept apart by who it is: a page that is left while it glides never says that it has stopped, and has to be
    /// let go of when it disappears without letting go of the one that moves now.
    func hold(_ on: Bool, by who: AnyObject) {
        if on { holders.insert(ObjectIdentifier(who)) } else { holders.remove(ObjectIdentifier(who)) }
        run()
    }
    /// Out of sight nothing moves. iOS lets a display link run on there while a song plays.
    func rest(_ on: Bool) {
        away = on
        if on { holders = [] }
        run()
    }
    private func run() {
        let on = moving && !away
        if on, link == nil {
            let l = CADisplayLink(target: self, selector: #selector(tick))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
            l.add(to: .main, forMode: .common)
            link = l
        }
        link?.isPaused = !on && (waiting.isEmpty || away)
    }
    @objc private func tick() {
        if !waiting.isEmpty { waiting.removeFirst().make() }
        if !moving, waiting.isEmpty { link?.isPaused = true }
    }
}

#if DEBUG || TRIALS
/// Launched with `-scroll`: every kind of page is scrolled down and up by the app itself, and a line says how many frames came late.
@MainActor
final class ScrollTest: NSObject {
    static let on = Trial.has("-scroll")
    private static var test: ScrollTest?
    private weak var list: UIScrollView?
    private var last = 0.0, gaps: [Double] = [], speed: CGFloat = 0, way: CGFloat = 1, places: [String] = []

    static func run() {
        guard on, test == nil else { return }
        let t = ScrollTest(); test = t
        Task { await t.all(); print("CADENCE-SCROLL done"); fflush(stdout); exit(0) }
    }

    private func all() async {
        try? await Task.sleep(for: .seconds(2))
        let app = AppModel.shared, root = Library.shared.root
        app.playerOpen = false
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 120, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        for (key, modes) in [("songs", [1, 0, 2, 3]), ("artists", [1, 3]), ("albums", [3, 2, 1]), ("folders", [1, 2])] {
            let args = Trial.words, only = args.firstIndex(of: "-only").flatMap { args.indices.contains($0 + 1) ? args[$0 + 1] : nil }       // `-only songs`: one kind of page
            if let only, only != key { continue }
            guard let n = root.child(key: key) else { continue }
            for m in modes {
                var s = ViewSettings.shared.get(n.viewKey); s.mode = ViewMode(rawValue: m)!
                ViewSettings.shared.set(n.viewKey, s, choseOrder: false)
                app.show(n)
                try? await Task.sleep(for: .seconds(0.9))
                list = Self.find(UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first)
                for (name, v) in [("first", CGFloat(2600)), ("again", 2600)] {
                    Smooth.shared.hold(true, by: self)
                    gaps = []; places = []; last = 0; way = 1; speed = v
                    try? await Task.sleep(for: .seconds(1.6))
                    speed = 0; Smooth.shared.hold(false, by: self)
                    let g = gaps, late = g.filter { $0 > 0.0125 }
                    print(String(format: "CADENCE-SCROLL %@ %@ %@: %.0f frames/s, %d of %d late, worst %.0f ms; at %@", key, ViewMode(rawValue: m)!.label, name, Double(g.count) / max(0.001, g.reduce(0, +)), late.count, g.count, (g.max() ?? 0) * 1000, places.prefix(12).joined(separator: " ")))
                    list?.contentOffset.y = -(list?.adjustedContentInset.top ?? 0)
                    try? await Task.sleep(for: .seconds(0.2))
                }
                app.path = []
                try? await Task.sleep(for: .seconds(0.5))
            }
        }
        link.invalidate()
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard speed > 0, let list else { return }
        if last != 0 { gaps.append(l.timestamp - last); if l.timestamp - last > 0.0125 { places.append("\(Int(list.contentOffset.y))\(way > 0 ? "v" : "^")\(Int((l.timestamp - last) * 1000))") } }
        last = l.timestamp
        let low = -list.adjustedContentInset.top, high = max(low, list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height)
        var y = list.contentOffset.y + way * speed * (l.targetTimestamp - l.timestamp)
        if y >= high { y = high; way = -1 } else if y <= low { y = low; way = 1 }
        list.contentOffset.y = y
    }

    private static func find(_ v: UIView?) -> UIScrollView? {
        guard let v else { return nil }
        if let c = v as? UICollectionView, c.window != nil, c.bounds.height > 300 { return c }
        for s in v.subviews.reversed() { if let f = find(s) { return f } }
        // The pages on two pages are not collection views.
        if AppModel.shared.wide, let c = v as? UIScrollView, c.window != nil, c.bounds.height > 300, c.contentSize.height > c.bounds.height * 2 { return c }
        return nil
    }
}

/// Launched with `-load`: the player and the list with a song playing, twice over: the poster at 60 frames a second with the hidden part drawn (`old`) and without it, and at 30.
/// The song runs without sound, and is put back where it was.
@MainActor
enum Load {
    static let resting = Trial.has("-rest"), testing = resting || Trial.has("-load")
    static var ribbonTicks = 0                          // how often the waveforms, large and small, have moved
    private static var running = false

    private static func used() -> (cpu: Double, joules: Double) {
        var u = rusage(); getrusage(RUSAGE_SELF, &u)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        #if arch(arm64)
        var info = task_power_info_v2(), n = mach_msg_type_number_t(MemoryLayout<task_power_info_v2>.size / MemoryLayout<natural_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO_V2), $0, &n) } }
        return (s(u.ru_utime) + s(u.ru_stime), ok == KERN_SUCCESS ? Double(info.task_energy) / 1e9 : 0)
        #else
        return (s(u.ru_utime) + s(u.ru_stime), 0)          // a Simulator on an Intel Mac does not count it
        #endif
    }

    /// Milliseconds since the phone started this app.
    static var age: Int {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return -1 }
        let t = info.kp_proc.p_starttime
        return Int((Date().timeIntervalSince1970 - Double(t.tv_sec) - Double(t.tv_usec) / 1e6) * 1000)
    }

    /// What the phone counts as this app's memory, in megabytes: by this it decides whom to end when it runs short.
    static var footprint: Double {
        var info = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return ok == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    /// Launched with `-rest`: a song plays without sound, and every five seconds a line says what the app costs: 15 seconds with the player
    /// open, 15 with it folded up, then for as long as it takes to send the app to the background and watch it there. Changes song twice near the end.
    static func rest(_ view: StageView) {
        guard !running else { return }
        running = true
        let player = Player.shared, app = AppModel.shared
        Task {
            try? await Task.sleep(for: .seconds(2))
            let again = player.repeatMode; while player.repeatMode != 1 { player.cycleRepeat() }      // so that there is always a next song
            player.seek(to: 0)
            if !player.isPlaying { player.toggle() }
            for i in 0..<16 {
                if i == 3 { app.closePlayer(); try? await Task.sleep(for: .seconds(1.5)) }
                if i == 10 { player.seek(to: player.duration - 3) }          // into the next song by itself
                if i == 13 { player.step(1) }
                let a = used(), f = view.stats?.allFrames ?? 0, r = ribbonTicks, at = player.time, t = CACurrentMediaTime()
                try? await Task.sleep(for: .seconds(5))
                let b = used(), d = CACurrentMediaTime() - t
                let place = UIApplication.shared.applicationState == .background ? "background" : (app.playerOpen ? "player open" : "minimized")
                print(String(format: "CADENCE-REST %2d %@: cpu %.2f%%, cpu power %.1f mW, visualizer %.0f/s, waveform %.0f/s, memory %.0f MB, song moved %.1f s in %.1f s, %@ %@", i, place, (b.cpu - a.cpu) / d * 100,
                             (b.joules - a.joules) / d * 1000, Double((view.stats?.allFrames ?? 0) - f) / d, Double(ribbonTicks - r) / d, footprint, player.time - at, d, player.isPlaying ? "playing" : "STOPPED", player.current?.title ?? "-"))
            }
            if player.isPlaying { player.toggle() }
            while player.repeatMode != again { player.cycleRepeat() }
            print("CADENCE-REST done"); fflush(stdout)
            exit(0)
        }
    }

    static func run(_ view: StageView) {
        guard !running else { return }
        running = true
        let player = Player.shared, app = AppModel.shared
        Task {
            try? await Task.sleep(for: .seconds(2))
            let was = player.time
            player.seek(to: player.duration * 0.4)
            print("CADENCE-LOAD low power \(ProcessInfo.processInfo.isLowPowerModeEnabled), display \(view.window?.screen.maximumFramesPerSecond ?? 0), plist \(Bundle.main.object(forInfoDictionaryKey: "CADisableMinimumFrameDurationOnPhone") ?? "-")")
            for _ in 0..<2 {
                for (thrift, rate) in [(false, Float(60)), (true, 60), (true, 30)] {
                    for (name, open, plays) in [("player at \(Int(rate))", true, true)] + (rate == 30 ? [("list", false, true)] : []) {
                        Thrift.on = thrift; Thrift.poster = Thrift.only(rate)
                        if player.isPlaying != plays { player.toggle() }
                        if app.playerOpen != open { if open { app.openPlayer() } else { app.closePlayer() } }
                        try? await Task.sleep(for: .seconds(1.5))
                        while UIApplication.shared.applicationState != .active { try? await Task.sleep(for: .milliseconds(300)) }
                        let a = used(), f = view.stats?.allFrames ?? 0, g = view.stats?.allGPU ?? 0, t = CACurrentMediaTime()
                        try? await Task.sleep(for: .seconds(7))
                        let b = used(), d = CACurrentMediaTime() - t
                        print(String(format: "CADENCE-LOAD %@ %@: cpu %.1f%%, cpu power %.0f mW, %.0f frames/s, poster gpu %.1f%%, thermal %d", thrift ? "new" : "old", name, (b.cpu - a.cpu) / d * 100,
                                     (b.joules - a.joules) / d * 1000, Double((view.stats?.allFrames ?? 0) - f) / d, ((view.stats?.allGPU ?? 0) - g) / d * 100, ProcessInfo.processInfo.thermalState.rawValue))
                    }
                }
            }
            Thrift.on = true; Thrift.poster = Thrift.only(30)
            if player.isPlaying { player.toggle() }
            player.seek(to: was)
            print("CADENCE-LOAD done"); running = false
        }
    }
}
#endif
