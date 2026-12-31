// SPDX-License-Identifier: GPL-3.0-only
import CryptoKit
import Foundation

struct Firmware: Equatable {
    /// D'où vient le paquet : la publication de son auteur (une pièce jointe GitHub, ou une adresse), sa page s'il faut le prendre à la main, ou un fichier de l'utilisateur.
    enum Origin: Equatable { case github(String, String), direct(URL), page, own }
    var id: String, name: String, author: String, kind: String, what: String, licence: String, version: String, date: String
    var sha: String, size: Int, origin: Origin, link: URL?, installs = 0
    var isOwn: Bool { origin == .own }
}

/// La liste du Hub, les paquets à bord, et les fichiers apportés par l'utilisateur.
/// Les règles du Hub (thefirmwarehub.com/kb/#catalog) : lire la liste au plus une fois par jour, dire qui on est,
/// prendre les paquets chez leurs auteurs, et n'installer que ce dont l'empreinte est la bonne.
final class Catalog {
    static let hub = URL(string: "https://thefirmwarehub.com/")!
    static let folder: URL = {
        if let p = ProcessInfo.processInfo.environment["RADE_SUPPORT"] { return URL(fileURLWithPath: p, isDirectory: true) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Rade", isDirectory: true)
    }()
    private static let offline = ProcessInfo.processInfo.environment["RADE_HORS_LIGNE"] == "1"
    private static let day = 24.0 * 3600, largest = 4 << 20

    private(set) var all: [Firmware] = [], own: [Firmware] = []
    private(set) var aboard: [String: Aboard] = [:]          // par identifiant
    private(set) var seen = Set<String>(), refused: [String: String] = [:]
    private(set) var busy = Set<String>(), reading = false, updated = ""
    var onChange: (() -> Void)?

    struct Aboard: Codable, Equatable { var version: String, sha: String, name: String, author: String? }

    private var list: URL { Catalog.folder.appendingPathComponent("catalogue.json") }
    private var log: URL { Catalog.folder.appendingPathComponent("a-bord.json") }
    private var hold: URL { Catalog.folder.appendingPathComponent("firmwares", isDirectory: true) }
    func file(_ sha: String) -> URL { hold.appendingPathComponent(sha + ".fwsc") }

    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpAdditionalHeaders = ["User-Agent": "Rade/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0") (application macOS pour le FM-1)"]
        c.timeoutIntervalForRequest = 30
        return URLSession(configuration: c)
    }()

