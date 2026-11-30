import Foundation
import Testing
@testable import ReportesVideo

// MARK: - Datos de prueba

enum Fixture {
    static let dayURL = URL(fileURLWithPath: "/Volumes/DISCO_TEST/D08_20261126", isDirectory: true)
    static let rollURL = dayURL.appendingPathComponent("Main_A014APFV", isDirectory: true)
    static let soundURL = dayURL.appendingPathComponent("SOUND", isDirectory: true)
    static let destination = URL(fileURLWithPath: "/Volumes/SSD/Proxies", isDirectory: true)

    static func clip(_ name: String = "A014C001_290613_APFV.mxf", tc: String? = "10:00:00:00", duration: Double? = 10,
                     width: Int? = 4480, height: Int? = 3096, gamma: String? = "LOG-C", sound: String? = "26-01T03.wav") -> ClipInfo {
        var c = ClipInfo(fileName: name, relativePath: name, fileSize: 1, fileDate: nil)
        c.timecode = tc
        c.duration = duration
        c.width = width
        c.height = height
        c.frameRate = 24
        c.gamma = gamma
        c.soundFile = sound
        return c
    }

    static func soundClip(_ name: String = "26-01T03.wav", start: Double? = 35_998, tc: String? = "09:59:58:00", duration: Double = 30) -> SoundClip {
        var s = SoundClip(fileName: name, fileSize: 1)
        s.startSeconds = start
        s.timecode = tc
        s.fps = "24"
        s.duration = duration
        return s
    }

    static func day(clips: [ClipInfo], sounds: [SoundClip] = [soundClip()], analyzed: Bool = true) -> DayEntry {
        var d = DayEntry(url: dayURL)
        var roll = FolderEntry(url: rollURL)
        roll.clips = clips
        roll.analyzed = analyzed
        d.rolls = [roll]
        var g = SoundGroup(url: soundURL, label: "SOUND")
        g.files = sounds
        d.sound = [g]
        d.analyzed = analyzed
        return d
    }

    static func settings(_ change: (inout ProxySettings) -> Void = { _ in }) -> ProxySettings {
        var s = ProxySettings()
        s.width = 1800
        s.height = 1080
        s.destinationPath = destination.path
        change(&s)
        return s
    }
}

// MARK: - Encuadre

@Suite("Recorte y escalado")
struct FramingTests {
    @Test("Open Gate de la Mini LF a 1.66 recorta arriba y abajo, centrado")
    func miniLFOpenGate() {
        #expect(ProxyPlanner.crop(sourceWidth: 4480, sourceHeight: 3096, targetWidth: 1800, targetHeight: 1080)
                == .init(x: 0, y: 204, width: 4480, height: 2688))
        // 4448 de ancho (otra variante de Open Gate): queda en pares.
        #expect(ProxyPlanner.crop(sourceWidth: 4448, sourceHeight: 3096, targetWidth: 1800, targetHeight: 1080)
                == .init(x: 0, y: 214, width: 4448, height: 2668))
    }

    @Test("Un cuadro más ancho que la salida se recorta a los lados")
    func widerSource() {
        #expect(ProxyPlanner.crop(sourceWidth: 3840, sourceHeight: 1600, targetWidth: 1920, targetHeight: 1080)
                == .init(x: 498, y: 0, width: 2844, height: 1600))
    }

    @Test("Con el mismo aspecto no hay recorte")
    func sameAspect() {
        #expect(ProxyPlanner.crop(sourceWidth: 3840, sourceHeight: 2160, targetWidth: 1920, targetHeight: 1080) == nil)
        #expect(ProxyPlanner.crop(sourceWidth: 0, sourceHeight: 2160, targetWidth: 1920, targetHeight: 1080) == nil)
    }

    @Test("El filtro recorta, escala y después aplica el LUT")
    func filterOrder() {
        let f = ProxyPlanner.videoFilter(sourceWidth: 4480, sourceHeight: 3096, settings: Fixture.settings(), lutPath: "/tmp/x.cube")
        let crop = try! #require(f.range(of: "crop=4480:2688:0:204"))
        let scale = try! #require(f.range(of: "scale=1800:1080"))
        let lut = try! #require(f.range(of: "lut3d=file=/tmp/x.cube"))
        #expect(crop.lowerBound < scale.lowerBound)
        #expect(scale.lowerBound < lut.lowerBound)
        #expect(f.hasSuffix("format=p210le"))
    }

    @Test("Cuadro completo agrega barras en vez de recortar")
    func fitAddsPadding() {
        let f = ProxyPlanner.videoFilter(sourceWidth: 4480, sourceHeight: 3096, settings: Fixture.settings { $0.framing = .fit }, lutPath: nil)
        #expect(!f.contains("crop="))
        #expect(f.contains("force_original_aspect_ratio=decrease"))
        #expect(f.contains("pad=1800:1080"))
        #expect(!f.contains("lut3d"))
    }

    @Test("Sin las medidas del clip, ffmpeg recorta al centro")
    func unknownSize() {
        let f = ProxyPlanner.videoFilter(sourceWidth: nil, sourceHeight: nil, settings: Fixture.settings(), lutPath: nil)
        #expect(f.contains("force_original_aspect_ratio=increase"))
        #expect(f.contains("crop=1800:1080"))
    }

    @Test("Texto del encuadre para la interfaz")
    func description() {
        let text = ProxyPlanner.framingDescription(sourceWidth: 4480, sourceHeight: 3096, settings: Fixture.settings())
        #expect(text.contains("4480×2688"))
        #expect(text.contains("204 px arriba y abajo"))
    }

    @Test("Los tamaños se ajustan a números pares")
    func normalize() {
        var s = ProxySettings()
        s.width = 1801; s.height = 3; s.parallelJobs = 9
        s.normalizeSize()
        #expect(s.width == 1800)
        #expect(s.height == 16)
        #expect(s.parallelJobs == 4)
    }
}

