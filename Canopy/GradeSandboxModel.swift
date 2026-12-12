import Foundation
import Observation

// "Grade Sandbox" — pretend ("what if I'd scored…") grades layered over a class's
// real ones. Off by default and always starts from the real grades; pretend
// scores autosave to the server so they survive relaunch and can be loaded
// again later. Turning it off just stops applying them. Mirrors the web
// useGradeSandbox hook (src/lib/useGradeSandbox.ts).

@MainActor
@Observable
final class GradeSandboxModel {
    enum SaveState { case idle, saving, saved, error }

    let classId: String
    private(set) var isOn = false
    private(set) var overrides: [String: Double] = [:]
    /// Pretend grades saved on the server (what "Load previous" brings back).
    private(set) var saved: [String: Double] = [:]
    private(set) var saveState: SaveState = .idle
    private(set) var loaded = false
    /// True while the "load your previous pretend grades?" question is showing.
    var asking = false

    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init(classId: String) { self.classId = classId }

    var hasSaved: Bool { !saved.isEmpty }

    func loadSaved() async {
        if let all = try? await APIClient.shared.getGradeSandboxes() { saved = all[classId] ?? [:] }
        loaded = true
    }

    /// User flipped the switch on: ask about previous pretend grades if there are any, otherwise just start (from the real grades).
    func requestOn() {
        if hasSaved { asking = true } else { overrides = [:]; isOn = true }
    }

    /// Answer to the "load previous?" question. The default / safe answer is the real grades.
    func start(loadPrevious: Bool) async {
        asking = false
        if loadPrevious {
            overrides = saved
        } else {
            overrides = [:]
            if hasSaved { await flush() } // starting from real grades replaces the old pretend ones
        }
        isOn = true
    }

    func turnOff() {
        if saveTask != nil { Task { await flush() } } // persist anything still pending
        isOn = false
    }

    /// Set (or with nil, clear) one assignment's pretend percent.
    func setScore(key: String, percent: Double?) {
        if let p = percent, p.isFinite { overrides[key] = min(200, max(0, p)) } else { overrides.removeValue(forKey: key) }
        scheduleSave()
    }

    func reset() async {
        overrides = [:]
        await flush()
    }

    private func scheduleSave() {
        saveState = .saving
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await self?.flush()
        }
    }

    private func flush() async {
        saveTask?.cancel()
        saveTask = nil
        saveState = .saving
        let snapshot = overrides
        do {
            try await APIClient.shared.setGradeSandbox(classId: classId, overrides: snapshot)
            saved = snapshot
            saveState = .saved
        } catch {
            saveState = .error
        }
    }
}
