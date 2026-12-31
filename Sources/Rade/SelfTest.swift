// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import AVFoundation
import CRade

/// Vérifie l'app sans fenêtre ni son : une fausse carte son tire la musique à l'heure du Mac, comme la vraie.
///   --selftest DOSSIER        le pont, la mémoire, les prises, le MIDI, sur les .fwsc du dossier
///   --essai PAQUET SECONDES   un firmware : son, écran, vitesse
///   --selftest-hub ID…        le téléchargement chez l'auteur, pour de vrai
///   --image SORTIE PAQUET     la fenêtre dans une image
enum SelfTest {
    private static var fails: Int32 = 0
    private static func check(_ what: String, _ ok: Bool) { print(ok ? "ok   " : "RATÉ ", what); fflush(stdout); if !ok { fails += 1 } }
    private static func verdict() -> Int32 { print(fails == 0 ? "tout est bon" : "\(fails) échec(s)"); return fails == 0 ? 0 : 1 }
    private static func box() -> URL {
        let b = FileManager.default.temporaryDirectory.appendingPathComponent("rade-" + UUID().uuidString, isDirectory: true)
        setenv("RADE_SUPPORT", b.path, 1); setenv("RADE_MUTE", "1", 1)
        guard Recorder.folder.path.hasPrefix(b.path), Memory.folder.path.hasPrefix(b.path) else { print("dossier d'essai refusé"); exit(1) }
        return b
    }
    /// La fausse carte son : un bloc de 256 à l'heure, et tout ce qui est sorti.
    final class Card {
        private let lock = NSLock()
        private var kept: [Float] = []
        init() {
            let t = Thread {
                var tb = mach_timebase_info(); mach_timebase_info(&tb)
                let tick = 1e9 / 44_100 * Double(tb.denom) / Double(tb.numer), zero = mach_absolute_time()
                var l = [Float](repeating: 0, count: 256), r = l, n = 0.0
                while true {
                    n += 256
                    let at = zero + UInt64(n * tick)
                    mach_wait_until(at)
                    rd_render(&l, &r, 256, at)
                    self.lock.lock(); for i in 0..<256 { self.kept.append(l[i]); self.kept.append(r[i]) }; self.lock.unlock()
                }
            }
            t.qualityOfService = .userInteractive; t.start()
        }
        func take() -> [Float] { lock.lock(); defer { kept = []; lock.unlock() }; return kept }
        func play(_ s: Double) -> [Float] { _ = take(); wait(s); return take() }
    }
    static func wait(_ s: Double) { RunLoop.main.run(until: Date(timeIntervalSinceNow: s)) }
    static func peak(_ a: [Float]) -> Float { a.map(abs).max() ?? 0 }
    static func screen() -> [UInt16] { var s = [UInt16](repeating: 0, count: Int(RD_LCD * RD_LCD)); rd_screen(&s); return s }
    static func message() -> String { var b = [CChar](repeating: 0, count: 300); rd_message(&b, 300); return String(cString: b) }
    static func tap(_ b: UInt32) { rd_button(b, true); wait(0.06); rd_button(b, false); wait(0.25) }
    static func until(_ s: Double, _ f: () -> Bool) -> Bool { let end = Date(timeIntervalSinceNow: s); while Date() < end { if f() { return true }; wait(0.05) }; return f() }

