// The panels for music servers: finding one and signing in, and what there is to know and do about one that is signed in to.

import SwiftUI

/// What went wrong, in as many words as fit a headline.
private func words(_ e: any Error) -> String {
    switch e as? StreamError {
    case .unreachable: "No answer"
    case .refused: "Wrong name or password"
    case .answer(let c): "Server error \(c)"
    default: "No server there"
    }
}
private func faint(_ t: RGB, _ g: RGB) -> RGB { RGB(g.r + (t.r - g.r) * 0.4, g.g + (t.g - g.g) * 0.4, g.b + (t.b - g.b) * 0.4) }
/// A certificate's fingerprint, to be compared by eye.
private func fingerprint(_ d: Data) -> String { d.map { String(format: "%02X", $0) }.joined(separator: " ") }

/// Where it is, whether it is to be trusted, and who one is there: one after the other.
struct ServerEntry: View {
    var to: Server?                                         // another address for this one; else a new server
    var again: Found?                                       // signing in once more where one was signed in
    let foot: CGFloat, high: CGFloat                        // the keyboard is in the first; what it leaves
    private let all = Streams.shared
    private let panels = Panels.shared
    @State private var address = ""
    @State private var found: Found?
    @State private var near: [Found] = []
    @State private var doubt: (certificate: Data, address: String)?
    @State private var led: Found?                          // the address leads to this one, on another host
    @State private var unsure: Found?                       // it does not show that it is the server it is to be another address of
    @State private var user = ""
    @State private var password = ""
    @State private var ticket: Ticket?
    @State private var trouble: String?
    @State private var busy = false
    @State private var work: Task<Void, Never>?
    @FocusState private var typing: Field?
    private enum Field { case address, user, password }

    private var title: String {
        if let trouble { return trouble }
        if doubt != nil { return "Unknown certificate" }
        if led != nil || unsure != nil { return "Is it yours?" }
        if let found { return busy ? "Signing in" : found.name }
        return busy ? "Looking" : to == nil ? "Music server" : "Another address"
    }

