import Foundation
import PDFKit

/// Reconoce la estructura de un día de rodaje: rollos de cámara, carpetas de
/// sonido, camera reports PDF y reportes de copia de Bitmatch. Solo lee.
enum DayScanner {
    static let audioExtensions: Set<String> = ["wav", "bwf"]

    /// Carpetas que solo agrupan rollos (01_CAMERA, CAM, VIDEO…).
    private static let containerPattern = #"^(\d+[ _-]?)?(camera|cameras|camara|cámara|camaras|cámaras|cam|cams|video|videos|footage|media)$"#
    /// Carpetas que no se recorren.
    private static let skippedFolders: Set<String> = ["ascmhl", "avf_info", "thmbnl", "sub", "general"]

    struct Structure {
        var rolls: [URL] = []
        var soundGroups: [(url: URL, label: String)] = []
        var pdfs: [URL] = []
        var bitmatchReports: [URL] = []
    }

    // MARK: Nombre del día

    /// "D08_20261126" → (8, 26-11-2026). También "DIA 3", "Day_12", o cualquier nombre con una fecha AAAAMMDD.
    static func parseDayName(_ name: String) -> (number: Int?, date: Date?) {
        var number: Int?
        if let r = name.range(of: #"^(d|dia|día|day)[ _-]?(\d{1,3})(?!\d)"#, options: [.regularExpression, .caseInsensitive]) {
            number = Int(name[r].filter(\.isNumber))
        }
        var date: Date?
        if let r = name.range(of: #"(19|20)\d{6}"#, options: .regularExpression) {
            let f = DateFormatter()
            f.dateFormat = "yyyyMMdd"
            f.locale = Locale(identifier: "en_US_POSIX")
            date = f.date(from: String(name[r]))
        }
        return (number, date)
    }

    static func isDayFolderName(_ name: String) -> Bool {
        parseDayName(name).number != nil
    }

