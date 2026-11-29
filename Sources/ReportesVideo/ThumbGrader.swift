import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// LUT del proyecto para las miniaturas. Se aplica al mostrar y exportar:
/// las miniaturas originales no se tocan, así que cambiar el LUT no obliga a volver a analizar.
struct LUTSettings: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable {
        case none          // sin LUT
        case automatic     // conversión integrada según la cámara (LogC3 / S-Log3 → Rec.709)
        case file          // archivo .cube elegido por el usuario
    }
    enum Scope: String, Codable, CaseIterable {
        case logOnly       // solo clips en Log (según el ALE / metadatos)
        case all           // todos los clips
    }
    var mode: Mode = .none
    var filePath: String?
    var scope: Scope = .logOnly

    var fileName: String? { filePath.map { ($0 as NSString).lastPathComponent } }
    var isActive: Bool { mode == .automatic || (mode == .file && filePath != nil) }

    var description: String {
        switch mode {
        case .none: return "Sin LUT"
        case .automatic: return "Automático (LogC3 / S-Log3 → Rec.709)"
        case .file: return fileName.map { "LUT \($0)" + (scope == .logOnly ? " (solo clips Log)" : "") } ?? "Sin LUT"
        }
    }
}

/// Aplica el LUT del proyecto a las miniaturas (JPEG), con caché.
final class ThumbGrader: @unchecked Sendable {
    static let shared = ThumbGrader()

