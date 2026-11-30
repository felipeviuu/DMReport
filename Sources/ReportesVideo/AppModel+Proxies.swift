import AppKit
import Foundation

/// Proxies: generar a pedido y, si está activado, solos al terminar cada copia verificada de Bitmatch.
extension AppModel {

    // MARK: Destino

    func chooseProxyDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Usar esta carpeta"
        panel.message = "Elige dónde se guardan los proxies (idealmente un SSD distinto del disco del material)"
        if let p = proxySettings.destinationPath { panel.directoryURL = URL(fileURLWithPath: p) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let problem = ProxyPlanner.destinationProblem(url, days: days) {
            errorMessage = problem
            return
        }
        proxySettings.destinationPath = url.standardizedFileURL.path
    }

    /// Por qué no se pueden generar proxies ahora (nil si se puede).
    var proxyBlocker: String? {
        if Tools.ffmpeg == nil { return "Hace falta ffmpeg para generar proxies (brew install ffmpeg)." }
        if let p = ProxyPlanner.destinationProblem(proxySettings.destinationURL, days: days) { return p }
        if let d = proxySettings.destinationPath, !FileManager.default.fileExists(atPath: d) {
            return "La carpeta de proxies no está disponible (\(DayScanner.volumeName(d))). Conecta el disco o elige otra."
        }
        return nil
    }

    // MARK: Generar

    /// Genera los proxies de esos días (o solo de esos rollos). Analiza antes los días que falten.
    func makeProxies(dayIDs: [UUID], rollIDs: Set<UUID>? = nil) {
        if let blocker = proxyBlocker {
            errorMessage = blocker
            return
        }
        let pending = dayIDs.filter { id in days.first { $0.id == id }?.analyzed == false }
        if !pending.isEmpty {
            guard !isAnalyzing else {
                errorMessage = "Espera a que termine el análisis para generar los proxies de días sin analizar."
                return
            }
            analyze(dayIDs: pending) { [weak self] in self?.makeProxies(dayIDs: dayIDs, rollIDs: rollIDs) }
            return
        }
        queueProxies(dayIDs: dayIDs, rollIDs: rollIDs)
    }

    func makeProxiesForAllDays() { makeProxies(dayIDs: days.map(\.id)) }

    /// Rollos de cámara (por ruta) de un día, para la vigilancia de copias.
    private func rollIDs(dayID: UUID, rollPaths: Set<String>) -> Set<UUID> {
        guard let d = days.first(where: { $0.id == dayID }) else { return [] }
        return Set(d.rolls.filter { rollPaths.contains($0.url.standardizedFileURL.path) }.map(\.id))
    }

    private func queueProxies(dayIDs: [UUID], rollIDs: Set<UUID>?) {
        // El WAV de cada clip se vuelve a elegir con las reglas actuales (p. ej. sonido directo antes que
        // ambiente) en días analizados con una versión anterior. No toca la escena/toma escrita a mano.
        for i in days.indices where dayIDs.contains(days[i].id) && days[i].analyzed {
            SceneMatcher.apply(to: &days[i])
        }
        planAndEnqueue(days.filter { dayIDs.contains($0.id) }, rollIDs: rollIDs)
    }

    /// Arma los trabajos fuera del hilo principal (revisa archivos y prepara el LUT) y los pone en cola.
    private func planAndEnqueue(_ selected: [DayEntry], rollIDs: Set<UUID>?, label: String? = nil) {
        guard let ffmpeg = Tools.ffmpeg, let destination = proxySettings.destinationURL else { return }
        let settings = proxySettings, projectLUT = lut
        isPlanningProxies = true
        Task {
            if proxyEncoders == nil { proxyEncoders = await ProxyEngine.detectEncoders(ffmpeg: ffmpeg) }
            let encoders = proxyEncoders ?? .all
            let plan = await Task.detached(priority: .userInitiated) {
                let staging = LUTStaging()
                return ProxyPlanner.plan(days: selected, rollIDs: rollIDs, settings: settings, projectLUT: projectLUT,
                                         destination: destination, encoders: encoders, lutPath: staging.path(for:))
            }.value
            isPlanningProxies = false
            let added = proxyQueue.enqueue(plan.jobs, ffmpeg: ffmpeg, parallel: settings.parallelJobs)
            var parts: [String] = []
            parts.append(added == 1 ? "1 proxy en cola" : "\(added) proxies en cola")
            if plan.skippedExisting > 0 { parts.append("\(plan.skippedExisting) ya existían") }
            if plan.skippedNoFile > 0 { parts.append("\(plan.skippedNoFile) clips no encontrados (¿disco desconectado?)") }
            if plan.jobs.isEmpty, plan.skippedExisting == 0, plan.skippedNoFile == 0 { parts = ["no se encontraron clips"] }
            statusMessage = "Proxies" + (label.map { " de \($0)" } ?? "") + ": " + parts.joined(separator: " · ")
        }
    }

