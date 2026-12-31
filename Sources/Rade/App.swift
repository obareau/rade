// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import CRade

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation, NSMenuDelegate {
    private let memory = Memory(), audio = Audio(), midi = MIDI(), catalog = Catalog()
    private var window: NSWindow!, desk: Desk!
    private var view: PanelView { desk.machine }
    private var shelf: TakesView { desk.shelf }
    private var quay: QuayView { desk.quay }
    private var opening: URL?, ready = false
    private var lastFlush = 0.0

    func applicationDidFinishLaunching(_ n: Notification) {
        rd_start()
        desk = Desk(catalog)
        desk.onDrop = { [weak self] u in self?.bring(u) }
        catalog.onChange = { [weak self] in self?.quay.reload() }
        quay.onPlay = { [weak self] f in self?.play(f) }
        quay.onMenu = { [weak self] f in self!.sheet(f) }
        quay.onLeave = { [weak self] in if let self { self.window.makeFirstResponder(self.view) } }
        quay.onHub = { NSWorkspace.shared.open(Catalog.hub) }
        quay.onRefresh = { [weak self] in self?.refresh() }
        view.onSlot = { [weak self] in if let self, let f = self.quay.playing { self.quay.reveal(f) } }
        shelf.muted = audio.muted
        shelf.outputUID = { [weak self] in self?.audio.device?.uid }
        view.onTick = { [weak self] in self?.housekeeping() }
        view.outputMenu = { [weak self] in let m = NSMenu(); self?.fillOutputs(m); return m }
        view.inputMenu = { [weak self] in let m = NSMenu(); self?.fillInputs(m); return m }
        let room = NSScreen.main?.visibleFrame.size ?? Desk.design
        let k = min(1, (room.width - 40) / Desk.design.width, (room.height - 60) / Desk.design.height)
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: Desk.design.width * k, height: Desk.design.height * k),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Rade"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Ink.black
        window.titlebarAppearsTransparent = true
        window.contentAspectRatio = Desk.design
        window.contentMinSize = CGSize(width: Desk.design.width * 0.5, height: Desk.design.height * 0.5)
        window.contentView = desk
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("rade")
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        NSApp.activate(ignoringOtherApps: true)
        audio.start()
        midi.start()
        view.output = audio.label
        view.input = midi.label
        ready = true
        if let u = opening { bring(u) } else if let id = UserDefaults.standard.string(forKey: "dernier"), let f = catalog.find(id), catalog.package(f) != nil { play(f); quay.reveal(f) }
        if catalog.canRefresh { catalog.refresh() }         // une fois par jour au plus
    }
    func application(_ a: NSApplication, open urls: [URL]) { if let u = urls.first { if ready { bring(u) } else { opening = u } } }

    // MARK: les firmwares

    /// Un clic : le prendre chez son auteur s'il n'est pas à bord, puis l'allumer.
    private func play(_ f: Firmware) {
        if let d = catalog.package(f) { return boot(f, d) }
        if f.origin == .page {
            desk.say("\(f.name) se prend sur la page de son auteur : glisse ensuite le .fwsc ici")
            if let u = f.link { NSWorkspace.shared.open(u) }
            return
        }
        desk.say("\(f.name) : téléchargement chez son auteur…")
        wanted = f.id
        catalog.fetch(f) { [weak self] r in
            guard let self else { return }
            switch r {
            case .success(let d): if self.wanted == f.id { self.boot(f, d) }       // un autre a pu être choisi entre-temps
            case .failure(let e): self.desk.say("\(f.name) : \(e.localizedDescription)")
            }
        }
    }
    private var wanted: String?
    private func boot(_ f: Firmware, _ d: Data) {
        wanted = f.id
        view.releaseAll()
        shelf.recorder.finish()
        shelf.recorder.title = f.name
        memory.boot(d)
        quay.playing = f
        let v = catalog.aboard[f.id]?.version ?? ""
        view.cargo = (f.name, [v, f.author].filter { !$0.isEmpty }.joined(separator: ", "))
        window?.title = "Rade — " + f.name
        UserDefaults.standard.set(f.id, forKey: "dernier")
        desk.say(catalog.refused[f.id].map { "\(f.name) : \($0)" } ?? "\(f.name) est allumé")
        window?.makeFirstResponder(view)
    }
    private func bring(_ u: URL) {
        do { let f = try catalog.bring(u); play(f); quay.reveal(f) } catch { desk.say("\(u.lastPathComponent) : \(error.localizedDescription)") }
    }
    @objc func refresh() {
        guard catalog.canRefresh else { return desk.say("Liste du Hub du \(catalog.updated) ; elle se relit une fois par jour au plus") }
        catalog.refresh { [weak self] e in self?.desk.say(e.map { "Liste du Hub : \($0)" } ?? "Liste du Hub à jour : \(self!.catalog.all.count) firmwares") }
    }
    private func sheet(_ f: Firmware) -> NSMenu {
        let m = NSMenu()
        func add(_ t: String, _ a: Selector) { let i = NSMenuItem(title: t, action: a, keyEquivalent: ""); i.target = self; i.representedObject = f.id; m.addItem(i) }
        add("Jouer", #selector(playItem))
        if catalog.isStale(f), f.origin != .page { add("Mettre à jour en \(f.version)", #selector(updateItem)) }
        if f.link != nil { add("Page de l'auteur", #selector(pageItem)) }
        if catalog.package(f) != nil {
            m.addItem(.separator())
            add("Effacer sa mémoire…", #selector(forgetItem))
            if quay.playing?.id != f.id { add("Retirer du bord", #selector(unloadItem)) }
        }
        return m
    }
    private func item(_ i: NSMenuItem) -> Firmware? { (i.representedObject as? String).flatMap(catalog.find) }
    @objc func playItem(_ i: NSMenuItem) { if let f = item(i) { play(f) } }
    @objc func pageItem(_ i: NSMenuItem) { if let u = item(i)?.link { NSWorkspace.shared.open(u) } }
    @objc func unloadItem(_ i: NSMenuItem) { if let f = item(i) { catalog.unload(f) } }
    /// Une version neuve commence avec une mémoire neuve : on le dit avant.
    @objc func updateItem(_ i: NSMenuItem) {
        guard let f = item(i) else { return }
        let a = NSAlert()
        a.messageText = "Passer \(f.name) en \(f.version) ?"
        a.informativeText = "La nouvelle version démarre avec une mémoire vide. Celle de la version actuelle reste sur le disque, mais la nouvelle ne la lira pas."
        a.addButton(withTitle: "Mettre à jour"); a.addButton(withTitle: "Annuler")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        desk.say("\(f.name) : téléchargement chez son auteur…")
        wanted = f.id
        catalog.fetch(f) { [weak self] r in
            switch r { case .success(let d): if self?.wanted == f.id { self?.boot(f, d) }; case .failure(let e): self?.desk.say("\(f.name) : \(e.localizedDescription)") }
        }
    }
    @objc func forgetItem(_ i: NSMenuItem) {
        guard let f = item(i), let d = catalog.package(f) else { return }
        let a = NSAlert()
        a.messageText = "Effacer la mémoire de \(f.name) ?"
        a.informativeText = "Ses sons, ses projets et ses réglages partent à la corbeille ; il redémarrera comme neuf."
        a.addButton(withTitle: "Annuler"); a.addButton(withTitle: "Effacer").hasDestructiveAction = true
        guard a.runModal() == .alertSecondButtonReturn else { return }
        do { try memory.drop(Catalog.hash(d)) } catch { return desk.say(error.localizedDescription) }
        if quay.playing?.id == f.id { boot(f, d) }
    }
    @objc func openFile() {
        let p = NSOpenPanel()
        p.message = "Un firmware du FM-1, en .fwsc"; p.allowsMultipleSelection = false
        if p.runModal() == .OK, let u = p.url { bring(u) }
    }
    @objc func find() { window.makeFirstResponder(quay.search) }
    @objc func restart() { if let f = quay.playing, let d = catalog.package(f) { boot(f, d) } }

    private func housekeeping() {
        let now = CACurrentMediaTime()
        guard now - lastFlush > 0.5 else { return }
        lastFlush = now
        memory.flush()
        view.problem = memory.problem ?? shelf.recorder.state.problem ?? audio.problem
        view.output = audio.label
        view.input = midi.label
    }

    func windowDidResignKey(_ n: Notification) { view.releaseAll() }
    func windowDidBecomeKey(_ n: Notification) { shelf.reload() }     // des fichiers ont pu bouger dans le Finder
    /// Fermer la fenêtre, c'est quitter : la question se pose donc avant.
    func windowShouldClose(_ w: NSWindow) -> Bool { NSApp.terminate(nil); return false }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        view.releaseAll()
        shelf.recorder.finish()
        rd_sync()
        return finish()
    }

    private func finish() -> NSApplication.TerminateReply {
        guard memory.flush() else {
            let a = NSAlert()
            a.messageText = "La mémoire n'a pas pu être écrite sur le disque."
            a.informativeText = memory.problem ?? ""
            a.addButton(withTitle: "Rester")
            a.addButton(withTitle: "Quitter quand même")
            if a.runModal() == .alertFirstButtonReturn { return .terminateCancel }
            audio.stop(); midi.stop()
            return .terminateNow
        }
        audio.stop(); midi.stop()
        return .terminateNow
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }

    // MARK: la sortie son

    func menuNeedsUpdate(_ m: NSMenu) {
        switch m.title {
        case "MIDI":
            fillInputs(m)
        default: fillOutputs(m)
        }
    }
    private func fillOutputs(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ title: String, _ uid: String?) {
            let i = NSMenuItem(title: title, action: #selector(chooseOutput), keyEquivalent: "")
            i.target = self; i.representedObject = uid; i.state = audio.chosen == uid ? .on : .off
            m.addItem(i)
        }
        let all = Device.all()
        add("Suivre la sortie du Mac" + (Device.standard().map { " (\($0.name))" } ?? ""), nil)
        m.addItem(.separator())
        for d in all { add(d.name, d.uid) }
        if let c = audio.chosen, !all.contains(where: { $0.uid == c }) { add("Sortie choisie, débranchée", c) }
    }
    @objc func chooseOutput(_ i: NSMenuItem) { audio.chosen = i.representedObject as? String; view.output = audio.label }

    // MARK: l'entrée MIDI

    private func fillInputs(_ m: NSMenu) {
        m.removeAllItems()
        func add(_ title: String, _ c: MIDI.Choice) {
            let i = NSMenuItem(title: title, action: #selector(chooseInput), keyEquivalent: "")
            i.target = self; i.representedObject = c; i.state = midi.choice == c ? .on : .off
            m.addItem(i)
        }
        add("Toutes les entrées", .all)
        add("Aucune entrée", .none)
        m.addItem(.separator())
        let all = MIDI.sources()
        for s in all {
            add(s.name, .one(s.id, s.name))
            if case .one(let id, _) = midi.choice, id == s.id { m.items.last?.state = .on }
        }
        if case .one(let id, let n) = midi.choice, !all.contains(where: { $0.id == id }) { add(n + " (débranchée)", midi.choice) }
        m.addItem(.separator())
        let info = NSMenuItem(title: "Les autres apps peuvent envoyer au port « Rade »", action: nil, keyEquivalent: "")
        info.isEnabled = false
        m.addItem(info)
    }
    @objc func chooseInput(_ i: NSMenuItem) { if let c = i.representedObject as? MIDI.Choice { midi.choice = c; view.input = midi.label } }
    // MARK: menus

    @objc func record() { shelf.recorder.toggle() }
    @objc func revealTakes() {
        try? FileManager.default.createDirectory(at: Recorder.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Recorder.folder)
    }
    @objc func toggleLegends() { view.showLegends.toggle() }
    @objc func revealMemory() {
        memory.flush()
        try? FileManager.default.createDirectory(at: Memory.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Memory.folder)
    }
    @objc func manual() { NSWorkspace.shared.open(quay.playing?.link ?? Catalog.hub) }
    @objc func about() {
        let credits = NSMutableAttributedString(string: "Le FM-1 émulé, avec ses firmwares.\nÉmulateur : fm1-emu, de Joakim Eriksson (MIT).\nFirmware list: The Firmware Hub – https://thefirmwarehub.com (CC BY 4.0, extrait).\nChaque firmware appartient à son auteur et garde sa licence.\nApp non officielle, sans lien avec M-VAVE. Logiciel libre, GPL v3, sans garantie.", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.labelColor])
        for (t, u) in [("https://thefirmwarehub.com", "https://thefirmwarehub.com"), ("fm1-emu", "https://github.com/joakimeriksson/fm1-emu")] { credits.addAttribute(.link, value: URL(string: u)!, range: (credits.string as NSString).range(of: t)) }
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        if i.action == #selector(toggleLegends) { i.state = view.showLegends ? .on : .off }
        if i.action == #selector(record) { i.title = shelf.recorder.state.phase == .idle ? "Enregistrer une prise" : "Arrêter la prise" }
        if i.action == #selector(restart) { return quay.playing != nil }
        return true
    }

    static func menu(_ target: AppDelegate) -> NSMenu {
        let bar = NSMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let m = NSMenu(title: title), i = NSMenuItem()
            items.forEach(m.addItem); i.submenu = m; bar.addItem(i)
            return m
        }
        func item(_ t: String, _ a: Selector, _ k: String = "", mine: Bool = true) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            if mine { i.target = target }
            return i
        }
        _ = sub("Rade", [item("À propos de Rade", #selector(about)), .separator(),
                             item("Masquer Rade", #selector(NSApplication.hide(_:)), "h", mine: false), .separator(),
                             item("Quitter Rade", #selector(NSApplication.terminate(_:)), "q", mine: false)])
        _ = sub("Firmware", [item("Ouvrir un .fwsc…", #selector(openFile), "o"), item("Chercher", #selector(find), "f"), item("Relire la liste du Hub", #selector(refresh)), .separator(),
                             item("Éteindre et rallumer", #selector(restart), "R")])
        _ = sub("Machine", [item("Enregistrer une prise", #selector(record), "r"),
                            item("Ouvrir le dossier des prises", #selector(revealTakes)), .separator(),
                            item("Repères du clavier", #selector(toggleLegends), "k"),
                            item("Ouvrir le dossier des mémoires", #selector(revealMemory))])
        _ = sub("Édition", [item("Couper", #selector(NSText.cut(_:)), "x", mine: false), item("Copier", #selector(NSText.copy(_:)), "c", mine: false),
                            item("Coller", #selector(NSText.paste(_:)), "v", mine: false), item("Tout sélectionner", #selector(NSText.selectAll(_:)), "a", mine: false)])
        sub("MIDI", []).delegate = target
        sub("Sortie", []).delegate = target
        NSApp.windowsMenu = sub("Fenêtre", [item("Réduire", #selector(NSWindow.performMiniaturize(_:)), "m", mine: false),
                                            item("Fermer", #selector(NSWindow.performClose(_:)), "w", mine: false),
                                            item("Plein écran", #selector(NSWindow.toggleFullScreen(_:)), "F", mine: false)])
        NSApp.helpMenu = sub("Aide", [item("Page du firmware en cours", #selector(manual), "?")])
        return bar
    }
}
