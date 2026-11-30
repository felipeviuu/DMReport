import Foundation

/// Datos generales del reporte (encabezado).
struct ProjectInfo: Codable, Equatable {
    var title: String = "Reporte de clips"
    var production: String = ""
    var client: String = ""
    var company: String = ""
    var operatorName: String = ""
    var date: Date = Date()
    var notes: String = ""
}

/// Un día de rodaje (p. ej. la carpeta D08_20261126) con sus rollos de
/// cámara, su sonido, las verificaciones de copia y los camera reports PDF.
struct DayEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var url: URL
    var label: String
    var dayNumber: Int?
    var date: Date?
    var notes: String = ""
    var rolls: [FolderEntry] = []
    var sound: [SoundGroup] = []
    var verifications: [VerificationRecord] = []
    /// PDFs que se anexan al reporte del día (camera reports de ZoeLog, etc.).
    var attachedPDFs: [URL] = []
    /// PDFs detectados que el usuario quitó; no se vuelven a agregar solos.
    var dismissedPDFs: [String] = []
    var analyzed = false

    init(url: URL) {
        self.url = url
        let info = DayScanner.parseDayName(url.lastPathComponent)
        self.dayNumber = info.number
        self.date = info.date
        self.label = info.number.map { "Día \($0)" } ?? url.lastPathComponent
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        url = try c.decode(URL.self, forKey: .url)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? url.lastPathComponent
        dayNumber = try c.decodeIfPresent(Int.self, forKey: .dayNumber)
        date = try c.decodeIfPresent(Date.self, forKey: .date)
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        rolls = try c.decodeIfPresent([FolderEntry].self, forKey: .rolls) ?? []
        sound = try c.decodeIfPresent([SoundGroup].self, forKey: .sound) ?? []
        verifications = try c.decodeIfPresent([VerificationRecord].self, forKey: .verifications) ?? []
        attachedPDFs = try c.decodeIfPresent([URL].self, forKey: .attachedPDFs) ?? []
        dismissedPDFs = try c.decodeIfPresent([String].self, forKey: .dismissedPDFs) ?? []
        analyzed = try c.decodeIfPresent(Bool.self, forKey: .analyzed) ?? false
    }

    var clipCount: Int { rolls.map(\.clips.count).reduce(0, +) }
    var totalDuration: Double { rolls.map(\.totalDuration).reduce(0, +) }
    var totalBytes: Int64 { rolls.map(\.totalBytes).reduce(0, +) }
    var soundCount: Int { sound.map(\.files.count).reduce(0, +) }
    var soundDuration: Double { sound.flatMap(\.files).compactMap(\.duration).reduce(0, +) }

    /// Verificaciones que corresponden a una carpeta (rollo o sonido).
    func verifications(for folder: URL) -> [VerificationRecord] {
        verifications.filter { Self.record($0, covers: folder) }
    }

    /// Verificaciones que no corresponden a ningún rollo ni grupo de sonido.
    var unmatchedVerifications: [VerificationRecord] {
        let folders = rolls.map(\.url) + sound.map(\.url)
        return verifications.filter { v in !folders.contains { Self.record(v, covers: $0) } }
    }

    /// Una copia corresponde a la carpeta si sus archivos quedaron dentro de
    /// ella (o, si el disco se montó con otro nombre, en una carpeta con el mismo nombre).
    static func record(_ v: VerificationRecord, covers folder: URL) -> Bool {
        let base = folder.standardizedFileURL.path
        if v.targetFolders.contains(where: { $0 == base || $0.hasPrefix(base + "/") }) { return true }
        // Copias hechas antes de reorganizar carpetas (p. ej. /Volumes/DISCO_B/Dia 5/Main_A009APFV):
        // se emparejan por el nombre de la carpeta del rollo.
        let name = "/" + folder.lastPathComponent
        return v.targetFolders.contains { $0.hasSuffix(name) || $0.contains(name + "/") }
    }

    var displayDate: String? { date.map { Format.dateOnly.string(from: $0) } }

    /// Aviso si la fecha en el nombre de un PDF anexado no coincide con la del día.
    func dateMismatch(for pdf: URL) -> String? {
        guard let day = date, let d = DayScanner.dateInName(pdf.lastPathComponent),
              !Calendar.current.isDate(d, inSameDayAs: day) else { return nil }
        return "La fecha del archivo (\(Format.shortDate.string(from: d))) no coincide con la del día (\(Format.shortDate.string(from: day)))"
    }

    /// Carpetas (rollos y sonido) con copia verificada o confirmada por el DIT, sobre las que tienen algún dato de copia.
    var copyStatus: (ok: Int, total: Int) {
        var ok = 0, total = 0
        for r in rolls {
            let v = verifications(for: r.url)
            let manual = !r.manualVerification.trimmingCharacters(in: .whitespaces).isEmpty
            guard manual || !v.isEmpty else { continue }
            total += 1
            if manual || v.allSatisfy(\.isOK) { ok += 1 }
        }
        for g in sound {
            let v = verifications(for: g.url)
            guard !v.isEmpty else { continue }
            total += 1
            if v.allSatisfy(\.isOK) { ok += 1 }
        }
        return (ok, total)
    }
}

