import Foundation

/// What the settings page can do with a service. Interface tests replace this
/// file, so the page never touches a real key or network there.
@MainActor enum ProviderDesk {
    static func ready(_ kind: ProviderKind) -> Bool { ProviderVault.ready(kind) }
    /// Says what was wrong, or nothing once it is saved.
    static func save(_ text: String, for kind: ProviderKind, sharedMemory: Bool = false) async -> String? {
        do {
            if kind == .mac {
                var pair = try MacPair(text)
                do {
                    if sharedMemory {
                        let status = try await SharedMemory.ask(.init(), through: pair)
                        guard status.on else { return "Turn on Shared memory in Kestrel Settings on your Mac." }
                        if let away = status.away, MacPair.place(away) != nil { pair.away = away }
                    } else {
                        for try await _ in MacLink.ask(pair, kind: "models", nil, model: "", effort: nil) {}
                    }
                } catch {
                    return (error as? ProviderFault)?.kind == .key ? "Your computer uses another link now. Copy it again." : pair.away == nil ? "Couldn’t reach your computer. Is Kestrel running there, on the same Wi-Fi?" : "Couldn’t reach your computer. Is it awake, online and running Kestrel?"
                }
                try ProviderVault.write(try JSONEncoder().encode(pair), kind.rawValue)
            } else { try ProviderVault.save(text, for: kind) }
            return nil
        } catch { return (error as? GlideError)?.message ?? "Couldn’t save it." }
    }
    /// Where a link leads, or nothing when it isn’t one of ours.
    static func address(of link: String) -> String? { (try? MacPair(link))?.host }
    static func remove(_ kind: ProviderKind) -> String? {
        do { try ProviderVault.remove(kind); return nil } catch { return (error as? GlideError)?.message ?? "Couldn’t remove it." }
    }
    /// The saved facts, or why there are none to show.
    static func memory() async -> (facts: [MemoryFact], note: String?) {
        let notes = SharedMemory.phone
        await notes.sync()
        let note: String? = switch notes.state {
        case .off: "Shared memory is off. Turn it on in Kestrel Settings on your Mac."
        case .unreachable, .unknown: "Couldn’t reach your Mac. This is the copy on this \(DeviceForm.name)."
        case .on, .unpaired: nil
        }
        return (notes.facts, note)
    }
    static func forget(_ id: String) async { _ = await SharedMemory.phone.forget(id) }
    static func models(_ kind: ProviderKind) async -> [ModelChoice] {
        let list = (try? await ModelLine.choices(kind)) ?? []
        ModelChoice.keep(list, kind)
        return list.isEmpty ? ModelChoice.known(kind) : list
    }
    /// Who is signed in on the Mac. The last answer stays when it can't be reached.
    static func accounts() async -> MacAccounts {
        guard let pair = MacPair.saved else { return MacAccounts() }
        do {
            for try await answer in MacLink.ask(pair, kind: "accounts", nil, model: "", effort: nil) {
                if case .accounts(let list) = answer, !list.isEmpty { MacAccounts.saved.known = list }
            }
        } catch {}
        return .saved
    }
    /// One real question with a small picture, timed.
    static func test(_ kind: ProviderKind) async -> String {
        var book = ProviderBook.saved
        book.chosen = kind
        book.backup = nil
        let line = ModelLine(book), start = ContinuousClock.now
        defer { line.close() }
        var reader = PlanReader(), first: Duration?
        do {
            let turn = ModelTurn(rules: PlanPrompt.rules(), messages: [.init(owner: true, "The owner says: tap the 6\nThe screen now:", image: ProviderPicture.keypad())])
            for try await text in line.ask(turn) {
                for raw in reader.add(text) {
                    first = first ?? ContinuousClock.now - start
                    guard case .tap(let target) = try PlanStep.read(raw).act, let spot = target.spot else { return "It answered, but didn’t tap." }
                    return ProviderPicture.six.contains(spot) ? String(format: "Works. First step after %.1f seconds.", first! / .seconds(1)) : "It answered, but tapped the wrong place."
                }
            }
            return "It answered, but not with a plan."
        } catch { return PlanCall.explain(error as? ProviderFault ?? ProviderFault(kind: .service, code: "test"), kind).message }
    }
}

extension SharedMemory {
    /// The one copy on this iPhone or iPad, for calls and for Settings.
    static let phone = SharedMemory(file: .applicationSupportDirectory.appending(path: "memory.json")) { ask in
        guard let pair = MacPair.saved else { return nil }
        return try await SharedMemory.ask(ask, through: pair)
    }
}
