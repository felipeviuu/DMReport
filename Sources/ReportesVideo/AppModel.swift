import AppKit
import Observation
import UniformTypeIdentifiers

enum SidebarItem: Hashable {
    case project
    case day(UUID)
    case roll(day: UUID, roll: UUID)
    case sound(day: UUID)
    case proxies
}

/// Lo que se guarda (autoguardado y archivos .reportevideo).
struct ProjectFile: Codable {
    var version = 3
    var project: ProjectInfo
    var days: [DayEntry]
    var thumbnailsPerClip: Int
    var lut: LUTSettings
    var proxy: ProxySettings

    init(project: ProjectInfo, days: [DayEntry], thumbnailsPerClip: Int, lut: LUTSettings, proxy: ProxySettings = ProxySettings()) {
        self.project = project
        self.days = days
        self.thumbnailsPerClip = thumbnailsPerClip
        self.lut = lut
        self.proxy = proxy
    }

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        project = try c.decodeIfPresent(ProjectInfo.self, forKey: .project) ?? ProjectInfo()
        days = (try? c.decodeIfPresent([DayEntry].self, forKey: .days)) ?? []
        thumbnailsPerClip = try c.decodeIfPresent(Int.self, forKey: .thumbnailsPerClip) ?? 3
        lut = (try? c.decodeIfPresent(LUTSettings.self, forKey: .lut)) ?? LUTSettings()
        proxy = (try? c.decodeIfPresent(ProxySettings.self, forKey: .proxy)) ?? ProxySettings()
    }
}

@MainActor
@Observable
final class AppModel {
    var project = ProjectInfo()
    var days: [DayEntry] = []
    /// Lo seleccionado en la barra lateral (admite varios con ⌘/⇧-clic).
    var selectedItems: Set<SidebarItem> = [.project]
    /// El elemento que muestra el panel de detalle (nil si hay varios seleccionados).
    var selection: SidebarItem? {
        get { selectedItems.count == 1 ? selectedItems.first : nil }
        set { selectedItems = newValue.map { [$0] } ?? [] }
    }
    /// Días seleccionados en la barra lateral.
    var selectedDayIDs: [UUID] {
        days.map(\.id).filter { selectedItems.contains(.day($0)) }
    }
    var thumbnailsPerClip = 3
    /// LUT del proyecto para las miniaturas (se aplica al mostrar y exportar).
    var lut = LUTSettings() {
        didSet { ThumbGrader.shared.settings = lut }
    }

    // MARK: Proxies (ver AppModel+Proxies.swift)

    /// Cómo se generan los proxies (se guarda con el proyecto).
    var proxySettings = ProxySettings() {
        didSet {
            if oldValue.autoAfterOffload != proxySettings.autoAfterOffload || oldValue.destinationPath != proxySettings.destinationPath {
                updateOffloadWatcher()
            }
        }
    }
    let proxyQueue = ProxyQueue()
    /// Texto de estado de la vigilancia de copias ("Vigilando 2 discos · revisado 18:40").
    var watcherNote: String?
    var proxyEncoders: ProxyPlanner.Encoders?
    var isPlanningProxies = false
    @ObservationIgnored var watcherTask: Task<Void, Never>?
    @ObservationIgnored var seenReports: Set<String> = []
    /// Rollos con copia verificada que esperan análisis para generar sus proxies.
    @ObservationIgnored var pendingAutoRolls: [UUID: Set<String>] = [:]
    /// Proxies desde una tarjeta o carpeta que no está en el reporte: carpeta de sonido elegida y avance de la lectura.
    var looseSoundFolder: URL?
    var looseProgress: LooseProxySource.Progress?
    @ObservationIgnored var looseTask: Task<Void, Never>?

    var isAnalyzing = false
    var isExporting = false
    var progressDone = 0
    var progressTotal = 0
    var progressFile = ""
    var statusMessage: String?
    var errorMessage: String?
    var projectFileURL: URL?

    private var analysisTask: Task<Void, Never>?
    private var autosaveTask: Task<Void, Never>?