// MARK: - Sonido

@Suite("Sonido sincronizado")
struct SoundSyncTests {
    @Test("Desfase positivo, negativo y cruzando la medianoche")
    func offsets() {
        #expect(ProxyPlanner.soundOffset(clipStart: 36_000, soundStart: 35_998) == 2)
        #expect(ProxyPlanner.soundOffset(clipStart: 35_998, soundStart: 36_000) == -2)
        // Sonido empezó a las 23:59:59 y el clip a las 00:00:01.
        #expect(ProxyPlanner.soundOffset(clipStart: 1, soundStart: 86_399) == 2)
        #expect(ProxyPlanner.soundOffset(clipStart: 86_399, soundStart: 1) == -2)
    }

    @Test("Usa el inicio exacto del WAV (muestras) en vez del timecode redondeado")
    func usesSampleAccurateStart() throws {
        let sound = Fixture.soundClip(start: 35_998.5, tc: "09:59:58:00")
        let day = Fixture.day(clips: [Fixture.clip()], sounds: [sound])
        let match = try #require(ProxyPlanner.sound(for: day.rolls[0].clips[0], in: day))
        #expect(match.offset == 1.5)
        #expect(match.url == Fixture.soundURL.appendingPathComponent("26-01T03.wav"))
    }

    @Test("Sin el inicio exacto (proyectos analizados antes) usa el timecode del WAV")
    func fallsBackToTimecode() throws {
        let day = Fixture.day(clips: [Fixture.clip()], sounds: [Fixture.soundClip(start: nil, tc: "09:59:58:00")])
        #expect(try #require(ProxyPlanner.sound(for: day.rolls[0].clips[0], in: day)).offset == 2)
    }

    @Test("Sin WAV asignado, sin timecode o sin solape real no hay sonido")
    func noMatch() {
        let noSound = Fixture.day(clips: [Fixture.clip(sound: nil)])
        #expect(ProxyPlanner.sound(for: noSound.rolls[0].clips[0], in: noSound) == nil)
        let noTC = Fixture.day(clips: [Fixture.clip(tc: nil)])
        #expect(ProxyPlanner.sound(for: noTC.rolls[0].clips[0], in: noTC) == nil)
        // El WAV dura 30 s y el clip empieza 2 minutos después: no se solapan.
        let far = Fixture.day(clips: [Fixture.clip(tc: "10:02:00:00")])
        #expect(ProxyPlanner.sound(for: far.rolls[0].clips[0], in: far) == nil)
    }
}

// MARK: - LUT

@Suite("LUT de los proxies")
struct LUTChoiceTests {
    let fileLUT = LUTSettings(mode: .file, filePath: "/luts/serie.cube", scope: .logOnly)

