// SPDX-License-Identifier: GPL-3.0-only
import AppKit

/// Le quai, à gauche de la machine : tous les firmwares en étiquettes, une recherche, des tris, et la fiche de celui qu'on survole.
final class QuayView: NSView, NSTextFieldDelegate {
    static let design = CGSize(width: 372, height: PanelView.design.height + TakesView.design.height)
    private static let row: CGFloat = 50, list = CGRect(x: 22, y: 150, width: 338, height: 556), card = CGRect(x: 22, y: 720, width: 338, height: design.height - 742)

    enum Shelf: Int, CaseIterable { case all, aboard, synth, groove, drums, other
        var title: String { ["TOUS", "À BORD", "SYNTH", "GROOVE", "DRUMS", "AUTRES"][rawValue] } }
    enum Order: String, CaseIterable { case loved, recent, name
        var title: String { switch self { case .loved: return "LES PLUS INSTALLÉS"; case .recent: return "LES PLUS RÉCENTS"; case .name: return "DE A À Z" } } }

    let catalog: Catalog
    var playing: Firmware? { didSet { needsDisplay = true } }
    var onPlay: ((Firmware) -> Void)?, onMenu: ((Firmware) -> NSMenu)?, onLeave: (() -> Void)?, onHub: (() -> Void)?, onRefresh: (() -> Void)?
    private(set) var shown: [Firmware] = []
    private(set) var shelf = Shelf.all
    private var order = Order(rawValue: UserDefaults.standard.string(forKey: "tri") ?? "") ?? .loved
    private var scroll: CGFloat = 0, over: Firmware?, pressed: String?
    let search = NSTextField()

    init(_ c: Catalog) {
        catalog = c
        super.init(frame: CGRect(origin: .zero, size: Self.design))
        search.isBordered = false; search.drawsBackground = false; search.focusRingType = .none
        search.textColor = Ink.paper; search.delegate = self
        search.cell?.usesSingleLineMode = true; search.cell?.isScrollable = true
        addSubview(search)
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    // MARK: ce qu'on voit

    func reload() {
        let words = search.stringValue.lowercased().split(separator: " ")
        let l = (catalog.own + catalog.all).filter { f in
            switch shelf {
            case .all: break
            case .aboard: guard f.isOwn || catalog.aboard[f.id] != nil else { return false }
            case .other: guard !["synth", "groove", "drums"].contains(f.kind) else { return false }
            default: guard f.kind == ["", "", "synth", "groove", "drums"][shelf.rawValue] else { return false }
            }
            let t = (f.name + " " + f.author + " " + f.what).lowercased()
            return words.allSatisfy { t.contains($0) }
        }
        switch order {
        case .loved: shown = l.enumerated().sorted { ($0.element.isOwn ? 1 : 0, $0.element.installs, -$0.offset) > ($1.element.isOwn ? 1 : 0, $1.element.installs, -$1.offset) }.map(\.element)
        case .recent: shown = l.sorted { ($0.isOwn ? 1 : 0, $0.date) > ($1.isOwn ? 1 : 0, $1.date) }
        case .name: shown = l.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        clamp(); needsDisplay = true
    }
    func show(_ s: Shelf) { shelf = s; scroll = 0; reload() }
    func reveal(_ f: Firmware) {
        if !shown.contains(where: { $0.id == f.id }) { search.stringValue = ""; show(.all) }
        if let i = shown.firstIndex(where: { $0.id == f.id }) { scroll = CGFloat(i) * Self.row - Self.list.height / 2; clamp() }
        over = f; needsDisplay = true
    }
    private func clamp() { scroll = max(0, min(scroll, CGFloat(shown.count) * Self.row - Self.list.height)) }
    func controlTextDidChange(_ n: Notification) { scroll = 0; reload() }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy s: Selector) -> Bool {
        if s == #selector(cancelOperation(_:)) { search.stringValue = ""; reload(); onLeave?(); return true }
        if s == #selector(insertNewline(_:)) { onLeave?(); return true }
        return false
    }

    // MARK: géométrie

    private var scale: CGFloat { bounds.width / Self.design.width }
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        search.font = NSFont(name: "Menlo", size: 13 * scale)
        search.placeholderAttributedString = Ink.text("chercher un nom, un auteur, un son…", 13 * scale, Ink.c(0xE8E4DC, 0.35))
        search.frame = CGRect(x: 54 * scale, y: 68 * scale, width: 296 * scale, height: 20 * scale)
        needsDisplay = true
    }
    private func point(_ e: NSEvent) -> CGPoint { let p = convert(e.locationInWindow, from: nil); return CGPoint(x: p.x / scale, y: p.y / scale) }
    private func chip(_ s: Shelf) -> CGRect {
        let w: [CGFloat] = [48, 60, 54, 60, 54, 57]
        return CGRect(x: 22 + w[0..<s.rawValue].reduce(0, +) + CGFloat(s.rawValue), y: 100, width: w[s.rawValue], height: 22)
    }
    private let title = CGRect(x: 22, y: 22, width: 250, height: 32), refresh = CGRect(x: 326, y: 25, width: 34, height: 26), sorter = CGRect(x: 22, y: 126, width: 338, height: 18)
    private func box(_ i: Int) -> CGRect { CGRect(x: Self.list.minX, y: Self.list.minY + CGFloat(i) * Self.row - scroll, width: Self.list.width - 10, height: Self.row - 6) }
    private func hit(_ p: CGPoint) -> Firmware? {
        guard Self.list.contains(p) else { return nil }
        let i = Int((p.y - Self.list.minY + scroll) / Self.row)
        return shown.indices.contains(i) && box(i).contains(p) ? shown[i] : nil
    }

