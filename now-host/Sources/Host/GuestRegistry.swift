import Foundation

/// A saved UUID follows the guest across network and application changes.
/// The short id is a human-editable address. Legacy peers still use the
/// observed address, fingerprint, loopback port and simultaneous dial slot.
@MainActor
final class GuestRegistry {
    /// One machine, as the host remembers it.
    struct Record: Codable, Equatable {
        enum Key: Hashable, Sendable {
            case persistent(UUID)
            case legacy(address: String, fingerprint: String, listenPort: UInt16?, slot: Int)
        }

        /// The port as the ANCHOR sees it: nil wherever the address is
        /// enough on its own. One place, because `identify` and `key` must
        /// agree or a record would be findable by one and not the other.
        static func anchorPort(address: String,
                               listenPort: UInt16?) -> UInt16? {
            GuestAddress(text: address).distinguishesMachines
                ? nil : listenPort
        }

        var id: GuestID
        var address: String
        var fingerprint: String
        var slot: Int
        /// True until a human names the machine.
        var autoAssigned: Bool
        var lastSeen: Date
        var lastName: String
        /// Host-owned title. Nil only for records written before display
        /// names existed; those are upgraded on their next connection.
        var displayName: String? = nil
        /// **This profile's own host port** — the one the host binds for
        /// this machine and the one its generated settings tell it to dial.
        ///
        /// It began as a record of where a guest happened to arrive, which
        /// was enough to print an address and nothing more. It is now the
        /// profile's port: host-observed on first sight, thereafter editable
        /// by a person, and bound by the listener whether or not the machine
        /// is here. That promotion is what lets one desk serve several Macs
        /// that cannot otherwise be told apart.
        ///
        /// Nil is a record written before this existed, or a machine that
        /// has never connected. Both mean "the host's default port", which
        /// is why an existing single-guest desk needs no migration.
        var listenPort: UInt16? = nil

        var machineUUID: UUID? = nil

        var storageID: String { machineUUID.map(GuestKey.identityString) ?? id.slug }

        var key: Key {
            if let machineUUID { return .persistent(machineUUID) }
            return .legacy(address: address, fingerprint: fingerprint,
                listenPort: Self.anchorPort(address: address,
                                            listenPort: listenPort),
                slot: slot)
        }
    }

    /// What a rename could not do, in the caller's words.
    enum RenameFailure: Error, Equatable {
        case notFound
        case malformed
        /// Another machine already holds it. Named, so the human can go
        /// and free it rather than guess.
        case taken(by: String)
    }

    enum DisplayNameFailure: Error, Equatable {
        case notFound
        case empty
        case tooLong
    }

    /// Where the book lives between launches. `UserDefaults` because the
    /// host already keeps its preferences there and a second store would
    /// be a second thing to lose.
    ///
    /// **Nil means memory-only, and that is the DEFAULT.** Persistence is
    /// something the app asks for once, where it builds its listener; a
    /// registry that persisted by default would have every test run and
    /// every fake guest writing machine records into the developer's own
    /// preferences, which is both noise and a way for one test to change
    /// what the next one sees.
    private let defaults: UserDefaults?
    private let storageKey: String
    private let ordinalKey: String
    private var records: [Record] = []
    private var nextOrdinalNumber = 1

    init(defaults: UserDefaults? = nil,
         storageKey: String = "guestRegistry.v1") {
        self.defaults = defaults
        self.storageKey = storageKey
        ordinalKey = storageKey + ".nextOrdinal"
        load()
        let stored = defaults?.integer(forKey: ordinalKey) ?? 0
        let afterExisting = records.compactMap { Self.ordinal($0.id) }
            .max().map { $0 + 1 } ?? 1
        nextOrdinalNumber = max(max(1, stored), afterExisting)
    }

    /// Every machine the host has ever seen, newest first. The roster of
    /// CONNECTED guests is a different list and is built from live
    /// sessions — a record here can never put a row on screen, which is
    /// how a machine that left cannot shadow one that is here.
    var known: [Record] {
        records.sorted { $0.lastSeen > $1.lastSeen }
    }