/// Un rollo / tarjeta de cámara (una carpeta con clips), con los datos que escribe el usuario.
struct FolderEntry: Identifiable, Codable, Equatable {
    var id = UUID()
    var url: URL
    var label: String
    var camera: String = ""
    var roll: String = ""
    var location: String = ""
    var shootDate: String = ""
    var notes: String = ""
    var clips: [ClipInfo] = []
    var analyzed = false
    /// Nombre del ALE usado para los metadatos, si había.
    var aleFile: String?
    /// Confirmación escrita por el DIT (p. ej. re-verificado con BitMatch Check contra el MHL).
    var manualVerification: String = ""

    init(url: URL) {
        self.url = url
        self.label = url.lastPathComponent
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        url = try c.decode(URL.self, forKey: .url)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? url.lastPathComponent
        camera = try c.decodeIfPresent(String.self, forKey: .camera) ?? ""
        roll = try c.decodeIfPresent(String.self, forKey: .roll) ?? ""
        location = try c.decodeIfPresent(String.self, forKey: .location) ?? ""
        shootDate = try c.decodeIfPresent(String.self, forKey: .shootDate) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        clips = try c.decodeIfPresent([ClipInfo].self, forKey: .clips) ?? []
        analyzed = try c.decodeIfPresent(Bool.self, forKey: .analyzed) ?? false
        aleFile = try c.decodeIfPresent(String.self, forKey: .aleFile)
        manualVerification = try c.decodeIfPresent(String.self, forKey: .manualVerification) ?? ""
    }

    var totalDuration: Double { clips.compactMap(\.duration).reduce(0, +) }
    var totalBytes: Int64 { clips.map(\.fileSize).reduce(0, +) }
}

/// Información técnica de un clip de video.
struct ClipInfo: Identifiable, Codable, Equatable {
    var id = UUID()
    var fileName: String
    var relativePath: String
    var fileSize: Int64
    var fileDate: Date?
    var duration: Double?
    var width: Int?
    var height: Int?
    var codec: String?
    var frameRate: Double?
    var timecode: String?
    var timecodeEnd: String?
    var creationDate: Date?
    var cameraMake: String?
    var cameraModel: String?
    var audioChannels: Int?
    var audioSampleRate: Double?
    var bitrate: Double?          // bits por segundo
    // Datos de cámara (ALE / metadatos)
    var iso: String?
    var whiteBalance: String?
    var shutter: String?
    var lens: String?
    var look: String?
    var scene: String?
    var take: String?
    var gamma: String?            // curva de la cámara (p. ej. LOG-C)
    var filters: String?          // de ZoeLog
    var stop: String?             // de ZoeLog
    /// De dónde salió la escena/toma: "sonido", "ZoeLog", "ALE" o "manual".
    var sceneSource: String?
    /// La escena/toma se asignó por orden y no coincide el número de tomas: revisar.
    var sceneUncertain: Bool?
    /// Archivo de sonido que se solapa con el clip (por timecode).
    var soundFile: String?
    var thumbnails: [Data] = []   // JPEG
    var userNote: String = ""
    var error: String?