    @Test("Respeta \"solo clips en Log\" del proyecto")
    func logOnly() {
        let s = Fixture.settings()
        #expect(ProxyPlanner.lut(for: Fixture.clip(gamma: "LOG-C"), proxy: s, project: fileLUT) == .file(path: "/luts/serie.cube"))
        #expect(ProxyPlanner.lut(for: Fixture.clip(gamma: nil), proxy: s, project: fileLUT) == nil)
        #expect(ProxyPlanner.lut(for: Fixture.clip(gamma: "Rec709"), proxy: s, project: fileLUT) == nil)
    }

    @Test("\"En todos los clips\" aplica el LUT aunque el clip no diga Log")
    func everyClip() {
        let s = Fixture.settings { $0.lut = .projectAll }
        #expect(ProxyPlanner.lut(for: Fixture.clip(gamma: nil), proxy: s, project: fileLUT) == .file(path: "/luts/serie.cube"))
    }

    @Test("Sin LUT en los proxies o en el proyecto")
    func none() {
        #expect(ProxyPlanner.lut(for: Fixture.clip(), proxy: Fixture.settings { $0.lut = .none }, project: fileLUT) == nil)
        #expect(ProxyPlanner.lut(for: Fixture.clip(), proxy: Fixture.settings(), project: LUTSettings()) == nil)
    }

    @Test("Automático elige la conversión por la curva del clip")
    func automatic() {
        let auto = LUTSettings(mode: .automatic, filePath: nil, scope: .logOnly)
        #expect(ProxyPlanner.lut(for: Fixture.clip(gamma: "LOG-C"), proxy: Fixture.settings(), project: auto) == .builtIn(.logC3))
        #expect(ProxyPlanner.lut(for: Fixture.clip(gamma: "S-Log3"), proxy: Fixture.settings(), project: auto) == .builtIn(.sLog3))
        #expect(ProxyPlanner.lut(for: Fixture.clip(gamma: nil), proxy: Fixture.settings(), project: auto) == nil)
    }

    @Test("El .cube escrito se puede volver a leer igual")
    func cubeRoundTrip() throws {
        let cube = ThumbGrader.makeCube(.logC3, size: 9)
        let text = ProxyPlanner.cubeText(size: cube.size, rgba: cube.data, title: "Prueba")
        #expect(text.split(separator: "\n").count == 9 * 9 * 9 + 2)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("roundtrip-\(UUID()).cube")
        defer { try? FileManager.default.removeItem(at: url) }
        try text.write(to: url, atomically: true, encoding: .utf8)
        let back = try #require(ThumbGrader.parseCube(url))
        #expect(back.size == 9)
        let a = cube.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let b = back.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        #expect(zip(a, b).allSatisfy { abs($0 - $1) < 0.000_01 })
    }

    @Test("Los nombres de LUT preparados son estables y sin caracteres raros")
    func stagingSlug() {
        #expect(LUTStaging.slug("/Users/x/Google Drive/LUT 1.cube") == LUTStaging.slug("/Users/x/Google Drive/LUT 1.cube"))
        #expect(LUTStaging.slug("a") != LUTStaging.slug("b"))
        #expect(LUTStaging.slug("/x y:z").allSatisfy { $0.isHexDigit })
    }
}

// MARK: - Nombres y carpetas

@Suite("Nombres y carpetas de salida")
struct OutputTests {
    @Test("Igual que en el disco: destino / día / rollo / clip.mov")
    func mirrorsStructure() {
        let day = Fixture.day(clips: [Fixture.clip()])
        let url = ProxyPlanner.outputURL(for: day.rolls[0].clips[0], roll: day.rolls[0], day: day, settings: Fixture.settings(), destination: Fixture.destination)
        #expect(url.path == "/Volumes/SSD/Proxies/D08_20261126/Main_A014APFV/A014C001_290613_APFV.mov")
    }

    @Test("Una tarjeta con los clips sueltos no repite su nombre: destino / tarjeta / clip.mov")
    func looseCardNotDoubled() {
        var day = Fixture.day(clips: [Fixture.clip()])
        day.url = day.rolls[0].url
        let url = ProxyPlanner.outputURL(for: day.rolls[0].clips[0], roll: day.rolls[0], day: day, settings: Fixture.settings(), destination: Fixture.destination)
        #expect(url.path == "/Volumes/SSD/Proxies/Main_A014APFV/A014C001_290613_APFV.mov")
    }

