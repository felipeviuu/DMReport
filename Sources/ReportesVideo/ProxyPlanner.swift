import Foundation

/// Un proxy por generar: de qué clip sale, dónde queda y con qué argumentos de ffmpeg.
struct ProxyJob: Identifiable, Equatable, Sendable {
    var id = UUID()
    var dayID: UUID
    var rollID: UUID
    var clipID: UUID
    var source: URL
    var output: URL
    var duration: Double?
    /// Argumentos de ffmpeg (sin el ejecutable). Escriben en `partialOutput`.
    var arguments: [String]
    /// Lo que se usó para el proxy, para mostrarlo en la cola.
    var soundFile: String?
    var lutName: String?
    var notes: [String] = []
    /// De dónde viene (día del reporte o carpeta suelta), para la cola.
    var sourceLabel: String?

    var fileName: String { source.lastPathComponent }
    /// El proxy se escribe con un nombre oculto y se renombra al terminar bien:
    /// un archivo a medias nunca parece un proxy terminado.
    var partialOutput: URL { Self.partialURL(for: output) }

    static func partialURL(for output: URL) -> URL {
        output.deletingLastPathComponent().appendingPathComponent("." + output.lastPathComponent + ".part")
    }
}

/// Decide cómo se hace cada proxy. No toca archivos ni ejecuta nada: todo aquí se puede probar.
enum ProxyPlanner {

    // MARK: Encuadre

    struct Rect: Equatable {
        var x: Int, y: Int, width: Int, height: Int
    }

    /// Recorte centrado del cuadro de origen que tiene el aspecto de la salida.
    /// nil si ya tiene ese aspecto (diferencia menor a 0,5 %).
    /// 4480×3096 (Open Gate) → 1800×1080 (1.66): 4480×2688 desde y = 204.
    static func crop(sourceWidth sw: Int, sourceHeight sh: Int, targetWidth tw: Int, targetHeight th: Int) -> Rect? {
        guard sw > 0, sh > 0, tw > 0, th > 0 else { return nil }
        let source = Double(sw) / Double(sh), target = Double(tw) / Double(th)
        guard abs(source / target - 1) > 0.005 else { return nil }
        if source < target {
            // Más alto que la salida: se usa todo el ancho y se recorta arriba y abajo.
            let h = ProxySettings.even(min(sh, Int((Double(sw) / target).rounded())))
            return Rect(x: 0, y: ProxySettings.even((sh - h) / 2), width: sw, height: h)
        } else {
            // Más ancho: se usa todo el alto y se recorta a los lados.
            let w = ProxySettings.even(min(sw, Int((Double(sh) * target).rounded())))
            return Rect(x: ProxySettings.even((sw - w) / 2), y: 0, width: w, height: sh)
        }
    }

    /// Texto para la interfaz: "4480×3096 → recorte 4480×2688 → 1800×1080".
    static func framingDescription(sourceWidth sw: Int, sourceHeight sh: Int, settings s: ProxySettings) -> String {
        let out = "\(s.width)×\(s.height)"
        guard let r = crop(sourceWidth: sw, sourceHeight: sh, targetWidth: s.width, targetHeight: s.height) else {
            return "\(sw)×\(sh) → \(out) (mismo aspecto, sin recorte)"
        }
        switch s.framing {
        case .crop:
            let lost = r.width < sw ? "\((sw - r.width) / 2) px a cada lado" : "\((sh - r.height) / 2) px arriba y abajo"
            return "\(sw)×\(sh) → recorte \(r.width)×\(r.height) (\(lost)) → \(out)"
        case .fit:
            return "\(sw)×\(sh) → cuadro completo dentro de \(out), con barras negras"
        }
    }

    // MARK: LUT

    enum LUTChoice: Hashable {
        case file(path: String)
        case builtIn(ThumbGrader.Curve)

        var name: String {
            switch self {
            case .file(let p): return (p as NSString).lastPathComponent
            case .builtIn(let c): return c == .logC3 ? "LogC3 → Rec.709" : "S-Log3 → Rec.709"
            }
        }
    }

