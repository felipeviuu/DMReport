import Foundation
import AVFoundation
import CoreMedia
import ImageIO
import UniformTypeIdentifiers

/// Busca clips en una carpeta y lee sus datos técnicos y miniaturas.
/// Usa AVFoundation; para formatos que AVFoundation no abre (MKV, MXF, AVI…)
/// recurre a ffprobe/ffmpeg si están instalados.
enum ClipAnalyzer {
    static let videoExtensions: Set<String> = [
        "mov", "mp4", "m4v", "mxf", "mkv", "avi", "mts", "m2ts", "3gp", "webm",
        "mpg", "mpeg", "wmv", "flv", "braw", "r3d", "crm", "insv", "lrv"
    ]

    struct Options {
        var includeSubfolders = true
        var thumbnailsPerClip = 3
    }

    // MARK: - Escaneo

    static func findClips(in folder: URL, includeSubfolders: Bool) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey]
        var opts: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
        if !includeSubfolders { opts.insert(.skipsSubdirectoryDescendants) }
        guard let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: opts) else { return [] }
        // Carpetas de proxies, miniaturas o checksums de las cámaras: no son clips originales.
        let skipped: Set<String> = ["sub", "thmbnl", "ascmhl", "reports", "proxy", "proxies"]
        var found: [URL] = []
        for case let url as URL in e {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if skipped.contains(url.lastPathComponent.lowercased()) { e.skipDescendants() }
                continue
            }
            guard !url.lastPathComponent.hasPrefix("._"),
                  videoExtensions.contains(url.pathExtension.lowercased()),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            found.append(url)
        }
        return found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    // MARK: - Análisis de un clip

    static func analyze(_ url: URL, folder: URL, options: Options) async -> ClipInfo {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let base = folder.standardizedFileURL.path
        var rel = url.standardizedFileURL.path
        if rel.hasPrefix(base + "/") { rel = String(rel.dropFirst(base.count + 1)) }

        var info = ClipInfo(
            fileName: url.lastPathComponent,
            relativePath: rel,
            fileSize: (attrs?[.size] as? NSNumber)?.int64Value ?? 0,
            fileDate: attrs?[.modificationDate] as? Date
        )

        let avOK = await readWithAVFoundation(url, into: &info)
        if !avOK || info.timecode == nil || info.cameraText == nil {
            await readWithFFprobe(url, into: &info, onlyMissing: avOK)
        }
        if info.cameraText == nil { readSidecarCamera(url, into: &info) }
        if info.duration == nil && info.width == nil {
            info.error = Tools.ffprobe == nil && !avOK
                ? "Formato no compatible (instala ffmpeg para leerlo)"
                : "No se pudieron leer los metadatos"
        }

        if options.thumbnailsPerClip > 0 {
            info.thumbnails = await thumbnails(url, duration: info.duration, count: options.thumbnailsPerClip, avOK: avOK)
        }
        return info
    }

    // MARK: AVFoundation

    private static func readWithAVFoundation(_ url: URL, into info: inout ClipInfo) async -> Bool {
        let asset = AVURLAsset(url: url)
        guard let (duration, tracks, metadata) = try? await asset.load(.duration, .tracks, .metadata) else { return false }
        guard let video = tracks.first(where: { $0.mediaType == .video }) else { return false }

        if duration.isNumeric { info.duration = duration.seconds }
        if let (size, transform, fps, formats, rate) = try? await video.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .formatDescriptions, .estimatedDataRate) {
            let r = CGRect(origin: .zero, size: size).applying(transform)
            info.width = Int(abs(r.width).rounded())
            info.height = Int(abs(r.height).rounded())
            if fps > 0 { info.frameRate = Double(fps) }
            if let f = formats.first { info.codec = codecName(CMFormatDescriptionGetMediaSubType(f)) }
            if rate > 0 { info.bitrate = Double(rate) }
        }

        var channels = 0
        for audio in tracks where audio.mediaType == .audio {
            guard let formats = try? await audio.load(.formatDescriptions) else { continue }
            for f in formats {
                if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee {
                    channels += Int(asbd.mChannelsPerFrame)
                    info.audioSampleRate = asbd.mSampleRate
                }
            }
        }
        if channels > 0 { info.audioChannels = channels }

        if let created = try? await asset.load(.creationDate), let d = try? await created.load(.dateValue) {
            info.creationDate = d
        }
        info.cameraMake = await firstString(metadata, [.commonIdentifierMake, .quickTimeMetadataMake])
        info.cameraModel = await firstString(metadata, [.commonIdentifierModel, .quickTimeMetadataModel])

        if let tc = tracks.first(where: { $0.mediaType == .timecode }) {
            info.timecode = await readTimecode(asset: asset, track: tc)
        }
        return true
    }

    private static func firstString(_ items: [AVMetadataItem], _ ids: [AVMetadataIdentifier]) async -> String? {
        for id in ids {
            for item in AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id) {
                if let s = try? await item.load(.stringValue), !s.isEmpty { return s }
            }
        }
        return nil
    }

    private static func readTimecode(asset: AVAsset, track: AVAssetTrack) async -> String? {
        guard let formats = try? await track.load(.formatDescriptions), let fmt = formats.first,
              let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading(), let sample = output.copyNextSampleBuffer(),
              let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        defer { reader.cancelReading() }

        let subtype = CMFormatDescriptionGetMediaSubType(fmt)
        var frameNumber: Int64
        if subtype == kCMTimeCodeFormatType_TimeCode32 {
            var v: Int32 = 0
            guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: 4, destination: &v) == noErr else { return nil }
            frameNumber = Int64(Int32(bigEndian: v))
        } else if subtype == kCMTimeCodeFormatType_TimeCode64 {
            var v: Int64 = 0
            guard CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: 8, destination: &v) == noErr else { return nil }
            frameNumber = Int64(bigEndian: v)
        } else { return nil }

        let quanta = Int64(CMTimeCodeFormatDescriptionGetFrameQuanta(fmt))
        let flags = CMTimeCodeFormatDescriptionGetTimeCodeFlags(fmt)
        let dropFrame = flags & kCMTimeCodeFlag_DropFrame != 0
        return formatTimecode(frame: frameNumber, fps: quanta, dropFrame: dropFrame)
    }

    static func formatTimecode(frame: Int64, fps: Int64, dropFrame: Bool) -> String? {
        guard fps > 0, frame >= 0 else { return nil }
        var f = frame
        if dropFrame {
            let drop = Int64((Double(fps) * 0.066666).rounded())
            let per10 = fps * 600 - 9 * drop
            let perMin = fps * 60 - drop
            let d = f / per10, m = f % per10
            f += m > drop ? 9 * drop * d + drop * ((m - drop) / perMin) : 9 * drop * d
        }
        let ff = f % fps, s = (f / fps) % 60, mi = (f / (fps * 60)) % 60, h = (f / (fps * 3600)) % 24
        return String(format: "%02lld:%02lld:%02lld%@%02lld", h, mi, s, dropFrame ? ";" : ":", ff)
    }

    static func codecName(_ code: FourCharCode) -> String {
        let known: [String: String] = [
            "avc1": "H.264", "avc3": "H.264", "hvc1": "HEVC (H.265)", "hev1": "HEVC (H.265)",
            "apch": "ProRes 422 HQ", "apcn": "ProRes 422", "apcs": "ProRes 422 LT", "apco": "ProRes 422 Proxy",
            "ap4h": "ProRes 4444", "ap4x": "ProRes 4444 XQ", "aprn": "ProRes RAW", "aprh": "ProRes RAW HQ",
            "mp4v": "MPEG-4", "jpeg": "Motion JPEG", "dvh1": "Dolby Vision HEVC", "av01": "AV1",
            "xdvc": "XDCAM HD", "dvc ": "DV", "dvcp": "DV PAL"
        ]
        let s = String(bytes: [UInt8(code >> 24 & 0xff), UInt8(code >> 16 & 0xff), UInt8(code >> 8 & 0xff), UInt8(code & 0xff)],
                       encoding: .macOSRoman) ?? "?"
        return known[s] ?? s.trimmingCharacters(in: .whitespaces)
    }

    // MARK: ffprobe

    private static func readWithFFprobe(_ url: URL, into info: inout ClipInfo, onlyMissing: Bool) async {
        guard let ffprobe = Tools.ffprobe,
              let data = await Tools.run(ffprobe, ["-v", "error", "-print_format", "json", "-show_format", "-show_streams", url.path]),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let streams = json["streams"] as? [[String: Any]] ?? []
        let format = json["format"] as? [String: Any] ?? [:]
        let ftags = lowercasedTags(format["tags"])
        let video = streams.first { $0["codec_type"] as? String == "video" && ($0["disposition"] as? [String: Any])?["attached_pic"] as? Int != 1 }
        let vtags = lowercasedTags(video?["tags"])

        func set<T>(_ kp: WritableKeyPath<ClipInfo, T?>, _ value: T?) {
            if !onlyMissing || info[keyPath: kp] == nil, let value { info[keyPath: kp] = value }
        }

        let tcFromStreams = streams.lazy.compactMap { self.lowercasedTags($0["tags"])["timecode"] }.first
        set(\.timecode, vtags["timecode"] ?? ftags["timecode"] ?? tcFromStreams)
        set(\.cameraMake, ftags["make"] ?? ftags["com.apple.quicktime.make"] ?? ftags["manufacturer"])
        set(\.cameraModel, ftags["model"] ?? ftags["com.apple.quicktime.model"] ?? ftags["model_name"])
        if onlyMissing { return }

        set(\.duration, Double(format["duration"] as? String ?? ""))
        set(\.bitrate, Double(format["bit_rate"] as? String ?? ""))
        if let v = video {
            set(\.width, v["width"] as? Int)
            set(\.height, v["height"] as? Int)
            set(\.codec, prettyFFCodec(v))
            set(\.frameRate, parseRate(v["avg_frame_rate"] as? String) ?? parseRate(v["r_frame_rate"] as? String))
        }
        let audio = streams.filter { $0["codec_type"] as? String == "audio" }
        let ch = audio.compactMap { $0["channels"] as? Int }.reduce(0, +)
        if ch > 0 { set(\.audioChannels, ch) }
        set(\.audioSampleRate, Double(audio.first?["sample_rate"] as? String ?? ""))
        if let s = ftags["creation_time"] {
            let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            set(\.creationDate, iso.date(from: s) ?? ISO8601DateFormatter().date(from: s))
        }
    }

    private static func lowercasedTags(_ any: Any?) -> [String: String] {
        guard let d = any as? [String: Any] else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in d { if let s = v as? String, !s.isEmpty { out[k.lowercased()] = s } }
        return out
    }

    private static func parseRate(_ s: String?) -> Double? {
        guard let s else { return nil }
        let p = s.split(separator: "/").compactMap { Double($0) }
        guard p.count == 2, p[1] > 0, p[0] > 0 else { return nil }
        return p[0] / p[1]
    }

    private static func prettyFFCodec(_ v: [String: Any]) -> String? {
        let name = v["codec_name"] as? String
        let profile = v["profile"] as? String
        switch name {
        case "h264": return "H.264"
        case "hevc": return "HEVC (H.265)"
        case "prores": return profile.map { "ProRes \($0)" } ?? "ProRes"
        case "dnxhd": return profile.map { "DNx \($0)" } ?? "DNxHD"
        case nil: return nil
        default: return name!.uppercased()
        }
    }

    /// Cámaras Sony/Canon guardan un XML al lado del clip (p. ej. C0001M01.XML).
    private static func readSidecarCamera(_ url: URL, into info: inout ClipInfo) {
        let stem = url.deletingPathExtension().lastPathComponent
        let dir = url.deletingLastPathComponent()
        for name in ["\(stem)M01.XML", "\(stem)M01.xml", "\(stem).XML", "\(stem).xml"] {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(name), options: .mappedIfSafe),
                  data.count < 2_000_000, let xml = String(data: data, encoding: .utf8) else { continue }
            func attr(_ a: String) -> String? {
                guard let r = xml.range(of: "<Device[^>]*\(a)=\"([^\"]+)\"", options: .regularExpression) else { return nil }
                let tag = String(xml[r])
                guard let v = tag.range(of: "\(a)=\"", options: []) else { return nil }
                return String(tag[v.upperBound...].prefix { $0 != "\"" })
            }
            info.cameraMake = info.cameraMake ?? attr("manufacturer")
            info.cameraModel = info.cameraModel ?? attr("modelName")
            if info.cameraText != nil { return }
        }
    }

    // MARK: - Miniaturas

    private static func thumbnails(_ url: URL, duration: Double?, count: Int, avOK: Bool) async -> [Data] {
        let d = max(duration ?? 0, 0)
        let times: [Double] = count == 1 ? [d * 0.5] : (0..<count).map { d * (0.1 + 0.8 * Double($0) / Double(count - 1)) }
        var out: [Data] = []
        if avOK {
            let gen = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            gen.appliesPreferredTrackTransform = true
            gen.maximumSize = CGSize(width: 480, height: 480)
            let tol = CMTime(seconds: min(1, max(d / 50, 0.05)), preferredTimescale: 600)
            gen.requestedTimeToleranceBefore = tol
            gen.requestedTimeToleranceAfter = tol
            for t in times {
                if let img = try? await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)).image,
                   let jpg = jpeg(img) { out.append(jpg) }
            }
        }
        if out.isEmpty, let ffmpeg = Tools.ffmpeg {
            for t in times {
                if let data = await Tools.run(ffmpeg, ["-v", "error", "-ss", String(format: "%.2f", t), "-i", url.path,
                                                       "-frames:v", "1",
                                                       // ProRes 4444 de ARRI viene etiquetado como "gbr": se fuerza bt709 para poder escalarlo.
                                                       "-vf", "setparams=colorspace=bt709:color_primaries=bt709:color_trc=bt709,scale='min(480,iw)':-2,format=yuvj420p",
                                                       "-f", "image2", "-c:v", "mjpeg", "-q:v", "5", "pipe:1"]),
                   !data.isEmpty { out.append(data) }
            }
        }
        return out
    }

    static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }
}

/// Localiza ffmpeg/ffprobe (las apps de Mac no heredan el PATH de la terminal).
enum Tools {
    static let searchPaths = ["/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.local/bin", "/usr/bin"]
    static let ffprobe = find("ffprobe")
    static let ffmpeg = find("ffmpeg")

    static func find(_ name: String) -> String? {
        searchPaths.map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Ejecuta un programa y devuelve su salida estándar (nil si falla o tarda más de `timeout`).
    static func run(_ exe: String, _ args: [String], timeout: TimeInterval = 60) async -> Data? {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                let out = Pipe()
                p.standardOutput = out
                p.standardError = FileHandle.nullDevice
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: nil); return }
                let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                timer.cancel()
                cont.resume(returning: p.terminationStatus == 0 ? data : nil)
            }
        }
    }
}