    init() {
        if !restoreAutosave() {
            let d = UserDefaults.standard
            project.company = d.string(forKey: "company") ?? ""
            project.operatorName = d.string(forKey: "operator") ?? ""
        }
        proxyQueue.onFinish = { [weak self] done, failed, cancelled in
            self?.proxyQueueFinished(done: done, failed: failed, cancelled: cancelled)
        }
        updateOffloadWatcher()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.autosaveNow(sync: true) }
        }
        // Al conectar o desconectar un disco, se actualiza el estado del origen.
        let wsc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            wsc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.mountTick += 1 }
            }
        }
    }

    // MARK: Origen (disco / carpeta del reporte)

    /// Cambia cuando se conecta o desconecta un disco, para refrescar la vista.
    var mountTick = 0

    /// Un disco o carpeta de donde vienen los días del reporte.
    struct SourceLocation: Identifiable {
        var id: String { path }
        var name: String          // DISCO_A
        var path: String          // /Volumes/DISCO_A
        var volumeName: String?   // disco que la contiene, si la carpeta no es la raíz del disco
        var dayCount: Int
        var connected: Bool
        var isExternal: Bool
    }

    var sources: [SourceLocation] {
        _ = mountTick
        var order: [String] = []
        var groups: [String: [DayEntry]] = [:]
        for d in days {
            let parent = d.url.deletingLastPathComponent().standardizedFileURL.path
            if groups[parent] == nil { order.append(parent) }
            groups[parent, default: []].append(d)
        }
        return order.map { path in
            let comps = (path as NSString).pathComponents
            let isVolume = comps.count >= 3 && comps[1] == "Volumes"
            let volume = isVolume ? comps[2] : nil
            let name = (isVolume && comps.count == 3) ? comps[2] : (path as NSString).lastPathComponent
            let connected = groups[path]!.contains { FileManager.default.fileExists(atPath: $0.url.path) }
            return SourceLocation(name: name, path: path, volumeName: (volume == name) ? nil : volume,
                                  dayCount: groups[path]!.count, connected: connected, isExternal: isVolume)
        }
    }

    func sourcePath(of day: DayEntry) -> String {
        day.url.deletingLastPathComponent().standardizedFileURL.path
    }

    /// Quita del reporte todos los días que vienen de un disco o carpeta (pide confirmación).
    func removeSource(_ path: String) {
        removeDays(days.filter { sourcePath(of: $0) == path }.map(\.id))
    }

    func isConnected(_ day: DayEntry) -> Bool {
        _ = mountTick
        return FileManager.default.fileExists(atPath: day.url.path)
    }

    /// Línea corta para el subtítulo de la ventana: "PROYECTO · DISCO_A · 8 días".
    var contextLine: String {
        var parts: [String] = []
        let names = sources.map(\.name)
        if !names.isEmpty { parts.append(names.joined(separator: ", ")) }
        if !days.isEmpty { parts.append(days.count == 1 ? "1 día" : "\(days.count) días") }
        if let f = projectFileURL { parts.append(f.lastPathComponent) }
        return parts.isEmpty ? "Sin disco: agrega el disco del rodaje con +" : parts.joined(separator: " · ")
    }

    func rememberDefaults() {
        UserDefaults.standard.set(project.company, forKey: "company")
        UserDefaults.standard.set(project.operatorName, forKey: "operator")
    }

    // MARK: Guardado automático

    /// ~/Library/Application Support/ReportesVideo/autoguardado.json
    static var autosaveURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ReportesVideo", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("autoguardado.json")
    }

    private var currentFile: ProjectFile {
        ProjectFile(project: project, days: days, thumbnailsPerClip: thumbnailsPerClip, lut: lut, proxy: proxySettings)
    }

    func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task {
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            autosaveNow()
        }
    }

    /// `sync`: escribe antes de volver (al cerrar la app).
    func autosaveNow(sync: Bool = false) {
        autosaveTask?.cancel()
        let file = currentFile
        let targets = [Self.autosaveURL] + (projectFileURL.map { [$0] } ?? [])
        rememberDefaults()
        let write: @Sendable () -> Void = {
            let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
            guard let data = try? enc.encode(file) else { return }
            for url in targets { try? data.write(to: url, options: .atomic) }
        }
        if sync { write() } else { Task.detached(priority: .utility, operation: write) }
    }

    private func restoreAutosave() -> Bool {
        guard let data = try? Data(contentsOf: Self.autosaveURL), let file = Self.decode(data) else { return false }
        apply(file)
        return true
    }

    private static func decode(_ data: Data) -> ProjectFile? {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(ProjectFile.self, from: data)
    }

    private func apply(_ file: ProjectFile) {
        project = file.project
        days = file.days
        thumbnailsPerClip = file.thumbnailsPerClip
        lut = file.lut
        proxySettings = file.proxy
        ThumbGrader.shared.settings = lut
    }

    // MARK: Días

    func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Agregar"
        panel.message = "Elige el disco del rodaje (con carpetas D01, D02…), uno o varios días, o cualquier carpeta con clips"
        if panel.runModal() == .OK { addLocations(panel.urls) }
    }

    /// Un disco o carpeta con días (D01_…, D02_…) agrega cada día; cualquier otra carpeta se agrega como un día.
    func addLocations(_ urls: [URL]) {
        if let last = addDays(from: urls) { selection = .day(last) }
    }

    /// Agrega los días de esas carpetas sin cambiar la selección; devuelve el último agregado.
    @discardableResult
    func addDays(from urls: [URL]) -> UUID? {
        var last: UUID?
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let found = DayScanner.dayFolders(in: url)
            for dayURL in (found.isEmpty ? [url] : found) {
                guard !days.contains(where: { $0.url.standardizedFileURL == dayURL.standardizedFileURL }) else { continue }
                let entry = DayEntry(url: dayURL)
                days.append(entry)
                last = entry.id
            }
        }
        days.sort { a, b in
            switch (a.date, b.date) {
            case let (x?, y?) where x != y: return x < y
            default: return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent) == .orderedAscending
            }
        }
        return last
    }

    func removeDay(_ id: UUID) {
        days.removeAll { $0.id == id }
        selectedItems = selectedItems.filter { item in
            switch item {
            case .day(let d), .roll(let d, _), .sound(let d): return d != id
            case .project, .proxies: return true
            }
        }
        if selectedItems.isEmpty { selection = .project }
    }

    /// Quita varios días del reporte (pide confirmación). No borra nada del disco.
    func removeDays(_ ids: [UUID]) {
        let targets = days.filter { ids.contains($0.id) }
        guard !targets.isEmpty, !isAnalyzing else { return }
        let alert = NSAlert()
        alert.messageText = targets.count == 1 ? "¿Quitar \(targets[0].label) del reporte?" : "¿Quitar \(targets.count) días del reporte?"
        let names = targets.prefix(8).map { d in
            "• " + d.label + (d.displayDate.map { " · \($0)" } ?? "") + " · " + DayScanner.volumeName(d.url.path)
        }.joined(separator: "\n")
        alert.informativeText = names + (targets.count > 8 ? "\n… y \(targets.count - 8) más" : "")
            + "\n\nSe quitan del reporte con sus notas y análisis. No se borra nada del disco."
        alert.addButton(withTitle: targets.count == 1 ? "Quitar" : "Quitar \(targets.count) días")
        alert.addButton(withTitle: "Cancelar")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        for d in targets { removeDay(d.id) }
        statusMessage = targets.count == 1 ? "Se quitó \(targets[0].label)" : "Se quitaron \(targets.count) días"
    }

    func dayIndex(_ id: UUID) -> Int? { days.firstIndex { $0.id == id } }

    func addPDF(to dayID: UUID) {
        guard let i = dayIndex(dayID) else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = true
        panel.directoryURL = days[i].url
        panel.message = "Elige los PDF que se anexan a este día (camera report, sound report…)"
        guard panel.runModal() == .OK else { return }
        for u in panel.urls where !days[i].attachedPDFs.contains(u) {
            days[i].attachedPDFs.append(u)
            days[i].dismissedPDFs.removeAll { $0 == u.path }
        }
        if days[i].analyzed { SceneMatcher.apply(to: &days[i]) }
    }

    func removePDF(_ url: URL, from dayID: UUID) {
        guard let i = dayIndex(dayID) else { return }
        days[i].attachedPDFs.removeAll { $0 == url }
        if !days[i].dismissedPDFs.contains(url.path) { days[i].dismissedPDFs.append(url.path) }
        if days[i].analyzed { SceneMatcher.apply(to: &days[i]) }
    }

    // MARK: Análisis

    var pendingCount: Int { days.filter { !$0.analyzed }.count }

    func analyze(all: Bool) { analyze(dayIDs: days.filter { all || !$0.analyzed }.map(\.id)) }

    /// `then` se llama al terminar sin cancelar (p. ej. para generar los proxies de lo analizado).
    func analyze(dayIDs requested: [UUID], then: (@MainActor () -> Void)? = nil) {
        guard !isAnalyzing, !requested.isEmpty else { return }
        // Un día cuyo disco no está conectado no se analiza: se perderían sus datos.
        let offline = days.filter { requested.contains($0.id) && !isConnected($0) }
        let dayIDs = requested.filter { id in !offline.contains { $0.id == id } }
        if !offline.isEmpty {
            let disks = Set(offline.map { DayScanner.volumeName($0.url.path) }).sorted().joined(separator: ", ")
            errorMessage = "No se analizó \(offline.map(\.label).joined(separator: ", ")) porque su disco (\(disks)) no está conectado. Conéctalo y vuelve a analizar."
        }
        guard !dayIDs.isEmpty else { return }
        isAnalyzing = true
        statusMessage = nil
        progressDone = 0
        progressTotal = 0
        progressFile = ""
        let thumbs = thumbnailsPerClip
        let opts = ClipAnalyzer.Options(includeSubfolders: true, thumbnailsPerClip: thumbs)

        analysisTask = Task {
            // 1. Reconocer la estructura de cada día.
            var plans: [(UUID, DayScanner.Structure, [URL: [URL]], [URL: [URL]])] = []
            for id in dayIDs {
                guard let d = days.first(where: { $0.id == id }) else { continue }
                let dayURL = d.url
                progressFile = "Revisando \(d.label)…"
                let plan = await Task.detached { () -> (DayScanner.Structure, [URL: [URL]], [URL: [URL]]) in
                    let s = DayScanner.scan(day: dayURL)
                    var clips: [URL: [URL]] = [:]
                    for r in s.rolls { clips[r] = ClipAnalyzer.findClips(in: r, includeSubfolders: true) }
                    var wavs: [URL: [URL]] = [:]
                    for g in s.soundGroups { wavs[g.url] = SoundAnalyzer.findSoundFiles(in: g.url) }
                    return (s, clips, wavs)
                }.value
                plans.append((id, plan.0, plan.1, plan.2))
            }
            progressTotal = plans.map { $0.2.values.map(\.count).reduce(0, +) + $0.3.values.map(\.count).reduce(0, +) }.reduce(0, +)

            // 2. Analizar cada día.
            for (id, structure, clipFiles, wavFiles) in plans {
                if Task.isCancelled { break }
                guard let di = dayIndex(id) else { continue }
                let old = days[di]

                // Verificaciones de Bitmatch
                let verifs = await Task.detached { structure.bitmatchReports.compactMap(DayScanner.readBitmatchReport) }.value

                // Rollos de cámara (conservando lo escrito a mano)
                var rolls: [FolderEntry] = []
                for rollURL in structure.rolls {
                    if Task.isCancelled { break }
                    var roll = old.rolls.first { $0.url.standardizedFileURL == rollURL.standardizedFileURL } ?? FolderEntry(url: rollURL)
                    let oldNotes = Dictionary(roll.clips.map { ($0.relativePath, $0.userNote) }, uniquingKeysWith: { a, _ in a })
                    let files = clipFiles[rollURL] ?? []
                    let ale = DayScanner.findALE(in: rollURL)
                    let aleRows = await Task.detached { ale.map(DayScanner.readALE) ?? [:] }.value
                    var results = [ClipInfo?](repeating: nil, count: files.count)
                    await withTaskGroup(of: (Int, ClipInfo).self) { group in
                        var next = 0
                        func addNext() {
                            guard next < files.count else { return }
                            let i = next, file = files[i]
                            next += 1
                            group.addTask { (i, await ClipAnalyzer.analyze(file, folder: rollURL, options: opts)) }
                        }
                        for _ in 0..<3 { addNext() }
                        for await (i, clip) in group {
                            var c = clip
                            DayScanner.apply(ale: aleRows, to: &c)
                            c.userNote = oldNotes[c.relativePath] ?? ""
                            if c.error != nil && c.duration != nil { c.error = nil }
                            results[i] = c
                            progressDone += 1
                            progressFile = clip.fileName
                            if Task.isCancelled { group.cancelAll() } else { addNext() }
                        }
                    }
                    roll.clips = results.compactMap { $0 }
                    roll.aleFile = aleRows.isEmpty ? nil : ale?.lastPathComponent
                    roll.analyzed = true
                    rolls.append(roll)
                }

                // Sonido
                var sound: [SoundGroup] = []
                for g in structure.soundGroups {
                    if Task.isCancelled { break }
                    var group = old.sound.first { $0.url.standardizedFileURL == g.url.standardizedFileURL } ?? SoundGroup(url: g.url, label: g.label)
                    let oldNotes = Dictionary(group.files.map { ($0.fileName, $0.userNote) }, uniquingKeysWith: { a, _ in a })
                    var files: [SoundClip] = []
                    for f in wavFiles[g.url] ?? [] {
                        var s = await Task.detached { SoundAnalyzer.analyze(f) }.value
                        s.userNote = oldNotes[s.fileName] ?? ""
                        files.append(s)
                        progressDone += 1
                        progressFile = s.fileName
                    }
                    group.files = files
                    sound.append(group)
                }

                guard !Task.isCancelled, let i = dayIndex(id) else { continue }
                days[i].rolls = rolls
                days[i].sound = sound
                days[i].verifications = verifs
                var pdfs = days[i].attachedPDFs.filter { FileManager.default.fileExists(atPath: $0.path) }
                for p in structure.pdfs where !pdfs.contains(p) && !days[i].dismissedPDFs.contains(p.path) { pdfs.append(p) }
                days[i].attachedPDFs = pdfs
                days[i].analyzed = true
                progressFile = "Asignando escena y toma…"
                SceneMatcher.apply(to: &days[i])
            }
            let cancelled = Task.isCancelled
            isAnalyzing = false
            progressFile = ""
            statusMessage = cancelled ? "Análisis cancelado" : "Listo: \(progressDone) archivos analizados"
            autosaveNow()
            if !cancelled { then?() }
        }
    }

    func cancelAnalysis() { analysisTask?.cancel() }

    /// Vuelve a asignar escena/toma (sonido + ZoeLog) sin volver a analizar los clips.
    func assignScenes(dayIDs: [UUID]? = nil) {
        var bySound = 0, byZoe = 0, uncertain = 0
        for i in days.indices where days[i].analyzed && (dayIDs?.contains(days[i].id) ?? true) {
            let r = SceneMatcher.apply(to: &days[i])
            bySound += r.bySound; byZoe += r.byZoeLog; uncertain += r.uncertain
        }
        statusMessage = "Escena/toma: \(bySound) por sonido, \(byZoe) por ZoeLog" + (uncertain > 0 ? " (\(uncertain) por revisar)" : "")
    }

    func chooseLUTFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        panel.allowsOtherFileTypes = true
        panel.message = "Elige el LUT (.cube) que se aplica a las miniaturas"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard ThumbGrader.parseCube(url) != nil else {
            errorMessage = "\(url.lastPathComponent) no es un LUT 3D .cube válido."
            return
        }
        lut.filePath = url.path
        lut.mode = .file
    }

    // MARK: Exportar

    var canExport: Bool { !days.isEmpty && days.allSatisfy(\.analyzed) && !isAnalyzing && !isExporting }

    private var baseName: String {
        let t = project.title.trimmingCharacters(in: .whitespaces)
        return safeName(t.isEmpty ? "Reporte" : t)
    }

    private func safeName(_ s: String) -> String {
        s.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    }

    func exportHTML() {
        guard let url = savePanel(name: baseName + ".html", type: .html) else { return }
        write { try ReportBuilder.html(project: self.project, days: self.days).write(to: url, atomically: true, encoding: .utf8) }
        reveal(url)
    }

    func exportCSV() {
        guard let url = savePanel(name: baseName + " - Clips.csv", type: .commaSeparatedText) else { return }
        write {
            try ReportBuilder.clipsCSV(days: self.days).write(to: url, atomically: true, encoding: .utf8)
            if self.days.contains(where: { !$0.sound.isEmpty }) {
                let soundURL = url.deletingLastPathComponent().appendingPathComponent(self.baseName + " - Sonido.csv")
                try ReportBuilder.soundCSV(days: self.days).write(to: soundURL, atomically: true, encoding: .utf8)
            }
        }
        reveal(url)
    }

    func exportMasterPDF() {
        guard let url = savePanel(name: baseName + " - Master.pdf", type: .pdf) else { return }
        runExport { try await PDFExporter.export(parts: ReportBuilder.masterParts(project: self.project, days: self.days), to: url) }
            finished: { self.reveal(url) }
    }

    func exportDayPDF(_ dayID: UUID) {
        guard let d = days.first(where: { $0.id == dayID }), d.analyzed else { return }
        guard let url = savePanel(name: "\(baseName) - \(safeName(d.label)).pdf", type: .pdf) else { return }
        runExport { try await PDFExporter.export(parts: ReportBuilder.dayParts(project: self.project, day: d), to: url) }
            finished: { self.reveal(url) }
    }

    /// Guarda todo en una carpeta: master PDF, un PDF por día, HTML y CSV.
    func exportAll() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Guardar aquí"
        panel.message = "Elige dónde guardar el reporte (master PDF, un PDF por día, HTML y CSV)"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        let master = dir.appendingPathComponent(baseName + " - Master.pdf")
        write {
            try ReportBuilder.html(project: self.project, days: self.days)
                .write(to: dir.appendingPathComponent(self.baseName + ".html"), atomically: true, encoding: .utf8)
            try ReportBuilder.clipsCSV(days: self.days)
                .write(to: dir.appendingPathComponent(self.baseName + " - Clips.csv"), atomically: true, encoding: .utf8)
            if self.days.contains(where: { !$0.sound.isEmpty }) {
                try ReportBuilder.soundCSV(days: self.days)
                    .write(to: dir.appendingPathComponent(self.baseName + " - Sonido.csv"), atomically: true, encoding: .utf8)
            }
        }
        let snapshotDays = days, snapshotProject = project, base = baseName
        runExport {
            try await PDFExporter.export(parts: ReportBuilder.masterParts(project: snapshotProject, days: snapshotDays), to: master)
            if snapshotDays.count > 1 {
                let daysDir = dir.appendingPathComponent("Días", isDirectory: true)
                try FileManager.default.createDirectory(at: daysDir, withIntermediateDirectories: true)
                for d in snapshotDays {
                    self.statusMessage = "Creando PDF de \(d.label)…"
                    try await PDFExporter.export(parts: ReportBuilder.dayParts(project: snapshotProject, day: d),
                                                 to: daysDir.appendingPathComponent("\(base) - \(self.safeName(d.label)).pdf"))
                }
            }
        } finished: { self.reveal(master) }
    }

    func preview() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vista-previa-reporte.html")
        write { try ReportBuilder.html(project: self.project, days: self.days).write(to: url, atomically: true, encoding: .utf8) }
        NSWorkspace.shared.open(url)
    }

    private func runExport(_ work: @escaping () async throws -> Void, finished: @escaping () -> Void) {
        isExporting = true
        statusMessage = "Creando PDF…"
        Task {
            do {
                try await work()
                statusMessage = "Reporte guardado"
                finished()
            } catch {
                errorMessage = error.localizedDescription
                statusMessage = nil
            }
            isExporting = false
        }
    }

    private func savePanel(name: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func write(_ block: () throws -> Void) {
        do { try block(); rememberDefaults() } catch { errorMessage = error.localizedDescription }
    }

    private func reveal(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    // MARK: Proyecto (guardar / abrir)

    func saveProject(as: Bool = false) {
        var target = projectFileURL
        if `as` || target == nil {
            let panel = NSSavePanel()
            panel.nameFieldStringValue = baseName + ".reportevideo"
            panel.allowedContentTypes = [.json]
            panel.allowsOtherFileTypes = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            target = url
        }
        guard let url = target else { return }
        projectFileURL = url
        autosaveNow()
        statusMessage = "Proyecto guardado"
    }

    func openProject() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, UTType(filenameExtension: "reportevideo") ?? .json]
        panel.allowsOtherFileTypes = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url), let file = Self.decode(data) else {
            errorMessage = "No se pudo abrir el proyecto."
            return
        }
        apply(file)
        projectFileURL = url
        selection = .project
    }

    func newProject() {
        guard !isAnalyzing else { return }
        if !days.isEmpty || !project.notes.isEmpty || !project.production.isEmpty {
            let alert = NSAlert()
            alert.messageText = "¿Empezar un proyecto nuevo?"
            alert.informativeText = "Se borrarán los días y los datos actuales (se conservan Empresa y Operador). Si quieres conservarlo, usa antes Guardar proyecto (⌘S)."
            alert.addButton(withTitle: "Nuevo proyecto")
            alert.addButton(withTitle: "Cancelar")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        days = []
        let company = project.company, op = project.operatorName
        project = ProjectInfo()
        project.company = company
        project.operatorName = op
        projectFileURL = nil
        selection = .project
        statusMessage = nil
    }
}
