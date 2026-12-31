// SPDX-License-Identifier: GPL-3.0-only
import CRade
import CoreMIDI
import Foundation

/// L'entrée MIDI. Les messages partent tels quels vers la prise MIDI IN de la machine, avec leur heure d'arrivée.
/// Un port virtuel « Rade » est toujours ouvert : les autres apps (Logic, Arpège…) peuvent y envoyer.
final class MIDI {
    struct Source: Equatable { let ref: MIDIEndpointRef, id: Int32, name: String }
    enum Choice: Equatable { case all, none, one(Int32, String) }

    private var client = MIDIClientRef(), port = MIDIPortRef(), inlet = MIDIEndpointRef()
    private var connected: [Source] = []
    private(set) var problem: String?

    var choice: Choice = MIDI.stored() { didSet { MIDI.store(choice); connect() } }

    // Une seule horloge à la fois : la première qui bat garde la main tant qu'elle ne se tait pas une seconde.
    private let clockLock = NSLock()
    private var clockOwner = 0, clockSeen: UInt64 = 0
    private static let second: UInt64 = {
        var t = mach_timebase_info(); mach_timebase_info(&t)
        return 1_000_000_000 * UInt64(t.denom) / UInt64(t.numer)
    }()

    func start() {
        let e = MIDIClientCreateWithBlock("Rade" as CFString, &client) { [weak self] n in
            if n.pointee.messageID == .msgSetupChanged { DispatchQueue.main.async { self?.connect() } }
        }
        guard e == noErr else { problem = "MIDI INDISPONIBLE"; return }
        MIDIInputPortCreateWithProtocol(client, "Entrée" as CFString, ._1_0, &port) { [weak self] list, from in
            self?.receive(list, Int(bitPattern: from))
        }
        MIDIDestinationCreateWithProtocol(client, "Rade" as CFString, ._1_0, &inlet) { [weak self] list, _ in self?.receive(list, -1) }
        MIDIObjectSetIntegerProperty(inlet, kMIDIPropertyUniqueID, 0x52414445)       // toujours les mêmes : Logic les reconnaît d'une fois sur l'autre
        connect()
    }
    func stop() {
        guard client != 0 else { return }
        MIDIClientDispose(client); client = 0
    }

    // MARK: réception

    static func sources() -> [Source] { list(MIDIGetNumberOfSources(), MIDIGetSource) }
    /// Sans nos propres ports : la machine se répondrait à elle-même.
    private static func list(_ n: Int, _ at: (Int) -> MIDIEndpointRef) -> [Source] {
        (0..<n).map { i in
            let e = at(i)
            var s: Unmanaged<CFString>?, id: Int32 = 0
            MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &s)
            MIDIObjectGetIntegerProperty(e, kMIDIPropertyUniqueID, &id)
            return Source(ref: e, id: id, name: (s?.takeRetainedValue() as String?) ?? "Sans nom")
        }.filter { $0.name != "Rade" }
    }
    private func connect() {
        guard port != 0 else { return }
        let want = MIDI.sources().filter { s in
            switch choice { case .all: return true; case .none: return false; case .one(let id, _): return s.id == id }
        }
        for s in connected where !want.contains(s) { MIDIPortDisconnectSource(port, s.ref) }
        for s in want where !connected.contains(s) { MIDIPortConnectSource(port, s.ref, UnsafeMutableRawPointer(bitPattern: Int(s.ref))) }
        connected = want
    }

    var label: String {
        if let p = problem { return p }
        switch choice {
        case .all: return "Toutes"
        case .none: return "Aucune"
        case .one(_, let n): return connected.isEmpty ? n + " (débranchée)" : n
        }
    }

    private static func stored(_ key: String = "midi", else other: Choice = .all) -> Choice {
        let d = UserDefaults.standard
        if let n = d.string(forKey: key + ".nom") { return .one(Int32(truncatingIfNeeded: d.integer(forKey: key + ".id")), n) }
        return d.bool(forKey: key + ".aucune") ? .none : other
    }
    private static func store(_ c: Choice, _ key: String = "midi") {
        let d = UserDefaults.standard
        d.removeObject(forKey: key + ".nom"); d.removeObject(forKey: key + ".id"); d.set(c == .none, forKey: key + ".aucune")
        if case .one(let id, let n) = c { d.set(n, forKey: key + ".nom"); d.set(Int(id), forKey: key + ".id") }
    }

    // MARK: réception (fil CoreMIDI)

    private func receive(_ list: UnsafePointer<MIDIEventList>, _ from: Int) {
        for p in list.unsafeSequence() {
            let time = p.pointee.timeStamp == 0 ? mach_absolute_time() : p.pointee.timeStamp, n = Int(p.pointee.wordCount)
            withUnsafeBytes(of: p.pointee.words) { raw in
                let words = raw.bindMemory(to: UInt32.self)
                var i = 0
                while i < min(n, words.count) {
                    let w = words[i], kind = w >> 28, status = (w >> 16) & 0xFF, d1 = (w >> 8) & 0x7F, d2 = w & 0x7F
                    if kind == 1, [0xF8, 0xFA, 0xFB, 0xFC].contains(status), ownsClock(from, time) {
                        rd_midi(0xF | status << 8, time)
                    } else if kind == 2 {
                        rd_midi(status >> 4 | status << 8 | d1 << 16 | d2 << 24, time)
                    }
                    i += kind < 3 ? 1 : kind < 5 ? 2 : 4        // la longueur d'un message dépend de son type
                }
            }
        }
    }
    private func ownsClock(_ from: Int, _ t: UInt64) -> Bool {
        clockLock.lock(); defer { clockLock.unlock() }
        if from != clockOwner, clockSeen != 0, t < clockSeen + MIDI.second { return false }
        clockOwner = from
        clockSeen = t
        return true
    }
}