    /// El LUT que lleva un clip, según el LUT del proyecto y la opción de los proxies.
    static func lut(for clip: ClipInfo, proxy: ProxySettings, project: LUTSettings) -> LUTChoice? {
        guard proxy.lut != .none else { return nil }
        switch project.mode {
        case .none:
            return nil
        case .file:
            guard let path = project.filePath else { return nil }
            let everyClip = proxy.lut == .projectAll || project.scope == .all
            return everyClip || ThumbGrader.isLog(clip.gamma) ? .file(path: path) : nil
        case .automatic:
            return ThumbGrader.curve(for: clip.gamma).map { .builtIn($0) }
        }
    }

    /// Un LUT 3D en formato .cube a partir de los datos RGBA de `ThumbGrader` (rojo varía más rápido).
    static func cubeText(size: Int, rgba: Data, title: String) -> String {
        let floats = rgba.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        var lines = ["TITLE \"\(title.replacingOccurrences(of: "\"", with: ""))\"", "LUT_3D_SIZE \(size)"]
        lines.reserveCapacity(size * size * size + 2)
        for i in stride(from: 0, to: min(floats.count, size * size * size * 4), by: 4) {
            lines.append(String(format: "%.6f %.6f %.6f", floats[i], floats[i + 1], floats[i + 2]))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Sonido

    struct SoundMatch: Equatable {
        var url: URL
        var fileName: String
        /// Segundos desde el inicio del WAV hasta el primer cuadro del clip (negativo si el clip empieza antes).
        var offset: Double
    }

    /// Segundos entre el inicio del sonido y el del clip, con el cruce de medianoche resuelto.
    static func soundOffset(clipStart: Double, soundStart: Double) -> Double {
        var d = clipStart - soundStart
        if d > 43_200 { d -= 86_400 } else if d < -43_200 { d += 86_400 }
        return d
    }

    /// El WAV que se solapa con el clip (lo eligió `SceneMatcher` al analizar) y su desfase.
    static func sound(for clip: ClipInfo, in day: DayEntry) -> SoundMatch? {
        guard let name = clip.soundFile,
              let clipStart = Timecode.seconds(clip.timecode, fps: clip.frameRate) else { return nil }
        for group in day.sound {
            guard let s = group.files.first(where: { $0.fileName == name }) else { continue }
            guard let soundStart = s.startSeconds ?? Timecode.seconds(s.timecode, fps: SoundAnalyzer.parseFPS(s.fps)) else { return nil }
            let offset = soundOffset(clipStart: clipStart, soundStart: soundStart)
            // Un desfase mayor que el WAV más el clip no es un solape real.
            if let d = s.duration, offset > d || offset < -(clip.duration ?? 0) { return nil }
            return SoundMatch(url: group.url.appendingPathComponent(name), fileName: name, offset: offset)
        }
        return nil
    }

    // MARK: Nombre y carpeta

    static func safeComponent(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>").union(.controlCharacters).union(.newlines)
        let cleaned = s.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        let noDots = String(cleaned.drop { $0 == "." })
        return noDots.isEmpty ? "_" : noDots
    }

    /// <destino>/<carpeta del día>/<carpeta del rollo>/<subcarpetas del clip>/<nombre>.mov
    /// Si el rollo es la misma carpeta elegida (una tarjeta con los clips sueltos), va una sola vez.
    static func outputURL(for clip: ClipInfo, roll: FolderEntry, day: DayEntry, settings: ProxySettings, destination: URL) -> URL {
        var dir = destination.appendingPathComponent(safeComponent(day.url.lastPathComponent), isDirectory: true)
        if roll.url.standardizedFileURL.path != day.url.standardizedFileURL.path {
            dir.appendPathComponent(safeComponent(roll.url.lastPathComponent), isDirectory: true)
        }
        for part in (clip.relativePath as NSString).deletingLastPathComponent.split(separator: "/") where part != "." && part != ".." {
            dir.appendPathComponent(safeComponent(String(part)), isDirectory: true)
        }
        var stem = (clip.fileName as NSString).deletingPathExtension
        if settings.naming == .originalSceneTake, let sc = clip.scene, !sc.isEmpty {
            stem += "_" + sc.replacingOccurrences(of: "/", with: "-")
            if let t = clip.take, !t.isEmpty { stem += "_T" + t }
        }
        return dir.appendingPathComponent(safeComponent(stem) + ".mov")
    }

    // MARK: ffmpeg

    struct Encoders: Equatable, Sendable {
        var proResHardware = true
        var h264Hardware = true
        var hevcHardware = true
        static let all = Encoders()
    }

    static func videoFilter(sourceWidth sw: Int?, sourceHeight sh: Int?, settings s: ProxySettings, lutPath: String?) -> String {
        // ProRes 4444 de ARRI puede venir sin etiqueta de color: se fija Rec.709 para convertir bien a RGB.
        var f = ["setparams=colorspace=bt709:color_primaries=bt709:color_trc=bt709"]
        let w = s.width, h = s.height
        switch s.framing {
        case .crop:
            if let sw, let sh, let r = crop(sourceWidth: sw, sourceHeight: sh, targetWidth: w, targetHeight: h) {
                f.append("crop=\(r.width):\(r.height):\(r.x):\(r.y)")
            }
            // Sin las medidas del clip, ffmpeg calcula el mismo recorte centrado.
            f.append(sw == nil || sh == nil
                     ? "scale=\(w):\(h):force_original_aspect_ratio=increase:flags=bicubic,crop=\(w):\(h)"
                     : "scale=\(w):\(h):flags=bicubic")
        case .fit:
            f.append("scale=\(w):\(h):force_original_aspect_ratio=decrease:flags=bicubic")
            f.append("pad=\(w):\(h):(ow-iw)/2:(oh-ih)/2:color=black")
        }
        f.append("setsar=1")
        // El LUT va después de reducir el tamaño: se aplica a muchos menos píxeles.
        if let lutPath { f.append("lut3d=file=\(filterQuote(lutPath)):interp=tetrahedral") }
        switch s.codec {
        case .proResProxy, .proResLT, .proRes422: f.append("format=p210le")
        case .h264: f.append("format=nv12")
        case .hevc: f.append("format=p010le")
        }
        return f.joined(separator: ",")
    }

    /// Escapa un valor para usarlo dentro de `-vf` (rutas con espacios, comas, dos puntos o comillas).
    /// ffmpeg lo lee en dos niveles: primero el grafo de filtros y después las opciones del filtro.
    static func filterQuote(_ s: String) -> String {
        func escape(_ text: String, _ special: Set<Character>) -> String {
            var out = ""
            for ch in text {
                if special.contains(ch) { out.append("\\") }
                out.append(ch)
            }
            return out
        }
        let option = escape(s, ["\\", "'", ":"])
        return escape(option, ["\\", "'", "[", "]", ",", ";"])
    }

    static func videoCodecArgs(_ s: ProxySettings, encoders: Encoders, frameRate: Double?) -> [String] {
        let pixels = Double(s.width * s.height) / (1920 * 1080)
        let fpsFactor = max(1, (frameRate ?? 24) / 30)
        switch s.codec {
        case .proResProxy, .proResLT, .proRes422:
            let profile = s.codec == .proResProxy ? ("proxy", "0") : s.codec == .proResLT ? ("lt", "1") : ("standard", "2")
            return encoders.proResHardware
                ? ["-c:v", "prores_videotoolbox", "-profile:v", profile.0]
                : ["-c:v", "prores_ks", "-profile:v", profile.1, "-vendor", "apl0"]
        case .h264:
            let kbps = Int(max(2_000, 10_000 * pixels * fpsFactor))
            return encoders.h264Hardware
                ? ["-c:v", "h264_videotoolbox", "-b:v", "\(kbps)k", "-profile:v", "high"]
                : ["-c:v", "libx264", "-preset", "fast", "-b:v", "\(kbps)k"]
        case .hevc:
            let kbps = Int(max(1_500, 6_000 * pixels * fpsFactor))
            return (encoders.hevcHardware
                ? ["-c:v", "hevc_videotoolbox", "-b:v", "\(kbps)k", "-profile:v", "main10"]
                : ["-c:v", "libx265", "-preset", "fast", "-b:v", "\(kbps)k"]) + ["-tag:v", "hvc1"]
        }
    }

    /// "10:02:26:20" válido para `-timecode` (también drop frame "10:02:26;20").
    static func validTimecode(_ tc: String?) -> String? {
        guard let tc, tc.range(of: #"^\d{2}:\d{2}:\d{2}[:;]\d{2}$"#, options: .regularExpression) != nil else { return nil }
        return tc
    }

    static func seconds(_ v: Double) -> String { String(format: "%.6f", v) }

    /// Argumentos completos de ffmpeg para un clip.
    static func arguments(source: URL, partialOutput: URL, clip: ClipInfo, settings s: ProxySettings,
                          sound: SoundMatch?, lutPath: String?, encoders: Encoders = .all) -> [String] {
        var a = ["-hide_banner", "-nostdin", "-y", "-v", "error", "-nostats", "-progress", "pipe:1",
                 // Decodifica con el hardware de Apple si puede (ProRes 4444 de ARRI ~5× más rápido); si no, por software.
                 "-hwaccel", "videotoolbox",
                 "-i", source.path]
        if let sound {
            if sound.offset >= 0 { a += ["-ss", seconds(sound.offset)] } else { a += ["-itsoffset", seconds(-sound.offset)] }
            a += ["-i", sound.url.path]
        }
        a += ["-map", "0:v:0"]
        switch (s.audio, sound) {
        case (.none, _): a += ["-an"]
        case (.synced, .some): a += ["-map", "1:a:0", "-c:a", "pcm_s24le"]
        default: a += ["-map", "0:a?", "-c:a", "pcm_s24le"]
        }
        a += ["-vf", videoFilter(sourceWidth: clip.width, sourceHeight: clip.height, settings: s, lutPath: lutPath)]
        a += videoCodecArgs(s, encoders: encoders, frameRate: clip.frameRate)
        if let tc = validTimecode(clip.timecode) { a += ["-timecode", tc] }
        // El largo lo manda el clip: un WAV más largo no alarga el proxy.
        if let d = clip.duration, d > 0 { a += ["-t", seconds(d)] }
        a += ["-metadata", "comment=Proxy de \(clip.fileName)", "-f", "mov", partialOutput.path]
        return a
    }

    // MARK: Plan

    struct Plan {
        var jobs: [ProxyJob] = []
        var skippedExisting = 0
        var skippedNoFile = 0
    }

    /// Los proxies de los rollos pedidos. `lutPath` convierte la elección de LUT en un .cube en disco.
    static func plan(days: [DayEntry], rollIDs: Set<UUID>?, settings s: ProxySettings, projectLUT: LUTSettings,
                     destination: URL, encoders: Encoders, lutPath: (LUTChoice) -> String?,
                     fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> Plan {
        var plan = Plan()
        for day in days where day.analyzed {
            for roll in day.rolls where rollIDs?.contains(roll.id) ?? true {
                for clip in roll.clips {
                    let source = roll.url.appendingPathComponent(clip.relativePath)
                    guard fileExists(source) else { plan.skippedNoFile += 1; continue }
                    let output = outputURL(for: clip, roll: roll, day: day, settings: s, destination: destination)
                    if s.skipExisting, fileExists(output) { plan.skippedExisting += 1; continue }
                    let choice = lut(for: clip, proxy: s, project: projectLUT)
                    let lutFile = choice.flatMap(lutPath)
                    let snd = s.audio == .synced ? sound(for: clip, in: day) : nil
                    var notes: [String] = []
                    if s.audio == .synced, snd == nil { notes.append(clip.soundFile == nil ? "Sin sonido por timecode: audio de cámara" : "No se pudo ubicar el WAV: audio de cámara") }
                    if s.lut != .none, projectLUT.isActive, choice == nil { notes.append("Sin LUT (el clip no está marcado como Log)") }
                    if choice != nil, lutFile == nil { notes.append("No se pudo leer el LUT: va sin LUT") }
                    var job = ProxyJob(dayID: day.id, rollID: roll.id, clipID: clip.id, source: source, output: output,
                                       duration: clip.duration, arguments: [], soundFile: snd?.fileName,
                                       lutName: lutFile == nil ? nil : choice?.name, notes: notes, sourceLabel: day.label)
                    job.arguments = arguments(source: source, partialOutput: job.partialOutput, clip: clip, settings: s,
                                              sound: snd, lutPath: lutFile, encoders: encoders)
                    plan.jobs.append(job)
                }
            }
        }
        return plan
    }

    /// Una carpeta de destino dentro del material original lo mezclaría con los clips.
    static func destinationProblem(_ destination: URL?, days: [DayEntry]) -> String? {
        guard let destination else { return "Elige la carpeta donde se guardan los proxies." }
        let dest = destination.standardizedFileURL.path
        for d in days {
            let day = d.url.standardizedFileURL.path
            if dest == day || dest.hasPrefix(day + "/") {
                return "La carpeta de proxies está dentro de \(d.label). Elige una carpeta fuera del material original (idealmente en otro disco)."
            }
        }
        return nil
    }
}