    var body: some View {
        let p = AppModel.shared.chrome, top = p.poster[0]
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                PosterText(text: title, most: 2, lean: 0.45).fill(p.over(top).color)
                if doubt == nil, let found, trouble == nil {
                    Text(([found.kindName, found.version.split(separator: " ").first.map(String.init) ?? ""].filter { !$0.isEmpty }.joined(separator: " ") + (found.url.scheme == "https" ? "" : ", not encrypted")).uppercased())
                        .font(.tall(20)).foregroundStyle(p.over(top).color)
                }
            }
            .padding(16).frame(maxWidth: .infinity).frame(height: min(168, max(84, high - 280)))
            .background(top.color)
            .accessibilityElement(children: .combine).accessibilityLabel(title).accessibilityAddTraits(.isHeader)
            if let doubt { question(p, doubt) } else if let led { question(p, led, led: true) } else if let unsure { question(p, unsure) } else if found != nil { person(p) } else { place(p) }
        }
        .allowsHitTesting(!busy)
        .animation(.snappy(duration: 0.18), value: found)
        .animation(.snappy(duration: 0.18), value: doubt?.certificate)
        .animation(.snappy(duration: 0.18), value: led)
        .animation(.snappy(duration: 0.18), value: unsure)
        .onDisappear { work?.cancel() }                     // put away: what comes of it now opens nothing any more
        .onAppear { if let again { found = again; user = to?.account.user ?? "" } }
        .onChange(of: address) { trouble = nil }
        .onChange(of: password) { trouble = nil }
        .task(id: found) {                                  // a number to sign in with, where the server gives one, and then the wait for it
            guard let f = found, to == nil || again != nil, let t = await all.ticket(f) else {
                ticket = nil
                if found != nil, !Task.isCancelled, typing == nil, !busy { typing = user.isEmpty ? .user : .password }          // nothing to read off first: the keyboard may come
                return
            }
            ticket = t
            if (try? await all.enter(f, t)) != nil { if !Task.isCancelled { done() } } else if !Task.isCancelled { ticket = nil }
        }
        .task(id: found == nil) {
            guard found == nil, again == nil else { return }
            for await f in Finder.scan() where !near.contains(where: { $0.id == f.id }) && !all.servers.contains(where: { $0 !== to && $0.account.kind == f.kind && ($0.account.addresses.contains(f.url) || (!f.serverID.isEmpty && $0.account.serverID == f.serverID)) }) { near.append(f) }
        }
    }

    // ---------- Where ----------

    @ViewBuilder private func place(_ p: Palette) -> some View {
        field("ADDRESS", $address, .address, p).keyboardType(.URL).textContentType(.URL).submitLabel(.go).onSubmit(look)
        ForEach(near.prefix(typing == nil ? 4 : 1)) { f in
            let ground = p.poster[1], type = p.over(ground).color
            Button { work = Task { await take(f) } } label: {
                HStack(spacing: 12) {
                    Text(f.name.uppercased()).font(.tall(28)).layoutPriority(1)
                    Spacer(minLength: 0)
                    Text("\(f.kindName), \(f.url.host() ?? "")".uppercased()).font(.tall(20)).opacity(0.75)
                }
                .lineLimit(1).minimumScaleFactor(0.6).foregroundStyle(type).padding(.horizontal, 16).frame(height: 60).background(ground.color).contentShape(.rect)
            }
            .buttonStyle(Pressed()).accessibilityLabel("\(f.name), \(f.kindName)")
        }
        let ground = p.poster[3], type = p.over(ground), empty = address.trimmingCharacters(in: .whitespaces).isEmpty
        Slab(title: "Connect", symbol: "arrow.right", ground: ground, type: empty ? faint(type, ground) : type, foot: foot, act: look).disabled(empty)
    }
    private func look() { look(address, nil) }
    private func look(_ a: String, _ trusted: Data?) {
        typing = nil; busy = true; trouble = nil
        work = Task {
            defer { busy = false }
            do { await take(try await Finder.look(a, trusted: trusted)) }
            catch StreamError.unknown(let c, _) { doubt = (c, a) }
            catch StreamError.elsewhere(let f) { guard !Task.isCancelled else { return }; led = f }
            catch { guard !Task.isCancelled else { return }; trouble = words(error); Haptics.shared.play(.edge) }
        }
    }
    private func take(_ f: Found) async {
        guard !Task.isCancelled else { return }
        doubt = nil; trouble = nil
        guard let to, again == nil else { found = f; return }
        // The same server by another way, and no other: it is about to be given this one's key.
        guard f.kind == to.account.kind else { trouble = "Another server"; Haptics.shared.play(.edge); return }
        typing = nil; busy = true; defer { busy = false }
        do {
            let same = try await Streams.same(to.account, f.url, trusted: f.trusted)
            guard !Task.isCancelled else { return }
            switch same {
            case .ours: use(f, to)
            case .unsure: unsure = f
            case .other: trouble = "Another server"; Haptics.shared.play(.edge)
            }
        } catch { guard !Task.isCancelled else { return }; trouble = words(error); Haptics.shared.play(.edge) }
    }
    private func use(_ f: Found, _ to: Server, sure: Bool = false) {
        if let c = f.trusted { all.trust(to, c) }
        all.set(to, addresses: [f.url] + to.account.addresses.filter { $0 != f.url }, sure: sure)
        Haptics.shared.play(.land); panels.show(.server(to.id))
    }

    // ---------- Whether it can be trusted ----------

    @ViewBuilder private func question(_ p: Palette, _ d: (certificate: Data, address: String)) -> some View {
        let ground = p.poster[4], type = p.over(ground).color
        VStack(alignment: .leading, spacing: 8) {
            Text("No authority vouches for this certificate. That is normal for a server that made its own. Its SHA-256 fingerprint:").font(.note(14.5, .medium))
            Text(fingerprint(d.certificate)).font(.system(size: 13, weight: .medium, design: .monospaced))
        }
        .foregroundStyle(type).fixedSize(horizontal: false, vertical: true)
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(ground.color)
        HStack(spacing: 0) {
            Slab(title: "Trust", symbol: "checkmark", ground: p.poster[3], type: p.over(p.poster[3]), foot: foot) { doubt = nil; look(d.address, d.certificate) }
            Slab(title: "Cancel", symbol: "xmark", ground: p.poster[1], type: p.over(p.poster[1]), foot: foot) { doubt = nil }
        }
    }

    @ViewBuilder private func question(_ p: Palette, _ f: Found, led on: Bool = false) -> some View {
        Unproved(url: f.url, kind: f.kindName, led: on)
        HStack(spacing: 0) {
            Slab(title: "It is mine", symbol: "checkmark", ground: p.poster[3], type: p.over(p.poster[3]), foot: foot) { if on { led = nil; work = Task { await take(f) } } else { unsure = nil; if let to { use(f, to, sure: true) } } }
            Slab(title: "Cancel", symbol: "xmark", ground: p.poster[1], type: p.over(p.poster[1]), foot: foot) { led = nil; unsure = nil }
        }
    }

    // ---------- Who ----------

    @ViewBuilder private func person(_ p: Palette) -> some View {
        if let ticket, typing == nil {
            let ground = p.poster[1], type = p.over(ground).color
            HStack(spacing: 12) {
                Text("QUICK CONNECT").font(.tall(25))
                Spacer(minLength: 0)
                Text(ticket.code).font(.tall(44)).monospacedDigit().tracking(3).textSelection(.enabled)
            }
            .foregroundStyle(type).padding(.horizontal, 16).frame(height: 66).background(ground.color)
            .accessibilityElement().accessibilityLabel("Quick Connect code").accessibilityValue(ticket.code.map(String.init).joined(separator: " "))
        }
        field("NAME", $user, .user, p).textContentType(.username).submitLabel(.next).onSubmit { typing = .password }
        field("PASSWORD", $password, .password, p).textContentType(.password).submitLabel(.go).onSubmit(enter)
        let ground = p.poster[3], type = p.over(ground), empty = user.trimmingCharacters(in: .whitespaces).isEmpty
        HStack(spacing: 0) {
            if again == nil { Slab(title: "Back", symbol: "chevron.left", ground: p.poster[4], type: p.over(p.poster[4]), foot: foot) { found = nil; password = ""; trouble = nil }.frame(width: 138) }
            Slab(title: "Sign in", symbol: "person.fill", ground: ground, type: empty ? faint(type, ground) : type, foot: foot, act: enter).disabled(empty)
        }
    }
    private func enter() {
        guard let f = found, !user.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        typing = nil; busy = true; trouble = nil
        work = Task {
            defer { busy = false }
            do { try await all.enter(f, user: user, password: password); if !Task.isCancelled { done() } }
            catch {
                guard !Task.isCancelled else { return }
                trouble = words(error); Haptics.shared.play(.edge)
                if case .refused? = error as? StreamError { typing = .password }
            }
        }
    }
    private func done() {
        password = ""
        Haptics.shared.play(.land)
        guard let f = found, let s = all.servers.last(where: { $0.account.kind == f.kind && ($0.account.addresses.contains(f.url) || (!f.serverID.isEmpty && $0.account.serverID == f.serverID)) }) else { panels.close(); return }
        panels.show(.server(s.id))
    }

    private func field(_ name: String, _ text: Binding<String>, _ which: Field, _ p: Palette) -> some View {
        let ground = p.poster[4], type = p.over(ground).color, prompt = Text(name).font(.tall(30)).foregroundStyle(type.opacity(0.4))
        return Group { if which == .password { SecureField("", text: text, prompt: prompt) } else { TextField("", text: text, prompt: prompt) } }
            .font(text.wrappedValue.isEmpty ? .tall(30) : .note(20, .semibold)).foregroundStyle(type).tint(type)
            .textInputAutocapitalization(.never).autocorrectionDisabled().focused($typing, equals: which)
            .environment(\.colorScheme, .dark).accessibilityLabel(name.capitalized)
            .padding(.horizontal, 16).frame(height: 62).background(ground.color)
            .overlay(alignment: .top) { Rectangle().fill(type.opacity(0.16)).frame(height: 1).padding(.leading, 16) }
            .contentShape(.rect).onTapGesture { typing = which }
    }
}