    /// The id for an arriving connection.
    ///
    /// `occupiedSlots` is the set of slots the caller already has live for
    /// this same anchor, so a concurrent second machine at a
    /// non-distinguishing address does not take the first one's id. The
    /// anchor now includes `listenPort`, so the caller must count slots per
    /// PORT: two Macs that dial their own ports are both slot 0, and
    /// counting them together would hand the second one the first's slot
    /// and undo the very distinction the port was configured to make.
    func identify(address: GuestAddress,
                  name: String?,
                  operatingSystem: String?,
                  occupiedSlots: Set<Int>,
                  listenPort: UInt16? = nil,
                  machineUUID: UUID? = nil,
                  now: Date = Date()) -> Record {
        let print = Self.fingerprint(name: name, operatingSystem: operatingSystem)
        var slot = 0
        while occupiedSlots.contains(slot) { slot += 1 }

        /* The port is part of the anchor now, so the match is exact first.
           The fallback is the upgrade path and nothing else: a record
           written before profiles had ports carries no port at all, and
           re-matching it here — rather than letting the exact test miss and
           mint a second row — is what keeps a desk's machine ids, display
           names and rename history across the version that adds this. It
           adopts the port it arrived on, so it upgrades once and is exact
           from then on. */
        /* The port completes the anchor only where the address cannot.
           At a routable address a Mac that moves ports is the same Mac. */
        let anchored = !address.distinguishesMachines
        let exact = records.firstIndex { record in
            if let machineUUID { return record.machineUUID == machineUUID }
            return record.machineUUID == nil && record.address == address.text && record.fingerprint == print
                && record.slot == slot
                && (!anchored || record.listenPort == listenPort)
        }
        let legacy = (machineUUID == nil && exact == nil && anchored) ? records.firstIndex {
            $0.machineUUID == nil && $0.address == address.text && $0.fingerprint == print
                && $0.listenPort == nil && $0.slot == slot
        } : nil

        if let index = exact ?? legacy {
            if records[index].displayName == nil {
                records[index].displayName = nextDisplayName(
                    basedOn: name, excluding: index)
            }
            records[index].address = address.text
            records[index].fingerprint = print
            records[index].lastSeen = now
            records[index].lastName = name ?? Session.unnamedGuest
            if let listenPort { records[index].listenPort = listenPort }
            save()
            return records[index]
        }

        let displayName = nextDisplayName(basedOn: name)
        let record = Record(
            id: nextOrdinal(), address: address.text, fingerprint: print,
            slot: slot, autoAssigned: true, lastSeen: now,
            lastName: name ?? Session.unnamedGuest,
            displayName: displayName, listenPort: listenPort, machineUUID: machineUUID)
        records.append(record)
        save()
        return record
    }

    /// Only an explicit owner choice can replace a saved profile's binding.
    /// Retain the new dial's endpoint and UUID, and the saved machine's names.
    func restoreProfile(_ saved: Record, onto current: Record) -> Bool {
        guard current.machineUUID != nil, current.key != saved.key,
              let source = records.firstIndex(of: saved),
              let destination = records.firstIndex(of: current) else { return false }
        records[destination].id = saved.id
        records[destination].displayName = saved.displayName
        records[destination].autoAssigned = saved.autoAssigned
        records.remove(at: source)
        save()
        return true
    }

    /// Change the public selector without changing a persistent UUID.
    @discardableResult
    func rename(_ current: GuestID, to proposed: String)
        -> Result<GuestID, RenameFailure> {
        guard let wanted = GuestID.slugify(proposed) else {
            return .failure(.malformed)
        }
        guard let index = records.firstIndex(where: { $0.id == current })
        else { return .failure(.notFound) }
        if let clash = records.enumerated().first(where: {
            $0.offset != index && $0.element.id == wanted
        })?.element {
            return .failure(.taken(by: clash.lastName))
        }
        records[index].id = wanted
        records[index].autoAssigned = false
        save()
        return .success(wanted)
    }