    init(fileName: String, relativePath: String, fileSize: Int64, fileDate: Date?) {
        self.fileName = fileName
        self.relativePath = relativePath
        self.fileSize = fileSize
        self.fileDate = fileDate
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        fileName = try c.decode(String.self, forKey: .fileName)
        relativePath = try c.decodeIfPresent(String.self, forKey: .relativePath) ?? fileName
        fileSize = try c.decodeIfPresent(Int64.self, forKey: .fileSize) ?? 0
        fileDate = try c.decodeIfPresent(Date.self, forKey: .fileDate)
        duration = try c.decodeIfPresent(Double.self, forKey: .duration)
        width = try c.decodeIfPresent(Int.self, forKey: .width)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        codec = try c.decodeIfPresent(String.self, forKey: .codec)
        frameRate = try c.decodeIfPresent(Double.self, forKey: .frameRate)
        timecode = try c.decodeIfPresent(String.self, forKey: .timecode)
        timecodeEnd = try c.decodeIfPresent(String.self, forKey: .timecodeEnd)
        creationDate = try c.decodeIfPresent(Date.self, forKey: .creationDate)
        cameraMake = try c.decodeIfPresent(String.self, forKey: .cameraMake)
        cameraModel = try c.decodeIfPresent(String.self, forKey: .cameraModel)
        audioChannels = try c.decodeIfPresent(Int.self, forKey: .audioChannels)
        audioSampleRate = try c.decodeIfPresent(Double.self, forKey: .audioSampleRate)
        bitrate = try c.decodeIfPresent(Double.self, forKey: .bitrate)
        iso = try c.decodeIfPresent(String.self, forKey: .iso)
        whiteBalance = try c.decodeIfPresent(String.self, forKey: .whiteBalance)
        shutter = try c.decodeIfPresent(String.self, forKey: .shutter)
        lens = try c.decodeIfPresent(String.self, forKey: .lens)
        look = try c.decodeIfPresent(String.self, forKey: .look)
        scene = try c.decodeIfPresent(String.self, forKey: .scene)
        take = try c.decodeIfPresent(String.self, forKey: .take)
        gamma = try c.decodeIfPresent(String.self, forKey: .gamma)
        filters = try c.decodeIfPresent(String.self, forKey: .filters)
        stop = try c.decodeIfPresent(String.self, forKey: .stop)
        sceneSource = try c.decodeIfPresent(String.self, forKey: .sceneSource)
        sceneUncertain = try c.decodeIfPresent(Bool.self, forKey: .sceneUncertain)
        soundFile = try c.decodeIfPresent(String.self, forKey: .soundFile)
        thumbnails = try c.decodeIfPresent([Data].self, forKey: .thumbnails) ?? []
        userNote = try c.decodeIfPresent(String.self, forKey: .userNote) ?? ""
        error = try c.decodeIfPresent(String.self, forKey: .error)
    }

    var resolutionText: String? {
        guard let w = width, let h = height else { return nil }
        return "\(w)×\(h)"
    }

    var cameraText: String? {
        let parts = [cameraMake, cameraModel].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        if parts.count == 2, parts[1].lowercased().hasPrefix(parts[0].lowercased()) { return parts[1] }
        return parts.joined(separator: " ")
    }
}

/// Una carpeta con archivos de sonido (WAV/BWF).
struct SoundGroup: Identifiable, Codable, Equatable {
    var id = UUID()
    var url: URL
    var label: String
    var files: [SoundClip] = []

    init(url: URL, label: String) {
        self.url = url
        self.label = label
    }

    var totalBytes: Int64 { files.map(\.fileSize).reduce(0, +) }
    var totalDuration: Double { files.compactMap(\.duration).reduce(0, +) }
}

/// Un archivo de sonido con sus metadatos BWF / iXML.
struct SoundClip: Identifiable, Codable, Equatable {
    var id = UUID()
    var fileName: String
    var fileSize: Int64
    var duration: Double?
    var sampleRate: Int?
    var bitDepth: Int?
    var channels: Int?
    var scene: String?
    var take: String?
    var tape: String?
    var project: String?
    var circled: Bool = false
    var timecode: String?
    /// Inicio exacto en segundos desde medianoche (de las muestras del BWF), para sincronizar sin redondear a cuadros.
    var startSeconds: Double?
    var fps: String?
    var trackNames: [String] = []
    var note: String?
    var recordDate: String?
    var userNote: String = ""
    var error: String?
    /// Clips de cámara que se solapan con este archivo (por timecode).
    var cameraClips: [String]?
}

/// Resumen de un reporte de copia de Bitmatch (BitMatch_Report_*.json).
struct VerificationRecord: Identifiable, Codable, Equatable {
    var id = UUID()
    var reportFile: String
    var sourceName: String
    var timestamp: Date?
    var fileCount: Int
    var totalBytes: Int64
    var matches: Int
    var issues: Int
    var totalResults: Int
    var safeToErase: Bool
    var algorithm: String?
    var mode: String?
    var destinations: [String]
    /// Carpetas (absolutas) donde quedaron las copias de este reporte.
    var targetFolders: [String]
    var notes: String?
    var durationSeconds: Double?
    /// Resultado por disco de destino (una copia puede estar bien en un disco y fallar en otro).
    var destinationResults: [DestinationResult] = []

    struct DestinationResult: Codable, Equatable {
        var name: String
        var path: String
        var verified: Int
        var failed: Int
        var isOK: Bool { failed == 0 && verified > 0 }
        var text: String { isOK ? "\(name) ✓ \(verified)" : "\(name) ✗ \(failed) fallidos" + (verified > 0 ? " / \(verified) ok" : "") }
    }

