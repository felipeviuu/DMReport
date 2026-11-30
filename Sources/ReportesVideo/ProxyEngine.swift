import Foundation

/// Ejecuta ffmpeg para un proxy: progreso, cancelación y archivo final solo si todo salió bien.
enum ProxyEngine {

    enum Outcome: Equatable, Sendable {
        case done
        case failed(String)
        case cancelled
    }

    /// Qué codificadores por hardware tiene este ffmpeg (se consulta una vez).
    static func detectEncoders(ffmpeg: String) async -> ProxyPlanner.Encoders {
        guard let data = await Tools.run(ffmpeg, ["-hide_banner", "-encoders"], timeout: 15),
              let text = String(data: data, encoding: .utf8) else { return .all }
        return ProxyPlanner.Encoders(proResHardware: text.contains("prores_videotoolbox"),
                                     h264Hardware: text.contains("h264_videotoolbox"),
                                     hevcHardware: text.contains("hevc_videotoolbox"))
    }

    /// Segundos procesados según una línea de `-progress` ("out_time_us=1234567").
    static func progressSeconds(_ line: Substring) -> Double? {
        for key in ["out_time_us=", "out_time_ms="] where line.hasPrefix(key) {   // ambos vienen en microsegundos
            return Double(line.dropFirst(key.count)).map { $0 / 1_000_000 }
        }
        return nil
    }

    /// Genera un proxy. `progress` recibe la fracción 0…1 (si se conoce la duración).
    static func run(_ job: ProxyJob, ffmpeg: String, progress: @escaping @Sendable (Double) -> Void) async -> Outcome {
        if Task.isCancelled { return .cancelled }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: job.output.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            return .failed("No se pudo crear la carpeta: \(error.localizedDescription)")
        }
        try? fm.removeItem(at: job.partialOutput)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = job.arguments
        process.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err

        let errors = ErrorTail()
        err.fileHandleForReading.readabilityHandler = { h in errors.append(h.availableData) }
        let duration = job.duration ?? 0
        let lines = LineBuffer()
        out.fileHandleForReading.readabilityHandler = { h in
            for line in lines.append(h.availableData) {
                if duration > 0, let s = progressSeconds(line[...]) { progress(min(max(s / duration, 0), 1)) }
            }
        }

        let status: Int32? = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Int32?, Never>) in
                process.terminationHandler = { p in cont.resume(returning: p.terminationStatus) }
                do { try process.run() } catch {
                    process.terminationHandler = nil
                    cont.resume(returning: nil)
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        out.fileHandleForReading.readabilityHandler = nil
        err.fileHandleForReading.readabilityHandler = nil

        if Task.isCancelled {
            try? fm.removeItem(at: job.partialOutput)
            return .cancelled
        }
        guard let status else {
            return .failed("No se pudo ejecutar ffmpeg")
        }
        guard status == 0, fm.fileExists(atPath: job.partialOutput.path) else {
            try? fm.removeItem(at: job.partialOutput)
            return .failed(errors.summary ?? "ffmpeg terminó con error \(status)")
        }
        do {
            if fm.fileExists(atPath: job.output.path) { try fm.removeItem(at: job.output) }
            try fm.moveItem(at: job.partialOutput, to: job.output)
        } catch {
            try? fm.removeItem(at: job.partialOutput)
            return .failed("No se pudo guardar el proxy: \(error.localizedDescription)")
        }
        progress(1)
        return .done
    }
}

/// Junta la salida en líneas completas (los datos llegan en trozos).
private final class LineBuffer: @unchecked Sendable {
    private var pending = Data()
    private let lock = NSLock()

    func append(_ data: Data) -> [String] {
        lock.lock(); defer { lock.unlock() }
        pending.append(data)
        var lines: [String] = []
        while let nl = pending.firstIndex(of: 0x0A) {
            lines.append(String(decoding: pending[pending.startIndex..<nl], as: UTF8.self))
            pending.removeSubrange(pending.startIndex...nl)
        }
        return lines
    }
}

/// Las últimas líneas de error de ffmpeg, para mostrar por qué falló.
private final class ErrorTail: @unchecked Sendable {
    private var text = ""
    private let lock = NSLock()

    func append(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        text += String(decoding: data, as: UTF8.self)
        if text.count > 4000 { text = String(text.suffix(4000)) }
    }

    var summary: String? {
        lock.lock(); defer { lock.unlock() }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        return lines.suffix(2).joined(separator: " · ")
    }
}
