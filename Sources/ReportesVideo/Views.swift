import SwiftUI
import AppKit
import UniformTypeIdentifiers

@main
struct ReportesVideoApp: App {
    @State private var model = AppModel()

    init() {
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("DMReport") {
            ContentView()
                .environment(model)
                .frame(minWidth: 1000, minHeight: 640)
                .onAppear { NSApp.activate(ignoringOtherApps: true) }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Nuevo proyecto") { model.newProject() }.keyboardShortcut("n")
                Button("Abrir proyecto…") { model.openProject() }.keyboardShortcut("o")
                Divider()
                Button("Agregar disco o días…") { model.chooseFolders() }.keyboardShortcut("a", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .saveItem) {
                Button("Guardar proyecto") { model.saveProject() }.keyboardShortcut("s")
                Button("Guardar proyecto como…") { model.saveProject(as: true) }.keyboardShortcut("s", modifiers: [.command, .shift])
            }
        }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 230, ideal: 270)
        } detail: {
            detail.navigationSubtitle(model.contextLine)
        }
        .toolbar { MainToolbar() }
        .safeAreaInset(edge: .bottom) { StatusBar() }
        .onChange(of: model.project) { model.scheduleAutosave() }
        .onChange(of: model.days) { model.scheduleAutosave() }
        .onChange(of: model.thumbnailsPerClip) { model.scheduleAutosave() }
        .onChange(of: model.proxySettings) { model.scheduleAutosave() }
        .alert("Error", isPresented: .constant(model.errorMessage != nil)) {
            Button("OK") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
    }

    @ViewBuilder private var detail: some View {
        if model.selectedItems.count > 1 {
            MultiSelectionView()
        } else {
            singleDetail
        }
    }

    @ViewBuilder private var singleDetail: some View {
        @Bindable var model = model
        switch model.selection {
        case .day(let id):
            if let i = model.dayIndex(id) { DayDetailView(day: $model.days[i]) } else { ProjectForm() }
        case .roll(let dayID, let rollID):
            if let i = model.dayIndex(dayID), let r = model.days[i].rolls.firstIndex(where: { $0.id == rollID }) {
                RollDetailView(roll: $model.days[i].rolls[r], dayID: dayID, verifications: model.days[i].verifications(for: model.days[i].rolls[r].url))
            } else { ProjectForm() }
        case .sound(let dayID):
            if let i = model.dayIndex(dayID) { SoundDetailView(day: $model.days[i]) } else { ProjectForm() }
        case .proxies:
            ProxyView()
        default:
            ProjectForm()
        }
    }
}

