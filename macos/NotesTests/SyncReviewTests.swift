import XCTest

final class SyncReviewTests: XCTestCase {
    private typealias Review = SyncReview

    func testTestLibrariesUseIndependentIdentitiesAndShowARealMove() throws {
        let folderKey = Review.Key(kind: .folder, id: "work")
        let archiveKey = Review.Key(kind: .folder, id: "archive")
        let original = Review.Record(revision: "1", parents: [], updated: .now,
                                     content: .folder(.init(name: "Fixture Workshop", parentID: nil, position: 0)))
        let archive = Review.Record(revision: "2", parents: [], updated: .now,
                                    content: .folder(.init(name: "Archive", parentID: nil, position: 0)))
        let moved = original.revised(content: .folder(.init(name: "Fixture Workshop", parentID: "archive", position: 0)),
                                     removed: false, parents: [original.revision], at: .now)
        let mac = SyncReviewSnapshot(device: .mac, library: .init(records: [folderKey: moved, archiveKey: archive], freeBytes: 0))
        let phone = SyncReviewSnapshot(device: .phone, library: .init(records: [archiveKey: archive], freeBytes: 0))
        let previousMac = SyncReviewSnapshot(device: .mac, library: .init(records: [folderKey: original, archiveKey: archive], freeBytes: 0))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let exchange = SyncReviewExchange(directory: directory, device: .mac)
        XCTAssertNil(try exchange.peerSnapshot())
        let state = exchange.state(local: mac, peer: phone)
        let rows = Review.testLibraryRows(in: state, previous: [.mac: previousMac.independentLibrary()])

        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(rows.filter { $0.title == "Archive" }.count, 2)
        let move = try row("Mac/work", in: rows)
        XCTAssertEqual(move.previousSnapshot?.path, ["Fixture Workshop"])
        XCTAssertEqual(move.mac?.path, ["Archive", "Fixture Workshop"])
        XCTAssertEqual(move.action, .copy(.mac))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testEmptyPhoneProducesOnlyAdditionsAndIncludesRecordingStorage() throws {
        let state = SyncReviewFixture.makeState(for: .firstCopy)
        let rows = Review.rows(in: state)
        XCTAssertTrue(state.phone.isEmpty)
        XCTAssertEqual(rows.count, state.mac.records.count)
        XCTAssertTrue(rows.allSatisfy { $0.action == .copy(.mac) && $0.isAddition })
        let selected = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, Review.Decision.apply) })
        let estimated = Review.copyBytes(for: selected, in: rows, state: state)
        let audioBytes = state.mac.verifiedAssets.values.reduce(0) { $0 + $1.byteCount }
        XCTAssertGreaterThan(estimated[.phone, default: 0], audioBytes)
        XCTAssertNil(estimated[.mac])

        let deferred = Review.apply([:], reviewed: rows, to: state)
        XCTAssertEqual(deferred.state, state)
        let result = Review.apply(selected, reviewed: rows, to: state)
        XCTAssertEqual(result.applied.count, rows.count)
        XCTAssertEqual(result.state.mac, state.mac)
        XCTAssertEqual(result.state.phone.records, state.mac.records)
        XCTAssertEqual(result.state.phone.verifiedAssets, state.mac.verifiedAssets)
    }

    func testOnlyCheckedRowsApplyAndMissingParentLeavesNotePending() throws {
        let state = SyncReviewFixture.makeState(for: .firstCopy)
        let rows = Review.rows(in: state)
        let note = try row("first-outline", in: rows)
        let folder = try row("archive", in: rows)
        let blocked = Review.apply([note.id: .apply], reviewed: rows, to: state)
        XCTAssertEqual(blocked.state, state)
        XCTAssertNotNil(blocked.pending[note.id])

        let chosen = Review.apply([note.id: .apply, folder.id: .apply], reviewed: rows, to: state)
        XCTAssertEqual(chosen.applied, [note.id, folder.id])
        XCTAssertEqual(Set(chosen.state.phone.records.keys), [note.key, folder.key])
        XCTAssertTrue(chosen.state.phone.verifiedAssets.isEmpty)
        XCTAssertEqual(chosen.state.mac, state.mac)
    }

    func testMovesPreserveIdentityAndReviewBothPathsAndSiblingPositions() throws {
        let state = SyncReviewFixture.makeState(for: .bothDevices)
        let rows = Review.rows(in: state)
        let talks = try row("talks", in: rows)
        XCTAssertEqual(talks.phone?.pathLabel, "Talks")
        XCTAssertEqual(talks.mac?.pathLabel, "Archive / Talks")
        let result = Review.apply([talks.id: .apply], reviewed: rows, to: state)
        XCTAssertEqual(result.state.phone.records[talks.key], state.mac.records[talks.key])
        XCTAssertEqual(result.state.phone.folderPath(to: talks.key.id), ["Archive", "Talks"])
        let rehearsal = try row("rehearsal", in: rows)
        XCTAssertEqual(rehearsal.action, .resolve)
        XCTAssertEqual(rehearsal.phone?.pathLabel, "Archive / Read-throughs")
        guard case .folder(let reordered) = rehearsal.mac?.record.content else { return XCTFail("Expected folder") }
        XCTAssertEqual(reordered.position, 1)
    }

    func testChoosingBothCreatesOneStableCopyAndRetainsEarlierVersions() throws {
        let state = SyncReviewFixture.makeState(for: .bothDevices)
        let rows = Review.rows(in: state)
        let setList = try row("set-list", in: rows)
        XCTAssertEqual(setList.action, .resolve)
        XCTAssertEqual(setList.shared?.record.revision, "set-1")
        let result = Review.apply([setList.id: .keepBoth], reviewed: rows, to: state)
        XCTAssertEqual(result.applied, [setList.id])
        let copy = try XCTUnwrap(result.state.mac.records.first { $0.value.content.title == "Set list (iPhone Version)" })
        XCTAssertEqual(result.state.phone.records[copy.key], copy.value)
        XCTAssertEqual(Set(result.state.history[setList.key, default: []].map(\.revision)), ["set-1", "set-mac", "set-phone"])
        let retry = Review.apply([setList.id: .keepBoth], reviewed: rows, to: result.state)
        XCTAssertEqual(retry.state, result.state)
    }

    func testKeepingBothPreservesEachVersionsRecordingLinksAndRequiresSeparateFileReview() throws {
        var state = SyncReviewFixture.makeState(for: .bothDevices)
        let field = Review.Key(kind: .recording, id: "phone-audio")
        let record = try XCTUnwrap(state.phone.records[field])
        guard case .recording(let asset) = record.content else { return XCTFail("Expected recording") }
        let attached = Review.Recording(name: asset.name, noteID: "set-list", asset: asset.asset)
        state.phone.records[field] = record.revised(content: .recording(attached), removed: false, parents: [], at: .now)
        let rows = Review.rows(in: state)
        let conflict = try row("set-list", in: rows)
        let audio = try row(field.id, in: rows)
        let resolved = Review.apply([conflict.id: .keepBoth, audio.id: .apply], reviewed: rows, to: state)
        XCTAssertEqual(resolved.applied, [conflict.id])
        XCTAssertNotNil(resolved.pending[audio.id])
        XCTAssertEqual(resolved.state.mac.verifiedAssets, state.mac.verifiedAssets)
        XCTAssertEqual(resolved.state.phone.verifiedAssets, state.phone.verifiedAssets)
        let pendingCopy = try XCTUnwrap(Review.rows(in: resolved.state).first { $0.action == .copyFile(.phone) })
        XCTAssertEqual(pendingCopy.mac?.path.last, "Set list (iPhone Version)")
        let copied = Review.apply([pendingCopy.id: .apply], reviewed: Review.rows(in: resolved.state), to: resolved.state)
        XCTAssertEqual(copied.state.mac.verifiedAssets[asset.asset.id], asset.asset)
    }

    func testStaleRowAndInvalidDecisionCannotOverwriteTheNote() throws {
        var state = SyncReviewFixture.makeState(for: .bothDevices)
        let rows = Review.rows(in: state)
        let conflict = try row("set-list", in: rows)
        let invalid = Review.apply([conflict.id: .apply], reviewed: rows, to: state)
        XCTAssertEqual(invalid.state, state)
        XCTAssertNotNil(invalid.pending[conflict.id])
        state.mac.records[conflict.key] = conflict.mac?.record.revised(removed: false, parents: ["set-mac"], at: .now)
        let stale = Review.apply([conflict.id: .keepPhone], reviewed: rows, to: state)
        XCTAssertEqual(stale.state, state)
        XCTAssertTrue(stale.pending[conflict.id]?.contains("Changed since review") == true)
    }

    func testExplicitNoteRemovalRetainsEditedVersionAndUnrelatedRows() throws {
        let state = SyncReviewFixture.makeState(for: .bothDevices)
        let rows = Review.rows(in: state)
        let note = try row("old-draft", in: rows)
        XCTAssertEqual(note.action, .remove(.phone))
        let result = Review.apply([note.id: .moveToRecentlyDeleted], reviewed: rows, to: state)
        XCTAssertTrue(result.state.mac.records[note.key]?.isRemoved == true)
        XCTAssertEqual(result.state.mac.records[note.key], result.state.phone.records[note.key])
        XCTAssertTrue(result.state.history[note.key, default: []].contains { $0.revision == "old-mac" })
        XCTAssertEqual(result.state.mac.verifiedAssets, state.mac.verifiedAssets)
        XCTAssertEqual(result.state.mac.records.count, state.mac.records.count)
    }

    func testRecordingReplacementAndRemovalRequireTheirOwnRows() throws {
        var state = SyncReviewFixture.makeState(for: .bothDevices)
        let rows = Review.rows(in: state)
        let recording = try row("room-audio", in: rows)
        let result = Review.apply([recording.id: .apply], reviewed: rows, to: state)
        XCTAssertEqual(result.applied, [recording.id])
        XCTAssertNotNil(result.state.phone.verifiedAssets["room-retake"])
        XCTAssertNotNil(result.state.phone.verifiedAssets["room"])
        XCTAssertEqual(result.state.phone.records.filter { $0.key.kind == .note },
                       state.phone.records.filter { $0.key.kind == .note })

        state = result.state
        let initial = try XCTUnwrap(state.mac.records[recording.key])
        state.mac.records[recording.key] = initial.revised(removed: true, parents: [initial.revision], at: .now)
        let removals = Review.rows(in: state)
        let removed = try row("room-audio", in: removals)
        let afterRemoval = Review.apply([removed.id: .removeFromNote], reviewed: removals, to: state)
        XCTAssertEqual(afterRemoval.applied, [removed.id])
        XCTAssertTrue(afterRemoval.state.phone.records[recording.key]?.isRemoved == true)
        XCTAssertEqual(afterRemoval.state.phone.verifiedAssets, state.phone.verifiedAssets)
    }

    func testFreeSpaceRequiresCurrentRecoverableCopyAndStaysDeferredAfterRestart() throws {
        var state = SyncReviewFixture.makeState(for: .bothDevices)
        let fixture = SyncReviewFixture(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true))
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        _ = try fixture.load(.bothDevices)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.directory.path))

        let rows = Review.rows(in: state)
        let freeSpace = try row("callback-audio", in: rows)
        let result = Review.apply([freeSpace.id: .apply], reviewed: rows, to: state)
        XCTAssertEqual(result.applied, [freeSpace.id])
        XCTAssertNil(result.state.mac.verifiedAssets["callback"])
        XCTAssertNotNil(result.state.phone.verifiedAssets["callback"])
        XCTAssertEqual(result.state.mac.records, state.mac.records)
        try fixture.save(result.state, for: .bothDevices)
        let reopened = try fixture.load(.bothDevices)
        XCTAssertEqual(reopened, result.state)
        XCTAssertFalse(Review.rows(in: reopened).contains { $0.key.id == "callback-audio" })
        XCTAssertTrue(Review.rows(in: reopened).contains { $0.key.id == "set-list" })

        state.phone.verifiedAssets.removeValue(forKey: "callback")
        let unsafe = Review.apply([freeSpace.id: .apply], reviewed: rows, to: state)
        XCTAssertEqual(unsafe.state, state)
        XCTAssertNotNil(unsafe.pending[freeSpace.id])
    }

    func testFolderCannotBeMovedIntoItsDescendantOnTheReceivingDevice() throws {
        var state = SyncReviewFixture.makeState(for: .bothDevices)
        let archive = Review.Key(kind: .folder, id: "archive")
        let base = try XCTUnwrap(state.shared[archive])
        let parent = Review.Folder(name: "Archive", parentID: "talks", position: 0)
        state.mac.records[archive] = base.revised(content: .folder(parent), removed: false, parents: [base.revision], at: .now)
        let talks = Review.Key(kind: .folder, id: "talks")
        let talksBase = try XCTUnwrap(state.shared[talks])
        state.mac.records[talks] = talksBase
        let deviceFolder = Review.Folder(name: "Talks", parentID: "archive", position: 0)
        state.phone.records[talks] = talksBase.revised(content: .folder(deviceFolder), removed: false,
                                                        parents: [talksBase.revision], at: .now)
        XCTAssertTrue(state.mac.hasValidHierarchy)
        XCTAssertTrue(state.phone.hasValidHierarchy)
        let rows = Review.rows(in: state)
        let moved = try row(archive.id, in: rows)
        let blocked = Review.apply([moved.id: .apply], reviewed: rows, to: state)
        XCTAssertEqual(blocked.state, state)
        XCTAssertNotNil(blocked.pending[moved.id])
    }

    func testARecordingWithInsufficientSpaceStaysPending() throws {
        var state = SyncReviewFixture.makeState(for: .bothDevices)
        state.phone.freeBytes = 100
        let rows = Review.rows(in: state)
        let recording = try row("outline-audio", in: rows)
        let result = Review.apply([recording.id: .apply], reviewed: rows, to: state)
        XCTAssertEqual(result.state, state)
        XCTAssertNotNil(result.pending[recording.id])
    }

    func testRestoredNoteAdvancesADeletedSharedVersion() throws {
        var state = SyncReviewFixture.makeState(for: .bothDevices)
        let key = Review.Key(kind: .note, id: "old-draft")
        let removed = try XCTUnwrap(state.phone.records[key])
        state.mac.records[key] = removed
        state.shared[key] = removed
        state.phone.records[key] = removed.revised(removed: false, parents: [removed.revision], at: .now)

        let rows = Review.rows(in: state)
        let restored = try row(key.id, in: rows)
        XCTAssertEqual(restored.action, .copy(.phone))
        let result = Review.apply([restored.id: .apply], reviewed: rows, to: state)
        XCTAssertEqual(result.applied, [restored.id])
        XCTAssertEqual(result.state.mac.records[key]?.isRemoved, false)
        XCTAssertTrue(result.state.history[key, default: []].contains(removed))
    }

    func testDetachingRecordingKeepsTheStandaloneFileAndPriorLink() throws {
        var state = SyncReviewFixture.makeState(for: .bothDevices)
        let key = Review.Key(kind: .recording, id: "callback-audio")
        let attached = try XCTUnwrap(state.shared[key])
        guard case .recording(let recording) = attached.content else { return XCTFail("Expected a recording.") }
        let standalone = Review.Recording(name: recording.name, noteID: nil, asset: recording.asset)
        state.phone.records[key] = attached.revised(content: .recording(standalone), removed: false,
                                                    parents: [attached.revision], at: .now)

        let rows = Review.rows(in: state)
        let detached = try row(key.id, in: rows)
        XCTAssertEqual(detached.decisions, [.removeFromNote, .keepRecording])
        let result = Review.apply([detached.id: .removeFromNote], reviewed: rows, to: state)
        XCTAssertEqual(result.applied, [detached.id])
        XCTAssertEqual(result.state.mac.records[key]?.content, .recording(standalone))
        XCTAssertEqual(result.state.mac.verifiedAssets, state.mac.verifiedAssets)
        XCTAssertEqual(result.state.phone.verifiedAssets, state.phone.verifiedAssets)
        XCTAssertTrue(result.state.history[key, default: []].contains(attached))
    }

    private func row(_ id: String, in rows: [Review.Row]) throws -> Review.Row {
        try XCTUnwrap(rows.first { $0.key.id == id })
    }
}
