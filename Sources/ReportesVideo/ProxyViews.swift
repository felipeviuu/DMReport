import SwiftUI
import AppKit

// MARK: - Panel de proxies

struct ProxyView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            destinationSection
            LooseSourceSection()
            formatSection
            colorAndSoundSection
            automaticSection
            generateSection
            ProxyQueueSection()
        }
        .formStyle(.grouped)
        .navigationTitle("Proxies")
    }

    // MARK: Destino

    @ViewBuilder private var destinationSection: some View {
        let s = model.proxySettings
        Section {
            LabeledContent("Carpeta") {
                HStack {
                    if let p = s.destinationPath {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text((p as NSString).lastPathComponent)
                            Text(DayScanner.volumeName(p) + " · " + p).font(.caption2).foregroundStyle(.tertiary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .help(p)
                    } else {
                        Text("Ninguna").foregroundStyle(.secondary)
                    }
                    Button("Elegir…") { model.chooseProxyDestination() }
                    Button { model.revealProxies() } label: { Image(systemName: "folder") }
                        .help("Mostrar en Finder").disabled(s.destinationPath == nil)
                }
            }
            if let blocker = model.proxyBlocker {
                Label(blocker, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        } header: {
            Text("Destino")
        } footer: {
            Text("Se crea una carpeta por día y por rollo, igual que en el disco: \(s.destinationName ?? "Proxies")/D08_20261126/A014APFV/A014C001….mov. El material original nunca se modifica. Para que sea rápido, usa un SSD distinto del disco donde está el material.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Formato

    @ViewBuilder private var formatSection: some View {
        @Bindable var model = model
        let s = model.proxySettings
        Section {
            Picker("Códec", selection: $model.proxySettings.codec) {
                ForEach(ProxySettings.Codec.allCases) { Text($0.label).tag($0) }
            }
            Picker("Tamaño", selection: sizeBinding) {
                ForEach(ProxySettings.sizePresets) { p in
                    Text("\(p.width)×\(p.height) · \(p.name)").tag(p.id)
                }
                Divider()
                Text(isCustomSize ? "Personalizado: \(s.width)×\(s.height) · \(s.aspectText)" : "Personalizado…").tag("custom")
            }
            if isCustomSize || showCustom {
                LabeledContent("Ancho × alto") {
                    HStack(spacing: 4) {
                        TextField("Ancho", value: $model.proxySettings.width, format: .number.grouping(.never)).frame(width: 70)
                        Text("×")
                        TextField("Alto", value: $model.proxySettings.height, format: .number.grouping(.never)).frame(width: 70)
                        Text(s.aspectText).foregroundStyle(.secondary).frame(width: 60, alignment: .leading)
                    }
                    .multilineTextAlignment(.trailing)
                    .onSubmit { model.proxySettings.normalizeSize() }
                }
            }
            Picker("Encuadre", selection: $model.proxySettings.framing) {
                Text("Recortar al aspecto (centrado)").tag(ProxySettings.Framing.crop)
                Text("Cuadro completo con barras").tag(ProxySettings.Framing.fit)
            }
            .pickerStyle(.radioGroup)
            if let (w, h) = sampleSize {
                LabeledContent("Tus clips") {
                    Text(ProxyPlanner.framingDescription(sourceWidth: w, sourceHeight: h, settings: s))
                        .monospacedDigit().foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                }
            }
        } header: {
            Text("Formato")
        } footer: {
            Text(codecNote).font(.caption).foregroundStyle(.secondary)
        }
    }

    @State private var showCustom = false

    private var isCustomSize: Bool {
        let s = model.proxySettings
        return !ProxySettings.sizePresets.contains { $0.width == s.width && $0.height == s.height }
    }

    private var sizeBinding: Binding<String> {
        Binding(get: {
            let s = model.proxySettings
            return isCustomSize || showCustom ? "custom" : "\(s.width)x\(s.height)"
        }, set: { id in
            if id == "custom" { showCustom = true; return }
            showCustom = false
            if let p = ProxySettings.sizePresets.first(where: { $0.id == id }) {
                model.proxySettings.width = p.width
                model.proxySettings.height = p.height
            }
        })
    }

    /// El tamaño más común de los clips analizados, para el ejemplo de encuadre.
    private var sampleSize: (Int, Int)? {
        let sizes = model.days.flatMap(\.rolls).flatMap(\.clips).compactMap { c -> String? in
            guard let w = c.width, let h = c.height else { return nil }
            return "\(w)x\(h)"
        }
        guard let top = Dictionary(grouping: sizes, by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key else { return nil }
        let p = top.split(separator: "x").compactMap { Int($0) }
        return p.count == 2 ? (p[0], p[1]) : nil
    }

    private var codecNote: String {
        switch model.proxySettings.codec {
        case .proResProxy: return "ProRes 422 Proxy: el más liviano para editar (≈ 20 GB por hora en 1080p). Se codifica con el chip ProRes de la Mac."
        case .proResLT: return "ProRes 422 LT: más calidad que Proxy, el doble de pesado. Se codifica con el chip ProRes de la Mac."
        case .proRes422: return "ProRes 422: calidad alta, pesado para proxies. Se codifica con el chip ProRes de la Mac."
        case .h264: return "H.264: archivos chicos para enviar por internet (≈ 4–5 GB por hora en 1080p), pero más pesados para editar."
        case .hevc: return "HEVC: aún más chico que H.264 (10 bits). Puede ir lento en equipos de edición antiguos."
        }
    }

    // MARK: Color y sonido

    @ViewBuilder private var colorAndSoundSection: some View {
        @Bindable var model = model
        Section {
            Picker("LUT", selection: $model.proxySettings.lut) {
                Text("Sin LUT (Log)").tag(ProxySettings.LUT.none)
                Text("LUT del proyecto · " + model.lut.description).tag(ProxySettings.LUT.project)
                if model.lut.mode == .file {
                    Text("LUT del proyecto en todos los clips").tag(ProxySettings.LUT.projectAll)
                }
            }
            if model.proxySettings.lut != .none && !model.lut.isActive {
                HStack {
                    Label("El proyecto no tiene LUT: los proxies saldrán en Log.", systemImage: "info.circle").foregroundStyle(.secondary)
                    Spacer()
                    Button("Elegir LUT…") { model.selection = .project }.buttonStyle(.link)
                }
            }
            if let e = ThumbGrader.shared.fileError, model.lut.mode == .file, model.proxySettings.lut != .none {
                Label("LUT del proyecto: \(e)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            Picker("Sonido", selection: $model.proxySettings.audio) {
                Text("Sincronizado por timecode (WAV)").tag(ProxySettings.Audio.synced)
                Text("Audio de cámara").tag(ProxySettings.Audio.camera)
                Text("Sin audio").tag(ProxySettings.Audio.none)
            }
            Picker("Nombre del archivo", selection: $model.proxySettings.naming) {
                Text("Igual al clip · A014C001_290613_APFV.mov").tag(ProxySettings.Naming.original)
                Text("Clip + escena/toma · A014C001_290613_APFV_26-1_T3.mov").tag(ProxySettings.Naming.originalSceneTake)
            }
        } header: {
            Text("Color, sonido y nombre")
        } footer: {
            Text("El LUT es el mismo de Datos del reporte (y respeta \"solo clips en Log\"). El sonido es el WAV que se solapa con el clip por timecode, el mismo que asigna escena y toma; si un clip no tiene, lleva el audio de cámara. Los proxies conservan el timecode del clip; con el nombre igual al clip, el montaje los reconecta directo con el original.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Automático

    @ViewBuilder private var automaticSection: some View {
        @Bindable var model = model
        Section {
            Toggle(isOn: $model.proxySettings.autoAfterOffload) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Generar proxies al terminar cada copia de Bitmatch")
                    Text("Cuando aparece un reporte de Bitmatch nuevo y verificado en un día del reporte, se analiza ese día y se generan los proxies de esos rollos. Los días nuevos (D09_…) del disco se agregan solos.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if model.proxySettings.autoAfterOffload {
                Label(model.watcherNote ?? "Iniciando…", systemImage: "eye")
                    .foregroundStyle(model.watcherNote?.hasPrefix("En pausa") == true ? Color.orange : .secondary)
            }
            Stepper(value: $model.proxySettings.parallelJobs, in: 1...4) {
                LabeledContent("Proxies a la vez", value: "\(model.proxySettings.parallelJobs)")
            }
            Toggle("No rehacer los proxies que ya existen", isOn: $model.proxySettings.skipExisting)
        } header: {
            Text("Automático y rendimiento")
        } footer: {
            Text("Solo cuentan las copias nuevas desde que lo activas, y solo las verificadas. Desde un disco duro (HDD) deja 1 proxy a la vez; desde un SSD, 2 suelen ir más rápido.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: Generar

    @ViewBuilder private var generateSection: some View {
        Section("Desde el reporte") {
            if model.days.isEmpty {
                Text("No hay días en el reporte. Puedes generar desde una tarjeta o carpeta (arriba) sin agregarla.").foregroundStyle(.secondary)
            }
            ForEach(model.days) { d in
                HStack {
                    Image(systemName: model.isConnected(d) ? "calendar" : "externaldrive.badge.xmark")
                        .foregroundStyle(model.isConnected(d) ? Color.secondary : Color.orange)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(d.label + (d.displayDate.map { " · \($0)" } ?? ""))
                        Text(d.analyzed ? "\(d.rolls.count) rollos · \(d.clipCount) clips · \(Format.duration(d.totalDuration))" : "Sin analizar: se analiza antes")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Generar") { model.makeProxies(dayIDs: [d.id]) }
                        .disabled(!model.isConnected(d) || model.proxyBlocker != nil || model.isPlanningProxies)
                }
            }
            if model.days.count > 1 {
                HStack {
                    Spacer()
                    Button("Generar los de todos los días") { model.makeProxiesForAllDays() }
                        .disabled(model.proxyBlocker != nil || model.isPlanningProxies)
                        .controlSize(.large)
                }
            }
        }
    }
}

// MARK: - Desde una tarjeta o carpeta

/// Proxies directo desde la tarjeta o un disco, sin agregarlo al reporte.
struct LooseSourceSection: View {
    @Environment(AppModel.self) private var model
    @State private var isTargeted = false

    var body: some View {
        Section {
            LabeledContent("Sonido") {
                HStack {
                    if let f = model.looseSoundFolder {
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(f.lastPathComponent)
                            Text(DayScanner.volumeName(f.path) + " · " + f.path).font(.caption2).foregroundStyle(.tertiary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .help(f.path)
                        Button { model.looseSoundFolder = nil } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary).help("Quitar la carpeta de sonido")
                    } else {
                        Text(model.proxySettings.audio == .synced ? "Solo el que haya dentro de la carpeta" : "No se usa (el sonido no está en \"sincronizado\")")
                            .foregroundStyle(.secondary)
                    }
                    Button("Elegir…") { model.chooseLooseSoundFolder() }
                        .disabled(model.proxySettings.audio != .synced)
                }
            }
            if let p = model.looseProgress {
                HStack {
                    if p.total > 0 {
                        ProgressView(value: Double(p.done), total: Double(p.total))
                        Text("Leyendo \(p.done) de \(p.total)").monospacedDigit().foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.small)
                        Text(p.file).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Button("Cancelar") { model.cancelLooseScan() }
                }
            } else {
                HStack {
                    Image(systemName: "sdcard").font(.title2).foregroundStyle(isTargeted ? Color.accentColor : .secondary)
                    Text(isTargeted ? "Suelta para generar los proxies" : "Arrastra aquí la tarjeta o carpeta, o elígela")
                        .foregroundStyle(isTargeted ? .primary : .secondary)
                    Spacer()
                    Button("Elegir carpeta y generar…") { model.makeProxiesFromFolder() }
                        .disabled(model.proxyBlocker != nil || model.isPlanningProxies)
                        .controlSize(.large)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .dropDestination(for: URL.self) { urls, _ in
                    let folders = urls.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                    guard !folders.isEmpty, model.proxyBlocker == nil else { return false }
                    model.makeLooseProxies(folders: folders)
                    return true
                } isTargeted: { isTargeted = $0 }
            }
        } header: {
            Text("Desde una tarjeta o carpeta")
        } footer: {
            Text("Genera los proxies directo desde la tarjeta de la cámara o cualquier carpeta, sin agregarla al reporte: solo lee los datos de los clips (sin miniaturas). Usa el mismo formato, LUT y nombre de abajo. Si eliges la carpeta del sonido, cada clip lleva su WAV por timecode.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Cola

struct ProxyQueueSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let q = model.proxyQueue
        Section {
            if q.items.isEmpty {
                Text(model.isPlanningProxies ? "Preparando la cola…" : "No hay proxies en cola.").foregroundStyle(.secondary)
            } else {
                HStack {
                    ProgressView(value: q.overallProgress)
                    Text("\(q.doneCount) de \(q.items.filter { $0.status != .cancelled }.count)").monospacedDigit().foregroundStyle(.secondary)
                }
                ForEach(q.items.reversed().filter { !$0.status.isFinished } + q.items.filter { $0.status.isFinished }.reversed()) { item in
                    ProxyRow(item: item, dayLabel: model.days.first { $0.id == item.job.dayID }?.label ?? item.job.sourceLabel)
                }
            }
        } header: {
            HStack {
                Text("Cola")
                Spacer()
                if q.isRunning {
                    Button("Cancelar", role: .destructive) { q.cancelAll() }
                }
                if q.failedCount > 0 && !q.isRunning {
                    Button("Reintentar con error") { model.retryFailedProxies() }
                }
                if q.items.contains(where: \.status.isFinished) {
                    Button("Limpiar terminados") { q.clearFinished() }
                }
            }
            .buttonStyle(.link)
        }
    }
}

struct ProxyRow: View {
    let item: ProxyQueue.Item
    let dayLabel: String?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            icon.frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.job.fileName).lineLimit(1)
                    Spacer()
                    Text([dayLabel, item.job.source.deletingLastPathComponent().lastPathComponent].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if case .running(let p) = item.status {
                    ProgressView(value: p).controlSize(.small)
                }
                HStack(spacing: 10) {
                    if let s = item.job.soundFile { Label(s, systemImage: "waveform") }
                    if let l = item.job.lutName { Label(l, systemImage: "camera.filters") }
                    if item.job.duration != nil { Label(Format.duration(item.job.duration), systemImage: "clock") }
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                ForEach(item.job.notes, id: \.self) { n in
                    Text(n).font(.caption).foregroundStyle(.orange)
                }
                if case .failed(let m) = item.status {
                    Text(m).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                }
            }
        }
        .contextMenu {
            Button("Mostrar el proxy en Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.job.output]) }
                .disabled(item.status != .done)
            Button("Mostrar el original en Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.job.source]) }
        }
    }

    @ViewBuilder private var icon: some View {
        switch item.status {
        case .pending: Image(systemName: "clock").foregroundStyle(.secondary)
        case .running: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
        case .cancelled: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        }
    }
}

/// Línea de avance de los proxies para la barra de estado.
struct ProxyStatusLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let q = model.proxyQueue
        HStack(spacing: 8) {
            Image(systemName: "film.stack").foregroundStyle(.secondary)
            ProgressView(value: q.overallProgress).frame(width: 140)
            Text("Proxies \(q.doneCount) de \(q.items.filter { $0.status != .cancelled }.count)").monospacedDigit()
            if let name = q.currentNames.first {
                Text(name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.selection = .proxies }
        .help("Ver la cola de proxies")
    }
}