// MARK: - Barra lateral

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @State private var dropTargeted = false
    @State private var expanded: Set<UUID> = []

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selectedItems) {
            Label("Datos del reporte", systemImage: "doc.text").tag(SidebarItem.project)
            HStack {
                Label("Proxies", systemImage: "film.stack")
                Spacer()
                if model.proxyQueue.isRunning {
                    ProgressView(value: model.proxyQueue.overallProgress).frame(width: 44).controlSize(.small)
                } else if model.proxySettings.autoAfterOffload {
                    Image(systemName: "eye").foregroundStyle(.secondary).help("Generando proxies al terminar cada copia de Bitmatch")
                }
            }
            .tag(SidebarItem.proxies)
            if model.days.isEmpty {
                Section("Días de rodaje") {
                    Text("Arrastra aquí el disco del rodaje, uno o varios días, o usa +").font(.callout).foregroundStyle(.secondary)
                }
            }
            // Un grupo por disco o carpeta de origen, para distinguir el original del respaldo.
            ForEach(model.sources) { src in
                Section {
                    ForEach(model.days.filter { model.sourcePath(of: $0) == src.path }) { d in
                        dayRow(d)
                    }
                } header: {
                    HStack(spacing: 5) {
                        Image(systemName: src.connected ? "externaldrive.fill" : "externaldrive.badge.xmark")
                            .foregroundStyle(src.connected ? Color.secondary : Color.orange)
                        Text(src.name).lineLimit(1)
                        Text("· \(src.dayCount) \(src.dayCount == 1 ? "día" : "días")").foregroundStyle(.tertiary)
                    }
                    .help(src.path)
                    .contextMenu {
                        Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: src.path)]) }
                            .disabled(!src.connected)
                        Divider()
                        Button("Quitar los días de \(src.name) del reporte…", role: .destructive) { model.removeSource(src.path) }
                    }
                }
            }
        }
        .onDeleteCommand { model.removeDays(model.selectedDayIDs) }
        .safeAreaInset(edge: .top) { SourceHeader() }
        .overlay { if dropTargeted { RoundedRectangle(cornerRadius: 8).stroke(Color.accentColor, lineWidth: 2).padding(4) } }
        .dropDestination(for: URL.self) { urls, _ in
            model.addLocations(urls); return true
        } isTargeted: { dropTargeted = $0 }
        .safeAreaInset(edge: .bottom) {
            HStack {
                Button { model.chooseFolders() } label: { Image(systemName: "plus") }.help("Agregar disco, días o carpetas")
                Button { model.removeDays(model.selectedDayIDs) } label: { Image(systemName: "minus") }
                    .help(model.selectedDayIDs.count > 1 ? "Quitar los \(model.selectedDayIDs.count) días seleccionados" : "Quitar los días seleccionados (⌘-clic para elegir varios)")
                    .disabled(model.selectedDayIDs.isEmpty || model.isAnalyzing)
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(8)
        }
    }

    @ViewBuilder private func dayRow(_ d: DayEntry) -> some View {
                DisclosureGroup(isExpanded: Binding(get: { expanded.contains(d.id) },
                                                    set: { if $0 { expanded.insert(d.id) } else { expanded.remove(d.id) } })) {
                    ForEach(d.rolls) { r in
                        HStack {
                            Label(r.label, systemImage: "film")
                            Spacer()
                            if r.manualVerification.isEmpty {
                                VerificationDot(records: d.verifications(for: r.url))
                            } else {
                                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).help("Confirmado por el DIT")
                            }
                        }
                        .tag(SidebarItem.roll(day: d.id, roll: r.id))
                        .contextMenu {
                            Button("Generar proxies de este rollo") { model.makeProxies(dayIDs: [d.id], rollIDs: [r.id]) }
                            Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting([r.url]) }
                        }
                    }
                    if !d.sound.isEmpty {
                        Label("Sonido (\(d.soundCount))", systemImage: "waveform").tag(SidebarItem.sound(day: d.id))
                    }
                } label: {
                    HStack {
                        let online = model.isConnected(d)
                        Image(systemName: !online ? "externaldrive.badge.xmark" : (d.analyzed ? "calendar" : "calendar.badge.clock"))
                            .foregroundStyle(!online ? Color.orange : (d.analyzed ? Color.accentColor : .secondary))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.label).lineLimit(1)
                            Text(!online ? "Disco desconectado" :
                                 d.analyzed ? (d.date.map { Format.shortDate.string(from: $0) + " · " } ?? "") + "\(d.rolls.count) rollos · \(d.clipCount) clips" + (d.soundCount > 0 ? " · \(d.soundCount) wav" : "")
                                            : (d.displayDate ?? "Sin analizar"))
                                .font(.caption).foregroundStyle(!online ? Color.orange : .secondary)
                        }
                    }
                    .tag(SidebarItem.day(d.id))
                    .help(d.url.path)
                    .contextMenu {
                        Button("Analizar este día") { model.analyze(dayIDs: [d.id]) }.disabled(model.isAnalyzing)
                        Button("Exportar PDF de este día…") { model.exportDayPDF(d.id) }.disabled(!d.analyzed || model.isExporting)
                        Button("Generar proxies de este día") { model.makeProxies(dayIDs: [d.id]) }.disabled(!model.isConnected(d))
                        Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting([d.url]) }
                        Divider()
                        let many = model.selectedDayIDs.count > 1 && model.selectedDayIDs.contains(d.id)
                        if many {
                            Button("Analizar los \(model.selectedDayIDs.count) días seleccionados") { model.analyze(dayIDs: model.selectedDayIDs) }
                                .disabled(model.isAnalyzing)
                            Button("Generar proxies de los \(model.selectedDayIDs.count) días seleccionados") { model.makeProxies(dayIDs: model.selectedDayIDs) }
                        }
                        Button(many ? "Quitar los \(model.selectedDayIDs.count) días seleccionados…" : "Quitar del reporte…", role: .destructive) {
                            model.removeDays(many ? model.selectedDayIDs : [d.id])
                        }
                    }
                }
    }
}