/// Why there is a question about an address at all.
private struct Unproved: View {
    let url: URL, kind: String
    var open = false, led = false
    /// Without a name in front of the host, which could be taken for it.
    private var place: String { var c = URLComponents(url: url, resolvingAgainstBaseURL: false); c?.user = nil; c?.password = nil; return c?.string ?? url.absoluteString }
    private var why: String {
        if open { return "This address is not encrypted. Others in this network could read your sign-in." }
        if led { return "The address you entered leads here. " + (url.scheme == "https" ? "This server would get your sign-in." : "The line is not encrypted, and this server would get your sign-in.") }
        return "\(kind) answers here, but could not show that it is your server. " + (url.scheme == "https" ? "It would get your sign-in." : "The line is not encrypted, and it would get your sign-in.")
    }
    var body: some View {
        let p = AppModel.shared.chrome, ground = p.poster[4], type = p.over(ground).color
        VStack(alignment: .leading, spacing: 8) {
            Text(place).font(.note(14.5, .bold)).lineLimit(led ? 5 : 1).truncationMode(.middle)
            Text(why).font(.note(14.5, .medium))
        }
        .foregroundStyle(type).fixedSize(horizontal: false, vertical: true)
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(ground.color)
        .accessibilityElement(children: .combine)
    }
}