    init() {
        if let d = Catalog.resource("essais"), let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
            seen = Set(j["vus"] as? [String] ?? []); refused = j["refus"] as? [String: String] ?? [:]
        }
        let kept = (try? Data(contentsOf: list)).flatMap(Catalog.parse), bundled = Catalog.resource("catalogue").flatMap(Catalog.parse)
        if let c = [kept, bundled].compactMap({ $0 }).max(by: { $0.updated < $1.updated }) { all = c.all; updated = c.updated }
        if let d = try? Data(contentsOf: log), let a = try? JSONDecoder().decode([String: Aboard].self, from: d) {
            aboard = a.filter { FileManager.default.fileExists(atPath: file($0.value.sha).path) }
        }
        listOwn()
    }
    static func resource(_ n: String) -> Data? {
        if let u = Bundle.main.url(forResource: n, withExtension: "json") { return try? Data(contentsOf: u) }
        return try? Data(contentsOf: URL(fileURLWithPath: "ressources/\(n).json"))      // essais, hors de l'app
    }

    static func parse(_ d: Data) -> (all: [Firmware], updated: String)? {
        guard let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let l = j["firmwares"] as? [[String: Any]], l.count > 20 else { return nil }
        func web(_ s: Any?) -> URL? { (s as? String).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" && $0.host != nil ? $0 : nil } }
        var out: [Firmware] = l.compactMap { f in
            guard let id = f["id"] as? String, let name = f["name"] as? String, let sha = f["sha256"] as? String, sha.count == 64, sha.allSatisfy(\.isHexDigit) else { return nil }
            let release = web(f["release"]), pkg = f["pkg"] as? String ?? ""
            var from = Firmware.Origin.page
            if let u = web(pkg), u.host != hub.host { from = .direct(u) } else if let r = release, r.host == "github.com", r.pathComponents.count > 3,
                let a = (f["asset"] as? String)?.split(separator: " ").first, a.allSatisfy(\.isNumber) { from = .github(r.pathComponents[1] + "/" + r.pathComponents[2], String(a)) }
            let kind = f["kind"] as? String ?? (f["kind"] as? [String])?.first ?? "other"
            return Firmware(id: id, name: name, author: f["author"] as? String ?? "", kind: kind, what: f["what"] as? String ?? "", licence: f["lic"] as? String ?? "voir le dépôt",
                            version: f["version"] as? String ?? "", date: f["date"] as? String ?? "", sha: sha.lowercased(), size: f["size"] as? Int ?? 0, origin: from,
                            link: web(f["source"]) ?? release ?? web(f["site"]), installs: f["installs"] as? Int ?? 0)
        }
        // le firmware d'usine V15, que M-VAVE publie dans son propre dépôt
        if let s = j["stock"] as? [String: Any], let sha = s["sha256"] as? String, let src = s["source"] as? String,
           let raw = web(src.replacingOccurrences(of: "https://github.com/", with: "https://raw.githubusercontent.com/").replacingOccurrences(of: "/blob/", with: "/")) {
            out.append(Firmware(id: "mvave-v15", name: "FM-1 d'usine", author: "M-VAVE", kind: "synth", what: "Le firmware livré avec le FM-1 : un synthé FM à six opérateurs, dans l'esprit du DX7. Il démarre avec une petite banque de l'émulateur : les sons d'usine ne sont pas dans le paquet.",
                                licence: "Apache-2.0", version: "V15", date: "", sha: sha.lowercased(), size: s["size"] as? Int ?? 0, origin: .direct(raw), link: web(src), installs: .max))
        }
        return (out, j["updated"] as? String ?? "")
    }

    // MARK: la liste

    private var lastRead: Date { UserDefaults.standard.object(forKey: "hub.lu") as? Date ?? .distantPast }
    var canRefresh: Bool { !reading && !Catalog.offline && Date().timeIntervalSince(lastRead) > Catalog.day }
    func refresh(_ done: ((String?) -> Void)? = nil) {
        guard canRefresh else { return }
        reading = true
        UserDefaults.standard.set(Date(), forKey: "hub.lu")
        session.dataTask(with: Catalog.hub.appendingPathComponent("catalog.json")) { [weak self] d, r, e in
            let c = d.flatMap { (r as? HTTPURLResponse)?.statusCode == 200 && $0.count < 32 << 20 ? Catalog.parse($0) : nil }
            DispatchQueue.main.async {
                guard let self else { return }
                self.reading = false
                if let c, let d {
                    self.all = c.all; self.updated = c.updated
                    try? FileManager.default.createDirectory(at: Catalog.folder, withIntermediateDirectories: true)
                    try? d.write(to: self.list, options: .atomic)
                }
                done?(c == nil ? e?.localizedDescription ?? "la liste du Hub est illisible" : nil)
                self.onChange?()
            }
        }.resume()
        onChange?()
    }

    // MARK: les paquets

    struct Trouble: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }
    static func hash(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

    /// Le paquet à bord, s'il est intact.
    func package(_ f: Firmware) -> Data? {
        if f.isOwn { return try? Data(contentsOf: ownFolder.appendingPathComponent(f.id)) }
        guard let a = aboard[f.id], let d = try? Data(contentsOf: file(a.sha)), Catalog.hash(d) == a.sha else { return nil }
        return d
    }
    func isStale(_ f: Firmware) -> Bool { aboard[f.id].map { $0.sha != f.sha } ?? false }

    func fetch(_ f: Firmware, _ done: @escaping (Result<Data, Error>) -> Void) {
        guard !busy.contains(f.id) else { return }
        var q: URLRequest
        switch f.origin {
        case .github(let repo, let asset):
            q = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/assets/\(asset)")!)
            q.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        case .direct(let u): q = URLRequest(url: u)
        default: return done(.failure(Trouble("ce paquet se prend sur la page de son auteur")))
        }
        if Catalog.offline { return done(.failure(Trouble("hors ligne"))) }
        busy.insert(f.id); onChange?()
        session.dataTask(with: q) { [weak self] d, r, e in
            let code = (r as? HTTPURLResponse)?.statusCode ?? 0
            var out: Result<Data, Error>
            if let e { out = .failure(e) } else if code == 403 || code == 429 { out = .failure(Trouble("GitHub limite les téléchargements : réessaie dans une heure")) } else if code == 404 { out = .failure(Trouble("son auteur a retiré cette version")) } else if let d, code == 200, d.count <= Catalog.largest {
                out = Catalog.hash(d) == f.sha ? .success(d) : .failure(Trouble("le fichier de l'auteur n'est plus celui que le Hub a vérifié"))
            } else { out = .failure(Trouble("réponse inattendue (\(code))")) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy.remove(f.id)
                if case .success(let d) = out { do { try self.stow(f, d) } catch { out = .failure(error) } }
                self.onChange?()
                done(out)
            }
        }.resume()
    }
    private func stow(_ f: Firmware, _ d: Data) throws {
        try FileManager.default.createDirectory(at: hold, withIntermediateDirectories: true)
        try d.write(to: file(f.sha), options: .atomic)
        let old = aboard[f.id]
        aboard[f.id] = Aboard(version: f.version, sha: f.sha, name: f.name, author: f.author)
        try JSONEncoder().encode(aboard).write(to: log, options: .atomic)
        if let o = old, o.sha != f.sha { try? FileManager.default.removeItem(at: file(o.sha)) }     // sa mémoire, elle, reste
    }
    func unload(_ f: Firmware) {
        if f.isOwn { try? FileManager.default.trashItem(at: ownFolder.appendingPathComponent(f.id), resultingItemURL: nil); listOwn() } else if let a = aboard.removeValue(forKey: f.id) {
            try? JSONEncoder().encode(aboard).write(to: log, options: .atomic)
            try? FileManager.default.removeItem(at: file(a.sha))
        }
        onChange?()
    }

    // MARK: les fichiers de l'utilisateur

    private var ownFolder: URL { Catalog.folder.appendingPathComponent("a-moi", isDirectory: true) }
    private func listOwn() {
        let l = (try? FileManager.default.contentsOfDirectory(at: ownFolder, includingPropertiesForKeys: [.fileSizeKey], options: .skipsHiddenFiles)) ?? []
        own = l.filter { $0.pathExtension.lowercased() == "fwsc" }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }.map { u in
            Firmware(id: u.lastPathComponent, name: u.deletingPathExtension().lastPathComponent, author: "fichier à toi", kind: "own", what: "Un paquet que tu as apporté.", licence: "", version: "", date: "",
                     sha: "", size: (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0, origin: .own, link: nil)
        }
    }
    /// Copie le fichier à bord. S'il est au catalogue, c'est lui qu'on prend.
    func bring(_ u: URL) throws -> Firmware {
        guard u.pathExtension.lowercased() == "fwsc" else { throw Trouble("ce n'est pas un fichier .fwsc") }
        let d = try Data(contentsOf: u)
        guard d.count > 4096, d.count <= Catalog.largest else { throw Trouble("ce fichier n'a pas la taille d'un firmware") }
        let h = Catalog.hash(d)
        if let f = all.first(where: { $0.sha == h }) { try stow(f, d); onChange?(); return f }
        try FileManager.default.createDirectory(at: ownFolder, withIntermediateDirectories: true)
        var n = u.lastPathComponent, k = 2
        while let old = try? Data(contentsOf: ownFolder.appendingPathComponent(n)), old != d { n = u.deletingPathExtension().lastPathComponent + " \(k).fwsc"; k += 1 }
        try d.write(to: ownFolder.appendingPathComponent(n), options: .atomic)
        listOwn(); onChange?()
        return own.first { $0.id == n }!
    }
    func find(_ id: String) -> Firmware? { own.first { $0.id == id } ?? all.first { $0.id == id } }
}
