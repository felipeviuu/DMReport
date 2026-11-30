import Foundation
import Testing
@testable import ReportesVideo

/// Pruebas con ffmpeg de verdad: crean un clip ProRes 4444 con timecode, un WAV BWF y un LUT,
/// generan el proxy y lo revisan con ffprobe. Se saltan si ffmpeg no está instalado.
@Suite("Proxies con ffmpeg", .enabled(if: Tools.ffmpeg != nil && Tools.ffprobe != nil, "Hace falta ffmpeg"), .serialized)
struct ProxyEngineTests {

    /// Carpeta temporal con la estructura de un día de rodaje.
    final class Workspace {
        let root: URL
        let day: URL
        let roll: URL
        let sound: URL
        let proxies: URL

        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("DMReportTests-\(UUID().uuidString)", isDirectory: true)
            day = root.appendingPathComponent("D01_20261118", isDirectory: true)
            roll = day.appendingPathComponent("A001APFV", isDirectory: true)
            sound = day.appendingPathComponent("SOUND", isDirectory: true)
            proxies = root.appendingPathComponent("Proxies", isDirectory: true)
            for d in [roll, sound, proxies] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }

    @discardableResult
    static func ffmpeg(_ args: [String]) throws -> Data {
        try run(Tools.ffmpeg!, ["-hide_banner", "-v", "error", "-y"] + args)
    }

    static func run(_ exe: String, _ args: [String]) throws -> Data {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        if p.terminationStatus != 0 {
            throw NSError(domain: "ffmpeg", code: Int(p.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: String(decoding: errData, as: UTF8.self)])
        }
        return data
    }