    // MARK: Desde una tarjeta o carpeta (sin agregarla al reporte)

    func makeProxiesFromFolder() {
        if let blocker = proxyBlocker {
            errorMessage = blocker
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Generar proxies"
        panel.message = "Elige la tarjeta, el disco o las carpetas con los clips. No se agregan al reporte."
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        makeLooseProxies(folders: panel.urls)
    }

    func makeLooseProxies(folders: [URL]) {
        if let blocker = proxyBlocker {
            errorMessage = blocker
            return
        }
        guard looseTask == nil else {
            errorMessage = "Espera a que termine de leer la carpeta anterior."
            return
        }
        let sources = folders.map { DayEntry(url: $0) }
        if let problem = ProxyPlanner.destinationProblem(proxySettings.destinationURL, days: sources) {
            errorMessage = problem
            return
        }
        if let sf = looseSoundFolder, !FileManager.default.fileExists(atPath: sf.path) {
            errorMessage = "La carpeta de sonido (\(sf.lastPathComponent)) no está disponible. Conecta el disco o quítala."
            return
        }
        let sound = looseSoundFolder
        let label = folders.count == 1 ? folders[0].lastPathComponent : "\(folders.count) carpetas"
        looseProgress = LooseProxySource.Progress(done: 0, total: 0, file: "Revisando \(label)…")
        let report = looseProgressReporter()
        looseTask = Task { [weak self] in
            let days = await Task.detached(priority: .userInitiated) {
                await LooseProxySource.load(folders: folders, soundFolder: sound, progress: report)
            }.value
            guard let self else { return }
            let cancelled = Task.isCancelled
            self.looseTask = nil
            self.looseProgress = nil
            if cancelled {
                self.statusMessage = "Lectura de \(label) cancelada"
                return
            }
            self.planAndEnqueue(days, rollIDs: nil, label: label)
        }
    }

    private func looseProgressReporter() -> @Sendable (LooseProxySource.Progress) -> Void {
        { [weak self] p in
            Task { @MainActor [weak self] in
                if self?.looseTask != nil { self?.looseProgress = p }
            }
        }
    }

    func cancelLooseScan() {
        looseTask?.cancel()
    }

    func chooseLooseSoundFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Usar este sonido"
        panel.message = "Elige la carpeta (o tarjeta del grabador) con los WAV para sincronizar por timecode"
        if let f = looseSoundFolder { panel.directoryURL = f }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        looseSoundFolder = url
    }

    func proxyQueueFinished(done: Int, failed: Int, cancelled: Bool) {
        if cancelled {
            statusMessage = "Proxies cancelados"
        } else if failed > 0 {
            statusMessage = "Proxies listos, \(failed) con error (revisa la cola en Proxies)"
        } else {
            statusMessage = "Proxies listos" + (proxySettings.destinationName.map { " en \($0)" } ?? "")
        }
    }

    func retryFailedProxies() {
        guard let ffmpeg = Tools.ffmpeg else { return }
        proxyQueue.retryFailed(ffmpeg: ffmpeg, parallel: proxySettings.parallelJobs)
    }