    // MARK: gestes

    override func mouseDown(with e: NSEvent) {
        let p = point(e)
        if e.modifierFlags.contains(.control) { return rightMouseDown(with: e) }
        pressed = nil
        if let s = Shelf.allCases.first(where: { chip($0).contains(p) }) { show(s) } else if title.contains(p) { onHub?() } else if refresh.contains(p) { onRefresh?() } else if sorter.contains(p) {
            order = Order.allCases[(Order.allCases.firstIndex(of: order)! + 1) % 3]
            UserDefaults.standard.set(order.rawValue, forKey: "tri"); scroll = 0; reload()
        } else if CGRect(x: 22, y: 62, width: 338, height: 30).contains(p) { window?.makeFirstResponder(search); return } else { pressed = hit(p)?.id; needsDisplay = true }
        onLeave?()
    }
    override func mouseUp(with e: NSEvent) {
        let f = hit(point(e)), was = pressed
        pressed = nil; needsDisplay = true
        if let f, f.id == was { onPlay?(f) }
    }
    override func rightMouseDown(with e: NSEvent) {
        guard let f = hit(point(e)), let m = onMenu?(f) else { return }
        NSMenu.popUpContextMenu(m, with: e, for: self)
    }
    override func scrollWheel(with e: NSEvent) {
        scroll -= e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / scale : e.scrollingDeltaY * 30
        clamp(); over = hit(point(e)) ?? over; needsDisplay = true
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with e: NSEvent) { let f = hit(point(e)); if f?.id != over?.id, f != nil { over = f; needsDisplay = true } }
    override func mouseExited(with e: NSEvent) { if over != nil { over = nil; needsDisplay = true } }

    // MARK: dessin