    /// Changes only the human-facing title. Stable addressing remains on
    /// `GuestID`, so spaces and punctuation here never enter a session id.
    @discardableResult
    func renameDisplayName(_ key: Record.Key, to proposed: String)
        -> Result<String, DisplayNameFailure> {
        let wanted = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return .failure(.empty) }
        guard wanted.count <= 80 else { return .failure(.tooLong) }
        guard let index = records.firstIndex(where: { $0.key == key })
        else { return .failure(.notFound) }
        records[index].displayName = wanted
        save()
        return .success(wanted)
    }

    /// The record currently holding an id, if any.
    func record(for id: GuestID) -> Record? {
        records.first { $0.id == id }
    }

    /// **Gives one machine its own port.**
    ///
    /// The port is part of the record's key, so this moves the record to a
    /// new key — which is exactly what it means: the same Mac, expected
    /// somewhere else. The id, the display name and the rename history ride
    /// along, because they belong to the machine and not to the socket.
    ///
    /// Refuses a port another profile already claims. Two profiles on one
    /// port is not an error the listener could report — it binds once and
    /// serves both — it is a person believing they have separated two Macs
    /// when they have not, which is the failure this whole seam exists to
    /// remove. `nil` returns the machine to the host's default port.
    @discardableResult
    func setListenPort(_ key: Record.Key, to port: UInt16?)
        -> Result<UInt16?, PortFailure> {
        if let port, port == 0 { return .failure(.reserved) }
        guard let index = records.firstIndex(where: { $0.key == key })
        else { return .failure(.notFound) }
        guard records[index].listenPort != port else { return .success(port) }
        if let port, let clash = records.enumerated().first(where: {
            $0.offset != index && $0.element.listenPort == port
        })?.element {
            return .failure(.taken(by: clash.displayName ?? clash.lastName))
        }
        records[index].listenPort = port
        save()
        return .success(port)
    }

    /// **Every port this host must bind to serve the machines it remembers.**
    ///
    /// Derived rather than stored, and derived HERE rather than at the
    /// listener, because the book is the only thing that knows what a
    /// profile expects. `base` is the host's default and is always included:
    /// a machine with no port of its own dials it, and so does a Mac nobody
    /// has met yet — which is every Mac, once.
    func portsToBind(base: UInt16) -> [UInt16] {
        var ports = [base]
        for record in records {
            guard let port = record.listenPort, port != 0,
                  !ports.contains(port) else { continue }
            ports.append(port)
        }
        return ports
    }

    enum PortFailure: Error, Equatable {
        case notFound
        /// Port 0 asks the OS for an ephemeral port, which is meaningless
        /// as a profile's port: nothing could be told to dial it.
        case reserved
        /// Another profile already expects this port, named so the human
        /// can go and free it rather than guess.
        case taken(by: String)
    }

    /// Removes one remembered machine. A live socket is owned by the
    /// listener and must be closed there first; this only edits the book the
    /// host will consult if that machine appears again.
    @discardableResult
    func forget(_ key: Record.Key) -> Bool {
        guard let index = records.firstIndex(where: { $0.key == key })
        else { return false }
        records.remove(at: index)
        save()
        return true
    }

    /// Strips the version off a guest-asserted name.
    ///
    /// `hello.name` is the deployed binary's name and the version rides in
    /// it, so "NOW-68K 0.14" and "NOW-68K 0.15" are the same product on the
    /// same Mac. What is left is a PRODUCT fingerprint, not an identity —
    /// it is only ever used to notice that the thing at a remembered
    /// address is not the thing that used to be there.
    static func fingerprint(name: String?, operatingSystem: String?) -> String {
        let raw = (name ?? Session.unnamedGuest)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var words = raw.split(separator: " ").map(String.init)
        while let last = words.last, Self.looksLikeVersion(last) {
            words.removeLast()
        }
        let product = words.isEmpty ? raw : words.joined(separator: " ")
        return "\(product.lowercased())|"
            + "\(operatingSystem?.lowercased() ?? "")"
    }

    /// A trailing "0.14", "v1.2.3", "1400c" is not a version — the last is
    /// a model number and part of the name — so the test is digits and dots
    /// with at least one dot, optionally prefixed by `v`.
    private static func looksLikeVersion(_ word: String) -> Bool {
        var text = word
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        guard text.contains("."), !text.isEmpty else { return false }
        return text.allSatisfy { $0.isNumber || $0 == "." }
    }

    private func nextOrdinal() -> GuestID {
        while records.contains(where: {
            $0.id.slug == "guest-\(nextOrdinalNumber)"
        }) {
            nextOrdinalNumber += 1
        }
        let id = GuestID("guest-\(nextOrdinalNumber)")!
        nextOrdinalNumber += 1
        defaults?.set(nextOrdinalNumber, forKey: ordinalKey)
        return id
    }

    private static func ordinal(_ id: GuestID) -> Int? {
        guard id.slug.hasPrefix("guest-") else { return nil }
        return Int(id.slug.dropFirst("guest-".count))
    }

    private func nextDisplayName(basedOn proposed: String?,
                                 excluding excludedIndex: Int? = nil) -> String {
        let trimmed = proposed?.trimmingCharacters(
            in: .whitespacesAndNewlines) ?? ""
        let base = trimmed.isEmpty ? Session.unnamedGuest : trimmed
        let taken: Set<String> = Set(records.enumerated().compactMap {
            index, record in
            guard index != excludedIndex else { return nil }
            return (record.displayName ?? record.lastName).lowercased()
        })
        guard taken.contains(base.lowercased()) else { return base }
        var suffix = 2
        while taken.contains("\(base)-\(suffix)".lowercased()) {
            suffix += 1
        }
        return "\(base)-\(suffix)"
    }

    private func load() {
        guard let data = defaults?.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([Record].self, from: data)
        else { return }
        records = decoded
    }

    private func save() {
        guard let defaults,
              let data = try? JSONEncoder().encode(records) else { return }
        defaults.set(data, forKey: storageKey)
    }
}