    @Test("Con escena y toma en el nombre, sin barras")
    func sceneTake() {
        var c = Fixture.clip()
        c.scene = "26/1"; c.take = "3"
        let day = Fixture.day(clips: [c])
        let url = ProxyPlanner.outputURL(for: c, roll: day.rolls[0], day: day, settings: Fixture.settings { $0.naming = .originalSceneTake }, destination: Fixture.destination)
        #expect(url.lastPathComponent == "A014C001_290613_APFV_26-1_T3.mov")
    }

    @Test("Conserva las subcarpetas de la tarjeta (p. ej. Sony M4ROOT/CLIP)")
    func keepsSubfolders() {
        var c = ClipInfo(fileName: "C0001.MP4", relativePath: "M4ROOT/CLIP/C0001.MP4", fileSize: 1, fileDate: nil)
        c.duration = 5
        let day = Fixture.day(clips: [c])
        let url = ProxyPlanner.outputURL(for: c, roll: day.rolls[0], day: day, settings: Fixture.settings(), destination: Fixture.destination)
        #expect(url.path.hasSuffix("/Main_A014APFV/M4ROOT/CLIP/C0001.mov"))
    }

    @Test("Limpia caracteres que no sirven en un nombre de archivo")
    func safeNames() {
        #expect(ProxyPlanner.safeComponent("26/1:T3") == "26-1-T3")
        #expect(ProxyPlanner.safeComponent("..oculto") == "oculto")
        #expect(ProxyPlanner.safeComponent("") == "_")
    }

    @Test("El archivo a medias es oculto y está en la misma carpeta")
    func partialFile() {
        let out = URL(fileURLWithPath: "/a/b/C001.mov")
        #expect(ProxyJob.partialURL(for: out).path == "/a/b/.C001.mov.part")
    }

    @Test("No se permite guardar proxies dentro del material original")
    func destinationInsideDay() {
        let day = Fixture.day(clips: [])
        #expect(ProxyPlanner.destinationProblem(Fixture.dayURL.appendingPathComponent("PROXIES"), days: [day]) != nil)
        #expect(ProxyPlanner.destinationProblem(Fixture.dayURL, days: [day]) != nil)
        #expect(ProxyPlanner.destinationProblem(nil, days: [day]) != nil)
        #expect(ProxyPlanner.destinationProblem(Fixture.destination, days: [day]) == nil)
        // Una carpeta hermana con nombre parecido no está "dentro".
        #expect(ProxyPlanner.destinationProblem(URL(fileURLWithPath: "/Volumes/DISCO_TEST/D08_20261126_proxies"), days: [day]) == nil)
    }
}

// MARK: - Argumentos de ffmpeg

@Suite("Argumentos de ffmpeg")
struct ArgumentTests {
    let source = URL(fileURLWithPath: "/src/A014C001.mxf")
    let partial = URL(fileURLWithPath: "/out/.A014C001.mov.part")
    let wav = URL(fileURLWithPath: "/snd/26-01T03.wav")

    func args(_ settings: ProxySettings = Fixture.settings(), sound: ProxyPlanner.SoundMatch? = nil, clip: ClipInfo = Fixture.clip()) -> [String] {
        ProxyPlanner.arguments(source: source, partialOutput: partial, clip: clip, settings: settings, sound: sound, lutPath: nil)
    }

