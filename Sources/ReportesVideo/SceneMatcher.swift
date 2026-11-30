import Foundation
import PDFKit

/// Una toma de un camera report de ZoeLog.
struct ZoeTake: Equatable {
    var roll: String          // "A014"
    var scene: String         // "70/broll"
    var take: String          // "1", "falso"
    var lens: String?
    var filters: String?
    var stop: String?
    var colorTemp: String?
}

/// Lee los camera reports de ZoeLog (PDF) y asigna escena/toma a cada clip:
/// 1. por timecode, con el archivo de sonido que se solapa con el clip (el más confiable);
/// 2. por el orden de las tomas en ZoeLog, para los clips sin sonido.
enum SceneMatcher {

    // MARK: ZoeLog

    static func isZoeLog(_ url: URL) -> Bool {
        guard let doc = PDFDocument(url: url), let first = doc.page(at: 0)?.string else { return false }
        return first.contains("Generated using ZoeLog")
    }

    /// Tomas del PDF, en orden, por rollo.
    static func readZoeLog(_ url: URL) -> [ZoeTake] {
        guard let doc = PDFDocument(url: url) else { return [] }
        var text = ""
        for i in 0..<doc.pageCount { text += (doc.page(at: i)?.string ?? "") + "\n" }
        guard text.contains("ZoeLog") else { return [] }

        var takes: [ZoeTake] = []
        var roll: String?
        var scene: String?
        var groupTakes: [String] = []
        var groupAttrs = ""
        var lastScene: String?

        func flush() {
            guard let roll, !groupTakes.isEmpty else { groupTakes = []; groupAttrs = ""; return }
            let a = parseAttributes(groupAttrs)
            let sc = scene ?? lastScene ?? "?"
            for t in groupTakes {
                takes.append(ZoeTake(roll: roll, scene: sc, take: t, lens: a["Lens"], filters: a["Filters"],
                                     stop: a["Stop"], colorTemp: a["Color Temp"]))
            }
            lastScene = sc
            groupTakes = []; groupAttrs = ""; scene = nil
        }

        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if let r = line.range(of: #"ROLL\s+(Camera\s+)?(\S+)"#, options: .regularExpression) {
                let newRoll = String(line[r].split(separator: " ").last ?? "")
                if newRoll != roll { flush(); lastScene = nil }
                roll = newRoll
                continue
            }
            if isHeader(line) { continue }
            if startsWithAttribute(line) {
                groupAttrs += " " + line
                continue
            }
            let parts = line.split(separator: " ", maxSplits: 2).map(String.init)
            if parts.count >= 2, parts[0].contains("/") || Int(parts[0]) != nil, isTake(parts[1]) {
                // "70/broll 1" → nueva escena con su primera toma
                flush()
                scene = parts[0]
                groupTakes = [parts[1]]
                if parts.count == 3 { groupAttrs += " " + parts[2] }
            } else if isTake(line) {
                // toma suelta: sigue el grupo actual, o empieza uno sin escena (continúa la anterior)
                if !groupAttrs.isEmpty { flush() }
                groupTakes.append(line)
            }
        }
        flush()
        return takes
    }

    private static func isHeader(_ l: String) -> Bool {
        l.hasSuffix("Camera Report") || l.hasPrefix("Generated using") || l.hasPrefix("DATE ") || l == "SCENE TAKE"
            || l.hasPrefix("Copyright") || l.hasPrefix("Continued") || l.range(of: #"^Page \d+ of \d+$"#, options: .regularExpression) != nil
    }

    private static let attributeKeys = ["Lens", "Filters", "Color Temp", "Stop", "FPS", "Shutter", "ISO", "Format", "Notes", "Note"]

    private static func startsWithAttribute(_ l: String) -> Bool {
        attributeKeys.contains { l.hasPrefix($0 + " ") }
    }

    private static func isTake(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, t.count <= 12, !t.contains(" ") else { return false }
        return Int(t) != nil || t.range(of: #"^[0-9]+[A-Za-z]?$"#, options: .regularExpression) != nil
            || ["falso", "false", "fs", "pu", "wild", "mos", "nc"].contains(t.lowercased())
    }

    /// "Lens (Supreme Prime 50mm) Filters Hollywood Black Magic 1/2, ND 1.2 Color Temp 5600K FPS 24fps …"
    static func parseAttributes(_ text: String) -> [String: String] {
        var marks: [(key: String, range: Range<String.Index>)] = []
        for k in attributeKeys {
            var search = text.startIndex..<text.endIndex
            while let r = text.range(of: k + " ", range: search) {
                let before = r.lowerBound == text.startIndex ? " " : text[text.index(before: r.lowerBound)]
                if before == " " { marks.append((k, r)) }
                search = r.upperBound..<text.endIndex
            }
        }
        // "Color Temp" contiene "Temp"; "Notes" contiene "Note": quedarse con la coincidencia más larga.
        marks.sort { $0.range.lowerBound < $1.range.lowerBound }
        var out: [String: String] = [:]
        for (i, m) in marks.enumerated() {
            let end = i + 1 < marks.count ? marks[i + 1].range.lowerBound : text.endIndex
            guard m.range.upperBound <= end else { continue }
            var v = String(text[m.range.upperBound..<end]).trimmingCharacters(in: .whitespaces)
            if v.hasPrefix("(") && v.hasSuffix(")") { v = String(v.dropFirst().dropLast()) }
            if !v.isEmpty, out[m.key] == nil { out[m.key] = v }
        }
        return out
    }

    // MARK: Normalización

    /// "26-01" / "26/1" / "26_1" → "26/1"; "70-BROLL" → "70/broll".
    static func normalizeScene(_ s: String) -> String {
        s.lowercased().split(whereSeparator: { "-/_ .".contains($0) }).map { tok -> String in
            if let n = Int(tok) { return String(n) }
            return String(tok)
        }.joined(separator: "/")
    }

    static func normalizeTake(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces).lowercased()
        let digits = t.drop { !$0.isNumber }.prefix { $0.isNumber }
        return Int(digits).map(String.init) ?? t
    }

    /// Escena para mostrar a partir del nombre del sonido: "26-01" → "26/1".
    static func displayScene(fromSound s: String) -> String {
        s.split(whereSeparator: { "-_".contains($0) }).map { tok -> String in
            if let n = Int(tok) { return String(n) }
            return String(tok)
        }.joined(separator: "/")
    }

    private static func sceneMatches(_ a: String, _ b: String) -> Bool {
        let x = normalizeScene(a), y = normalizeScene(b)
        return x == y || x.hasPrefix(y + "/") || y.hasPrefix(x + "/")
    }

    // MARK: Asignación

    struct Summary {
        var bySound = 0
        var byZoeLog = 0
        var uncertain = 0
        var zoeLogRolls: [String] = []
    }

    /// Asigna escena/toma (y lente, filtros, stop de ZoeLog) a los clips del día.
    /// No toca la escena/toma que el usuario escribió a mano.
    @discardableResult
    static func apply(to day: inout DayEntry) -> Summary {
        var summary = Summary()
        let sounds: [(clip: SoundClip, start: Double, end: Double, rank: Int)] = day.sound.flatMap { g in
            g.files.compactMap { s in
                guard let st = s.startSeconds ?? Timecode.seconds(s.timecode, fps: SoundAnalyzer.parseFPS(s.fps)),
                      let d = s.duration, d > 0 else { return nil }
                return (s, st, st + d, soundRank(s, groupLabel: g.label))
            }
        }
        var soundToClips: [String: [String]] = [:]

        // Tomas de ZoeLog de todos los PDFs anexados del día.
        let zoe = day.attachedPDFs.filter { FileManager.default.fileExists(atPath: $0.path) }.flatMap(readZoeLog)
        let zoeByRoll = Dictionary(grouping: zoe, by: { $0.roll.uppercased() })

        for ri in day.rolls.indices {
            // 1. Por timecode con el sonido. Dentro de un rollo, si un WAV se solapa con varios
            //    clips (falsos arranques con el sonido grabando), solo el que más se solapa toma
            //    escena/toma del sonido; los demás quedan como "secundarios" para ZoeLog.
            var bestByClip: [Int: (sound: SoundClip, overlap: Double)] = [:]
            for ci in day.rolls[ri].clips.indices {
                var c = day.rolls[ri].clips[ci]
                if c.sceneSource != "manual" && c.sceneSource != "ALE" {
                    c.scene = nil; c.take = nil; c.sceneSource = nil; c.sceneUncertain = nil
                }
                c.soundFile = nil
                defer { day.rolls[ri].clips[ci] = c }
                guard let cs = Timecode.seconds(c.timecode, fps: c.frameRate) else { continue }
                let ce = Timecode.seconds(c.timecodeEnd, fps: c.frameRate) ?? cs + (c.duration ?? 0)
                let dur = max(ce - cs, 0.1)
                // Entre los WAV que se solapan, manda el sonido directo (con escena, fuera de carpetas de
                // ambiente) y después el que más se solapa: un Zoom de ambiente suele cubrir el clip entero.
                let best = sounds.map { s in (s, min(ce, s.end) - max(cs, s.start)) }
                    .filter { $0.1 >= min(2, dur * 0.3) }
                    .max { ($0.0.rank, $0.1) < ($1.0.rank, $1.1) }
                if let (s, ov) = best {
                    c.soundFile = s.clip.fileName
                    soundToClips[s.clip.fileName, default: []].append(c.fileName)
                    bestByClip[ci] = (s.clip, ov)
                }
            }
            var winner: [String: Int] = [:]   // WAV → clip con más solape en este rollo
            for (ci, b) in bestByClip {
                if let w = winner[b.sound.fileName], bestByClip[w]!.overlap >= b.overlap { continue }
                winner[b.sound.fileName] = ci
            }
            var secondary: [Int: SoundClip] = [:]
            for (ci, b) in bestByClip {
                guard day.rolls[ri].clips[ci].sceneSource == nil, let sc = b.sound.scene else { continue }
                if winner[b.sound.fileName] == ci {
                    day.rolls[ri].clips[ci].scene = displayScene(fromSound: sc)
                    day.rolls[ri].clips[ci].take = b.sound.take.map(normalizeTake)
                    day.rolls[ri].clips[ci].sceneSource = "sonido"
                    summary.bySound += 1
                } else {
                    secondary[ci] = b.sound
                }
            }

            // 2. Por orden de ZoeLog
            guard let rollKey = zoeRollKey(for: day.rolls[ri], in: Array(zoeByRoll.keys)), let list = zoeByRoll[rollKey] else {
                // Sin camera report: los secundarios usan el sonido, marcados para revisar.
                for (ci, snd) in secondary where day.rolls[ri].clips[ci].sceneSource == nil {
                    day.rolls[ri].clips[ci].scene = snd.scene.map(displayScene(fromSound:))
                    day.rolls[ri].clips[ci].take = snd.take.map(normalizeTake)
                    day.rolls[ri].clips[ci].sceneSource = "sonido"
                    day.rolls[ri].clips[ci].sceneUncertain = true
                    summary.bySound += 1; summary.uncertain += 1
                }
                continue
            }
            summary.zoeLogRolls.append(rollKey)
            func knownToZoe(_ scene: String?) -> Bool {
                guard let scene else { return false }
                return list.contains { sceneMatches($0.scene, scene) }
            }
            let order = day.rolls[ri].clips.indices.sorted {
                let a = day.rolls[ri].clips[$0], b = day.rolls[ri].clips[$1]
                return (Timecode.seconds(a.timecode, fps: a.frameRate) ?? 0, a.fileName) < (Timecode.seconds(b.timecode, fps: b.frameRate) ?? 0, b.fileName)
            }
            let countsMatch = list.count == order.count
            // Para alinear, una escena que ZoeLog no conoce (p. ej. el nombre del ambiente
            // que grabó sonido) cuenta como "sin dato".
            let clips = order.map { idx -> ClipInfo in
                var c = day.rolls[ri].clips[idx]
                if c.sceneSource == "sonido", !knownToZoe(c.scene) { c.scene = nil; c.take = nil }
                return c
            }
            let pairs = align(clips: clips, takes: list)
            for (k, ci) in order.enumerated() {
                var c = day.rolls[ri].clips[ci]
                defer { day.rolls[ri].clips[ci] = c }
                if let i = pairs[k] {
                    let t = list[i]
                    if c.sceneSource == nil || (c.sceneSource == "sonido" && !knownToZoe(c.scene)) {
                        // Sin sonido, falso arranque o escena que el camera report no tiene:
                        // manda el orden de ZoeLog.
                        if c.sceneSource == "sonido" { summary.bySound -= 1 }
                        c.scene = t.scene
                        c.take = t.take
                        c.sceneSource = "ZoeLog"
                        c.sceneUncertain = countsMatch ? nil : true
                        summary.byZoeLog += 1
                        if !countsMatch { summary.uncertain += 1 }
                    } else if c.sceneSource == "sonido", let sc = c.scene, sceneMatches(t.scene, sc), normalizeTake(t.take) == normalizeTake(c.take ?? "") {
                        c.scene = t.scene   // mismo plano: usar el nombre de ZoeLog (p. ej. "70/broll")
                    }
                    c.lens = t.lens ?? c.lens
                    c.filters = t.filters ?? c.filters
                    c.stop = t.stop ?? c.stop
                    if c.whiteBalance == nil { c.whiteBalance = t.colorTemp }
                } else if c.sceneSource == nil, let snd = secondary[ci] {
                    // Falso arranque que ZoeLog no lista: queda con el sonido, para revisar.
                    c.scene = snd.scene.map(displayScene(fromSound:))
                    c.take = snd.take.map(normalizeTake)
                    c.sceneSource = "sonido"
                    c.sceneUncertain = true
                    summary.bySound += 1; summary.uncertain += 1
                }
                // Toma que ZoeLog no lista: hereda lente/filtros/stop de la misma escena.
                if c.lens == nil, let sc = c.scene, let t = list.first(where: { sceneMatches($0.scene, sc) }) {
                    if normalizeScene(sc) != normalizeScene(t.scene), normalizeScene(sc).hasPrefix(normalizeScene(t.scene) + "/") {
                        c.scene = t.scene   // "35/broll/1" (sonido) → "35/broll" (ZoeLog)
                    }
                    c.lens = t.lens
                    c.filters = c.filters ?? t.filters
                    c.stop = c.stop ?? t.stop
                    if c.whiteBalance == nil { c.whiteBalance = t.colorTemp }
                }
            }
        }

        // Clips de cámara de cada archivo de sonido
        for gi in day.sound.indices {
            for fi in day.sound[gi].files.indices {
                let name = day.sound[gi].files[fi].fileName
                day.sound[gi].files[fi].cameraClips = soundToClips[name]
            }
        }
        return summary
    }

    /// Carpeta o archivo de ambiente (AMB, Audio-AMB_FOLDER02, ambiente, room tone…).
    static func isAmbient(_ text: String) -> Bool {
        let tokens = text.lowercased().split { !$0.isLetter }
        return tokens.contains { ["amb", "ambient", "ambiente", "ambience", "ambiance", "roomtone", "wild"].contains($0) }
            || text.lowercased().contains("room tone")
    }

    /// Prioridad de un WAV para un clip: 2 = sonido directo con escena, 1 = sin escena, 0 = ambiente.
    static func soundRank(_ s: SoundClip, groupLabel: String) -> Int {
        if isAmbient(groupLabel) || isAmbient(s.fileName) { return 0 }
        return (s.scene?.isEmpty == false) ? 2 : 1
    }

    /// Alinea la secuencia de clips (en orden de timecode) con la de tomas de ZoeLog
    /// (Needleman–Wunsch). Los clips ya identificados por sonido anclan la alineación;
    /// los demás toman la toma que les queda enfrente. Devuelve, por clip, el índice de la toma o nil.
    static func align(clips: [ClipInfo], takes: [ZoeTake]) -> [Int?] {
        let n = clips.count, m = takes.count
        guard n > 0, m > 0 else { return Array(repeating: nil, count: n) }
        func score(_ c: ClipInfo, _ t: ZoeTake) -> Int {
            guard let sc = c.scene else { return 0 }            // sin dato: neutro
            guard sceneMatches(t.scene, sc) else { return -3 }
            return normalizeTake(t.take) == normalizeTake(c.take ?? "") ? 4 : 1
        }
        let gap = -1
        var dp = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        for i in 0...n { dp[i][0] = i * gap }
        for j in 0...m { dp[0][j] = j * gap }
        for i in 1...n {
            for j in 1...m {
                dp[i][j] = max(dp[i - 1][j - 1] + score(clips[i - 1], takes[j - 1]), dp[i - 1][j] + gap, dp[i][j - 1] + gap)
            }
        }
        var result = [Int?](repeating: nil, count: n)
        var i = n, j = m
        while i > 0 && j > 0 {
            if dp[i][j] == dp[i - 1][j - 1] + score(clips[i - 1], takes[j - 1]) {
                result[i - 1] = j - 1; i -= 1; j -= 1
            } else if dp[i][j] == dp[i - 1][j] + gap {
                i -= 1
            } else {
                j -= 1
            }
        }
        return result
    }

    /// Rollo de ZoeLog ("A014") que corresponde a la carpeta (Main_A014APFV) o a sus clips (A014C001…).
    static func zoeRollKey(for roll: FolderEntry, in keys: [String]) -> String? {
        let folder = roll.url.lastPathComponent.uppercased()
        if let k = keys.first(where: { folder.contains($0) }) { return k }
        let names = roll.clips.map { $0.fileName.uppercased() }
        return keys.first { k in !names.isEmpty && names.filter { $0.hasPrefix(k) }.count * 2 > names.count }
    }
}
