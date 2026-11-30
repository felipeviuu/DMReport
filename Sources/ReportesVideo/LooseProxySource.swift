import Foundation

/// Proxies directo desde una tarjeta, un disco o cualquier carpeta, sin agregarla al reporte.
/// Lee solo lo necesario (metadatos de los clips, sin miniaturas, y las cabeceras de los WAV).
enum LooseProxySource {

    struct Progress: Sendable {
        var done: Int
        var total: Int
        var file: String
    }

    /// Una carpeta con días (D01_…, D02_…) se trata día por día; cualquier otra, entera.
    static func dayFolders(for folder: URL) -> [URL] {
        let days = DayScanner.dayFolders(in: folder)
        return days.isEmpty ? [folder] : days
    }

    /// Carpetas con WAV dentro de `folder` (incluida ella misma), con su nombre para mostrar.
    static func soundGroups(in folder: URL) -> [(url: URL, label: String)] {
        DayScanner.scan(day: folder).soundGroups.map { g in
            (g.url, g.url.standardizedFileURL == folder.standardizedFileURL ? folder.lastPathComponent : g.label)
        }
    }

    /// Arma días temporales (no se guardan en el reporte), listos para `ProxyPlanner.plan`:
    /// clips con sus datos técnicos y, si hay sonido, el WAV de cada clip por timecode.
    /// - Parameter soundFolder: WAV de otra carpeta (p. ej. la tarjeta del grabador), además de los que haya dentro.
    static func load(folders: [URL], soundFolder: URL?,
                     progress: @escaping @Sendable (Progress) -> Void = { _ in }) async -> [DayEntry] {
        // 1. Estructura: rollos, clips y carpetas de sonido.
        struct Layout {
            var day: URL
            var rolls: [(url: URL, files: [URL])]
            var sound: [(url: URL, label: String, files: [URL])]
        }
        let extraSound = soundFolder.map { soundGroups(in: $0).map { ($0.url, $0.label, SoundAnalyzer.findSoundFiles(in: $0.url)) } } ?? []
        var layouts: [Layout] = []
        for folder in folders {
            for d in dayFolders(for: folder) {
                if Task.isCancelled { return [] }
                progress(Progress(done: 0, total: 0, file: "Revisando \(d.lastPathComponent)…"))
                let s = DayScanner.scan(day: d)
                let rolls = s.rolls.map { ($0, ClipAnalyzer.findClips(in: $0, includeSubfolders: true)) }.filter { !$0.1.isEmpty }
                var sound = s.soundGroups.map { ($0.url, $0.label, SoundAnalyzer.findSoundFiles(in: $0.url)) }
                let inside = Set(sound.map { $0.0.standardizedFileURL.path })
                sound += extraSound.filter { !inside.contains($0.0.standardizedFileURL.path) }
                layouts.append(Layout(day: d, rolls: rolls, sound: sound))
            }
        }
        let total = layouts.map { $0.rolls.map(\.files.count).reduce(0, +) + $0.sound.map(\.files.count).reduce(0, +) }.reduce(0, +)
        var done = 0

        // 2. Datos de cada clip y cada WAV. El mismo WAV (de la carpeta de sonido) se lee una sola vez.
        var soundCache: [String: SoundClip] = [:]
        let options = ClipAnalyzer.Options(includeSubfolders: true, thumbnailsPerClip: 0)
        var days: [DayEntry] = []
        for layout in layouts {
            var day = DayEntry(url: layout.day)
            for (rollURL, files) in layout.rolls {
                if Task.isCancelled { return [] }
                var roll = FolderEntry(url: rollURL)
                let ale = DayScanner.findALE(in: rollURL)
                let aleRows = ale.map(DayScanner.readALE) ?? [:]
                var results = [ClipInfo?](repeating: nil, count: files.count)
                await withTaskGroup(of: (Int, ClipInfo).self) { group in
                    var next = 0
                    func addNext() {
                        guard next < files.count, !Task.isCancelled else { return }
                        let i = next, file = files[i]
                        next += 1
                        group.addTask { (i, await ClipAnalyzer.analyze(file, folder: rollURL, options: options)) }
                    }
                    for _ in 0..<3 { addNext() }
                    for await (i, clip) in group {
                        var c = clip
                        DayScanner.apply(ale: aleRows, to: &c)
                        if c.error != nil && c.duration != nil { c.error = nil }
                        results[i] = c
                        done += 1
                        progress(Progress(done: done, total: total, file: clip.fileName))
                        addNext()
                    }
                }
                roll.clips = results.compactMap { $0 }
                roll.aleFile = aleRows.isEmpty ? nil : ale?.lastPathComponent
                roll.analyzed = true
                day.rolls.append(roll)
            }
            for (url, label, files) in layout.sound {
                if Task.isCancelled { return [] }
                var group = SoundGroup(url: url, label: label)
                group.files = files.map { f in
                    done += 1
                    progress(Progress(done: done, total: total, file: f.lastPathComponent))
                    if let hit = soundCache[f.standardizedFileURL.path] { return hit }
                    let clip = SoundAnalyzer.analyze(f)
                    soundCache[f.standardizedFileURL.path] = clip
                    return clip
                }
                day.sound.append(group)
            }
            day.analyzed = true
            SceneMatcher.apply(to: &day)
            days.append(day)
        }
        return days
    }
}