    func value(after flag: String, in a: [String]) -> String? {
        a.firstIndex(of: flag).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil }
    }

    @Test("El WAV empieza antes del clip: se adelanta con -ss")
    func soundStartsBefore() {
        let a = args(sound: .init(url: wav, fileName: "26-01T03.wav", offset: 2.5))
        let ss = a.firstIndex(of: "-ss")!, secondInput = a.lastIndex(of: "-i")!
        #expect(ss < secondInput)
        #expect(a[ss + 1] == "2.500000")
        #expect(a[secondInput + 1] == wav.path)
        #expect(value(after: "-map", in: Array(a[(a.lastIndex(of: "0:v:0") ?? 0)...])) == "1:a:0")
        #expect(!a.contains("-itsoffset"))
    }

    @Test("El WAV empieza después del clip: se retrasa con -itsoffset")
    func soundStartsAfter() {
        let a = args(sound: .init(url: wav, fileName: "26-01T03.wav", offset: -0.75))
        #expect(value(after: "-itsoffset", in: a) == "0.750000")
        #expect(!a.contains("-ss"))
    }

    @Test("Sin WAV usa el audio de cámara; \"sin audio\" no lleva audio")
    func cameraAndNoAudio() {
        let camera = args()
        #expect(camera.contains("0:a?"))
        #expect(camera.filter { $0 == "-i" }.count == 1)
        let none = args(Fixture.settings { $0.audio = .none }, sound: .init(url: wav, fileName: "x", offset: 1))
        #expect(none.contains("-an"))
        #expect(!none.contains("1:a:0"))
    }

    @Test("Conserva el timecode y el largo del clip, y escribe en el archivo a medias")
    func timecodeDurationOutput() {
        let a = args()
        #expect(value(after: "-timecode", in: a) == "10:00:00:00")
        #expect(value(after: "-t", in: a) == "10.000000")
        #expect(a.last == partial.path)
        #expect(value(after: "-f", in: a) == "mov")
        #expect(value(after: "-hwaccel", in: a) == "videotoolbox")
        #expect(a.contains("pipe:1"))
    }

    @Test("Timecodes raros no se pasan a ffmpeg")
    func invalidTimecode() {
        #expect(ProxyPlanner.validTimecode("10:00:00;12") == "10:00:00;12")
        #expect(ProxyPlanner.validTimecode("10:00:00") == nil)
        #expect(ProxyPlanner.validTimecode(nil) == nil)
        #expect(!args(clip: Fixture.clip(tc: "basura")).contains("-timecode"))
    }

    @Test("Códecs: ProRes por hardware o por software, H.264 y HEVC")
    func codecs() {
        #expect(ProxyPlanner.videoCodecArgs(Fixture.settings(), encoders: .all, frameRate: 24) == ["-c:v", "prores_videotoolbox", "-profile:v", "proxy"])
        let soft = ProxyPlanner.Encoders(proResHardware: false, h264Hardware: false, hevcHardware: false)
        #expect(ProxyPlanner.videoCodecArgs(Fixture.settings { $0.codec = .proResLT }, encoders: soft, frameRate: 24).prefix(4) == ["-c:v", "prores_ks", "-profile:v", "1"])
        let h264 = ProxyPlanner.videoCodecArgs(Fixture.settings { $0.codec = .h264; $0.width = 1920; $0.height = 1080 }, encoders: .all, frameRate: 24)
        #expect(h264.starts(with: ["-c:v", "h264_videotoolbox", "-b:v", "10000k"]))
        let hevc = ProxyPlanner.videoCodecArgs(Fixture.settings { $0.codec = .hevc }, encoders: .all, frameRate: 24)
        #expect(hevc.contains("hvc1"))
        #expect(ProxyPlanner.videoFilter(sourceWidth: 1, sourceHeight: 1, settings: Fixture.settings { $0.codec = .h264 }, lutPath: nil).hasSuffix("format=nv12"))
    }

    @Test("Rutas de LUT con espacios, comas, dos puntos y comillas se escapan")
    func lutPathEscaping() {
        let q = ProxyPlanner.filterQuote("/a b/c:d,e'f.cube")
        #expect(q == #"/a b/c\\:d\,e\\\'f.cube"#)
    }

    @Test("Lee el avance de -progress")
    func progressParsing() {
        #expect(ProxyEngine.progressSeconds("out_time_us=1500000") == 1.5)
        #expect(ProxyEngine.progressSeconds("out_time_ms=2000000") == 2)
        #expect(ProxyEngine.progressSeconds("frame=12") == nil)
        #expect(ProxyEngine.progressSeconds("out_time_us=N/A") == nil)
    }
}

// MARK: - Plan

@Suite("Plan de proxies")
struct PlanTests {
    func plan(_ days: [DayEntry], rolls: Set<UUID>? = nil, settings: ProxySettings = Fixture.settings(),
              lut: LUTSettings = LUTSettings(), exists: @escaping (URL) -> Bool = { _ in true }) -> ProxyPlanner.Plan {
        ProxyPlanner.plan(days: days, rollIDs: rolls, settings: settings, projectLUT: lut, destination: Fixture.destination,
                          encoders: .all, lutPath: { _ in "/tmp/lut.cube" }, fileExists: exists)
    }

    /// Existen los originales; los proxies no.
    let onlySources: (URL) -> Bool = { !$0.path.hasPrefix(Fixture.destination.path) }

