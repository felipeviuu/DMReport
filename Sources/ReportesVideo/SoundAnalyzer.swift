import Foundation

/// Lee los metadatos de archivos WAV/BWF (chunks fmt, bext e iXML) sin leer el audio.
/// Funciona con grabadores Sound Devices, Zoom, Zaxcom, etc.
enum SoundAnalyzer {

    static func findSoundFiles(in folder: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return items.filter { DayScanner.audioExtensions.contains($0.pathExtension.lowercased()) && !$0.lastPathComponent.hasPrefix("._") }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func analyze(_ url: URL) -> SoundClip {
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
        var clip = SoundClip(fileName: url.lastPathComponent, fileSize: size)
        guard let h = try? FileHandle(forReadingFrom: url) else { clip.error = "No se pudo abrir"; return clip }
        defer { try? h.close() }

        func read(_ n: Int) -> Data? {
            guard let d = try? h.read(upToCount: n), d.count == n else { return nil }
            return d
        }
        guard let header = read(12) else { clip.error = "Archivo vacío"; return clip }
        let riff = String(data: header.prefix(4), encoding: .ascii)
        guard riff == "RIFF" || riff == "RF64" || riff == "BW64",
              String(data: header[8..<12], encoding: .ascii) == "WAVE" else { clip.error = "No es un WAV"; return clip }

        var dataSize: UInt64?
        var ds64DataSize: UInt64?
        var blockAlign = 0
        var bext: Data?
        var ixml: String?
        var offset: UInt64 = 12
        var chunks = 0

        while chunks < 200, let ch = read(8) {
            chunks += 1
            let id = String(data: ch.prefix(4), encoding: .ascii) ?? ""
            let sz = UInt64(ch.le32(4))
            offset += 8
            switch id {
            case "fmt ":
                if let f = read(Int(min(sz, 64))) {
                    clip.channels = Int(f.le16(2))
                    clip.sampleRate = Int(f.le32(4))
                    blockAlign = Int(f.le16(12))
                    clip.bitDepth = Int(f.le16(14))
                }
            case "ds64":
                if let f = read(Int(min(sz, 28))), f.count >= 16 { ds64DataSize = f.le64(8) }
            case "bext":
                bext = read(Int(min(sz, 1_000_000)))
            case "iXML":
                if let d = read(Int(min(sz, 2_000_000))) {
                    ixml = String(data: d, encoding: .utf8) ?? String(data: d, encoding: .isoLatin1)
                }
            case "data":
                dataSize = sz == 0xFFFF_FFFF ? ds64DataSize : sz
            default:
                break
            }
            // Salta al siguiente chunk (los chunks se alinean a 2 bytes).
            let chunkSize = (id == "data" && sz == 0xFFFF_FFFF) ? (ds64DataSize ?? 0) : sz
            offset += chunkSize + (chunkSize & 1)
            guard (try? h.seek(toOffset: offset)) != nil else { break }
        }

        if let size = dataSize, let sr = clip.sampleRate, sr > 0 {
            let align = blockAlign > 0 ? blockAlign : max(1, (clip.channels ?? 1) * (clip.bitDepth ?? 16) / 8)
            clip.duration = Double(size) / Double(align) / Double(sr)
        }

        // bext: descripción "sSCENE=…\r\nsTAKE=…", fecha/hora y referencia de tiempo.
        var timeReference: UInt64?
        var bextFields: [String: String] = [:]
        if let b = bext, b.count >= 346 {
            let desc = String(data: b.prefix(256), encoding: .ascii)?.replacingOccurrences(of: "\0", with: "") ?? ""
            for line in desc.components(separatedBy: CharacterSet(charactersIn: "\r\n")) {
                let kv = line.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { bextFields[kv[0].lowercased()] = kv[1].trimmingCharacters(in: .whitespaces) }
            }
            let date = String(data: b[320..<330], encoding: .ascii)?.trimmingCharacters(in: .controlCharacters) ?? ""
            let time = String(data: b[330..<338], encoding: .ascii)?.trimmingCharacters(in: .controlCharacters) ?? ""
            if !date.isEmpty { clip.recordDate = date + (time.isEmpty ? "" : " " + time) }
            timeReference = b.le64(338)
        }

        // iXML (preferido) con respaldo en bext.
        if let x = ixml {
            clip.project = tag("PROJECT", in: x)
            clip.scene = tag("SCENE", in: x)
            clip.take = tag("TAKE", in: x)
            clip.tape = tag("TAPE", in: x)
            clip.note = tag("NOTE", in: x)
            clip.circled = tag("CIRCLED", in: x)?.uppercased() == "TRUE"
            clip.fps = tag("TIMECODE_RATE", in: x)
            clip.trackNames = tags("NAME", inside: "TRACK", in: x)
            if let hi = tag("TIMESTAMP_SAMPLES_SINCE_MIDNIGHT_HI", in: x).flatMap(UInt64.init),
               let lo = tag("TIMESTAMP_SAMPLES_SINCE_MIDNIGHT_LO", in: x).flatMap(UInt64.init) {
                timeReference = (hi << 32) | lo
            }
            if let flag = tag("TIMECODE_FLAG", in: x), flag.uppercased() == "DF" { clip.fps = (clip.fps ?? "") + " DF" }
        }
        clip.scene = clip.scene ?? bextFields["sscene"]
        clip.take = clip.take ?? bextFields["stake"]
        clip.tape = clip.tape ?? bextFields["stape"]
        clip.note = clip.note ?? bextFields["snote"]
        if bextFields["scircled"]?.uppercased() == "TRUE" { clip.circled = true }
        if clip.trackNames.isEmpty {
            clip.trackNames = (1...64).compactMap { bextFields["strk\($0)"] }.filter { !$0.isEmpty }
        }
        if clip.fps == nil, let speed = bextFields["sspeed"] {   // "024.000-ND"
            clip.fps = speed.split(separator: "-").first.flatMap { Double($0) }.map { Format.fps($0) }
        }
        if clip.note?.isEmpty == true { clip.note = nil }

        // Timecode de inicio a partir de las muestras desde medianoche.
        if let tr = timeReference, let sr = clip.sampleRate, sr > 0 {
            clip.startSeconds = Double(tr) / Double(sr)
            let fps = parseFPS(clip.fps) ?? 24
            let frames = Int64((Double(tr) / Double(sr) * fps).rounded(.down))
            let dropFrame = clip.fps?.contains("DF") == true
            clip.timecode = ClipAnalyzer.formatTimecode(frame: frames, fps: Int64(fps.rounded()), dropFrame: false)
            if dropFrame { clip.timecode = clip.timecode.map { String($0.dropLast(3)) + ";" + $0.suffix(2) } }
        }
        return clip
    }

    /// "24/1", "30000/1001", "25", "23.976" → fps.
    static func parseFPS(_ s: String?) -> Double? {
        guard let s = s?.replacingOccurrences(of: "DF", with: "").trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        let p = s.split(separator: "/").compactMap { Double($0) }
        if p.count == 2, p[1] > 0 { return p[0] / p[1] }
        return Double(s)
    }

    private static func tag(_ name: String, in xml: String) -> String? {
        guard let r = xml.range(of: "<\(name)>([^<]*)</\(name)>", options: .regularExpression) else { return nil }
        let v = xml[r].dropFirst(name.count + 2).dropLast(name.count + 3)
        let s = String(v).trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : unescape(s)
    }

    private static func tags(_ name: String, inside parent: String, in xml: String) -> [String] {
        var out: [String] = []
        var rest = xml[...]
        while let open = rest.range(of: "<\(parent)>"), let close = rest.range(of: "</\(parent)>", range: open.upperBound..<rest.endIndex) {
            if let v = tag(name, in: String(rest[open.upperBound..<close.lowerBound])) { out.append(v) }
            rest = rest[close.upperBound...]
        }
        return out
    }

    private static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

private extension Data {
    func le16(_ at: Int) -> UInt16 {
        guard count >= at + 2 else { return 0 }
        return UInt16(self[startIndex + at]) | UInt16(self[startIndex + at + 1]) << 8
    }
    func le32(_ at: Int) -> UInt32 {
        guard count >= at + 4 else { return 0 }
        return (0..<4).reduce(UInt32(0)) { $0 | UInt32(self[startIndex + at + $1]) << (8 * $1) }
    }
    func le64(_ at: Int) -> UInt64 {
        guard count >= at + 8 else { return 0 }
        return (0..<8).reduce(UInt64(0)) { $0 | UInt64(self[startIndex + at + $1]) << (8 * $1) }
    }
}