    override func draw(_ dirty: NSRect) {
        guard let g = NSGraphicsContext.current?.cgContext else { return }
        Ink.black.setFill(); bounds.fill()
        g.saveGState(); g.scaleBy(x: scale, y: scale)
        Ink.text("LE HUB", 22, Ink.paper, bold: true, kern: 3).draw(at: CGPoint(x: 22, y: 22))
        Ink.text("\(catalog.all.count)", 13, Ink.orange, bold: true).draw(at: CGPoint(x: 134, y: 31))
        Ink.text("thefirmwarehub.com", 9.5, Ink.c(0xE8E4DC, 0.5)).draw(at: CGPoint(x: 174, y: 34))
        let c = CGPoint(x: refresh.midX, y: refresh.midY), arc = NSBezierPath()
        arc.appendArc(withCenter: c, radius: 7, startAngle: catalog.reading ? 90 : 20, endAngle: catalog.reading ? 200 : 320)
        arc.lineWidth = 2; (catalog.reading ? Ink.orange : catalog.canRefresh ? Ink.paper : Ink.edge).setStroke(); arc.stroke()
        // la recherche, et sa loupe
        let f = CGRect(x: 22, y: 62, width: 338, height: 30)
        Ink.tray.setFill(); let p = NSBezierPath(roundedRect: f, xRadius: 8, yRadius: 8); p.fill()
        Ink.edge.setStroke(); p.lineWidth = 1; p.stroke()
        let l = NSBezierPath(ovalIn: CGRect(x: 32, y: 70, width: 10, height: 10)); l.move(to: CGPoint(x: 41, y: 79)); l.line(to: CGPoint(x: 46, y: 84)); l.lineWidth = 1.8; Ink.orange.setStroke(); l.stroke()
        for s in Shelf.allCases {
            let r = chip(s), on = s == shelf
            (on ? Ink.paper : Ink.tray).setFill(); NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
            Ink.center(Ink.text(s.title, 9.5, on ? Ink.black : Ink.c(0xE8E4DC, 0.7), bold: true), CGPoint(x: r.midX, y: r.midY))
        }
        Ink.text(order.title + " ›", 9, Ink.c(0xE8E4DC, 0.5)).draw(at: CGPoint(x: 24, y: 130))
        let n = Ink.text(shown.count == 1 ? "1 firmware" : "\(shown.count) firmwares", 9, Ink.c(0xE8E4DC, 0.5)); n.draw(at: CGPoint(x: 350 - n.size().width, y: 130))

        g.saveGState(); g.clip(to: Self.list)
        let first = max(0, Int(scroll / Self.row)), last = min(shown.count, first + Int(Self.list.height / Self.row) + 2)
        if first < last { for i in first..<last { drawRow(shown[i], box(i)) } }
        if shown.isEmpty { Ink.center(Ink.text(shelf == .aboard && search.stringValue.isEmpty ? "Rien à bord : choisis dans TOUS" : "Aucun firmware ne répond", 11.5, Ink.c(0xE8E4DC, 0.5)), CGPoint(x: Self.list.midX, y: Self.list.minY + 60)) }
        g.restoreGState()
        let whole = CGFloat(shown.count) * Self.row
        if whole > Self.list.height {
            let h = max(30, Self.list.height * Self.list.height / whole)
            Ink.edge.setFill(); NSBezierPath(roundedRect: CGRect(x: Self.list.maxX - 4, y: Self.list.minY + (Self.list.height - h) * scroll / (whole - Self.list.height), width: 4, height: h), xRadius: 2, yRadius: 2).fill()
        }
        drawCard(over ?? playing)
        g.restoreGState()
    }

