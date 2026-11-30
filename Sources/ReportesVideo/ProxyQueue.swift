import Foundation
import Observation

/// La cola de proxies: lo pendiente, lo que se está generando y lo terminado.
@MainActor
@Observable
final class ProxyQueue {
    enum Status: Equatable {
        case pending
        case running(Double)
        case done
        case failed(String)
        case cancelled

        var isFinished: Bool {
            switch self {
            case .pending, .running: return false
            default: return true
            }
        }
    }

    struct Item: Identifiable, Equatable {
        var job: ProxyJob
        var status: Status = .pending
        var id: UUID { job.id }
    }

    private(set) var items: [Item] = []
    private(set) var isRunning = false
    private var runner: Task<Void, Never>?
    /// Al terminar la cola (para el aviso en la barra de estado).
    var onFinish: ((_ done: Int, _ failed: Int, _ cancelled: Bool) -> Void)?

    var pendingCount: Int { items.filter { $0.status == .pending }.count }
    var doneCount: Int { items.filter { $0.status == .done }.count }
    var failedCount: Int { items.filter { if case .failed = $0.status { return true } else { return false } }.count }
    var activeCount: Int { items.filter { !$0.status.isFinished }.count }

    /// Avance de lo que queda en la cola, ponderado por duración.
    var overallProgress: Double {
        let active = items.filter { $0.status != .cancelled }
        let total = active.map { max($0.job.duration ?? 1, 0.1) }.reduce(0, +)
        guard total > 0 else { return 0 }
        let done = active.map { item -> Double in
            let w = max(item.job.duration ?? 1, 0.1)
            switch item.status {
            case .done, .failed: return w
            case .running(let p): return w * p
            default: return 0
            }
        }.reduce(0, +)
        return done / total
    }

    var currentNames: [String] {
        items.filter { if case .running = $0.status { return true } else { return false } }.map(\.job.fileName)
    }

    /// Agrega trabajos (sin repetir un proxy que ya está en cola) y empieza si no estaba corriendo.
    @discardableResult
    func enqueue(_ jobs: [ProxyJob], ffmpeg: String, parallel: Int) -> Int {
        let queued = Set(items.filter { !$0.status.isFinished }.map(\.job.output))
        let fresh = jobs.filter { !queued.contains($0.output) }
        items += fresh.map { Item(job: $0) }
        if !fresh.isEmpty { start(ffmpeg: ffmpeg, parallel: parallel) }
        return fresh.count
    }

    func cancelAll() {
        runner?.cancel()
        for i in items.indices where items[i].status == .pending { items[i].status = .cancelled }
    }

    func clearFinished() {
        items.removeAll { $0.status.isFinished }
    }

    func retryFailed(ffmpeg: String, parallel: Int) {
        for i in items.indices {
            switch items[i].status {
            case .failed, .cancelled: items[i].status = .pending
            default: break
            }
        }
        start(ffmpeg: ffmpeg, parallel: parallel)
    }

    private func start(ffmpeg: String, parallel: Int) {
        guard !isRunning else { return }
        isRunning = true
        runner = Task { [weak self] in
            await self?.drain(ffmpeg: ffmpeg, parallel: max(1, parallel))
        }
    }

    private func nextPending() -> Int? { items.firstIndex { $0.status == .pending } }

    /// El siguiente trabajo pendiente, marcado como en curso.
    private func takeNext() -> ProxyJob? {
        guard let i = nextPending() else { return nil }
        items[i].status = .running(0)
        return items[i].job
    }

    private func drain(ffmpeg: String, parallel: Int) async {
        await withTaskGroup(of: Void.self) { group in
            var running = 0
            while true {
                while running < parallel, !Task.isCancelled, let job = takeNext() {
                    let report = progressReporter(job.id)
                    group.addTask { [weak self] in
                        let outcome = await ProxyEngine.run(job, ffmpeg: ffmpeg, progress: report)
                        await self?.finish(job.id, outcome)
                    }
                    running += 1
                }
                if running == 0 { break }
                await group.next()
                running -= 1
            }
        }
        let cancelled = Task.isCancelled
        if cancelled {
            for i in items.indices where !items[i].status.isFinished { items[i].status = .cancelled }
        }
        isRunning = false
        runner = nil
        onFinish?(items.filter { $0.status == .done }.count, failedCount, cancelled)
        // Si se agregó algo mientras terminaba, seguir.
        if !cancelled, nextPending() != nil { start(ffmpeg: ffmpeg, parallel: parallel) }
    }

    /// Avisa el avance de un trabajo desde cualquier hilo (a lo más ~10 veces por segundo, lo que da ffmpeg).
    private func progressReporter(_ id: UUID) -> @Sendable (Double) -> Void {
        { [weak self] p in
            Task { @MainActor [weak self] in self?.setProgress(id, p) }
        }
    }

    private func setProgress(_ id: UUID, _ p: Double) {
        guard let i = items.firstIndex(where: { $0.id == id }), case .running = items[i].status else { return }
        items[i].status = .running(p)
    }

    private func finish(_ id: UUID, _ outcome: ProxyEngine.Outcome) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        switch outcome {
        case .done: items[i].status = .done
        case .failed(let m): items[i].status = .failed(m)
        case .cancelled: items[i].status = .cancelled
        }
    }
}
