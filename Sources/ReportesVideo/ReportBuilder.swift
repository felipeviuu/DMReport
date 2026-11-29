import Foundation

/// Partes del PDF final: páginas generadas desde HTML o PDFs anexados tal cual.
enum PDFPart {
    case html(String)
    case pdf(URL)
}

/// Arma el reporte: HTML (autocontenido), partes para el PDF y CSV.
enum ReportBuilder {

    // MARK: Documentos

    /// Reporte completo en un solo HTML (portada + todos los días).
    static func html(project: ProjectInfo, days: [DayEntry]) -> String {
        document(title: project.title, body: cover(project: project, days: days) + days.map { dayBody($0, project: project, forHTML: true) }.joined())
    }

    /// Master del rodaje para PDF: portada, y por cada día sus páginas seguidas de los PDFs anexados.
    static func masterParts(project: ProjectInfo, days: [DayEntry]) -> [PDFPart] {
        var parts: [PDFPart] = [.html(document(title: project.title, body: cover(project: project, days: days)))]
        for d in days { parts += dayParts(project: project, day: d, standalone: false) }
        return parts
    }

    /// Reporte de un solo día (con su camera report anexado).
    static func dayParts(project: ProjectInfo, day: DayEntry, standalone: Bool = true) -> [PDFPart] {
        let head = standalone ? miniHeader(project) : ""
        return [.html(document(title: "\(project.title) · \(day.label)", body: head + dayBody(day, project: project, forHTML: false)))]
            + day.attachedPDFs.filter { FileManager.default.fileExists(atPath: $0.path) }.map { .pdf($0) }
    }

    static func document(title: String, body: String) -> String {
        """
        <!doctype html><html lang="es"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'; form-action 'none'; base-uri 'none'">
        <title>\(esc(title))</title><style>\(css)</style></head><body>
        \(body)
        <footer>Generado el \(esc(Format.dateTime.string(from: Date()))) con DMReport</footer>
        </body></html>
        """
    }

    // MARK: Portada

    private static func cover(project: ProjectInfo, days: [DayEntry]) -> String {
        let clips = days.map(\.clipCount).reduce(0, +)
        let dur = days.map(\.totalDuration).reduce(0, +)
        let bytes = days.map(\.totalBytes).reduce(0, +)
        let sound = days.map(\.soundCount).reduce(0, +)
        let copyOK = days.map(\.copyStatus.ok).reduce(0, +)
        let copyTotal = days.map(\.copyStatus.total).reduce(0, +)

        var h = "<header class=\"cover\"><div class=\"kicker\">\(days.count > 1 ? "Master report" : "Reporte de rodaje")</div>"
        h += "<h1>\(esc(project.title))</h1>" + projectMeta(project)
        let origins = Array(NSOrderedSet(array: days.map { $0.url.deletingLastPathComponent().path })) as? [String] ?? []
        if !origins.isEmpty {
            h += "<p class=\"path\"><b>Origen:</b> " + origins.map { o in
                let disk = DayScanner.volumeName(o)
                return esc(o) + (o == "/Volumes/" + disk ? "" : " (disco \(esc(disk)))")
            }.joined(separator: " · ") + "</p>"
        }
        if !project.notes.isEmpty { h += "<p class=\"notes\">\(esc(project.notes))</p>" }
        h += "<div class=\"stats\">"
        h += stat("\(days.count)", days.count == 1 ? "día" : "días")
        h += stat("\(clips)", "clips de cámara")
        h += stat(Format.duration(dur), "material de cámara")
        h += stat(Format.bytes(bytes), "tamaño cámara")
        h += stat("\(sound)", "archivos de sonido")
        h += stat(copyTotal == 0 ? "—" : "\(copyOK)/\(copyTotal)", "carpetas verificadas")
        h += "</div>"

        h += "<table class=\"index\"><thead><tr><th>Día</th><th>Fecha</th><th class=\"r\">Rollos</th><th class=\"r\">Clips</th><th class=\"r\">Duración</th><th class=\"r\">Tamaño</th><th class=\"r\">Sonido</th><th>Verificadas</th><th>Camera report</th></tr></thead><tbody>"
        let multiDisk = Set(days.map { $0.url.deletingLastPathComponent().path }).count > 1
        for d in days {
            let cs = d.copyStatus
            let vText = cs.total == 0 ? "—" : (cs.ok == cs.total ? "<span class=\"ok\">✓ \(cs.ok)/\(cs.total)</span>" : "<span class=\"warn\">\(cs.ok)/\(cs.total)</span>")
            let diskTag = multiDisk ? "<br><span class=\"muted small\">\(esc(DayScanner.volumeName(d.url.path)))</span>" : ""
            h += "<tr><td><b>\(esc(d.label))</b>\(diskTag)</td><td>\(esc(d.displayDate ?? ""))</td><td class=\"r\">\(d.rolls.count)</td><td class=\"r\">\(d.clipCount)</td><td class=\"r\">\(Format.duration(d.totalDuration))</td><td class=\"r\">\(Format.bytes(d.totalBytes))</td><td class=\"r\">\(d.soundCount)</td><td>\(vText)</td><td>\(d.attachedPDFs.isEmpty ? "<span class=\"muted\">—</span>" : "Anexado")</td></tr>"
        }
        h += "</tbody></table>"