    @Test("Un trabajo por clip, con sonido y LUT")
    func basic() throws {
        let day = Fixture.day(clips: [Fixture.clip(), Fixture.clip("A014C002_290613_APFV.mxf", sound: nil)])
        let p = plan([day], lut: LUTSettings(mode: .file, filePath: "/luts/serie.cube", scope: .logOnly), exists: onlySources)
        #expect(p.jobs.count == 2)
        let first = try #require(p.jobs.first)
        #expect(first.soundFile == "26-01T03.wav")
        #expect(first.lutName == "serie.cube")
        #expect(first.notes.isEmpty)
        #expect(first.arguments.contains { $0.contains("lut3d=file=/tmp/lut.cube") })
        #expect(p.jobs[1].soundFile == nil)
        #expect(p.jobs[1].notes.contains { $0.contains("audio de cámara") })
    }

    @Test("No rehace proxies existentes salvo que se pida")
    func skipExisting() {
        let day = Fixture.day(clips: [Fixture.clip()])
        #expect(plan([day]).skippedExisting == 1)
        #expect(plan([day]).jobs.isEmpty)
        #expect(plan([day], settings: Fixture.settings { $0.skipExisting = false }).jobs.count == 1)
    }

    @Test("Cuenta los clips cuyo original no está (disco desconectado)")
    func missingSources() {
        let day = Fixture.day(clips: [Fixture.clip()])
        let p = plan([day], exists: { _ in false })
        #expect(p.jobs.isEmpty)
        #expect(p.skippedNoFile == 1)
    }

    @Test("Solo los rollos pedidos y solo días analizados")
    func filters() {
        let day = Fixture.day(clips: [Fixture.clip()])
        #expect(plan([day], rolls: [UUID()], exists: onlySources).jobs.isEmpty)
        #expect(plan([day], rolls: [day.rolls[0].id], exists: onlySources).jobs.count == 1)
        #expect(plan([Fixture.day(clips: [Fixture.clip()], analyzed: false)], exists: onlySources).jobs.isEmpty)
    }

    @Test("Avisa cuando un clip queda sin LUT por no estar marcado como Log")
    func lutNote() {
        let day = Fixture.day(clips: [Fixture.clip(gamma: nil)])
        let p = plan([day], lut: LUTSettings(mode: .file, filePath: "/luts/serie.cube", scope: .logOnly), exists: onlySources)
        #expect(p.jobs[0].lutName == nil)
        #expect(p.jobs[0].notes.contains { $0.contains("Sin LUT") })
    }
}

// MARK: - Guardado

@Suite("Guardado del proyecto")
struct PersistenceTests {
    @Test("Un proyecto guardado antes de los proxies se abre con valores por defecto")
    func legacyProject() throws {
        let json = #"{"version":2,"project":{"title":"X","production":"","client":"","company":"","operatorName":"","date":"2026-11-29T10:00:00Z","notes":""},"days":[],"thumbnailsPerClip":3}"#
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let file = try dec.decode(ProjectFile.self, from: Data(json.utf8))
        #expect(file.proxy == ProxySettings())
        #expect(file.proxy.codec == .proResProxy)
        #expect(file.proxy.autoAfterOffload == false)
    }

    @Test("La configuración de proxies se guarda y se recupera igual")
    func roundTrip() throws {
        let s = Fixture.settings { $0.codec = .h264; $0.framing = .fit; $0.naming = .originalSceneTake; $0.parallelJobs = 2; $0.autoAfterOffload = true }
        let data = try JSONEncoder().encode(s)
        #expect(try JSONDecoder().decode(ProxySettings.self, from: data) == s)
    }

    @Test("Valores desconocidos (de una versión futura) no rompen la apertura")
    func unknownValues() throws {
        let s = try JSONDecoder().decode(ProxySettings.self, from: Data(#"{"codec":"av1","width":1801,"framing":"zoom"}"#.utf8))
        #expect(s.codec == .proResProxy)
        #expect(s.framing == .crop)
        #expect(s.width == 1800)
    }

    @Test("Un WAV analizado antes (sin inicio exacto) se sigue leyendo")
    func legacySoundClip() throws {
        let s = try JSONDecoder().decode(SoundClip.self, from: Data(#"{"id":"\#(UUID())","fileName":"a.wav","fileSize":1,"circled":false,"trackNames":[],"userNote":""}"#.utf8))
        #expect(s.startSeconds == nil)
    }
}