    /// Si `url` contiene subcarpetas de días (D01_…, D02_…), las devuelve ordenadas.
    static func dayFolders(in url: URL) -> [URL] {
        let children = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey],
                                                                     options: [.skipsHiddenFiles])) ?? []
        return children.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && isDayFolderName($0.lastPathComponent)
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    // MARK: Estructura

    static func scan(day: URL) -> Structure {
        var s = Structure()
        let fm = FileManager.default
        let dayPath = day.standardizedFileURL.path
        var rollSet: [String: URL] = [:]
        var soundSet: [String: URL] = [:]

        guard let e = fm.enumerator(at: day, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                                    options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return s }
        for case let url as URL in e {
            let name = url.lastPathComponent
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            if isDir {
                if skippedFolders.contains(name.lowercased()) { e.skipDescendants() }
                continue
            }
            guard !name.hasPrefix("._") else { continue }
            let ext = url.pathExtension.lowercased()
            let parent = url.deletingLastPathComponent()

            if ext == "json", name.hasPrefix("BitMatch_Report") {
                s.bitmatchReports.append(url)
            } else if ext == "pdf", !name.hasPrefix("BitMatch_Report"),
                      parent.standardizedFileURL.path == dayPath || parent.lastPathComponent.lowercased() == "reports" {
                // Camera reports en la carpeta del día y documentos propios en Reports (p. ej. un reporte aclaratorio).
                if isOwnReport(url) { continue }
                s.pdfs.append(url)
            } else if parent.lastPathComponent.lowercased() == "reports" {
                continue
            } else if ClipAnalyzer.videoExtensions.contains(ext) {
                let roll = rollFolder(for: url, day: day)
                rollSet[roll.standardizedFileURL.path] = roll
            } else if audioExtensions.contains(ext) {
                soundSet[parent.standardizedFileURL.path] = parent
            }
        }
        let sorter: (URL, URL) -> Bool = { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        s.rolls = rollSet.values.sorted(by: sorter)
        s.soundGroups = soundSet.values.sorted(by: sorter).map { ($0, relative($0, to: day)) }
        s.pdfs.sort(by: sorter)
        s.bitmatchReports.sort(by: sorter)
        return s
    }

    /// El rollo de un clip: la primera carpeta bajo el día, saltando carpetas
    /// contenedoras como 01_CAMERA. D08/01_CAMERA/Main_A014APFV/x.mxf → Main_A014APFV;
    /// D08/01_CAMERA/B-Cam/M4ROOT/CLIP/x.MP4 → B-Cam.
    static func rollFolder(for file: URL, day: URL) -> URL {
        let dayComps = day.standardizedFileURL.pathComponents
        let comps = file.standardizedFileURL.deletingLastPathComponent().pathComponents
        guard comps.count > dayComps.count, Array(comps.prefix(dayComps.count)) == dayComps else {
            return file.deletingLastPathComponent()
        }
        var rel = Array(comps.dropFirst(dayComps.count))
        var base = day
        while let first = rel.first, rel.count > 1,
              first.range(of: containerPattern, options: [.regularExpression, .caseInsensitive]) != nil {
            base = base.appendingPathComponent(first, isDirectory: true)
            rel.removeFirst()
        }
        guard let first = rel.first else { return file.deletingLastPathComponent() }
        return base.appendingPathComponent(first, isDirectory: true)
    }

    static func relative(_ url: URL, to base: URL) -> String {
        let b = base.standardizedFileURL.path
        let p = url.standardizedFileURL.path
        return p.hasPrefix(b + "/") ? String(p.dropFirst(b.count + 1)) : url.lastPathComponent
    }

    // MARK: PDFs

    /// PDF exportado por esta app (nunca se anexa a un reporte).
    static func isOwnReport(_ url: URL) -> Bool {
        guard let doc = CGPDFDocument(url as CFURL) else { return false }
        if let info = doc.info {
            var ref: CGPDFStringRef?
            if CGPDFDictionaryGetString(info, "Creator", &ref), let r = ref,
               let creator = CGPDFStringCopyTextString(r) as String?, creator == PDFExporter.ownCreator { return true }
        }
        // Reportes exportados antes de tener la marca: buscar el pie "Generado el … con …".
        guard let pdf = PDFDocument(url: url) else { return false }
        for i in 0..<min(pdf.pageCount, 80) {
            if let t = pdf.page(at: i)?.string, t.contains("con Reportes Video") || t.contains("con DMReport"), t.contains("Generado el") { return true }
        }
        return false
    }

    /// Fecha escrita en el nombre de un archivo (2026-11-21, 20261121, 21-11-2026).
    static func dateInName(_ name: String) -> Date? {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        for (pattern, format) in [(#"(19|20)\d{2}-\d{2}-\d{2}"#, "yyyy-MM-dd"), (#"(19|20)\d{6}"#, "yyyyMMdd"), (#"\d{2}-\d{2}-(19|20)\d{2}"#, "dd-MM-yyyy")] {
            if let r = name.range(of: pattern, options: .regularExpression) {
                f.dateFormat = format
                if let d = f.date(from: String(name[r])) { return d }
            }
        }
        return nil
    }

    // MARK: Reportes de Bitmatch

    static func readBitmatchReport(_ url: URL) -> VerificationRecord? {
        guard let data = try? Data(contentsOf: url), data.count < 200_000_000,
              let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let source = j["source"] as? [String: Any] ?? [:]
        let stats = j["statistics"] as? [String: Any] ?? [:]
        let verification = j["verification"] as? [String: Any] ?? [:]
        let scope = verification["scope"] as? [String: Any] ?? [:]
        let performance = j["performance"] as? [String: Any] ?? [:]
        let destinations = (j["destinations"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
        let results = j["results"] as? [[String: Any]] ?? []
        var folders = Set<String>()
        var excluded = 0, verifiedTotal = 0, failedTotal = 0
        var perDest = destinations.map { VerificationRecord.DestinationResult(name: volumeName($0), path: $0, verified: 0, failed: 0) }
        for r in results {
            guard let t = r["target"] as? String else { continue }
            folders.insert((t as NSString).deletingLastPathComponent)
            let status = (r["status"] as? String ?? "").lowercased()
            // Archivos ._ de macOS que Bitmatch excluye a propósito: no son material ni fallos.
            if status.contains("excluded") || status.contains("⏭") { excluded += 1; continue }
            let ok = status.contains("verified") || status.contains("✅")
            if ok { verifiedTotal += 1 } else { failedTotal += 1 }
            if let i = perDest.firstIndex(where: { t.hasPrefix($0.path + "/") }) {
                if ok { perDest[i].verified += 1 } else { perDest[i].failed += 1 }
            }
        }
        let iso = ISO8601DateFormatter()
        let ts = (j["timestamp"] as? String).flatMap { iso.date(from: $0) }
        let sourcePath = source["path"] as? String ?? ""
        let int: (Any?) -> Int = { ($0 as? NSNumber)?.intValue ?? 0 }
        return VerificationRecord(
            reportFile: url.lastPathComponent,
            sourceName: (source["name"] as? String).flatMap { $0.isEmpty || $0 == "—" ? nil : $0 }
                ?? (sourcePath as NSString).lastPathComponent,
            timestamp: ts,
            fileCount: int(source["fileCount"]),
            totalBytes: (source["totalSize"] as? NSNumber)?.int64Value ?? 0,
            matches: results.isEmpty ? int(stats["matches"]) : verifiedTotal,
            issues: results.isEmpty ? int(stats["issues"]) : failedTotal,
            totalResults: results.isEmpty ? int(stats["totalFiles"]) : verifiedTotal + failedTotal,
            safeToErase: j["safeToErase"] as? Bool ?? false,
            algorithm: verification["algorithm"] as? String,
            mode: scope["selectedMode"] as? String,
            destinations: destinations,
            targetFolders: folders.sorted(),
            notes: (j["notes"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            durationSeconds: (performance["totalDuration"] as? NSNumber)?.doubleValue,
            destinationResults: perDest
        )
    }

    /// "/Volumes/DISCO_A/D08/01_CAMERA" → "DISCO_A".
    static func volumeName(_ path: String) -> String {
        let c = (path as NSString).pathComponents
        if c.count > 2, c[1] == "Volumes" { return c[2] }
        return "Disco interno"
    }

    // MARK: ALE (Avid Log Exchange, p. ej. ARRI)

    /// Filas del ALE indexadas por nombre de archivo y por nombre de clip (en minúsculas).
    static func readALE(_ url: URL) -> [String: [String: String]] {
        guard let text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else { return [:] }
        let lines = text.components(separatedBy: .newlines)
        guard let ci = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "Column" }),
              ci + 1 < lines.count,
              let di = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "Data" }) else { return [:] }
        let headers = lines[ci + 1].components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        var out: [String: [String: String]] = [:]
        for line in lines[(di + 1)...] where !line.trimmingCharacters(in: .whitespaces).isEmpty {
            let values = line.components(separatedBy: "\t")
            var row: [String: String] = [:]
            for (i, h) in headers.enumerated() where i < values.count {
                let v = values[i].trimmingCharacters(in: .whitespaces)
                if !v.isEmpty { row[h] = v }
            }
            if let f = row["source file"] { out[f.lowercased()] = row }
            if let n = row["name"] { out[n.lowercased()] = row }
        }
        return out
    }

    static func findALE(in folder: URL) -> URL? {
        let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return items.filter { $0.pathExtension.lowercased() == "ale" && !$0.lastPathComponent.hasPrefix("._") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }.first
    }

    /// Completa un clip con los datos del ALE (timecode, cámara, ISO, WB, shutter, lente, look…).
    static func apply(ale rows: [String: [String: String]], to clip: inout ClipInfo) {
        let stem = (clip.fileName as NSString).deletingPathExtension.lowercased()
        guard let r = rows[clip.fileName.lowercased()] ?? rows[stem] else { return }
        func v(_ k: String) -> String? { r[k].flatMap { $0.isEmpty ? nil : $0 } }
        clip.timecode = v("start") ?? clip.timecode
        clip.timecodeEnd = v("end") ?? clip.timecodeEnd
        clip.cameraMake = v("manufacturer") ?? clip.cameraMake
        clip.cameraModel = v("camera_model") ?? clip.cameraModel
        if let codec = v("original_video") { clip.codec = codec }
        if clip.width == nil, let w = v("frame_width").flatMap(Int.init) { clip.width = w }
        if clip.height == nil, let h = v("frame_height").flatMap(Int.init) { clip.height = h }
        let fps = v("project_fps").flatMap(Double.init) ?? v("fps").flatMap(Double.init)
        if clip.frameRate == nil { clip.frameRate = fps }
        if clip.duration == nil, let d = v("duration"), let f = fps ?? clip.frameRate { clip.duration = seconds(fromTimecode: d, fps: f) }
        clip.iso = v("exposure_index").map { $0.hasSuffix("EI") ? $0 : "\($0) EI" } ?? clip.iso
        clip.whiteBalance = v("white_balance").map { Int($0) != nil ? "\($0)K" : $0 } ?? clip.whiteBalance
        clip.shutter = v("shutter_angle").map { s in Double(s).map { "\(Format.fps($0))°" } ?? s } ?? clip.shutter
        clip.lens = v("lens_type") ?? clip.lens
        clip.look = v("look_name") ?? clip.look
        clip.scene = v("scene") ?? clip.scene
        clip.take = v("take") ?? clip.take
        clip.gamma = v("gamma") ?? clip.gamma
        if clip.scene != nil, clip.sceneSource == nil { clip.sceneSource = "ALE" }
    }

    static func seconds(fromTimecode tc: String, fps: Double) -> Double? {
        let p = tc.split(whereSeparator: { $0 == ":" || $0 == ";" }).compactMap { Double($0) }
        guard p.count == 4, fps > 0 else { return nil }
        return p[0] * 3600 + p[1] * 60 + p[2] + p[3] / fps.rounded()
    }
}