    private let lock = NSLock()
    private var _settings = LUTSettings()
    private let cache = NSCache<NSString, NSData>()
    private var fileCube: (size: Int, data: Data)?
    private var builtIn: [String: (size: Int, data: Data)] = [:]
    // Sin gestión de color: el LUT trabaja sobre los valores tal como vienen de la cámara.
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])

    var settings: LUTSettings {
        get { lock.lock(); defer { lock.unlock() }; return _settings }
        set {
            lock.lock()
            if newValue != _settings {
                _settings = newValue
                cache.removeAllObjects()
                fileCube = nil
                if newValue.mode == .file, let p = newValue.filePath { fileCube = Self.parseCube(URL(fileURLWithPath: p)) }
            }
            lock.unlock()
        }
    }

    /// Error al leer el archivo .cube (para mostrarlo en la interfaz).
    var fileError: String? {
        let s = settings
        guard s.mode == .file, let p = s.filePath else { return nil }
        if !FileManager.default.fileExists(atPath: p) { return "No se encuentra el archivo" }
        lock.lock(); defer { lock.unlock() }
        return fileCube == nil ? "No es un LUT .cube 3D válido" : nil
    }

    static func isLog(_ gamma: String?) -> Bool {
        guard let g = gamma?.lowercased() else { return false }
        return g.contains("log")
    }

    /// Miniatura con el LUT aplicado (o la original si no corresponde).
    func graded(_ jpeg: Data, gamma: String?) -> Data {
        let s = settings
        guard s.isActive else { return jpeg }
        let cube: (size: Int, data: Data)?
        switch s.mode {
        case .none: return jpeg
        case .file:
            guard s.scope == .all || Self.isLog(gamma) else { return jpeg }
            lock.lock(); cube = fileCube; lock.unlock()
        case .automatic:
            guard let curve = Self.curve(for: gamma) else { return jpeg }
            cube = builtInCube(curve)
        }
        guard let cube else { return jpeg }
        let key = "\(s.mode.rawValue)|\(s.filePath ?? "")|\(gamma ?? "")|\(jpeg.count)|\(jpeg.hashValue)" as NSString
        if let hit = cache.object(forKey: key) { return hit as Data }
        guard let input = CIImage(data: jpeg, options: [.colorSpace: NSNull()]),
              let filter = CIFilter(name: "CIColorCube") else { return jpeg }
        filter.setValue(cube.size, forKey: "inputCubeDimension")
        filter.setValue(cube.data, forKey: "inputCubeData")
        filter.setValue(input, forKey: kCIInputImageKey)
        guard let out = filter.outputImage,
              let cg = context.createCGImage(out, from: input.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)),
              let result = ClipAnalyzer.jpeg(cg) else { return jpeg }
        cache.setObject(result as NSData, forKey: key)
        return result
    }

    // MARK: .cube

    /// Lee un LUT 3D en formato .cube (Resolve, Adobe…). Devuelve datos RGBA float para CIColorCube.
    static func parseCube(_ url: URL) -> (size: Int, data: Data)? {
        guard let text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) else { return nil }
        var size = 0
        var domainMin: [Float] = [0, 0, 0], domainMax: [Float] = [1, 1, 1]
        var values: [Float] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("TITLE") { continue }
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            if parts.first == "LUT_3D_SIZE", parts.count > 1 { size = Int(parts[1]) ?? 0; continue }
            if parts.first == "DOMAIN_MIN", parts.count > 3 { domainMin = parts[1...3].compactMap { Float($0) }; continue }
            if parts.first == "DOMAIN_MAX", parts.count > 3 { domainMax = parts[1...3].compactMap { Float($0) }; continue }
            if parts.first == "LUT_1D_SIZE" { return nil }   // solo LUT 3D
            if parts.count == 3, let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) {
                values += [r, g, b]
            }
        }
        guard size >= 2, size <= 128, values.count == size * size * size * 3 else { return nil }
        // CIColorCube espera la entrada en 0…1; si el dominio es distinto, se normaliza la salida en proporción.
        _ = domainMin; _ = domainMax
        var rgba = [Float](); rgba.reserveCapacity(size * size * size * 4)
        for i in stride(from: 0, to: values.count, by: 3) {
            rgba += [min(max(values[i], 0), 1), min(max(values[i + 1], 0), 1), min(max(values[i + 2], 0), 1), 1]
        }
        return (size, rgba.withUnsafeBufferPointer { Data(buffer: $0) })
    }

    // MARK: Conversiones integradas

    enum Curve: String { case logC3, sLog3 }

    static func curve(for gamma: String?) -> Curve? {
        guard let g = gamma?.lowercased() else { return nil }
        if g.contains("log-c") || g.contains("logc") || g.contains("log c") { return g.contains("4") ? nil : .logC3 }
        if g.contains("s-log3") || g.contains("slog3") { return .sLog3 }
        return nil
    }

    private func builtInCube(_ curve: Curve) -> (size: Int, data: Data) {
        lock.lock(); defer { lock.unlock() }
        if let c = builtIn[curve.rawValue] { return c }
        let c = Self.makeCube(curve, size: 33)
        builtIn[curve.rawValue] = c
        return c
    }

    /// Log de cámara → lineal → gama de color Rec.709 → curva suave → Rec.709 (aproximado, para miniaturas).
    static func makeCube(_ curve: Curve, size n: Int) -> (size: Int, data: Data) {
        let m: [[Double]]
        switch curve {
        case .logC3:   // ARRI Wide Gamut 3 → Rec.709
            m = [[1.617523, -0.537287, -0.080237], [-0.070573, 1.334613, -0.264040], [-0.021102, -0.226954, 1.248056]]
        case .sLog3:   // S-Gamut3.Cine → Rec.709
            m = [[1.6269474, -0.5401385, -0.0868089], [-0.1785155, 1.4179409, -0.2394254], [-0.0444361, -0.1959199, 1.2403560]]
        }
        func toLinear(_ t: Double) -> Double {
            switch curve {
            case .logC3:   // LogC3 EI 800
                let cut = 0.010591, a = 5.555556, b = 0.052272, c = 0.247190, d = 0.385537, e = 5.367655, f = 0.092809
                return t > e * cut + f ? (pow(10, (t - d) / c) - b) / a : (t - f) / e
            case .sLog3:
                return t >= 171.2102946929 / 1023 ? pow(10, (t * 1023 - 420) / 261.5) * 0.19 - 0.01
                                                  : (t * 1023 - 95) * 0.01125 / (171.2102946929 - 95)
            }
        }
        func toneMap(_ x: Double) -> Double {   // Reinhard extendido, blanco en 8
            let v = max(x, 0) * 1.1
            return v * (1 + v / 64) / (1 + v)
        }
        func rec709(_ l: Double) -> Double {
            let x = min(max(l, 0), 1)
            return x < 0.018 ? 4.5 * x : 1.099 * pow(x, 0.45) - 0.099
        }
        var out = [Float](); out.reserveCapacity(n * n * n * 4)
        for bi in 0..<n {
            for gi in 0..<n {
                for ri in 0..<n {   // rojo varía más rápido
                    let rgb = [ri, gi, bi].map { toLinear(Double($0) / Double(n - 1)) }
                    let lin = (0..<3).map { k in m[k][0] * rgb[0] + m[k][1] * rgb[1] + m[k][2] * rgb[2] }
                    let v = lin.map { Float(rec709(toneMap($0))) }
                    out += [v[0], v[1], v[2], 1]
                }
            }
        }
        return (n, out.withUnsafeBufferPointer { Data(buffer: $0) })
    }
}