        // Cámaras usadas en el rodaje
        let cameras = Dictionary(grouping: days.flatMap(\.rolls).flatMap(\.clips).compactMap(\.cameraText), by: { $0 }).mapValues(\.count)
        if !cameras.isEmpty {
            if ThumbGrader.shared.settings.isActive { h += "<p class=\"muted small\">Miniaturas: \(esc(ThumbGrader.shared.settings.description)).</p>" }
            h += "<p class=\"muted small\">Cámaras: " + cameras.sorted { $0.value > $1.value }.map { "\(esc($0.key)) (\($0.value) clips)" }.joined(separator: " · ") + "</p>"
        }
        return h + "</header>"
    }

    private static func projectMeta(_ p: ProjectInfo) -> String {
        var h = "<dl class=\"meta\">"
        for (k, v) in [("Producción", p.production), ("Cliente", p.client), ("Empresa", p.company),
                       ("Operador / DIT", p.operatorName), ("Fecha del reporte", Format.dateOnly.string(from: p.date))] where !v.isEmpty {
            h += "<div><dt>\(k)</dt><dd>\(esc(v))</dd></div>"
        }
        return h + "</dl>"
    }

    private static func miniHeader(_ p: ProjectInfo) -> String {
        "<div class=\"mini\"><b>\(esc(p.title))</b>" + [p.production, p.company, p.operatorName].filter { !$0.isEmpty }.map { " · " + esc($0) }.joined() + "</div>"
    }

    private static func stat(_ value: String, _ label: String) -> String {
        "<div><b>\(esc(value))</b><span>\(esc(label))</span></div>"
    }

    // MARK: Día

    private static func dayBody(_ d: DayEntry, project: ProjectInfo, forHTML: Bool) -> String {
        var h = "<section class=\"day\" id=\"d-\(d.id.uuidString)\"><div class=\"dayhead\"><div class=\"kicker\">\(esc(d.label))</div>"
        h += "<h2>\(esc(d.displayDate ?? d.url.lastPathComponent))</h2></div>"
        h += "<p class=\"path\">\(esc(d.url.path))</p>"
        if !d.notes.isEmpty { h += "<p class=\"notes\">\(esc(d.notes))</p>" }
        h += "<div class=\"stats\">"
        h += stat("\(d.rolls.count)", "rollos de cámara")
        h += stat("\(d.clipCount)", "clips")
        h += stat(Format.duration(d.totalDuration), "duración")
        h += stat(Format.bytes(d.totalBytes), "tamaño")
        h += stat("\(d.soundCount)", "archivos de sonido")
        h += stat(Format.duration(d.soundDuration), "duración sonido")
        h += "</div>"

        // Resumen de rollos
        if !d.rolls.isEmpty {
            h += "<h3 class=\"sec\">Rollos de cámara</h3><table><thead><tr><th>Rollo</th><th>Cámara</th><th class=\"r\">Clips</th><th class=\"r\">Duración</th><th class=\"r\">Tamaño</th><th>TC inicio – fin</th><th>Copia</th></tr></thead><tbody>"
            for r in d.rolls {
                let tcs = r.clips.compactMap(\.timecode)
                let tce = r.clips.compactMap { $0.timecodeEnd ?? $0.timecode }
                let range = tcs.isEmpty ? "—" : "\(tcs.min()!) – \(tce.max()!)"
                h += "<tr><td><b>\(esc(r.label))</b></td><td>\(esc(rollCamera(r) ?? "—"))</td><td class=\"r\">\(r.clips.count)</td><td class=\"r\">\(Format.duration(r.totalDuration))</td><td class=\"r\">\(Format.bytes(r.totalBytes))</td><td class=\"mono\">\(esc(range))</td><td>\(rollBadge(r, d.verifications(for: r.url)))</td></tr>"
            }
            h += "</tbody></table>"
        }

        // Verificación de copias (como el Master Report de Bitmatch)
        if !d.verifications.isEmpty {
            let ok = d.verifications.filter(\.isOK).count
            let safe = d.verifications.filter { $0.isOK && $0.safeToErase }.count
            let bytes = d.verifications.map(\.totalBytes).reduce(0, +)
            h += "<h3 class=\"sec\">Verificación de copias</h3>"
            h += "<p class=\"small\">\(d.verifications.count) transferencias · \(ok) verificadas en todos los destinos (\(safe) marcadas seguras para borrar) · \(Format.bytes(bytes)) copiados</p>"
            h += "<table><thead><tr><th>Origen</th><th>Nota</th><th class=\"r\">Archivos</th><th class=\"r\">Tamaño</th><th>Método</th><th>Destinos</th><th>Estado</th><th>Terminó</th></tr></thead><tbody>"
            for v in d.verifications.sorted(by: { ($0.timestamp ?? .distantPast) < ($1.timestamp ?? .distantPast) }) {
                let method = [v.mode, v.algorithm].compactMap { $0 }.joined(separator: " · ")
                h += "<tr><td><b>\(esc(v.sourceName))</b></td><td class=\"small\">\(esc(v.shortNote ?? ""))</td><td class=\"r\">\(v.fileCount)</td><td class=\"r\">\(Format.bytes(v.totalBytes))</td><td class=\"small\">\(esc(method))</td><td class=\"small\">\(destinationsHTML(v))</td><td>\(badge([v]))</td><td>\(v.timestamp.map { esc(Format.dateTime.string(from: $0)) } ?? "—")</td></tr>"
            }
            h += "</tbody></table>"
        }

        if !d.attachedPDFs.isEmpty {
            h += "<p class=\"small muted\">Anexado al final de este día: "
            h += d.attachedPDFs.map { u in forHTML && u.isFileURL ? "<a href=\"\(esc(u.absoluteString))\">\(esc(u.lastPathComponent))</a>" : esc(u.lastPathComponent) }.joined(separator: ", ")
            h += "</p>"
        }

        // Clips por rollo
        for r in d.rolls { h += rollBody(r, verifs: d.verifications(for: r.url)) }

        // Sonido
        if !d.sound.isEmpty {
            h += "<h3 class=\"sec soundsec\">Sonido</h3>"
            for g in d.sound { h += soundBody(g, verifs: d.verifications(for: g.url)) }
        }
        return h + "</section>"
    }

    private static func rollCamera(_ r: FolderEntry) -> String? {
        if !r.camera.isEmpty { return r.camera }
        let names = r.clips.compactMap(\.cameraText)
        return Dictionary(grouping: names, by: { $0 }).max { $0.value.count < $1.value.count }?.key
    }

    private static func rollBadge(_ r: FolderEntry, _ v: [VerificationRecord]) -> String {
        if !r.manualVerification.trimmingCharacters(in: .whitespaces).isEmpty, !v.allSatisfy(\.isOK) || v.isEmpty {
            return "<span class=\"ok\">✓ Confirmado por DIT</span>"
        }
        return badge(v)
    }

    private static func destinationsHTML(_ v: VerificationRecord) -> String {
        v.destinationResults.map { d in
            let cls = d.isOK ? "ok" : "bad"
            return "<span class=\"\(cls)\">\(esc(d.text))</span>"
        }.joined(separator: "<br>")
    }

    private static func badge(_ v: [VerificationRecord]) -> String {
        guard !v.isEmpty else { return "<span class=\"muted\">Sin reporte</span>" }
        if v.allSatisfy(\.isOK) {
            return v.allSatisfy(\.safeToErase) ? "<span class=\"ok\">✓ Verificado · seguro borrar</span>" : "<span class=\"ok\">✓ Verificado</span>"
        }
        let bad = v.filter { !$0.isOK }
        let partial = bad.allSatisfy { r in r.destinationResults.contains(where: \.isOK) }
        return "<span class=\"\(partial ? "warn" : "bad")\">\(partial ? "⚠" : "✗") \(esc(bad.map(\.statusText).joined(separator: "; ")))</span>"
    }

    private static func rollBody(_ r: FolderEntry, verifs: [VerificationRecord]) -> String {
        var h = "<div class=\"rollhead keepnext\"><h3>\(esc(r.label))</h3><dl class=\"meta\">"
        for (k, v) in [("Cámara", rollCamera(r) ?? ""), ("Rollo / tarjeta", r.roll), ("Lugar", r.location), ("Fecha", r.shootDate)] where !v.isEmpty {
            h += "<div><dt>\(k)</dt><dd>\(esc(v))</dd></div>"
        }
        h += "<div><dt>Clips</dt><dd>\(r.clips.count) · \(Format.duration(r.totalDuration)) · \(Format.bytes(r.totalBytes))</dd></div>"
        h += "<div><dt>Copia</dt><dd>\(rollBadge(r, verifs))</dd></div>"
        if let ale = r.aleFile { h += "<div><dt>Metadatos</dt><dd>\(esc(ale))</dd></div>" }
        h += "</dl>"
        if !r.manualVerification.isEmpty { h += "<p class=\"notes okbox\"><b>Confirmación DIT:</b> \(esc(r.manualVerification))</p>" }
        if !r.notes.isEmpty { h += "<p class=\"notes\">\(esc(r.notes))</p>" }
        h += "</div>"
        if r.clips.isEmpty { h += "<p class=\"muted\">No se encontraron clips.</p>" }

        for c in r.clips {
            h += "<article class=\"clip\"><div class=\"thumbs\">"
            if c.thumbnails.isEmpty {
                h += "<div class=\"nothumb\">Sin vista previa</div>"
            } else {
                for t in c.thumbnails.prefix(3) {
                    let img = ThumbGrader.shared.graded(t, gamma: c.gamma)
                    h += "<img src=\"data:image/jpeg;base64,\(img.base64EncodedString())\" alt=\"\">"
                }
            }
            h += "</div><div class=\"info\"><h4>\(esc(c.fileName))"
            if let s = c.scene {
                let warn = c.sceneUncertain == true ? " ⚠︎" : ""
                h += " <span class=\"tag\(c.sceneUncertain == true ? " tagwarn" : "")\" title=\"\(esc(c.sceneSource ?? ""))\">Esc. \(esc(s))\(c.take.map { t in " / " + (Int(t) != nil ? "T" : "") + esc(t) } ?? "")\(warn)</span>"
                if let src = c.sceneSource { h += " <span class=\"src\">\(esc(src == "sonido" ? "por sonido" : src == "ZoeLog" ? "por ZoeLog" : src))</span>" }
            }
            h += "</h4>"
            if c.relativePath != c.fileName { h += "<p class=\"path\">\(esc(c.relativePath))</p>" }
            h += "<dl class=\"specs\">"
            let tc: String? = c.timecode.map { s in c.timecodeEnd.map { "\(s) – \($0)" } ?? s }
            let specs: [(String, String?)] = [
                ("Duración", c.duration.map { Format.duration($0) }),
                ("Timecode", tc),
                ("Resolución", c.resolutionText),
                ("FPS", c.frameRate.map { Format.fps($0) }),
                ("Códec", c.codec),
                ("Cámara", c.cameraText),
                ("ISO", c.iso),
                ("WB", c.whiteBalance),
                ("Shutter", c.shutter),
                ("Lente", c.lens),
                ("Filtros", c.filters),
                ("Stop", c.stop),
                ("Look", c.look),
                ("Sonido", c.soundFile),
                ("Audio", c.audioChannels.map { ch in "\(ch) ch" + (c.audioSampleRate.map { String(format: " · %.0f kHz", $0 / 1000) } ?? "") }),
                ("Bitrate", c.bitrate.map { Format.bitrate($0) }),
                ("Grabado", c.timecode == nil ? (c.creationDate ?? c.fileDate).map { Format.dateTime.string(from: $0) } : nil),
                ("Tamaño", Format.bytes(c.fileSize))
            ]
            for (k, v) in specs { if let v, !v.isEmpty { h += "<div><dt>\(k)</dt><dd>\(esc(v))</dd></div>" } }
            h += "</dl>"
            if let e = c.error { h += "<p class=\"err\">\(esc(e))</p>" }
            if !c.userNote.isEmpty { h += "<p class=\"notes\">\(esc(c.userNote))</p>" }
            h += "</div></article>"
        }
        return h
    }

    private static func soundBody(_ g: SoundGroup, verifs: [VerificationRecord]) -> String {
        let projects = Set(g.files.compactMap(\.project)).sorted().joined(separator: ", ")
        let tapes = Set(g.files.compactMap(\.tape)).sorted().joined(separator: ", ")
        var h = "<div class=\"rollhead keepnext\"><h3>\(esc(g.label))</h3><dl class=\"meta\">"
        for (k, v) in [("Proyecto", projects), ("Tape", tapes)] where !v.isEmpty { h += "<div><dt>\(k)</dt><dd>\(esc(v))</dd></div>" }
        h += "<div><dt>Archivos</dt><dd>\(g.files.count) · \(Format.duration(g.totalDuration)) · \(Format.bytes(g.totalBytes))</dd></div>"
        h += "<div><dt>Copia</dt><dd>\(badge(verifs))</dd></div></dl></div>"
        h += "<table class=\"sound\"><thead><tr><th>Archivo</th><th>Escena</th><th>Toma</th><th></th><th>TC inicio</th><th class=\"r\">Duración</th><th>Formato</th><th>Pistas</th><th>Cámara</th><th>Nota</th></tr></thead><tbody>"
        for f in g.files {
            let fmt = [f.sampleRate.map { "\($0 / 1000)k" }, f.bitDepth.map { "\($0)b" }, f.channels.map { "\($0)ch" }].compactMap { $0 }.joined(separator: "/")
            let note = [f.note, f.userNote.isEmpty ? nil : f.userNote, f.error].compactMap { $0 }.joined(separator: " — ")
            h += "<tr><td><b>\(esc(f.fileName))</b></td><td>\(esc(f.scene ?? ""))</td><td>\(esc(f.take ?? ""))</td><td>\(f.circled ? "<span class=\"ok\">●</span>" : "")</td><td class=\"mono\">\(esc(f.timecode ?? "—"))</td><td class=\"r\">\(Format.duration(f.duration))</td><td class=\"mono\">\(esc(fmt))</td><td class=\"small\">\(esc(f.trackNames.joined(separator: ", ")))</td><td class=\"small\">\(esc((f.cameraClips ?? []).map { ($0 as NSString).deletingPathExtension }.joined(separator: ", ")))</td><td class=\"small\">\(esc(note))</td></tr>"
        }
        return h + "</tbody></table>"
    }

    // MARK: CSV

    static func clipsCSV(days: [DayEntry]) -> String {
        let header = ["Día", "Fecha", "Rollo", "Cámara (rollo)", "Archivo", "Ruta relativa", "Duración (s)", "Duración",
                      "TC inicio", "TC fin", "Ancho", "Alto", "FPS", "Códec", "Cámara", "ISO", "WB", "Shutter", "Lente", "Look",
                      "Escena", "Toma", "Origen escena", "Filtros", "Stop", "Sonido", "Bitrate (Mb/s)", "Canales audio", "Fecha grabación", "Tamaño (bytes)", "Copia", "Nota", "Error"]
        let iso = ISO8601DateFormatter()
        var lines = [header.map(field).joined(separator: ",")]
        for d in days {
            for r in d.rolls {
                let v = d.verifications(for: r.url)
                let copy = v.isEmpty ? "" : (v.allSatisfy(\.isOK) ? "Verificado" : "Revisar")
                for c in r.clips {
                    var row: [String] = [d.label, d.displayDate ?? "", r.label, r.camera, c.fileName, c.relativePath]
                    row.append(c.duration.map { String(format: "%.3f", $0) } ?? "")
                    row.append(Format.duration(c.duration))
                    row += [c.timecode ?? "", c.timecodeEnd ?? ""]
                    row.append(c.width.map(String.init) ?? "")
                    row.append(c.height.map(String.init) ?? "")
                    row.append(c.frameRate.map { Format.fps($0) } ?? "")
                    row += [c.codec ?? "", c.cameraText ?? "", c.iso ?? "", c.whiteBalance ?? ""]
                    row += [c.shutter ?? "", c.lens ?? "", c.look ?? "", c.scene ?? "", c.take ?? ""]
                    row += [(c.sceneSource ?? "") + (c.sceneUncertain == true ? " (revisar)" : ""), c.filters ?? "", c.stop ?? "", c.soundFile ?? ""]
                    row.append(c.bitrate.map { String(format: "%.2f", $0 / 1_000_000) } ?? "")
                    row.append(c.audioChannels.map(String.init) ?? "")
                    row.append((c.creationDate ?? c.fileDate).map { iso.string(from: $0) } ?? "")
                    row += [String(c.fileSize), copy, c.userNote, c.error ?? ""]
                    lines.append(row.map(field).joined(separator: ","))
                }
            }
        }
        return "\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n"
    }

    static func soundCSV(days: [DayEntry]) -> String {
        let header = ["Día", "Fecha", "Carpeta", "Archivo", "Escena", "Toma", "Circled", "Tape", "Proyecto", "TC inicio", "FPS",
                      "Duración (s)", "Sample rate", "Bits", "Canales", "Pistas", "Clips de cámara", "Nota grabador", "Nota", "Fecha grabación", "Tamaño (bytes)"]
        var lines = [header.map(field).joined(separator: ",")]
        for d in days {
            for g in d.sound {
                for f in g.files {
                    var row: [String] = [d.label, d.displayDate ?? "", g.label, f.fileName, f.scene ?? "", f.take ?? ""]
                    row += [f.circled ? "Sí" : "", f.tape ?? "", f.project ?? "", f.timecode ?? "", f.fps ?? ""]
                    row.append(f.duration.map { String(format: "%.3f", $0) } ?? "")
                    row.append(f.sampleRate.map(String.init) ?? "")
                    row.append(f.bitDepth.map(String.init) ?? "")
                    row.append(f.channels.map(String.init) ?? "")
                    row += [f.trackNames.joined(separator: " | "), (f.cameraClips ?? []).joined(separator: " | "), f.note ?? "", f.userNote, f.recordDate ?? "", String(f.fileSize)]
                    lines.append(row.map(field).joined(separator: ","))
                }
            }
        }
        return "\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n"
    }

    private static func field(_ s: String) -> String {
        s.contains(where: { ",\"\n\r".contains($0) }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s
    }

    static func esc(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\n", with: "<br>")
    }

    static let css = """
    :root{--ink:#16181d;--muted:#6b7080;--line:#e3e5ea;--bg:#fff;--soft:#f5f6f8;--accent:#d9480f;--ok:#2b8a3e;--bad:#c92a2a;--warn:#b35c00}
    *{box-sizing:border-box}
    body{margin:0 auto;padding:32px;font:12.5px/1.45 -apple-system,BlinkMacSystemFont,"Helvetica Neue",sans-serif;color:var(--ink);background:var(--bg);max-width:1100px}
    h1{font-size:30px;margin:4px 0 16px;letter-spacing:-.02em}
    h2{font-size:24px;margin:2px 0 4px;letter-spacing:-.01em}
    h3{font-size:15px;margin:0 0 6px}
    h4{font-size:13px;margin:0 0 2px;word-break:break-all}
    h3.sec{margin-top:22px;padding-bottom:4px;border-bottom:2px solid var(--ink);text-transform:uppercase;letter-spacing:.06em;font-size:12px}
    .kicker{text-transform:uppercase;letter-spacing:.12em;font-size:11px;color:var(--accent);font-weight:700}
    .mini{font-size:11px;color:var(--muted);border-bottom:1px solid var(--line);padding-bottom:6px;margin-bottom:14px}
    .dayhead{border-top:4px solid var(--ink);padding-top:10px}
    dl{margin:0}
    .meta{display:flex;flex-wrap:wrap;gap:6px 26px;margin-bottom:8px}
    .meta dt,.specs dt{font-size:9.5px;text-transform:uppercase;letter-spacing:.06em;color:var(--muted)}
    .meta dd,.specs dd{margin:0;font-weight:500}
    .notes{background:var(--soft);border-left:3px solid var(--accent);padding:7px 11px;margin:8px 0}
    .okbox{border-left-color:var(--ok)}
    .path{color:var(--muted);font-size:10.5px;margin:0 0 8px;word-break:break-all}
    .small{font-size:11px}.muted{color:var(--muted)}.mono{font-family:ui-monospace,Menlo,monospace;font-size:11px}
    .ok{color:var(--ok);font-weight:600}.bad{color:var(--bad);font-weight:600}.warn{color:var(--warn);font-weight:600}
    .src{font-size:9.5px;color:var(--muted);font-weight:400}
    .tag{font-size:10px;font-weight:600;background:var(--soft);border-radius:4px;padding:1px 6px;margin-left:6px;color:var(--accent)}
    .tag.tagwarn{color:var(--warn);background:#fff4e6}
    .stats{display:grid;grid-template-columns:repeat(6,1fr);gap:8px;margin:14px 0}
    .stats div{background:var(--soft);border-radius:8px;padding:10px}
    .stats b{display:block;font-size:19px;font-variant-numeric:tabular-nums;white-space:nowrap}
    .stats span{color:var(--muted);font-size:10.5px}
    table{width:100%;border-collapse:collapse;font-variant-numeric:tabular-nums;margin:6px 0 10px}
    th,td{text-align:left;padding:5px 7px;border-bottom:1px solid var(--line);vertical-align:top}
    th{font-size:9.5px;text-transform:uppercase;letter-spacing:.06em;color:var(--muted);font-weight:600}
    .r{text-align:right;white-space:nowrap}
    td.mono{white-space:nowrap}
    a{color:inherit}
    .rollhead{margin-top:22px;padding-top:10px;border-top:2px solid var(--ink)}
    .clip{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1.35fr);gap:14px;padding:10px 0;border-bottom:1px solid var(--line);break-inside:avoid}
    .thumbs{display:grid;grid-template-columns:repeat(3,1fr);gap:3px;align-content:start}
    .thumbs img{width:100%;aspect-ratio:16/9;object-fit:cover;border-radius:3px;background:#000;display:block}
    .nothumb{grid-column:1/-1;aspect-ratio:48/9;background:var(--soft);border-radius:3px;display:flex;align-items:center;justify-content:center;color:var(--muted);font-size:11px}
    .specs{display:grid;grid-template-columns:repeat(4,minmax(0,1fr));gap:4px 10px;margin-top:4px}
    .specs dd{font-size:11.5px;word-break:break-word}
    .err{color:var(--bad);font-size:11.5px}
    table.sound td{font-size:11.5px}
    section.day{margin-top:48px}
    footer{margin-top:36px;color:var(--muted);font-size:10.5px;text-align:center}
    @media (max-width:720px){body{padding:16px}.clip{grid-template-columns:1fr}.stats{grid-template-columns:repeat(3,1fr)}.specs{grid-template-columns:repeat(2,1fr)}}
    """
}