    init(reportFile: String, sourceName: String, timestamp: Date?, fileCount: Int, totalBytes: Int64, matches: Int, issues: Int,
         totalResults: Int, safeToErase: Bool, algorithm: String?, mode: String?, destinations: [String], targetFolders: [String],
         notes: String?, durationSeconds: Double?, destinationResults: [DestinationResult]) {
        self.reportFile = reportFile; self.sourceName = sourceName; self.timestamp = timestamp; self.fileCount = fileCount
        self.totalBytes = totalBytes; self.matches = matches; self.issues = issues; self.totalResults = totalResults
        self.safeToErase = safeToErase; self.algorithm = algorithm; self.mode = mode; self.destinations = destinations
        self.targetFolders = targetFolders; self.notes = notes; self.durationSeconds = durationSeconds
        self.destinationResults = destinationResults
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        reportFile = try c.decode(String.self, forKey: .reportFile)
        sourceName = try c.decode(String.self, forKey: .sourceName)
        timestamp = try c.decodeIfPresent(Date.self, forKey: .timestamp)
        fileCount = try c.decodeIfPresent(Int.self, forKey: .fileCount) ?? 0
        totalBytes = try c.decodeIfPresent(Int64.self, forKey: .totalBytes) ?? 0
        matches = try c.decodeIfPresent(Int.self, forKey: .matches) ?? 0
        issues = try c.decodeIfPresent(Int.self, forKey: .issues) ?? 0
        totalResults = try c.decodeIfPresent(Int.self, forKey: .totalResults) ?? 0
        safeToErase = try c.decodeIfPresent(Bool.self, forKey: .safeToErase) ?? false
        algorithm = try c.decodeIfPresent(String.self, forKey: .algorithm)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        destinations = try c.decodeIfPresent([String].self, forKey: .destinations) ?? []
        targetFolders = try c.decodeIfPresent([String].self, forKey: .targetFolders) ?? []
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
        durationSeconds = try c.decodeIfPresent(Double.self, forKey: .durationSeconds)
        destinationResults = try c.decodeIfPresent([DestinationResult].self, forKey: .destinationResults) ?? []
    }

    /// Todas las copias verificadas en todos los destinos.
    var isOK: Bool { issues == 0 && totalResults > 0 && matches >= totalResults }

    var statusText: String {
        if isOK { return safeToErase ? "Verificado · seguro borrar" : "Verificado" }
        let ok = destinationResults.filter(\.isOK).map(\.name)
        let bad = destinationResults.filter { !$0.isOK }.map(\.name)
        if !ok.isEmpty && !bad.isEmpty {
            return "Verificado en \(ok.joined(separator: ", ")) · falló en \(bad.joined(separator: ", "))"
        }
        return issues > 0 ? "\(issues) archivos con problemas" : "Copiado sin verificar"
    }

    /// Primera línea de las notas, corta (Bitmatch a veces guarda notas técnicas largas).
    var shortNote: String? {
        guard let n = notes?.components(separatedBy: .newlines).first?.trimmingCharacters(in: .whitespaces), !n.isEmpty else { return nil }
        return n.count > 70 ? String(n.prefix(67)) + "…" : n
    }
}

enum Timecode {
    /// "09:33:07:22" → segundos desde medianoche.
    static func seconds(_ tc: String?, fps: Double?) -> Double? {
        guard let tc else { return nil }
        let p = tc.split(whereSeparator: { $0 == ":" || $0 == ";" || $0 == "." }).compactMap { Double($0) }
        guard p.count == 4 else { return nil }
        let f = max(1, (fps ?? 24).rounded())
        return p[0] * 3600 + p[1] * 60 + p[2] + p[3] / f
    }
}

enum Format {
    static func duration(_ seconds: Double?) -> String {
        guard let s = seconds, s.isFinite else { return "—" }
        let total = Int(s.rounded())
        let h = total / 3600, m = (total % 3600) / 60, sec = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
    }

    static func bytes(_ b: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
    }

    static func fps(_ f: Double?) -> String {
        guard let f, f > 0 else { return "—" }
        var s = String(format: "%.3f", f)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }

    static func bitrate(_ b: Double?) -> String {
        guard let b, b > 0 else { return "—" }
        return b >= 1_000_000 ? String(format: "%.1f Mb/s", b / 1_000_000) : String(format: "%.0f kb/s", b / 1000)
    }

    static let dateTime: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f
    }()
    static let dateOnly: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .long; f.timeStyle = .none; return f
    }()
    static let shortDate: DateFormatter = {
        let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("d MMM"); return f
    }()
    static let timeOnly: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .none; f.timeStyle = .short; return f
    }()
}