    static func run(_ folder: String) -> Int32 {
        let b = box(); defer { try? FileManager.default.removeItem(at: b) }
        let dir = URL(fileURLWithPath: folder)
        func pkg(_ s: String) -> URL { dir.appendingPathComponent(((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).first { $0.hasPrefix(s) } ?? s) }
        guard let hor = try? Data(contentsOf: pkg("hortator")), let v15 = try? Data(contentsOf: pkg("FM-1_015")) else { print("il faut hortator et FM-1_015 dans \(folder)"); return 1 }
        rd_start()
        let card = Card(), memory = Memory()

        // le catalogue
        let c = Catalog()
        check("catalogue : \(c.all.count) firmwares, \(c.all.filter { $0.origin == .page }.count) à prendre à la main", c.all.count > 600 && c.all.filter { $0.origin == .page }.count < 40)
        check("chacun a un auteur et une page", c.all.allSatisfy { !$0.author.isEmpty && $0.link != nil })
        check("identifiants uniques", Set(c.all.map(\.id)).count == c.all.count)
        let known = try? c.bring(pkg("hortator"))
        check("un .fwsc déjà au catalogue est reconnu : \(known?.name ?? "?")", known?.id == "hortator" && c.package(known!) == hor)
        let odd = b.appendingPathComponent("à moi.fwsc"); try? (hor + Data([0])).write(to: odd)
        let mine = try? c.bring(odd)
        check("un fichier inconnu est rangé à part", mine?.isOwn == true && c.own.count == 1 && c.package(mine!)?.count == hor.count + 1)
        check("un fichier qui n'est pas un .fwsc est refusé", (try? c.bring(URL(fileURLWithPath: "/etc/hosts"))) == nil)
        check("au redémarrage, tout est encore à bord", { let d = Catalog(); return d.aboard == c.aboard && d.own.count == 1 && !d.aboard.isEmpty }())
        try? Data("faux".utf8).write(to: c.file(known!.sha))
        check("un paquet abîmé sur le disque n'est pas lancé", c.package(known!) == nil)

        // la machine
        memory.boot(hor)
        check("Hortator démarre", until(8) { rd_state().phase == RP_RUN && Set(screen()).count > 1 })
        wait(1); let calm = screen()
        rd_key(7, true); rd_key(7, false); wait(0.4)
        let step = screen()
        check("une touche très brève pose un pas, et s'allume", step != calm && rd_state().lights[21] > 100)
        tap(UInt32(RB_PLAY))
        check("PLAY : le pas sonne", peak(card.play(2.2)) > 0.02)
        tap(UInt32(RB_PLAY)); rd_key(7, true); rd_key(7, false); wait(0.4)
        check("reposée, la touche s'éteint", rd_state().lights[21] < 60)
        tap(UInt32(RB_EDIT)); let edit = screen()
        check("EDIT change l'écran", edit != calm && edit != step)
        rd_encoder(UInt32(RE_K1), 6); wait(0.4)
        check("KNOB 1 change l'écran", screen() != edit)
        rd_master(0); wait(0.5); tap(UInt32(RB_PLAY)); let quiet = peak(card.play(2)); tap(UInt32(RB_PLAY)); rd_master(800); wait(0.5)
        check("MASTER à zéro : silence (\(quiet))", quiet < 0.002)
        let s = rd_state()
        check(String(format: "vitesse ×%.1f, réserve %d échantillons, %d trou(s)", s.speed, s.delay, s.dropouts), s.speed > 2 && s.dropouts == 0)

        // MIDI : des notes régulières doivent tomber régulièrement
        var tb = mach_timebase_info(); mach_timebase_info(&tb)
        let ms = 1e6 * Double(tb.denom) / Double(tb.numer)
        func send(_ st: UInt32, _ a: UInt32, _ v: UInt32) { rd_midi(st >> 4 | st << 8 | a << 16 | v << 24, mach_absolute_time()) }
        // le canal qui sonne dépend du firmware : on les essaie
        var ch: UInt32?
        for k in 0..<16 as Range<UInt32> where ch == nil { for n in [36, 60] as [UInt32] where ch == nil {
            _ = card.take(); send(0x90 + k, n, 110); let p = peak(card.play(0.25)); send(0x80 + k, n, 0); if p > 0.02 { ch = k << 8 | n } } }
        check("une note MIDI sonne (canal \(ch.map { Int($0 >> 8) + 1 } ?? 0))", ch != nil)
        if let ch {
            check("la réserve de départ a fondu", until(20) { rd_state().delay == 640 || rd_state().dropouts > 0 })
            wait(2); _ = card.take()
            let zero = mach_absolute_time() + UInt64(20 * ms)
            for i in 0..<12 {
                let at = zero + UInt64(Double(i) * 250 * ms)
                mach_wait_until(at); rd_midi(9 | (0x90 + ch >> 8) << 8 | (ch & 255) << 16 | 110 << 24, at)
                mach_wait_until(at + UInt64(60 * ms)); rd_midi(8 | (0x80 + ch >> 8) << 8 | (ch & 255) << 16, at + UInt64(60 * ms))
            }
            wait(0.3)
            let a = card.take(); var hits: [Int] = [], i = 0, floor: Float = 0
            // une attaque : le niveau d'une milliseconde double celui des dix d'avant
            let e = stride(from: 0, to: a.count - 88, by: 88).map { k in peak(Array(a[k..<k + 88])) }
            i = 12
            while i < e.count { floor = e[(i - 10)..<i].max()!; if e[i] > 0.01, e[i] > 1.8 * floor { hits.append(i); i += 150 } else { i += 1 } }
            let d = zip(hits, hits.dropFirst()).map { $1 - $0 }
            print("      (écarts entre attaques, en ms : \(d) ; \(rd_state().dropouts) trou(s), réserve \(rd_state().delay))")
            // Hortator lit le MIDI au début de ses blocs de 256 échantillons, 5,8 ms : on ne peut pas faire mieux que lui
            let off = hits.enumerated().map { $1 - hits[0] - $0 * 250 }
            check("12 notes à 250 ms, à un bloc du firmware près (de \(off.min() ?? 0) à \(off.max() ?? 0) ms)", hits.count == 12 && off.max()! - off.min()! <= 9)
        }
        check("les messages reçus sont comptés", rd_state().midi_seen > 20)

        // les prises
        let r = Recorder(); r.title = "Hortator"
        var got: [URL] = []; r.onTake = { got.append($0) }
        _ = until(5) { peak(card.play(0.3)) < 0.0001 }
        _ = card.take(); r.start(); wait(0.7)
        check("armé, sans son : il attend", r.state.phase == .waiting)
        for k in [2, 9, 5, 12] as [UInt32] { rd_key(k, true); wait(0.4); rd_key(k, false) }
        check("la prise est partie", r.state.phase == .running)
        r.stop(); wait(0.6)
        let truth = card.take()
        let d: Data = got.first.flatMap { try? Data(contentsOf: $0) } ?? Data()
        let w = samples(d), name = got.first?.lastPathComponent ?? "?"
        check("identique à la sortie, échantillon par échantillon (\(w.count / 2)) : \(name)", w.count > 60_000 && contains(truth, w))

        // changer de bateau, et retrouver sa mémoire
        memory.boot(v15)
        check("le V15 d'usine démarre à la place", until(15) { rd_state().phase == RP_RUN && rd_state().load == memory.current && Set(screen()).count > 1 })
        wait(4); rd_key(7, true); let v = peak(card.play(1)); rd_key(7, false)
        check("il sonne (\(v)), vitesse ×\(rd_state().speed)", v > 0.005)
        memory.flush()
        let shaH = Catalog.hash(hor), shaV = Catalog.hash(v15)
        // on écrit à la main une mémoire reconnaissable pour Hortator, puis on le rallume : elle doit revenir telle quelle
        let kept = (try? Data(contentsOf: Memory.file(shaH))) ?? Data()
        print("      (mémoire d'Hortator : \(kept.count / 4100) secteurs, du V15 : \(((try? Data(contentsOf: Memory.file(shaV)))?.count ?? 0) / 4100))")
        memory.boot(hor); _ = until(8) { rd_state().phase == RP_RUN }; wait(1)
        let blank = screen()
        rd_key(4, true); rd_key(4, false); wait(0.4)
        let step2 = screen()
        tap(UInt32(RB_SAVE)); for _ in 0..<2 { wait(0.5); rd_encoder(UInt32(RE_K4), 1) }; wait(3)     // la page PROJECTS : deux crans de KNOB 4 enregistrent dans A
        memory.boot(v15); wait(0.5); memory.flush()
        let after = (try? Data(contentsOf: Memory.file(shaH))) ?? Data()
        check("Hortator enregistre son projet (\(after.count / 4100) secteurs)", after.count >= 4100 && after != kept)
        memory.boot(hor); _ = until(8) { rd_state().phase == RP_RUN }; wait(2)
        check("rallumé après un autre firmware, son projet est revenu", step2 != blank && screen() == step2)
        rd_sync(); memory.flush()
        check("et sa mémoire est intacte, à part de celle du V15", (try? Data(contentsOf: Memory.file(shaH))) == after && FileManager.default.fileExists(atPath: Memory.file(shaV).path))
        try? memory.drop(shaH); wait(0.7); memory.flush()
        check("effacée, elle ne revient pas toute seule", !FileManager.default.fileExists(atPath: Memory.file(shaH).path))
        try? Data("abîmé".utf8).write(to: Memory.file(shaH))
        memory.boot(hor)
        check("une mémoire illisible est mise de côté, et la machine démarre", until(8) { rd_state().phase == RP_RUN } && ((try? FileManager.default.contentsOfDirectory(atPath: Memory.folder.path)) ?? []).contains { $0.contains("illisible") })

        // ce qui ne doit pas emporter l'app
        for (what, bad) in [("du bruit", Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 7919 >> 3) })), ("un paquet coupé", hor.prefix(hor.count / 2)), ("un paquet vide", Data())] {
            memory.boot(bad)
            check("\(what) : elle s'arrête en le disant (\(until(6) { rd_state().phase == RP_HALT } ? message() : "non"))", rd_state().phase == RP_HALT && !message().isEmpty)
        }
        var hurt = hor; for i in stride(from: 60_000, to: hurt.count, by: 997) { hurt[i] ^= 0x5A }
        memory.boot(hurt); wait(3); print("      (un paquet troué : état \(rd_state().phase), \(message()))")
        memory.boot(hor)
        check("après tout ça, un bon paquet repart", until(8) { rd_state().phase == RP_RUN } && { wait(1); rd_key(7, true); rd_key(7, false); wait(0.3); tap(UInt32(RB_PLAY)); return peak(card.play(2.2)) > 0.02 }())

        // la façade
        let fixed = Panel.boxes.map { $0.1 } + [Panel.slot, Panel.input, Panel.output, Panel.vu, Panel.bezel]
        check("rien ne se chevauche sur la façade", fixed.indices.allSatisfy { a in fixed.indices.allSatisfy { a == $0 || !fixed[a].intersects(fixed[$0]) } })
        check("tout tient dans la façade", fixed.allSatisfy { CGRect(origin: .zero, size: Panel.size).contains($0) })
        let q = QuayView(c)
        q.search.stringValue = "felucca"; q.reload()
        check("chercher « felucca » : \(q.shown.count) réponses", !q.shown.isEmpty && q.shown.count < 60 && q.shown.contains { $0.id == "felucca" })
        q.search.stringValue = ""; q.show(.drums); check("DRUMS : \(q.shown.count)", !q.shown.isEmpty && q.shown.allSatisfy { $0.kind == "drums" })
        q.show(.aboard); check("À BORD : \(q.shown.count)", q.shown.count == 2)
        return verdict()
    }
    /// Les échantillons d'un WAV 24 bits.
    private static func samples(_ d: Data) -> [Float] {
        var out: [Float] = [], i = 44
        while i + 2 < d.count {
            let v = UInt32(d[i]) << 8 | UInt32(d[i + 1]) << 16 | UInt32(d[i + 2]) << 24
            out.append(Float(Int32(bitPattern: v) >> 8) / 8_388_608)
            i += 3
        }
        return out
    }
    /// `part` se trouve-t-il quelque part dans `all`, à l'identique ?
    private static func contains(_ all: [Float], _ part: [Float]) -> Bool {
        var o = 0
        while o + part.count <= all.count {
            var k = 0
            while k < part.count, all[o + k] == part[k] { k += 1 }
            if k == part.count { return true }
            o += 2
        }
        return false
    }

    static func trial(_ path: String, _ seconds: Double) -> Int32 {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return 1 }
        rd_start()
        let card = Card()
        d.withUnsafeBytes { p in _ = rd_load(p.bindMemory(to: UInt8.self).baseAddress, UInt32(d.count), nil, 0) }
        wait(min(5, seconds / 2)); _ = card.take()
        var slow: Float = 99, p: Float = 0
        tap(UInt32(RB_PLAY))
        for i in 0..<Int(seconds) {
            for k in [5, 9, 12] as [UInt32] { rd_key(k + UInt32(i % 3), true) }
            p = max(p, peak(card.play(0.6)))
            for k in [5, 9, 12] as [UInt32] { rd_key(k + UInt32(i % 3), false) }
            p = max(p, peak(card.play(0.4)))
            if rd_state().speed > 0 { slow = min(slow, rd_state().speed) }
        }
        let s = rd_state()
        print(String(format: "%@ : état %d, son %.3f, vitesse au pire ×%.1f, %d trou(s), réserve %d, %d couleurs%@", (path as NSString).lastPathComponent, s.phase, p, slow, s.dropouts, s.delay, Set(screen()).count, s.phase == 3 ? " — " + message() : ""))
        return 0
    }

    static func hub(_ ids: [String]) -> Int32 {
        let b = box(); defer { try? FileManager.default.removeItem(at: b) }
        let c = Catalog()
        for id in ids {
            guard let f = c.find(id) else { check("\(id) est au catalogue", false); continue }
            var r: Result<Data, Error>?
            c.fetch(f) { r = $0 }
            _ = until(60) { r != nil }
            switch r {
            case .success(let d): check("\(f.name) : \(d.count) octets, empreinte bonne, rangé", c.package(f) == d)
                if let out = ProcessInfo.processInfo.environment["RADE_GARDER"] { try? d.write(to: URL(fileURLWithPath: out).appendingPathComponent(id + ".fwsc")) }
            case .failure(let e): check("\(f.name) : \(e.localizedDescription)", false)
            case nil: check("\(f.name) : pas de réponse", false)
            }
        }
        return verdict()
    }

    /// La fenêtre dans une image, sans l'ouvrir.
    static func snapshot(_ out: String, _ path: String) -> Int32 {
        let b = box(); defer { try? FileManager.default.removeItem(at: b) }
        rd_start()
        let card = Card(), c = Catalog(), memory = Memory(), desk = Desk(c), w = NSWindow(contentRect: desk.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = desk
        guard let f = try? c.bring(URL(fileURLWithPath: path)), let d = c.package(f) else { return 1 }
        desk.quay.reload(); desk.quay.playing = f; desk.machine.cargo = (f.name, f.author); desk.machine.output = "Haut-parleurs du Mac"; desk.machine.input = "Toutes"
        desk.shelf.recorder.title = f.name
        memory.boot(d); wait(4)
        desk.shelf.recorder.start(); for k in [2, 9, 5] as [UInt32] { rd_key(k, true); wait(0.4); rd_key(k, false); wait(0.2) }; desk.shelf.recorder.stop(); wait(1)
        rd_key(7, true); wait(0.3); desk.machine.tick(); _ = card.take()
        for v in [desk.quay, desk.machine, desk.shelf] as [NSView] { print("     ", type(of: v), v.frame, v.isHidden, v.visibleRect, "calque", v.layer != nil) }
        if let r = desk.quay.bitmapImageRepForCachingDisplay(in: desk.quay.bounds) {
            desk.quay.cacheDisplay(in: desk.quay.bounds, to: r)
            try? r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out + ".quai.png"))
        }
        let k = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(desk.bounds.width) * k, pixelsHigh: Int(desk.bounds.height) * k, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return 1 }
        rep.size = desk.bounds.size
        desk.cacheDisplay(in: desk.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
        return 0
    }
}
