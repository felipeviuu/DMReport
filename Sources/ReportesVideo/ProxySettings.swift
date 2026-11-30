import Foundation

/// Cómo se generan los proxies (se guarda con el proyecto).
struct ProxySettings: Codable, Equatable {
    enum Codec: String, Codable, CaseIterable, Identifiable {
        case proResProxy, proResLT, proRes422, h264, hevc
        var id: String { rawValue }

        var label: String {
            switch self {
            case .proResProxy: return "ProRes 422 Proxy"
            case .proResLT: return "ProRes 422 LT"
            case .proRes422: return "ProRes 422"
            case .h264: return "H.264"
            case .hevc: return "HEVC (H.265)"
            }
        }

        var isProRes: Bool { self == .proResProxy || self == .proResLT || self == .proRes422 }
    }

    /// Qué hacer cuando el aspecto del clip no es el de la salida.
    enum Framing: String, Codable, CaseIterable, Identifiable {
        case crop   // llena el cuadro recortando, centrado (p. ej. Open Gate → 1.66)
        case fit    // muestra todo el cuadro, con barras negras
        var id: String { rawValue }
    }

    enum Audio: String, Codable, CaseIterable, Identifiable {
        case synced   // WAV de sonido por timecode (si no hay, el audio de cámara)
        case camera   // audio de cámara
        case none
        var id: String { rawValue }
    }

    enum LUT: String, Codable, CaseIterable, Identifiable {
        case none
        case project      // el LUT del proyecto, con su alcance (p. ej. solo clips en Log)
        case projectAll   // el LUT del proyecto en todos los clips
        var id: String { rawValue }
    }

    enum Naming: String, Codable, CaseIterable, Identifiable {
        case original            // A014C001_290613_APFV.mov (relink directo en el montaje)
        case originalSceneTake   // A014C001_290613_APFV_26-1_T3.mov
        var id: String { rawValue }
    }

    /// Carpeta donde se guardan los proxies (nunca dentro del material original).
    var destinationPath: String?
    var codec: Codec = .proResProxy
    var width = 1920
    var height = 1080
    var framing: Framing = .crop
    var lut: LUT = .project
    var audio: Audio = .synced
    var naming: Naming = .original
    /// No volver a generar un proxy que ya existe.
    var skipExisting = true
    /// Generar proxies solos cuando aparece una copia verificada de Bitmatch.
    var autoAfterOffload = false
    /// Proxies que se generan a la vez (2 ayuda desde un SSD; desde un HDD conviene 1).
    var parallelJobs = 1

    var destinationURL: URL? { destinationPath.map { URL(fileURLWithPath: $0, isDirectory: true) } }
    var destinationName: String? { destinationPath.map { ($0 as NSString).lastPathComponent } }

    /// Tamaños de salida frecuentes.
    struct SizePreset: Identifiable, Hashable {
        var width: Int
        var height: Int
        var name: String
        var id: String { "\(width)x\(height)" }
    }

    static let sizePresets: [SizePreset] = [
        .init(width: 1920, height: 1080, name: "HD 16:9"),
        .init(width: 1800, height: 1080, name: "1.66:1"),
        .init(width: 1998, height: 1080, name: "1.85:1"),
        .init(width: 1920, height: 804, name: "2.39:1"),
        .init(width: 1280, height: 720, name: "720p 16:9"),
        .init(width: 1080, height: 1920, name: "Vertical 9:16"),
    ]

    var aspectText: String { Self.aspectText(width: width, height: height) }

    static func aspectText(width: Int, height: Int) -> String {
        guard width > 0, height > 0 else { return "—" }
        return String(format: "%.2f:1", Double(width) / Double(height))
    }

    /// Ajusta el tamaño a números pares y razonables (los códecs piden pares).
    mutating func normalizeSize() {
        width = Self.even(min(max(width, 16), 8192))
        height = Self.even(min(max(height, 16), 8192))
        parallelJobs = min(max(parallelJobs, 1), 4)
    }

    static func even(_ v: Int) -> Int { v - v % 2 }

    init() {}

    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        let def = ProxySettings()
        destinationPath = try c.decodeIfPresent(String.self, forKey: .destinationPath)
        codec = (try? c.decodeIfPresent(Codec.self, forKey: .codec)) ?? def.codec
        width = try c.decodeIfPresent(Int.self, forKey: .width) ?? def.width
        height = try c.decodeIfPresent(Int.self, forKey: .height) ?? def.height
        framing = (try? c.decodeIfPresent(Framing.self, forKey: .framing)) ?? def.framing
        lut = (try? c.decodeIfPresent(LUT.self, forKey: .lut)) ?? def.lut
        audio = (try? c.decodeIfPresent(Audio.self, forKey: .audio)) ?? def.audio
        naming = (try? c.decodeIfPresent(Naming.self, forKey: .naming)) ?? def.naming
        skipExisting = try c.decodeIfPresent(Bool.self, forKey: .skipExisting) ?? def.skipExisting
        autoAfterOffload = try c.decodeIfPresent(Bool.self, forKey: .autoAfterOffload) ?? def.autoAfterOffload
        parallelJobs = try c.decodeIfPresent(Int.self, forKey: .parallelJobs) ?? def.parallelJobs
        normalizeSize()
    }
}