    private func drawRow(_ f: Firmware, _ r: CGRect) {
        let on = playing?.id == f.id, here = f.isOwn || catalog.aboard[f.id] != nil, no = catalog.refused[f.id] != nil, down = pressed == f.id
        let k = down ? r.offsetBy(dx: 0, dy: 1) : r
        (on ? Ink.orange : here ? Ink.paper : over?.id == f.id ? Ink.cap : Ink.tray).setFill()
        NSBezierPath(roundedRect: k, xRadius: 7, yRadius: 7).fill()
        let dark = on || here, ink = dark ? Ink.black : Ink.c(0xE8E4DC, no ? 0.4 : 1), soft = dark ? Ink.c(0x0A0A0A, 0.6) : Ink.c(0xE8E4DC, no ? 0.3 : 0.5)
        QuayView.glyph(f.kind, CGPoint(x: k.minX + 21, y: k.midY), dark ? Ink.black : no ? Ink.edge : Ink.orange)
        Ink.fit(f.name, 13, ink, bold: true, CGPoint(x: k.minX + 42, y: k.minY + 14), k.width - 80)
        Ink.fit([f.author, f.version].filter { !$0.isEmpty }.joined(separator: " · "), 9.5, soft, CGPoint(x: k.minX + 42, y: k.minY + 31), k.width - 80)
        // à droite : ce que fera le clic
        let c = CGPoint(x: k.maxX - 19, y: k.midY), p = NSBezierPath()
        ink.setStroke(); ink.setFill(); p.lineWidth = 1.8
        if catalog.busy.contains(f.id) { for i in 0..<3 { CGRect(x: c.x - 9 + CGFloat(i) * 7, y: c.y - 2, width: 4, height: 4).fill() } } else if on { for i in 0..<3 { CGRect(x: c.x - 7 + CGFloat(i) * 5, y: c.y + 6 - [8, 13, 6][i], width: 3, height: [8, 13, 6][i]).fill() } } else if here {
            p.move(to: CGPoint(x: c.x - 5, y: c.y - 7)); p.line(to: CGPoint(x: c.x + 7, y: c.y)); p.line(to: CGPoint(x: c.x - 5, y: c.y + 7)); p.close(); p.fill()
            if catalog.isStale(f) { Ink.orange.setFill(); NSBezierPath(ovalIn: CGRect(x: c.x + 5, y: k.minY + 5, width: 7, height: 7)).fill() }
        } else if f.origin == .page { p.move(to: CGPoint(x: c.x - 5, y: c.y + 5)); p.line(to: CGPoint(x: c.x + 5, y: c.y - 5)); p.line(to: CGPoint(x: c.x - 3, y: c.y - 5)); p.move(to: CGPoint(x: c.x + 5, y: c.y - 5)); p.line(to: CGPoint(x: c.x + 5, y: c.y + 3)); p.stroke() } else {
            p.move(to: CGPoint(x: c.x, y: c.y - 7)); p.line(to: CGPoint(x: c.x, y: c.y + 4)); p.move(to: CGPoint(x: c.x - 5, y: c.y - 1)); p.line(to: CGPoint(x: c.x, y: c.y + 4)); p.line(to: CGPoint(x: c.x + 5, y: c.y - 1)); p.move(to: CGPoint(x: c.x - 6, y: c.y + 8)); p.line(to: CGPoint(x: c.x + 6, y: c.y + 8)); p.stroke()
        }
    }
    /// Une onde, une grille, une peau, un accord, une partition.
    static func glyph(_ kind: String, _ c: CGPoint, _ color: NSColor) {
        color.setFill(); color.setStroke()
        let p = NSBezierPath(); p.lineWidth = 2
        switch kind {
        case "synth":
            p.move(to: CGPoint(x: c.x - 10, y: c.y)); p.curve(to: CGPoint(x: c.x, y: c.y), controlPoint1: CGPoint(x: c.x - 7, y: c.y - 14), controlPoint2: CGPoint(x: c.x - 3, y: c.y - 14))
            p.curve(to: CGPoint(x: c.x + 10, y: c.y), controlPoint1: CGPoint(x: c.x + 3, y: c.y + 14), controlPoint2: CGPoint(x: c.x + 7, y: c.y + 14)); p.stroke()
        case "groove": for y in 0..<3 { for x in 0..<4 where (x + y * 2) % 3 != 1 { CGRect(x: c.x - 11 + CGFloat(x) * 6, y: c.y - 8 + CGFloat(y) * 6, width: 4, height: 4).fill() } }
        case "drums": p.appendOval(in: CGRect(x: c.x - 9, y: c.y - 9, width: 18, height: 18)); p.stroke(); NSBezierPath(ovalIn: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)).fill()
        case "chords": for i in 0..<3 { CGRect(x: c.x - 9, y: c.y - 8 + CGFloat(i) * 7, width: 18, height: 3).fill() }
        case "tracker": for i in 0..<4 { CGRect(x: c.x - 9 + CGFloat(i) * 5, y: c.y - [9, 3, 7, 1][i], width: 3, height: 9).fill() }
        case "own": p.appendRect(CGRect(x: c.x - 7, y: c.y - 9, width: 14, height: 18)); p.stroke(); CGRect(x: c.x - 3, y: c.y - 4, width: 6, height: 2).fill(); CGRect(x: c.x - 3, y: c.y + 1, width: 6, height: 2).fill()
        default: p.move(to: CGPoint(x: c.x, y: c.y - 9)); p.line(to: CGPoint(x: c.x + 9, y: c.y)); p.line(to: CGPoint(x: c.x, y: c.y + 9)); p.line(to: CGPoint(x: c.x - 9, y: c.y)); p.close(); p.stroke()
        }
    }
    private func drawCard(_ f: Firmware?) {
        let r = Self.card, p = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
        Ink.tray.setFill(); p.fill()
        guard let f else {
            return Ink.center(Ink.text("clic : télécharger et jouer\nclic droit : page, mise à jour, mémoire", 10.5, Ink.c(0xE8E4DC, 0.5)), CGPoint(x: r.midX, y: r.midY))
        }
        Ink.fit(f.name, 14, Ink.orange, bold: true, CGPoint(x: r.minX + 14, y: r.minY + 20), r.width - 28)
        let s = NSMutableParagraphStyle(); s.lineSpacing = 2; s.lineBreakMode = .byWordWrapping
        let t = NSMutableAttributedString(attributedString: Ink.text(f.what, 10.5, Ink.paper)); t.addAttribute(.paragraphStyle, value: s, range: NSRange(location: 0, length: t.length))
        t.draw(with: CGRect(x: r.minX + 14, y: r.minY + 36, width: r.width - 28, height: r.height - 92), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        let known = catalog.refused[f.id] ?? (f.isOwn ? "" : catalog.seen.contains(f.id) || f.id == "mvave-v15" ? "déjà vu tourner dans fm1-emu" : "pas encore essayé dans l'émulateur")
        let state = catalog.isStale(f) ? "à bord en \(catalog.aboard[f.id]!.version), la \(f.version) est sortie : clic droit" : f.origin == .page && catalog.aboard[f.id] == nil ? "à prendre chez son auteur, puis à glisser ici" : known
        Ink.fit(state, 9.5, catalog.refused[f.id] != nil || catalog.isStale(f) ? Ink.orange : Ink.c(0xE8E4DC, 0.55), CGPoint(x: r.minX + 14, y: r.maxY - 36), r.width - 28)
        Ink.fit([f.licence, f.date, f.size > 0 ? "\(f.size / 1024) Ko" : ""].filter { !$0.isEmpty }.joined(separator: " · "), 9.5, Ink.c(0xE8E4DC, 0.55), CGPoint(x: r.minX + 14, y: r.maxY - 19), r.width - 28)
    }
}

