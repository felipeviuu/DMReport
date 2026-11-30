import Foundation
import Testing
@testable import ReportesVideo

@Suite("Elección del WAV de cada clip")
struct SceneMatcherSoundTests {
    func day(dialogue: (tc: String, duration: Double), ambient: (tc: String, duration: Double)) -> DayEntry {
        var d = DayEntry(url: Fixture.dayURL)
        var roll = FolderEntry(url: Fixture.rollURL)
        roll.clips = [Fixture.clip(tc: "10:00:00:00", duration: 20, sound: nil)]
        roll.analyzed = true
        d.rolls = [roll]
        var dx = SoundGroup(url: Fixture.soundURL.appendingPathComponent("Sonido_D2"), label: "02_SOUND/01_DX/Sonido_D2")
        var s = Fixture.soundClip("05-02T01.wav", start: nil, tc: dialogue.tc, duration: dialogue.duration)
        s.scene = "05-02"; s.take = "1"
        dx.files = [s]
        var amb = SoundGroup(url: Fixture.soundURL.appendingPathComponent("AMB"), label: "Audio-AMB_FOLDER02/ZOOM0006")
        amb.files = [Fixture.soundClip("ZOOM0006_LR.WAV", start: nil, tc: ambient.tc, duration: ambient.duration)]
        // El ambiente va primero, como en el disco (orden alfabético).
        d.sound = [amb, dx]
        d.analyzed = true
        return d
    }

    @Test("Con el mismo solape gana el sonido directo, no el ambiente")
    func tieGoesToDialogue() {
        var d = day(dialogue: ("09:59:00:00", 300), ambient: ("09:50:00:00", 3600))
        SceneMatcher.apply(to: &d)
        #expect(d.rolls[0].clips[0].soundFile == "05-02T01.wav")
        #expect(d.rolls[0].clips[0].scene == "5/2")
    }

    @Test("El sonido directo gana aunque el ambiente cubra más del clip")
    func dialogueBeatsLongerAmbient() {
        // El directo empieza 5 s después de la cámara; el ambiente cubre todo el clip.
        var d = day(dialogue: ("10:00:05:00", 60), ambient: ("09:50:00:00", 3600))
        SceneMatcher.apply(to: &d)
        #expect(d.rolls[0].clips[0].soundFile == "05-02T01.wav")
    }

    @Test("Si solo hay ambiente, se usa el ambiente")
    func ambientWhenAlone() {
        var d = day(dialogue: ("12:00:00:00", 60), ambient: ("09:50:00:00", 3600))
        SceneMatcher.apply(to: &d)
        #expect(d.rolls[0].clips[0].soundFile == "ZOOM0006_LR.WAV")
    }

    @Test("Reconoce carpetas y archivos de ambiente")
    func ambientNames() {
        for amb in ["AMB_FOLDER01/ZOOM0001", "Audio-AMB_FOLDER02/ZOOM0006", "02_SOUND/02_AMB/Audio_D6", "Audio_PROD_D5_AMB", "Ambiente plaza", "Room Tone"] {
            #expect(SceneMatcher.isAmbient(amb), "\(amb)")
        }
        for dx in ["Sonido_D2_PROD", "02_SOUND/01_DX/Audio_D10", "Main_D5_PROD", "Cámara", "Sonido/D1", "Ambar"] {
            #expect(!SceneMatcher.isAmbient(dx), "\(dx)")
        }
    }
}
