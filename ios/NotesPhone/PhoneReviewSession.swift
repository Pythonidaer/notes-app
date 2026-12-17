import Foundation
import Observation

@MainActor
@Observable
final class PhoneReviewSession {
    private let repository: PhoneReviewRepository
    private(set) var scenario: PhoneReviewRepository.Scenario =
        PhoneLibraryLocation.isReviewPractice ? .bothDevices : .testLibraries
    private(set) var state: SyncReview.State?
    private(set) var rows: [SyncReview.Row] = []
    private(set) var selected: [SyncReview.Row.ID: SyncReview.Decision] = [:]
    private(set) var expanded: Set<SyncReview.Row.ID> = []
    private(set) var pending: [SyncReview.Row.ID: String] = [:]
    private(set) var error: String?
    private(set) var peerCapturedAt: Date?

    init(repository: PhoneReviewRepository) {
        self.repository = repository
    }

    var scenarios: [PhoneReviewRepository.Scenario] { repository.scenarios }
    var isReadOnly: Bool { scenario == .testLibraries }

    func exportSnapshot() -> URL? {
        do {
            return try repository.exchange.export(repository.testLibrarySnapshot())
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func importSnapshot(from url: URL) {
        do {
            try repository.exchange.importPeerSnapshot(from: url)
            open(.testLibraries)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Counts rows awaiting an explicit decision in one pass over the pending rows.
    var decisionCount: Int { rows.count { !$0.decisions.isEmpty && selected[$0.id] == nil } }

    /// Estimates the complete first copy, including recordings, by visiting the pending rows.
    var firstCopyBytes: Int64? {
        guard let state, scenario == .firstCopy, state.phone.isEmpty else { return nil }
        let proposed = rows.filter { $0.action == .copy(.mac) || $0.action == .copyFile(.mac) }
        let all = Dictionary(uniqueKeysWithValues: proposed.map { ($0.id, SyncReview.Decision.apply) })
        return SyncReview.copyBytes(for: all, in: proposed, state: state)[.phone, default: 0]
    }

    /// Estimates the selected payload, including recordings, by visiting the pending rows.
    var selectedBytes: [SyncReview.Device: Int64] {
        guard let state else { return [:] }
        return SyncReview.copyBytes(for: selected, in: rows, state: state)
    }

    /// Estimates audio for pending copy rows and for decisions already selected.
    var proposedAudioBytes: [SyncReview.Device: Int64] {
        guard let state else { return [:] }
        var proposed = selected
        for row in rows {
            switch row.action {
            case .copy, .copyFile: proposed[row.id] = .apply
            default: break
            }
        }
        return SyncReview.copyBytes(for: proposed, in: rows, state: state, includingMetadata: false)
    }

    func open(_ scenario: PhoneReviewRepository.Scenario) {
        self.scenario = scenario
        selected.removeAll()
        expanded.removeAll()
        pending.removeAll()
        do {
            peerCapturedAt = isReadOnly ? try repository.exchange.peerSnapshot()?.capturedAt : nil
            let snapshot = try repository.load(scenario)
            state = snapshot
            rows = isReadOnly ? try SyncReview.testLibraryRows(in: snapshot, previous: repository.exchange.previousLibraries())
                : SyncReview.rows(in: snapshot)
            error = nil
        } catch {
            state = nil
            rows = []
            self.error = error.localizedDescription
        }
    }

    func toggleDetails(for row: SyncReview.Row) {
        if expanded.remove(row.id) == nil { expanded.insert(row.id) }
    }

    func toggleSelection(for row: SyncReview.Row) {
        if selected.removeValue(forKey: row.id) == nil {
            if row.decisions.isEmpty { selected[row.id] = .apply }
            else { expanded.insert(row.id) }
        }
    }

    func select(_ decision: SyncReview.Decision, for row: SyncReview.Row) {
        guard expanded.contains(row.id), row.decisions.contains(decision) else { return }
        selected[row.id] = decision
    }

    func applySelected() {
        guard !isReadOnly, !selected.isEmpty else { return }
        do {
            let result = try repository.apply(selected, reviewed: rows, in: scenario)
            state = result.state
            let updated = SyncReview.rows(in: result.state)
            let previouslyReviewed = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
            let stillReviewed = Set(updated.filter { previouslyReviewed[$0.id] == $0 }.map(\.id))
            selected = selected.filter { stillReviewed.contains($0.key) && !result.applied.contains($0.key) }
            expanded.formIntersection(updated.map(\.id))
            pending = result.pending
            rows = updated
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