struct VerificationDot: View {
    let records: [VerificationRecord]
    var body: some View {
        if records.isEmpty {
            EmptyView()
        } else if records.allSatisfy(\.isOK) {
            Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).help("Copia verificada (Bitmatch)")
        } else {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help("Revisar la copia")
        }
    }
}

struct VerificationBadge: View {
    let records: [VerificationRecord]
    var body: some View {
        if records.isEmpty {
            Text("Sin reporte de copia").foregroundStyle(.secondary)
        } else if records.allSatisfy(\.isOK) {
            Label("Verificado · seguro borrar", systemImage: "checkmark.seal.fill").foregroundStyle(.green)
        } else {
            Label(records.first { !$0.isOK }?.statusText ?? "Revisar", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}

// MARK: - Barra de herramientas

struct MainToolbar: ToolbarContent {
    @Environment(AppModel.self) private var model

    private var selectedDay: UUID? {
        switch model.selection {
        case .day(let d), .roll(let d, _), .sound(let d): return d
        default: return nil
        }
    }

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if model.isAnalyzing {
                Button { model.cancelAnalysis() } label: { Label("Cancelar", systemImage: "stop.fill") }
            } else {
                Menu {
                    Button("Analizar días nuevos") { model.analyze(all: false) }.disabled(model.pendingCount == 0)
                    if let d = selectedDay { Button("Volver a analizar el día seleccionado") { model.analyze(dayIDs: [d]) } }
                    Button("Volver a analizar todo") { model.analyze(all: true) }
                    Divider()
                    Button("Volver a asignar escena/toma (sin analizar)") { model.assignScenes() }
                } label: {
                    Label("Analizar", systemImage: "wand.and.stars")
                } primaryAction: {
                    model.analyze(all: model.pendingCount == 0)
                }
                .disabled(model.days.isEmpty)
                .help("Leer clips, sonido y reportes de copia")
            }

            Menu {
                if let d = selectedDay, let day = model.days.first(where: { $0.id == d }) {
                    if case .roll(_, let r) = model.selection, let roll = day.rolls.first(where: { $0.id == r }) {
                        Button("Generar proxies de \(roll.label)") { model.makeProxies(dayIDs: [d], rollIDs: [r]) }
                    }
                    Button("Generar proxies de \(day.label)") { model.makeProxies(dayIDs: [d]) }
                }
                Button("Generar proxies de todos los días") { model.makeProxiesForAllDays() }
                    .disabled(model.days.isEmpty)
                Button("Generar proxies desde una tarjeta o carpeta…") { model.makeProxiesFromFolder() }
                Divider()
                Button("Opciones y cola de proxies…") { model.selection = .proxies }
                if model.proxyQueue.isRunning {
                    Button("Cancelar proxies") { model.proxyQueue.cancelAll() }
                }
            } label: {
                Label("Proxies", systemImage: "film.stack")
            } primaryAction: {
                model.selection = .proxies
            }
            .help("Generar proxies con LUT, recorte y sonido sincronizado")

            Button { model.preview() } label: { Label("Vista previa", systemImage: "eye") }
                .disabled(!model.canExport)
                .help("Abrir el reporte en el navegador")

            Menu {
                Button("Exportar todo (master, PDF por día, HTML y CSV)…") { model.exportAll() }
                Divider()
                Button("Master PDF…") { model.exportMasterPDF() }
                if let d = selectedDay, let day = model.days.first(where: { $0.id == d }) {
                    Button("PDF de \(day.label)…") { model.exportDayPDF(d) }.disabled(!day.analyzed)
                }
                Button("HTML…") { model.exportHTML() }
                Button("CSV (Excel)…") { model.exportCSV() }
            } label: { Label("Exportar", systemImage: "square.and.arrow.up") }
                .disabled(!model.canExport)
                .help(model.canExport ? "Exportar el reporte" : "Analiza todos los días antes de exportar")
        }
    }
}

struct StatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if model.isAnalyzing || model.isExporting || model.statusMessage != nil || model.proxyQueue.isRunning {
            HStack(spacing: 10) {
                if model.isAnalyzing {
                    if model.progressTotal > 0 {
                        ProgressView(value: Double(model.progressDone), total: Double(model.progressTotal)).frame(width: 200)
                        Text("\(model.progressDone) de \(model.progressTotal)").monospacedDigit()
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    Text(model.progressFile).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                } else if model.isExporting {
                    ProgressView().controlSize(.small)
                    Text(model.statusMessage ?? "Creando PDF…")
                } else if let s = model.statusMessage {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text(s)
                }
                Spacer()
                if model.proxyQueue.isRunning { ProxyStatusLine() }
            }
            .font(.callout)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(.bar)
        }
    }
}

