// SPDX-License-Identifier: GPL-3.0-only
import CRade
import Foundation

/// Ce que chaque firmware écrit dans sa flash (presets, projets, réglages), un fichier par paquet exact.
/// Le format est celui de fm1-emu : l'adresse du secteur sur 4 octets, puis ses 4096 octets.
final class Memory {
    static let folder = Catalog.folder.appendingPathComponent("memoires", isDirectory: true)
    private(set) var problem: String?
    private var buffer = [UInt8](repeating: 0, count: Int(RD_FLASH_MAX))
    private var keys: [UInt32: String] = [:], pending: [String: Data] = [:]
    private(set) var current: UInt32 = 0

    static func file(_ sha: String) -> URL { folder.appendingPathComponent(sha + ".flash") }

    /// Allume la machine avec ce paquet et la mémoire qu'il avait laissée.
    @discardableResult func boot(_ package: Data) -> UInt32 {
        rd_sync(); flush()                              // l'ancienne d'abord
        let sha = Catalog.hash(package), u = Memory.file(sha)
        var saved = pending[sha] ?? (try? Data(contentsOf: u)) ?? Data()
        if saved.count % 4100 != 0 || saved.count > Int(RD_FLASH_MAX) {       // jamais écrasé : mis de côté
            try? FileManager.default.moveItem(at: u, to: Memory.folder.appendingPathComponent(sha + "-illisible-\(Int(Date().timeIntervalSince1970)).flash"))
            saved = Data()
        }
        current = package.withUnsafeBytes { p in saved.withUnsafeBytes { s in
            rd_load(p.bindMemory(to: UInt8.self).baseAddress, UInt32(package.count), s.bindMemory(to: UInt8.self).baseAddress, UInt32(saved.count))
        } }
        keys[current] = sha
        return current
    }
    /// Écrit ce qui a changé. Un échec est gardé et retenté au passage suivant.
    @discardableResult func flush() -> Bool {
        var load: UInt32 = 0
        while true {
            let n = Int(rd_take_flash(&buffer, &load))
            if n == 0 { break }
            if let k = keys[load] { pending[k] = Data(buffer[0..<n]) }
        }
        guard !pending.isEmpty else { return true }
        do {
            try FileManager.default.createDirectory(at: Memory.folder, withIntermediateDirectories: true)
            for (k, d) in pending { try d.write(to: Memory.file(k), options: .atomic); pending[k] = nil }
            problem = nil
        } catch { problem = "ÉCRITURE IMPOSSIBLE : " + error.localizedDescription }
        return pending.isEmpty
    }
    static func forget(_ sha: String) throws {
        let u = file(sha)
        if FileManager.default.fileExists(atPath: u.path) { try FileManager.default.trashItem(at: u, resultingItemURL: nil) }
    }
    /// La mémoire du paquet qu'on va rallumer part à la corbeille : la prochaine flash relevée ne doit pas la recréer.
    func drop(_ sha: String) throws { rd_sync(); flush(); keys = keys.filter { $0.value != sha }; pending[sha] = nil; try Memory.forget(sha) }
}