/// Le quai à gauche, la machine à droite, l'étagère des prises dessous, à la même échelle. On y glisse un .fwsc.
final class Desk: NSView {
    static let design = CGSize(width: QuayView.design.width + PanelView.design.width, height: QuayView.design.height)
    let machine = PanelView(frame: CGRect(origin: .zero, size: PanelView.design)), shelf = TakesView(frame: CGRect(origin: .zero, size: TakesView.design)), quay: QuayView
    var onDrop: ((URL) -> Void)?
    private var said = -10.0
    init(_ c: Catalog) {
        quay = QuayView(c)
        super.init(frame: CGRect(origin: .zero, size: Self.design))
        addSubview(quay); addSubview(machine); addSubview(shelf)
        // sinon, avant macOS 27, un volet peut peindre par-dessus son voisin
        for v in [quay, machine, shelf] as [NSView] { v.clipsToBounds = true }
        shelf.onHint = { [weak self] h in if let self, CACurrentMediaTime() > self.said + 6 { self.machine.guestHint = h } }
        registerForDraggedTypes([.fileURL])
        place()
    }
    required init?(coder: NSCoder) { fatalError() }
    func say(_ s: String) {
        said = CACurrentMediaTime(); machine.guestHint = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 6.1) { [weak self] in if let self, self.machine.guestHint == s, CACurrentMediaTime() > self.said + 6 { self.machine.guestHint = nil } }
    }
    override var isFlipped: Bool { true }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); place() }
    private func place() {
        let k = min(bounds.width / Desk.design.width, bounds.height / Desk.design.height)
        let x = (bounds.width - Desk.design.width * k) / 2, y = (bounds.height - Desk.design.height * k) / 2, q = QuayView.design.width * k, w = PanelView.design.width * k
        quay.frame = CGRect(x: x, y: y, width: q, height: Desk.design.height * k)
        machine.frame = CGRect(x: x + q, y: y, width: w, height: PanelView.design.height * k)
        shelf.frame = CGRect(x: x + q, y: y + PanelView.design.height * k, width: w, height: TakesView.design.height * k)
        machine.needsDisplay = true; shelf.needsDisplay = true
    }
    override func draw(_ r: NSRect) { Ink.black.setFill(); r.fill() }

    private func dropped(_ i: NSDraggingInfo) -> URL? {
        let l = i.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        return l?.first { $0.pathExtension.lowercased() == "fwsc" }
    }
    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation { dropped(i) == nil ? [] : .copy }
    override func performDragOperation(_ i: NSDraggingInfo) -> Bool { guard let u = dropped(i) else { return false }; DispatchQueue.main.async { self.onDrop?(u) }; return true }
}