// MARK: - Datos del reporte

struct ProjectForm: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Encabezado del reporte") {
                TextField("Título", text: $model.project.title)
                TextField("Producción / proyecto", text: $model.project.production)
                TextField("Cliente", text: $model.project.client)
                TextField("Empresa", text: $model.project.company)
                TextField("Operador / DIT", text: $model.project.operatorName)
                DatePicker("Fecha del reporte", selection: $model.project.date, displayedComponents: .date)
            }
            Section("Notas generales") {
                TextEditor(text: $model.project.notes).frame(minHeight: 80).font(.body)
            }
            Section {
                Picker("LUT", selection: $model.lut.mode) {
                    Text("Sin LUT").tag(LUTSettings.Mode.none)
                    Text("Automático: LogC3 / S-Log3 → Rec.709").tag(LUTSettings.Mode.automatic)
                    Text("Archivo .cube").tag(LUTSettings.Mode.file)
                }
                if model.lut.mode == .file {
                    LabeledContent("Archivo") {
                        HStack {
                            Text(model.lut.fileName ?? "Ninguno").foregroundStyle(model.lut.fileName == nil ? .secondary : .primary)
                            if let e = ThumbGrader.shared.fileError { Text(e).foregroundStyle(.orange) }
                            Button("Elegir…") { model.chooseLUTFile() }
                        }
                    }
                    Picker("Aplicar a", selection: $model.lut.scope) {
                        Text("Solo clips en Log").tag(LUTSettings.Scope.logOnly)
                        Text("Todos los clips").tag(LUTSettings.Scope.all)
                    }
                }
            } header: {
                Text("LUT para las miniaturas")
            } footer: {
                Text("Se aplica al ver y al exportar el reporte; no hace falta volver a analizar. Los clips en Log se reconocen por el ALE (p. ej. LOG-C). La conversión automática es aproximada; para ver el look de la serie, usa su LUT .cube.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Opciones de análisis") {
                Picker("Miniaturas por clip", selection: $model.thumbnailsPerClip) {
                    Text("Ninguna").tag(0)
                    ForEach([1, 3], id: \.self) { Text("\($0)").tag($0) }
                }
                LabeledContent("ffmpeg / ffprobe") {
                    Text(Tools.ffprobe != nil ? "Encontrado (para MXF, MKV, AVI…)" : "No instalado: solo MOV, MP4 y M4V")
                        .foregroundStyle(Tools.ffprobe != nil ? Color.secondary : Color.orange)
                }
            }
            if !model.days.isEmpty {
                Section("Resumen del rodaje") {
                    LabeledContent("Días", value: "\(model.days.count)")
                    LabeledContent("Clips de cámara", value: "\(model.days.map(\.clipCount).reduce(0, +))")
                    LabeledContent("Duración de cámara", value: Format.duration(model.days.map(\.totalDuration).reduce(0, +)))
                    LabeledContent("Tamaño de cámara", value: Format.bytes(model.days.map(\.totalBytes).reduce(0, +)))
                    LabeledContent("Archivos de sonido", value: "\(model.days.map(\.soundCount).reduce(0, +))")
                    let ok = model.days.map(\.copyStatus.ok).reduce(0, +), total = model.days.map(\.copyStatus.total).reduce(0, +)
                    LabeledContent("Carpetas verificadas", value: total == 0 ? "—" : "\(ok) de \(total)")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Datos del reporte")
    }
}

// MARK: - Día

struct DayDetailView: View {
    @Binding var day: DayEntry
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            if !model.isConnected(day) {
                Section {
                    Label("El disco de este día no está conectado (\(DayScanner.volumeName(day.url.path))). Puedes ver y exportar lo ya analizado, pero para volver a analizar hay que conectarlo.",
                          systemImage: "externaldrive.badge.xmark")
                        .foregroundStyle(.orange)
                }
            }
            Section {
                TextField("Nombre en el reporte", text: $day.label)
                DatePicker("Fecha de rodaje", selection: Binding(get: { day.date ?? Date() }, set: { day.date = $0 }), displayedComponents: .date)
                TextField("Notas del día", text: $day.notes, axis: .vertical).lineLimit(2...6)
            } header: {
                HStack {
                    Text(day.url.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    Button("Analizar este día") { model.analyze(dayIDs: [day.id]) }.disabled(model.isAnalyzing)
                    Button("Exportar PDF del día…") { model.exportDayPDF(day.id) }.disabled(!day.analyzed || model.isExporting)
                    Button("Generar proxies") { model.makeProxies(dayIDs: [day.id]) }.disabled(!model.isConnected(day))
                }
            }

            Section {
                if day.attachedPDFs.isEmpty {
                    Text(day.analyzed ? "No se encontró un camera report PDF en la carpeta del día." : "Se detecta al analizar el día.")
                        .foregroundStyle(.secondary)
                }
                ForEach(day.attachedPDFs, id: \.self) { url in
                    HStack {
                        Image(systemName: "doc.richtext").foregroundStyle(.red)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(url.lastPathComponent)
                            if let warn = day.dateMismatch(for: url) {
                                Label(warn, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                            }
                        }
                        if !FileManager.default.fileExists(atPath: url.path) { Text("(no encontrado)").foregroundStyle(.orange) }
                        Spacer()
                        Button("Abrir") { NSWorkspace.shared.open(url) }.buttonStyle(.link).disabled(!url.isFileURL)
                        Button { model.removePDF(url, from: day.id) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help("No anexar este PDF")
                    }
                }
                HStack {
                    Button("Agregar PDF…") { model.addPDF(to: day.id) }
                    Button("Volver a asignar escena/toma") { model.assignScenes(dayIDs: [day.id]) }
                        .disabled(!day.analyzed)
                        .help("Usa el timecode del sonido y los camera reports de ZoeLog anexados")
                }
            } header: {
                Text("Camera reports anexados (van al final del día en el PDF)")
            }

            if day.analyzed {
                Section("Rollos de cámara") {
                    if day.rolls.isEmpty { Text("No se encontraron clips de video.").foregroundStyle(.secondary) }
                    ForEach(day.rolls) { r in
                        HStack {
                            Image(systemName: "film")
                            VStack(alignment: .leading) {
                                Text(r.label)
                                Text("\(r.clips.count) clips · \(Format.duration(r.totalDuration)) · \(Format.bytes(r.totalBytes))" + (r.aleFile != nil ? " · ALE" : ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if r.manualVerification.isEmpty {
                                VerificationBadge(records: day.verifications(for: r.url)).font(.caption)
                            } else {
                                Label("Confirmado por DIT", systemImage: "checkmark.seal.fill").foregroundStyle(.green).font(.caption)
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { model.selection = .roll(day: day.id, roll: r.id) }
                    }
                }
                if !day.sound.isEmpty {
                    Section("Sonido") {
                        ForEach(day.sound) { g in
                            HStack {
                                Image(systemName: "waveform")
                                VStack(alignment: .leading) {
                                    Text(g.label)
                                    Text("\(g.files.count) archivos · \(Format.duration(g.totalDuration)) · \(Format.bytes(g.totalBytes))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                VerificationBadge(records: day.verifications(for: g.url)).font(.caption)
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { model.selection = .sound(day: day.id) }
                        }
                    }
                }
                Section("Reportes de copia (Bitmatch)") {
                    if day.verifications.isEmpty {
                        Text("No hay reportes BitMatch_Report_*.json en este día.").foregroundStyle(.secondary)
                    }
                    ForEach(day.verifications) { v in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(v.sourceName + (v.notes.map { " · \($0)" } ?? ""))
                                Text("\(v.fileCount) archivos · \(Format.bytes(v.totalBytes))" + (v.mode.map { " · \($0)" } ?? "")
                                     + (v.timestamp.map { " · " + Format.dateTime.string(from: $0) } ?? ""))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VerificationBadge(records: [v]).font(.caption)
                        }
                    }
                }
            } else {
                Section {
                    Label("Pulsa Analizar para leer los clips, el sonido y los reportes de copia de este día.", systemImage: "wand.and.stars")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(day.label + (day.displayDate.map { " · \($0)" } ?? "") + " · " + DayScanner.volumeName(day.url.path))
    }
}

// MARK: - Rollo

struct RollDetailView: View {
    @Binding var roll: FolderEntry
    let dayID: UUID
    let verifications: [VerificationRecord]
    @Environment(AppModel.self) private var model
    @State private var selectedClip: ClipInfo.ID?

    var body: some View {
        VSplitView {
            Form {
                Section {
                    TextField("Nombre en el reporte", text: $roll.label)
                    HStack {
                        TextField("Cámara", text: $roll.camera, prompt: Text(suggestedCamera ?? "p. ej. Cámara A"))
                        if roll.camera.isEmpty, let s = suggestedCamera {
                            Button("Usar \"\(s)\"") { roll.camera = s }.buttonStyle(.link)
                        }
                    }
                    TextField("Rollo / tarjeta", text: $roll.roll, prompt: Text("p. ej. A014"))
                    TextField("Lugar", text: $roll.location)
                    TextField("Notas del rollo", text: $roll.notes, axis: .vertical).lineLimit(2...5)
                    LabeledContent("Copia (Bitmatch)") { VerificationBadge(records: verifications) }
                    TextField("Confirmación del DIT", text: $roll.manualVerification,
                              prompt: Text("p. ej. Re-verificado con BitMatch Check contra MHL: 17/17 intactos"), axis: .vertical)
                        .lineLimit(1...3)
                        .help("Si la copia se confirmó por otro medio, escríbelo aquí: el rollo aparecerá como confirmado por el DIT en el reporte.")
                    if let ale = roll.aleFile { LabeledContent("Metadatos", value: ale) }
                } header: {
                    HStack {
                        Text(roll.url.path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer()
                        Text("\(roll.clips.count) clips · \(Format.duration(roll.totalDuration)) · \(Format.bytes(roll.totalBytes))")
                        Button("Generar proxies") { model.makeProxies(dayIDs: [dayID], rollIDs: [roll.id]) }
                    }
                }
            }
            .formStyle(.grouped)
            .frame(minHeight: 260, idealHeight: 330)

            if roll.clips.isEmpty {
                ContentUnavailableView("No hay clips", systemImage: "film", description: Text("No se encontraron archivos de video en este rollo."))
            } else {
                Table($roll.clips, selection: $selectedClip) {
                    TableColumn("") { $c in Thumb(data: c.thumbnails.first, gamma: c.gamma, lut: model.lut) }.width(80)
                    TableColumn("Archivo") { $c in
                        VStack(alignment: .leading) {
                            Text(c.fileName)
                            if let e = c.error { Text(e).font(.caption).foregroundStyle(.red) }
                        }
                    }.width(min: 140, ideal: 210)
                    TableColumn("Duración") { $c in Text(Format.duration(c.duration)).monospacedDigit() }.width(60)
                    TableColumn("TC inicio") { $c in Text(c.timecode ?? "—").monospacedDigit() }.width(85)
                    TableColumn("Esc. / Toma") { $c in SceneTakeCell(clip: $c) }.width(min: 110, ideal: 130)
                    TableColumn("Formato") { $c in
                        Text([c.resolutionText, c.frameRate.map { Format.fps($0) + " fps" }].compactMap { $0 }.joined(separator: " · ").ifEmpty("—"))
                    }.width(min: 90, ideal: 130)
                    TableColumn("Códec") { $c in Text(c.codec ?? "—") }.width(min: 70, ideal: 120)
                    TableColumn("ISO · WB") { $c in Text([c.iso, c.whiteBalance].compactMap { $0 }.joined(separator: " · ").ifEmpty("—")) }.width(min: 70, ideal: 95)
                    TableColumn("Cámara") { $c in Text(c.cameraText ?? "—") }.width(min: 70, ideal: 110)
                    TableColumn("Nota") { $c in TextField("Nota…", text: $c.userNote).textFieldStyle(.plain) }.width(min: 100, ideal: 180)
                }
            }
        }
        .navigationTitle(roll.label)
    }

    private var suggestedCamera: String? {
        let names = roll.clips.compactMap(\.cameraText)
        return Dictionary(grouping: names, by: { $0 }).max { $0.value.count < $1.value.count }?.key
    }
}

// MARK: - Sonido

struct SoundDetailView: View {
    @Binding var day: DayEntry

    var body: some View {
        List {
            ForEach($day.sound) { $g in
                Section {
                    HStack {
                        Text("Archivo").frame(width: 190, alignment: .leading)
                        Text("Escena").frame(width: 80, alignment: .leading)
                        Text("Toma").frame(width: 40, alignment: .leading)
                        Text("TC inicio").frame(width: 85, alignment: .leading)
                        Text("Duración").frame(width: 60, alignment: .trailing)
                        Text("Cámara · Pistas").frame(minWidth: 120, alignment: .leading)
                        Spacer()
                        Text("Nota").frame(width: 170, alignment: .leading)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    ForEach($g.files) { $f in
                        HStack {
                            HStack(spacing: 4) {
                                if f.circled { Image(systemName: "circle.fill").foregroundStyle(.green).font(.system(size: 7)) }
                                Text(f.fileName).lineLimit(1)
                            }.frame(width: 190, alignment: .leading)
                            Text(f.scene ?? "—").frame(width: 80, alignment: .leading)
                            Text(f.take ?? "—").frame(width: 40, alignment: .leading)
                            Text(f.timecode ?? "—").monospacedDigit().frame(width: 85, alignment: .leading)
                            Text(Format.duration(f.duration)).monospacedDigit().frame(width: 60, alignment: .trailing)
                            Text(((f.cameraClips ?? []).isEmpty ? "" : "🎥 " + (f.cameraClips ?? []).map { ($0 as NSString).deletingPathExtension }.joined(separator: ", ") + " · ")
                                 + f.trackNames.joined(separator: ", "))
                                .lineLimit(1).foregroundStyle(.secondary).frame(minWidth: 120, alignment: .leading)
                                .help(((f.cameraClips ?? []).isEmpty ? "Sin clip de cámara por timecode" : "Clips de cámara: " + (f.cameraClips ?? []).joined(separator: ", ")) + "\nPistas: " + f.trackNames.joined(separator: ", "))
                            Spacer()
                            TextField("Nota…", text: $f.userNote).textFieldStyle(.plain).frame(width: 170)
                        }
                        .help(f.error ?? f.note ?? "")
                    }
                } header: {
                    HStack {
                        Text(g.label)
                        Spacer()
                        Text("\(g.files.count) archivos · \(Format.duration(g.totalDuration)) · \(Format.bytes(g.totalBytes))")
                        VerificationDot(records: day.verifications(for: g.url))
                    }
                }
            }
        }
        .navigationTitle("Sonido · \(day.label)")
    }
}

struct Thumb: View {
    let data: Data?
    var gamma: String? = nil
    var lut = LUTSettings()   // forma parte de la vista: al cambiar el LUT se vuelve a dibujar
    var body: some View {
        if let data, let img = NSImage(data: lut.isActive ? ThumbGrader.shared.graded(data, gamma: gamma) : data) {
            Image(nsImage: img).resizable().aspectRatio(16/9, contentMode: .fill)
                .frame(width: 72, height: 40).clipShape(RoundedRectangle(cornerRadius: 3))
        } else {
            RoundedRectangle(cornerRadius: 3).fill(.quaternary).frame(width: 72, height: 40)
                .overlay(Image(systemName: "film").foregroundStyle(.secondary))
        }
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}


// MARK: - Origen del reporte

/// Recuadro arriba de la barra lateral: qué reporte es y de qué disco/carpeta viene.
struct SourceHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text.fill").foregroundStyle(Color.accentColor)
                Text(model.project.title.trimmingCharacters(in: .whitespaces).isEmpty ? "Sin título" : model.project.title)
                    .font(.headline).lineLimit(1)
            }
            if !model.project.production.isEmpty {
                Text(model.project.production).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }

            if model.sources.isEmpty {
                Label("Sin disco: agrega el disco del rodaje con +", systemImage: "externaldrive.badge.questionmark")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(model.sources) { s in
                HStack(alignment: .top, spacing: 8) {
                    icon(for: s).frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(s.name).fontWeight(.semibold).lineLimit(1)
                            Circle().fill(s.connected ? Color.green : Color.orange).frame(width: 7, height: 7)
                                .help(s.connected ? "Conectado" : "Desconectado")
                        }
                        Text((s.connected ? "" : "Desconectado · ") + (s.volumeName.map { "en \($0) · " } ?? "")
                             + (s.dayCount == 1 ? "1 día" : "\(s.dayCount) días"))
                            .font(.caption).foregroundStyle(s.connected ? Color.secondary : Color.orange)
                        Text(s.path).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                    }
                }
                .contentShape(Rectangle())
                .help(s.path)
                .onTapGesture(count: 2) { reveal(s) }
                .contextMenu {
                    Button("Mostrar en Finder") { reveal(s) }.disabled(!s.connected)
                    Button("Copiar ruta") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(s.path, forType: .string)
                    }
                }
            }

            if let f = model.projectFileURL {
                Label(f.lastPathComponent, systemImage: "doc").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).help("Proyecto guardado en \(f.path)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 10)
        .padding(.top, 6)
    }

    @ViewBuilder private func icon(for s: AppModel.SourceLocation) -> some View {
        if s.connected {
            Image(nsImage: NSWorkspace.shared.icon(forFile: s.path)).resizable().aspectRatio(contentMode: .fit)
        } else {
            Image(systemName: "externaldrive.badge.xmark").font(.system(size: 20)).foregroundStyle(.orange)
        }
    }

    private func reveal(_ s: AppModel.SourceLocation) {
        guard s.connected else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: s.path)])
    }
}


/// Escena y toma editables; al editarlas quedan marcadas como "manual" y no se sobrescriben.
struct SceneTakeCell: View {
    @Binding var clip: ClipInfo

    var body: some View {
        HStack(spacing: 4) {
            TextField("Esc.", text: field(\.scene)).frame(width: 62)
            TextField("T", text: field(\.take)).frame(width: 30)
            if clip.sceneUncertain == true {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .help("Asignada por orden de ZoeLog y el número de tomas no coincide con el de clips: revísala")
            } else if let src = clip.sceneSource {
                Image(systemName: src == "sonido" ? "waveform" : src == "ZoeLog" ? "doc.text" : src == "manual" ? "pencil" : "tag")
                    .foregroundStyle(.secondary).font(.caption)
                    .help(src == "sonido" ? "Por timecode del sonido (\(clip.soundFile ?? ""))" : src == "ZoeLog" ? "Por orden del camera report de ZoeLog" : src == "manual" ? "Escrita a mano" : "Del ALE")
            }
        }
        .textFieldStyle(.plain)
    }

    private func field(_ kp: WritableKeyPath<ClipInfo, String?>) -> Binding<String> {
        Binding(get: { clip[keyPath: kp] ?? "" }, set: { v in
            clip[keyPath: kp] = v.isEmpty ? nil : v
            clip.sceneSource = "manual"
            clip.sceneUncertain = nil
        })
    }
}


// MARK: - Varios seleccionados

struct MultiSelectionView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let ids = model.selectedDayIDs
        let days = model.days.filter { ids.contains($0.id) }
        VStack(spacing: 14) {
            Image(systemName: "calendar.badge.checkmark").font(.system(size: 44)).foregroundStyle(.secondary)
            if days.isEmpty {
                Text("\(model.selectedItems.count) elementos seleccionados").font(.title2)
                Text("Selecciona días (no rollos) para quitarlos o analizarlos juntos.").foregroundStyle(.secondary)
            } else {
                Text(days.count == 1 ? "1 día seleccionado" : "\(days.count) días seleccionados").font(.title2)
                Text("\(days.map(\.clipCount).reduce(0, +)) clips · \(Format.duration(days.map(\.totalDuration).reduce(0, +))) · "
                     + Set(days.map { DayScanner.volumeName($0.url.path) }).sorted().joined(separator: ", "))
                    .foregroundStyle(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(days) { d in
                            Text(d.label + (d.displayDate.map { " · \($0)" } ?? "") + " · " + DayScanner.volumeName(d.url.path))
                        }
                    }
                }
                .frame(maxHeight: 220)
                HStack {
                    Button("Analizar") { model.analyze(dayIDs: ids) }.disabled(model.isAnalyzing)
                    Button("Generar proxies") { model.makeProxies(dayIDs: ids) }
                    Button("Quitar del reporte…", role: .destructive) { model.removeDays(ids) }.disabled(model.isAnalyzing)
                }
                .controlSize(.large)
                Text("Quitar no borra nada del disco. Tecla ⌫ para quitar, ⌘-clic para cambiar la selección.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Selección")
    }
}