    static func probe(_ url: URL) throws -> [String: Any] {
        let data = try run(Tools.ffprobe!, ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", url.path])
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// Un LUT que vuelve todo rojo puro: fácil de comprobar en la imagen.
    static func writeRedLUT(to url: URL) throws {
        var lines = ["LUT_3D_SIZE 2"]
        for _ in 0..<8 { lines.append("1.0 0.0 0.0") }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// Volumen medio (dB) de un tramo del audio del archivo.
    static func meanVolume(_ url: URL, from start: Double, duration: Double) throws -> Double {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Tools.ffmpeg!)
        p.arguments = ["-hide_banner", "-nostats", "-ss", String(start), "-t", String(duration), "-i", url.path,
                       "-map", "0:a:0", "-af", "volumedetect", "-f", "null", "-"]
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        let text = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        let line = try #require(text.split(separator: "\n").first { $0.contains("mean_volume:") })
        return try #require(Double(line.split(separator: ":").last!.replacingOccurrences(of: "dB", with: "").trimmingCharacters(in: .whitespaces)))
    }

    @Test("Genera el proxy recortado, con LUT, sonido sincronizado y timecode")
    func endToEnd() async throws {
        let ws = try Workspace()
        // Clip: 2 s de ProRes 4444 a 448×310 (aspecto de Open Gate) con TC 10:00:00:00 y audio de cámara en silencio.
        let clipURL = ws.roll.appendingPathComponent("A001C001_261118_R1AB.mov")
        try Self.ffmpeg(["-f", "lavfi", "-i", "testsrc2=size=448x310:rate=24", "-f", "lavfi", "-i", "anullsrc=r=48000:cl=mono",
                         "-t", "2", "-c:v", "prores_ks", "-profile:v", "4", "-pix_fmt", "yuv444p10le",
                         "-c:a", "pcm_s24le", "-timecode", "10:00:00:00", clipURL.path])
        // Sonido: empieza 1 s antes que el clip (09:59:59:00). 1 s de silencio y luego 2 s de tono:
        // si la sincronización está bien, el proxy tiene tono desde el primer cuadro.
        let wavURL = ws.sound.appendingPathComponent("26-01T03.wav")
        try Self.ffmpeg(["-f", "lavfi", "-i", "anullsrc=r=48000:cl=mono", "-f", "lavfi", "-i", "sine=frequency=1000:sample_rate=48000",
                         "-filter_complex", "[0]atrim=duration=1[s];[1]atrim=duration=2[t];[s][t]concat=n=2:v=0:a=1",
                         "-c:a", "pcm_s24le", "-write_bext", "1", "-metadata", "time_reference=\(35_999 * 48_000)", wavURL.path])
        // LUT en una ruta con espacios, coma, dos puntos y comilla (como las de Google Drive).
        let lutURL = ws.root.appendingPathComponent("LUT, serie: 'final'/rojo 1.cube")
        try Self.writeRedLUT(to: lutURL)

        // Analizar como lo hace la app.
        var day = DayEntry(url: ws.day)
        var roll = FolderEntry(url: ws.roll)
        roll.clips = [await ClipAnalyzer.analyze(clipURL, folder: ws.roll, options: .init(includeSubfolders: true, thumbnailsPerClip: 0))]
        roll.analyzed = true
        day.rolls = [roll]
        var group = SoundGroup(url: ws.sound, label: "SOUND")
        group.files = [SoundAnalyzer.analyze(wavURL)]
        day.sound = [group]
        day.analyzed = true
        SceneMatcher.apply(to: &day)

        let clip = day.rolls[0].clips[0]
        #expect(clip.timecode == "10:00:00:00")
        #expect(day.sound[0].files[0].startSeconds == 35_999)
        #expect(clip.soundFile == "26-01T03.wav")

        var settings = ProxySettings()
        settings.width = 180
        settings.height = 108
        settings.destinationPath = ws.proxies.path
        let projectLUT = LUTSettings(mode: .file, filePath: lutURL.path, scope: .all)
        let plan = ProxyPlanner.plan(days: [day], rollIDs: nil, settings: settings, projectLUT: projectLUT, destination: ws.proxies,
                                     encoders: await ProxyEngine.detectEncoders(ffmpeg: Tools.ffmpeg!), lutPath: { _ in lutURL.path })
        let job = try #require(plan.jobs.first)
        #expect(job.soundFile == "26-01T03.wav")
        #expect(job.output.path == ws.proxies.path + "/D01_20261118/A001APFV/A001C001_261118_R1AB.mov")

        let progress = ProgressLog()
        let outcome = await ProxyEngine.run(job, ffmpeg: Tools.ffmpeg!) { progress.add($0) }
        #expect(outcome == .done)
        #expect(FileManager.default.fileExists(atPath: job.output.path))
        #expect(!FileManager.default.fileExists(atPath: job.partialOutput.path))
        #expect(progress.last == 1)

        // Imagen: 180×108, ProRes Proxy, 2 s, con el timecode del clip.
        let info = try Self.probe(job.output)
        let streams = try #require(info["streams"] as? [[String: Any]])
        let video = try #require(streams.first { $0["codec_type"] as? String == "video" })
        #expect(video["width"] as? Int == 180)
        #expect(video["height"] as? Int == 108)
        #expect(video["codec_name"] as? String == "prores")
        #expect((video["profile"] as? String)?.lowercased() == "proxy")
        let duration = Double((info["format"] as? [String: Any])?["duration"] as? String ?? "") ?? 0
        #expect(abs(duration - 2) < 0.1)
        let tcs = streams.compactMap { ($0["tags"] as? [String: Any])?["timecode"] as? String }
        #expect(tcs.contains("10:00:00:00"))

        // LUT aplicado: todo rojo.
        let pixel = try Self.ffmpeg(["-i", job.output.path, "-frames:v", "1", "-vf", "scale=1:1", "-f", "rawvideo", "-pix_fmt", "rgb24", "pipe:1"])
        #expect(pixel.count == 3)
        #expect(pixel[0] > 200 && pixel[1] < 60 && pixel[2] < 60)

        // Sonido: una pista, la del WAV, con tono desde el principio (no el silencio del primer segundo del WAV).
        let audio = streams.filter { $0["codec_type"] as? String == "audio" }
        #expect(audio.count == 1)
        #expect(try Self.meanVolume(job.output, from: 0, duration: 0.5) > -30)
    }

    @Test("Prepara el LUT automático y el del proyecto como .cube con rutas simples")
    func lutStaging() throws {
        let ws = try Workspace()
        let staging = LUTStaging()
        let builtIn = try #require(staging.path(for: .builtIn(.logC3)))
        #expect(ThumbGrader.parseCube(URL(fileURLWithPath: builtIn))?.size == 33)
        let original = ws.root.appendingPathComponent("Mi LUT, v2: final.cube")
        try Self.writeRedLUT(to: original)
        let staged = try #require(staging.path(for: .file(path: original.path)))
        #expect(!staged.contains(" ") && !staged.contains(","))
        #expect(ThumbGrader.parseCube(URL(fileURLWithPath: staged))?.size == 2)
        #expect(staging.path(for: .file(path: ws.root.appendingPathComponent("no-existe.cube").path)) == nil)
    }

    @Test("Si ffmpeg falla, no queda ningún archivo y se explica el error")
    func failure() async throws {
        let ws = try Workspace()
        let output = ws.proxies.appendingPathComponent("X/no.mov")
        var job = ProxyJob(dayID: UUID(), rollID: UUID(), clipID: UUID(), source: ws.roll.appendingPathComponent("no-existe.mov"),
                           output: output, duration: 1, arguments: [])
        job.arguments = ProxyPlanner.arguments(source: job.source, partialOutput: job.partialOutput, clip: Fixture.clip(sound: nil),
                                               settings: ProxySettings(), sound: nil, lutPath: nil)
        let outcome = await ProxyEngine.run(job, ffmpeg: Tools.ffmpeg!) { _ in }
        guard case .failed(let message) = outcome else {
            Issue.record("Se esperaba un error y fue \(outcome)")
            return
        }
        #expect(message.contains("no-existe.mov") || message.lowercased().contains("no such file"))
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(!FileManager.default.fileExists(atPath: job.partialOutput.path))
    }

    @Test("Cancelar detiene ffmpeg y borra el archivo a medias")
    func cancel() async throws {
        let ws = try Workspace()
        let output = ws.proxies.appendingPathComponent("largo.mov")
        var job = ProxyJob(dayID: UUID(), rollID: UUID(), clipID: UUID(), source: output, output: output, duration: 30, arguments: [])
        // 30 s en tiempo real (-re): da tiempo de cancelar.
        job.arguments = ["-hide_banner", "-nostdin", "-y", "-v", "error", "-progress", "pipe:1", "-re",
                         "-f", "lavfi", "-i", "testsrc2=size=64x64:rate=24", "-t", "30", "-c:v", "prores_ks", "-f", "mov", job.partialOutput.path]
        let task = Task { await ProxyEngine.run(job, ffmpeg: Tools.ffmpeg!) { _ in } }
        try await Task.sleep(for: .milliseconds(800))
        task.cancel()
        let outcome = await task.value
        #expect(outcome == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(!FileManager.default.fileExists(atPath: job.partialOutput.path))
    }

    @MainActor
    @Test("La cola genera varios proxies, de a dos, y no repite uno que ya está en cola")
    func queue() async throws {
        let ws = try Workspace()
        func job(_ name: String) -> ProxyJob {
            let out = ws.proxies.appendingPathComponent(name + ".mov")
            var j = ProxyJob(dayID: UUID(), rollID: UUID(), clipID: UUID(), source: out, output: out, duration: 0.5, arguments: [])
            j.arguments = ["-hide_banner", "-nostdin", "-y", "-v", "error", "-progress", "pipe:1",
                           "-f", "lavfi", "-i", "testsrc2=size=64x64:rate=24", "-t", "0.5", "-c:v", "prores_ks", "-f", "mov", j.partialOutput.path]
            return j
        }
        let q = ProxyQueue()
        let finished = FinishFlag()
        q.onFinish = { done, failed, cancelled in finished.set(done: done, failed: failed, cancelled: cancelled) }
        let jobs = ["a", "b", "c"].map(job)
        #expect(q.enqueue(jobs, ffmpeg: Tools.ffmpeg!, parallel: 2) == 3)
        #expect(q.enqueue([job("a")], ffmpeg: Tools.ffmpeg!, parallel: 2) == 0)
        for _ in 0..<200 where !finished.isSet { try await Task.sleep(for: .milliseconds(50)) }
        #expect(finished.isSet)
        #expect(q.doneCount == 3)
        #expect(q.overallProgress == 1)
        for j in jobs { #expect(FileManager.default.fileExists(atPath: j.output.path)) }
        q.clearFinished()
        #expect(q.items.isEmpty)
    }
}

final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    func add(_ v: Double) { lock.lock(); values.append(v); lock.unlock() }
    var last: Double? { lock.lock(); defer { lock.unlock() }; return values.last }
}

final class FinishFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var result: (Int, Int, Bool)?
    func set(done: Int, failed: Int, cancelled: Bool) { lock.lock(); result = (done, failed, cancelled); lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return result != nil }
}
