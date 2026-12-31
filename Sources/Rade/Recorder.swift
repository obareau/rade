// SPDX-License-Identifier: GPL-3.0-only
import Accelerate
import CRade
import Foundation

/// Un WAV 24 bits stéréo à 44,1 kHz : exactement ce que calcule la machine. L'en-tête est remis à jour chaque seconde,
/// donc un fichier interrompu reste lisible.
final class WavFile {
    static let rate = 44_100, frameBytes = 6
    let url: URL
    private let handle: FileHandle
    private(set) var frames = 0
    private var headed = 0

    init(_ url: URL) throws {
        self.url = url
        try WavFile.header(0).write(to: url, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
    }
    private static func header(_ frames: Int) -> Data {
        var d = Data()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).littleEndian) { d.append(contentsOf: $0) } }
        let bytes = frames * frameBytes
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(2); u32(rate); u32(rate * frameBytes); u16(frameBytes); u16(24)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        return d
    }
    func write(_ samples: UnsafeBufferPointer<Float>) throws {
        var d = Data(count: samples.count * 3)
        d.withUnsafeMutableBytes { (o: UnsafeMutableRawBufferPointer) in
            for (i, v) in samples.enumerated() {
                let s = max(-8_388_608, min(8_388_607, Int32((v * 8_388_608).rounded())))
                o[3 * i] = UInt8(truncatingIfNeeded: s); o[3 * i + 1] = UInt8(truncatingIfNeeded: s >> 8); o[3 * i + 2] = UInt8(truncatingIfNeeded: s >> 16)
            }
        }
        try handle.write(contentsOf: d)
        frames += samples.count / 2
        if frames - headed >= WavFile.rate { try stamp() }
    }
    private func stamp() throws {
        headed = frames
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: WavFile.header(frames))
        try handle.seekToEnd()
    }
    func close() throws { try stamp(); try handle.close() }
}

/// L'enregistreur. Il attend le premier son, pour que la prise commence net, puis écrit sur son propre fil.
final class Recorder {
    enum Phase { case idle, waiting, running }
    struct Live { var phase = Phase.idle, seconds = 0.0, peaks: [Float] = [], problem: String? }

    static let folder: URL = {
        if let p = ProcessInfo.processInfo.environment["RADE_SUPPORT"] { return URL(fileURLWithPath: p, isDirectory: true).appendingPathComponent("Prises", isDirectory: true) }
        return FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].appendingPathComponent("Rade", isDirectory: true)
    }()
    /// Une prise vient d'être rangée (fil principal).
    var onTake: ((URL) -> Void)?
    /// Le firmware qui joue : la prise porte son nom. Lu quand le fichier se crée.
    var title: String { get { lock.lock(); defer { lock.unlock() }; return named } set { lock.lock(); named = newValue; lock.unlock() } }
    private var named = "FM-1"
    private let queue = DispatchQueue(label: "rade.prises", qos: .userInitiated), lock = NSLock()
    private var timer: DispatchSourceTimer?, file: WavFile?, live = Live()
    private var sent: UInt32 = 0, stopping = false, binPeak: Float = 0, binFrames = 0
    private var buffer = [Float](repeating: 0, count: 2 * 16_384)
    private static let bin = 1024, longest = 4 * 3600 * WavFile.rate      // 4 h : sous la limite de 4 Go d'un WAV

    var state: Live { lock.lock(); defer { lock.unlock() }; return live }
    private func update(_ f: (inout Live) -> Void) { lock.lock(); f(&live); lock.unlock() }

    func toggle() { state.phase == .idle ? start() : stop() }

    func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            update { $0 = Live(phase: .waiting) }
            stopping = false; binPeak = 0; binFrames = 0
            sent = rd_record(true)
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: .milliseconds(40))
            t.setEventHandler { [weak self] in self?.drain() }
            timer = t
            t.resume()
        }
    }
    func stop() { queue.async { [self] in requestStop() } }
    private func requestStop() {
        guard timer != nil, !stopping else { return }
        stopping = true
        sent = rd_record(false)
    }
    /// Avant de quitter : termine la prise en cours et attend qu'elle soit écrite.
    func finish() {
        stop()
        let end = Date(timeIntervalSinceNow: 2)
        while queue.sync(execute: { timer != nil }), Date() < end { RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02)) }
        queue.sync { if timer != nil { close(nil) } }
    }

    private func drain() {
        let last = stopping && rd_record_done() == sent      // lu avant de vider : après, plus rien n'arrive
        while true {
            let n = min(Int(rd_record_ready()), buffer.count / 2)
            if n == 0 { break }
            do {
                if file == nil { try create(); update { $0.phase = .running } }
                _ = rd_record_read(&buffer, UInt32(n))
                try buffer.withUnsafeBufferPointer { try file!.write(UnsafeBufferPointer(rebasing: $0[0..<(2 * n)])) }
            } catch {
                _ = rd_record(false)
                return close("PRISE ARRÊTÉE : " + error.localizedDescription)
            }
            for i in 0..<n {
                binPeak = max(binPeak, abs(buffer[2 * i]), abs(buffer[2 * i + 1]))
                binFrames += 1
                if binFrames == Recorder.bin { let p = binPeak; update { $0.peaks.append(p) }; binPeak = 0; binFrames = 0 }
            }
            let s = Double(file!.frames) / Double(WavFile.rate)
            update { $0.seconds = s }
        }
        if rd_record_lost() > 0 { _ = rd_record(false); return close("PRISE ARRÊTÉE : LE DISQUE NE SUIT PAS") }
        if last { return close(nil) }
        if let f = file, f.frames >= Recorder.longest { requestStop() }
    }

    private func close(_ problem: String?) {
        timer?.cancel()
        timer = nil
        var p = problem
        if let f = file {
            do { try f.close() } catch { p = p ?? "PRISE INCOMPLÈTE : " + error.localizedDescription }
            let u = f.url
            DispatchQueue.main.async { self.onTake?(u) }
        }
        file = nil
        update { $0 = Live(problem: p) }
    }

    private func create() throws {
        try FileManager.default.createDirectory(at: Recorder.folder, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.locale = Locale(identifier: "fr_FR"); f.dateFormat = "yyyy-MM-dd HH'h'mm ss"
        file = try WavFile(Recorder.free(Recorder.clean(title) + " " + f.string(from: Date()), in: Recorder.folder))
    }
    static func clean(_ n: String) -> String { n.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") }
    static func free(_ base: String, in folder: URL) -> URL {
        var u = folder.appendingPathComponent(base + ".wav"), n = 2
        while FileManager.default.fileExists(atPath: u.path) { u = folder.appendingPathComponent("\(base) (\(n)).wav"); n += 1 }
        return u
    }
}