    func revealProxies() {
        guard let d = proxySettings.destinationURL, FileManager.default.fileExists(atPath: d.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([d])
    }

    /// Proxies que ya existen de un rollo (para mostrarlo en la interfaz).
    func existingProxyCount(day: DayEntry, roll: FolderEntry) -> Int {
        guard let dest = proxySettings.destinationURL else { return 0 }
        return roll.clips.filter {
            FileManager.default.fileExists(atPath: ProxyPlanner.outputURL(for: $0, roll: roll, day: day, settings: proxySettings, destination: dest).path)
        }.count
    }

    // MARK: Vigilancia de copias (Bitmatch)

    /// Cada cuánto se revisan los discos.
    static let watchInterval: Duration = .seconds(15)

    func updateOffloadWatcher() {
        watcherTask?.cancel()
        watcherTask = nil
        guard proxySettings.autoAfterOffload else {
            watcherNote = nil
            pendingAutoRolls = [:]
            return
        }
        watcherNote = "Revisando las copias que ya existen…"
        watcherTask = Task { [weak self] in
            // Las copias que ya estaban no cuentan: solo las nuevas desde que se activó.
            await self?.markExistingReportsSeen()
            while !Task.isCancelled {
                await self?.watchTick()
                try? await Task.sleep(for: Self.watchInterval)
            }
        }
    }

    private func connectedDayURLs() -> [(UUID, URL)] {
        days.filter { isConnected($0) }.map { ($0.id, $0.url) }
    }

    private func markExistingReportsSeen() async {
        let targets = connectedDayURLs()
        let found = await Task.detached(priority: .utility) {
            targets.flatMap { DayScanner.scan(day: $0.1).bitmatchReports.map(\.path) }
        }.value
        seenReports.formUnion(found)
    }

    /// Una revisión: días nuevos en los discos, copias nuevas verificadas y sus proxies.
    func watchTick() async {
        guard proxySettings.autoAfterOffload else { return }
        if let blocker = proxyBlocker {
            watcherNote = "En pausa: " + blocker
            return
        }

        // 1. Días nuevos (D09_…) en los discos que ya tienen días.
        for src in sources where src.connected {
            let srcURL = URL(fileURLWithPath: src.path, isDirectory: true)
            let hasDayFolders = days.contains { sourcePath(of: $0) == src.path && $0.dayNumber != nil }
            guard hasDayFolders else { continue }
            let folders = await Task.detached(priority: .utility) { DayScanner.dayFolders(in: srcURL) }.value
            let known = Set(days.map { $0.url.standardizedFileURL.path })
            let fresh = folders.filter { !known.contains($0.standardizedFileURL.path) }
            if !fresh.isEmpty { addDays(from: fresh) }
        }

        // 2. Reportes de Bitmatch nuevos.
        let targets = connectedDayURLs()
        let seen = seenReports
        let found = await Task.detached(priority: .utility) { () -> [(UUID, String, VerificationRecord?, [String])] in
            var out: [(UUID, String, VerificationRecord?, [String])] = []
            for (id, url) in targets {
                let s = DayScanner.scan(day: url)
                for r in s.bitmatchReports where !seen.contains(r.path) {
                    let record = DayScanner.readBitmatchReport(r)
                    let rolls = record.map { rec in s.rolls.filter { DayEntry.record(rec, covers: $0) }.map { $0.standardizedFileURL.path } } ?? []
                    out.append((id, r.path, record, rolls))
                }
            }
            return out
        }.value

        var failedCopies: [String] = []
        for (dayID, path, record, rolls) in found {
            // Un reporte que no se puede leer puede estar a medio escribir: se vuelve a mirar en la próxima revisión.
            guard let record else { continue }
            seenReports.insert(path)
            guard record.isOK else { failedCopies.append(record.sourceName); continue }
            guard !rolls.isEmpty else { continue }
            pendingAutoRolls[dayID, default: []].formUnion(rolls)
        }
        if !failedCopies.isEmpty {
            statusMessage = "Copia no verificada (\(failedCopies.joined(separator: ", "))): no se generan sus proxies"
        }

        // 3. Analizar los días con copias nuevas y generar sus proxies.
        if !pendingAutoRolls.isEmpty, !isAnalyzing {
            let batch = pendingAutoRolls
            pendingAutoRolls = [:]
            let dayIDs = Array(batch.keys)
            analyze(dayIDs: dayIDs) { [weak self] in
                guard let self else { return }
                for (dayID, paths) in batch {
                    let ids = self.rollIDs(dayID: dayID, rollPaths: paths)
                    if !ids.isEmpty { self.queueProxies(dayIDs: [dayID], rollIDs: ids) }
                }
            }
        }

        let disks = Set(days.filter { isConnected($0) }.map { DayScanner.volumeName($0.url.path) }).sorted()
        let waiting = pendingAutoRolls.values.map(\.count).reduce(0, +)
        watcherNote = (disks.isEmpty ? "Sin discos conectados" : "Vigilando " + disks.joined(separator: ", "))
            + " · revisado a las " + Format.timeOnly.string(from: Date())
            + (waiting > 0 ? " · \(waiting) rollos esperan el análisis" : "")
    }
}

/// Deja los LUT del proyecto en archivos .cube con rutas simples para ffmpeg
/// (el original puede estar en Google Drive o tener caracteres raros en la ruta).
final class LUTStaging: @unchecked Sendable {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DMReport-LUT", isDirectory: true)
    private var cache: [ProxyPlanner.LUTChoice: String?] = [:]

    func path(for choice: ProxyPlanner.LUTChoice) -> String? {
        if let hit = cache[choice] { return hit }
        let result = make(choice)
        cache[choice] = result
        return result
    }

    private func make(_ choice: ProxyPlanner.LUTChoice) -> String? {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let cube: (size: Int, data: Data)?
        let name: String
        switch choice {
        case .file(let path):
            let url = URL(fileURLWithPath: path)
            cube = ThumbGrader.parseCube(url)
            let stamp = (try? fm.attributesOfItem(atPath: path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            name = "lut-" + Self.slug(path + "\(stamp)")
        case .builtIn(let curve):
            cube = ThumbGrader.makeCube(curve, size: 33)
            name = "builtin-" + curve.rawValue
        }
        guard let cube else { return nil }
        let dest = Self.folder.appendingPathComponent(name + ".cube")
        if !fm.fileExists(atPath: dest.path) {
            let text = ProxyPlanner.cubeText(size: cube.size, rgba: cube.data, title: choice.name)
            guard (try? text.write(to: dest, atomically: true, encoding: .utf8)) != nil else { return nil }
        }
        return dest.path
    }

    /// Nombre de archivo estable y sin caracteres especiales.
    static func slug(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325   // FNV-1a
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return String(h, radix: 16)
    }
}
