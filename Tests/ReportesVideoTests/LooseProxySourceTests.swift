import Foundation
import Testing
@testable import ReportesVideo

/// Proxies desde una tarjeta o carpeta que no está en el reporte.
@Suite("Proxies desde una tarjeta o carpeta", .enabled(if: Tools.ffmpeg != nil, "Hace falta ffmpeg"), .serialized)
struct LooseProxySourceTests {

    final class Card {
        let root: URL
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("DMReportLoose-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        deinit { try? FileManager.default.removeItem(at: root) }

        func folder(_ path: String) throws -> URL {
            let u = root.appendingPathComponent(path, isDirectory: true)
            try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
            return u
        }

        /// Clip de 1 s con timecode 10:00:00:00.
        func clip(in folder: URL, _ name: String) throws -> URL {
            let u = folder.appendingPathComponent(name)
            try ProxyEngineTests.ffmpeg(["-f", "lavfi", "-i", "testsrc2=size=448x310:rate=24", "-t", "1", "-c:v", "prores_ks",
                                         "-profile:v", "0", "-timecode", "10:00:00:00", u.path])
            return u
        }

        /// WAV BWF que empieza a las 09:59:59 y dura 3 s: cubre el clip.
        func wav(in folder: URL, _ name: String) throws -> URL {
            let u = folder.appendingPathComponent(name)
            try ProxyEngineTests.ffmpeg(["-f", "lavfi", "-i", "sine=frequency=1000:sample_rate=48000", "-t", "3", "-c:a", "pcm_s24le",
                                         "-write_bext", "1", "-metadata", "time_reference=\(35_999 * 48_000)", u.path])
            return u
        }
    }

    @Test("Una tarjeta con un rollo: lee los clips sin miniaturas y sincroniza con el WAV de otra carpeta")
    func cardWithSeparateSound() async throws {
        let card = try Card()
        let media = try card.folder("A001_CARD")
        try card.clip(in: try card.folder("A001_CARD/A001R1AB"), "A001C001_261118_R1AB.mov")
        let sound = try card.folder("Recorder/DAY01")
        try card.wav(in: sound, "26-01T03.wav")

        let days = await LooseProxySource.load(folders: [media], soundFolder: card.root.appendingPathComponent("Recorder"))
        let day = try #require(days.first)
        #expect(days.count == 1)
        #expect(day.analyzed)
        #expect(day.rolls.map(\.label) == ["A001R1AB"])
        let clip = try #require(day.rolls.first?.clips.first)
        #expect(clip.timecode == "10:00:00:00")
        #expect(clip.thumbnails.isEmpty)
        #expect(clip.soundFile == "26-01T03.wav")

        var s = ProxySettings()
        s.destinationPath = "/Volumes/SSD/Proxies"
        let plan = ProxyPlanner.plan(days: days, rollIDs: nil, settings: s, projectLUT: LUTSettings(),
                                     destination: URL(fileURLWithPath: "/Volumes/SSD/Proxies"), encoders: .all, lutPath: { _ in nil },
                                     fileExists: { $0.path.hasPrefix(card.root.path) || $0.path.hasPrefix("/private" + card.root.path) })
        let job = try #require(plan.jobs.first)
        #expect(job.soundFile == "26-01T03.wav")
        #expect(job.sourceLabel == "A001_CARD")
        #expect(job.output.path == "/Volumes/SSD/Proxies/A001_CARD/A001R1AB/A001C001_261118_R1AB.mov")
    }

    @Test("Elegir directo la carpeta del rollo: un solo nivel en el destino")
    func rollFolderItself() async throws {
        let card = try Card()
        let roll = try card.folder("A002R1AB")
        try card.clip(in: roll, "A002C001_261118_R1AB.mov")
        let days = await LooseProxySource.load(folders: [roll], soundFolder: nil)
        let day = try #require(days.first)
        let out = ProxyPlanner.outputURL(for: day.rolls[0].clips[0], roll: day.rolls[0], day: day, settings: ProxySettings(),
                                         destination: URL(fileURLWithPath: "/P"))
        #expect(out.path == "/P/A002R1AB/A002C001_261118_R1AB.mov")
    }

    @Test("Un disco con días (D01, D02) se separa por día y usa el sonido de cada día")
    func diskWithDays() async throws {
        let card = try Card()
        try card.clip(in: try card.folder("Disco/D01_20261118/A001R1AB"), "A001C001.mov")
        try card.wav(in: try card.folder("Disco/D01_20261118/SOUND"), "01.wav")
        try card.clip(in: try card.folder("Disco/D02_20261119/B001R1AB"), "B001C001.mov")
        let days = await LooseProxySource.load(folders: [card.root.appendingPathComponent("Disco")], soundFolder: nil)
        #expect(days.map(\.label) == ["Día 1", "Día 2"])
        #expect(days[0].rolls.first?.clips.first?.soundFile == "01.wav")
        #expect(days[1].rolls.first?.clips.first?.soundFile == nil)
    }

    @Test("Una carpeta sin clips no genera nada")
    func empty() async throws {
        let card = try Card()
        let days = await LooseProxySource.load(folders: [try card.folder("Vacia")], soundFolder: nil)
        #expect(days.allSatisfy { $0.rolls.isEmpty })
    }
}