/// One server: how it stands, and what can be done about it.
struct ServerCard: View {
    let server: Server, foot: CGFloat, high: CGFloat
    private let all = Streams.shared
    private let panels = Panels.shared
    @State private var sure = false

    private var state: String {
        switch server.mood {
        case .fine: "\(plural(server.songs, "song")), \(plural(server.albums, "album"))"
        case .looking(let d): d > 0 ? "Reading \(Int(d * 100)) %" : "Checking"
        case .away: "Not reachable"
        case .refused: "Signed out by the server"
        case .strange: "Its certificate has changed"
        case .unsure: "Is it yours?"
        case .open: "Use it here?"
        }
    }

    var body: some View {
        let p = AppModel.shared.chrome, top = p.poster[0], a = server.account
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                PosterText(text: sure ? "Sign out" : a.server, most: 2, lean: 0.45).fill(p.over(top).color)
                Text("\(a.kindName), \(a.user)".uppercased()).font(.tall(20)).foregroundStyle(p.over(top).color)
            }
            .padding(16).frame(maxWidth: .infinity).frame(height: 168).background(top.color)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
            if sure {
                pair(p, foot, ("Sign out", "xmark", 3, { all.leave(server); Haptics.shared.play(.land); panels.close() }), ("Stay", "arrow.uturn.backward", 1, { sure = false }))
            } else {
                let ground = p.poster[4], type = p.over(ground).color
                VStack(alignment: .leading, spacing: 6) {
                    Text(state.uppercased()).font(.tall(30)).monospacedDigit().contentTransition(.identity)
                    if case .strange(let c) = server.mood { Text(fingerprint(c)).font(.system(size: 13, weight: .medium, design: .monospaced)) }
                    ForEach(server.mood.isUnsure ? [] : a.addresses, id: \.self) { u in          // then the one it is about stands below
                        Text(u.absoluteString).font(.note(14.5, u == a.addresses.first ? .bold : .medium)).opacity(u == a.addresses.first ? 1 : 0.7).lineLimit(1).truncationMode(.middle)
                    }
                }
                .foregroundStyle(type).padding(16).frame(maxWidth: .infinity, alignment: .leading).background(ground.color)
                .accessibilityElement(children: .combine)
                if case .unsure(let u) = server.mood { Unproved(url: u, kind: a.kindName) }
                if case .open(let u) = server.mood { Unproved(url: u, kind: a.kindName, open: true) }
                switch server.mood {
                case .refused: Slab(title: "Sign in again", symbol: "person.fill", ground: p.poster[1], type: p.over(p.poster[1])) { panels.show(.serverAgain(server.id)) }
                case .strange(let c): Slab(title: "Trust the new one", symbol: "checkmark", ground: p.poster[1], type: p.over(p.poster[1])) { all.trust(server, c); Haptics.shared.play(.land) }
                case .unsure: Slab(title: "It is mine", symbol: "checkmark", ground: p.poster[1], type: p.over(p.poster[1])) { all.vouch(server); Haptics.shared.play(.land) }
                case .open: Slab(title: "Use it here", symbol: "checkmark", ground: p.poster[1], type: p.over(p.poster[1])) { all.vouch(server); Haptics.shared.play(.land) }
                default: Slab(title: "Check for new songs", symbol: "arrow.clockwise", ground: p.poster[1], type: p.over(p.poster[1])) { all.refresh(server, now: true); Haptics.shared.play(.tick) }
                }
                pair(p, foot, ("Add address", "plus", 3, { panels.show(.serverAddress(server.id)) }), ("Sign out", "xmark", 4, { withAnimation(.snappy(duration: 0.18)) { sure = true } }))
            }
        }
    }
    private typealias Act = (title: String, symbol: String, ink: Int, act: () -> Void)
    private func pair(_ p: Palette, _ foot: CGFloat, _ a: Act, _ b: Act) -> some View {
        HStack(spacing: 0) {
            Slab(title: a.title, symbol: a.symbol, ground: p.poster[a.ink], type: p.over(p.poster[a.ink]), foot: foot, act: a.act)
            Slab(title: b.title, symbol: b.symbol, ground: p.poster[b.ink], type: p.over(p.poster[b.ink]), foot: foot, act: b.act)
        }
    }
}
