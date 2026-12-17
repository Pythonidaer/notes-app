import XCTest
import AVFoundation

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
        let rows = Review.rows(in: state)
        let freeSpace = try row("callback-audio", in: rows)
        let result = Review.apply([freeSpace.id: .apply], reviewed: rows, to: state)
        XCTAssertEqual(result.applied, [freeSpace.id])
        XCTAssertNil(result.state.mac.verifiedAssets["callback"])
        XCTAssertNotNil(result.state.phone.verifiedAssets["callback"])
        XCTAssertEqual(result.state.mac.records, state.mac.records)
        let reopened = try JSONDecoder().decode(Review.State.self, from: JSONEncoder().encode(result.state))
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

@MainActor
final class NearbyLibraryTests: XCTestCase {
    private func makeLibrary(_ device: SyncReview.Device, in root: URL) throws -> NearbyLibrary {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("notes.sqlite")
        try LibraryFixtureSchema.write(LibraryFixtureSchema.baseSQL.replacingOccurrences(of: "created_at TEXT NOT NULL", with: "created_at TEXT NOT NULL DEFAULT ''").replacingOccurrences(of: "updated_at TEXT NOT NULL", with: "updated_at TEXT NOT NULL DEFAULT ''") + "\nALTER TABLE notes ADD COLUMN deleted_at TEXT; ALTER TABLE folders ADD COLUMN deleted_at TEXT;", to: url)
        if device == .phone { try LibraryFixtureSchema.write("DELETE FROM folders;", to: url) }
        return try NearbyLibrary(device: device, databaseURL: url, audioRoot: root.appendingPathComponent("audio"),
                                 audioRoots: [root.appendingPathComponent("audio")], name: device.rawValue)
    }

    private func waitUntil(_ message: String, _ condition: () throws -> Bool) async throws {
        let deadline = Date.now.addingTimeInterval(12)
        while try !condition() {
            if Date.now > deadline { XCTFail(message); throw LibraryError.message(message) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testRealLibraryPairingSelectiveAudioAndEditsInBothDirections() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let mac = try makeLibrary(.mac, in: root.appendingPathComponent("mac"))
        let phone = try makeLibrary(.phone, in: root.appendingPathComponent("phone"))
        let macDB = try LibraryDatabase.open(file: mac.databaseURL)
        let parent = try macDB.createFolder(name: "Workshop")
        let child = try macDB.createFolder(name: "Rehearsal", parentID: parent.id)
        let note = try macDB.createNote(folderID: child.id)
        let excluded = try macDB.createNote(folderID: parent.id)
        try FileManager.default.createDirectory(at: mac.audioRoot, withIntermediateDirectories: true)
        // A complete mono PCM WAV, large enough to exercise multiple bounded transfer chunks.
        var wave = Data("RIFF".utf8)
        func little(_ value: UInt32) -> Data { var little = value.littleEndian; return withUnsafeBytes(of: &little) { Data($0) } }
        let pcm = Data(repeating: 0, count: 640_000)
        wave.append(little(UInt32(pcm.count + 36))); wave.append(Data("WAVEfmt ".utf8))
        wave.append(little(16)); wave.append(contentsOf: [1, 0, 1, 0]); wave.append(little(8000))
        wave.append(little(16000)); wave.append(contentsOf: [2, 0, 16, 0]); wave.append(Data("data".utf8)); wave.append(little(UInt32(pcm.count))); wave.append(pcm)
        try wave.write(to: mac.audioRoot.appendingPathComponent("test.wav"))
        try wave.write(to: mac.audioRoot.appendingPathComponent("unselected.wav"))
        let audio = RecordedAudio(storagePath: "legacy/test.wav", fileName: "Test recording", mimeType: "audio/wav", sizeBytes: wave.count, uploadedAt: .now)
        _ = try macDB.saveNote(id: note.id, title: "Selected note", bodyHTML: "<p>Original text</p>" + audio.figureHTML, createdAtSource: note.createdAtSource)
        let original = try mac.snapshot()
        let left = NearbyReviewSession(repository: mac)
        let right = NearbyReviewSession(repository: phone)
        defer { left.stop(); right.stop() }
        left.start()
        try await waitUntil("Mac did not listen") { (left.listeningPortForTests ?? 0) > 0 }
        right.connectForTests(port: left.listeningPortForTests!)
        try await waitUntil("Pairing code did not arrive: \(left.status), \(right.status)") { left.code != nil && right.code != nil }
        XCTAssertEqual(left.code, right.code)
        XCTAssertNil(left.state); XCTAssertNil(right.state)
        left.confirmCode()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(right.state, "No library data before both confirmations")
        right.confirmCode()
        try await waitUntil("Real manifests did not arrive") { left.state != nil && right.state != nil }
        XCTAssertTrue(right.state!.phone.isEmpty)
        XCTAssertGreaterThan(right.firstCopyBytes ?? 0, Int64(wave.count))
        for row in left.rows where [parent.id, child.id, note.id].contains(row.key.id) || (row.key.kind == .recording && row.title == "Test recording") {
            left.toggleSelection(for: row)
        }
        left.applySelected()
        try await waitUntil("First copy failed: \(left.status), \(right.status)") {
            if left.error != nil || right.error != nil { throw LibraryError.message("\(left.status), \(right.status)") }
            return try !left.isBusy && !right.isBusy && (phone.snapshot().records[.init(kind: .note, id: note.id)] != nil)
        }
        XCTAssertEqual(try mac.snapshot().records, original.records, "Unchanged Mac contents survive first copy")
        var received = try phone.snapshot()
        XCTAssertNil(received.records[.init(kind: .note, id: excluded.id)])
        XCTAssertNil(received.records[.init(kind: .folder, id: LibraryDatabase.comedyFolderID)])
        XCTAssertEqual(received.folderPath(to: child.id), ["Workshop", "Rehearsal"])
        let asset = try XCTUnwrap(original.records.values.compactMap { record -> SyncReview.Asset? in
            if case .recording(let recording) = record.content, recording.name == "Test recording" { return recording.asset }; return nil
        }.first)
        XCTAssertEqual(received.verifiedAssets.count, 1)
        XCTAssertEqual(received.verifiedAssets[asset.id], asset)
        let receivedFile = try phone.file(for: asset)
        XCTAssertEqual(try Data(contentsOf: receivedFile), wave)
        XCTAssertGreaterThan((try AVAudioPlayer(contentsOf: receivedFile)).duration, 0)

        _ = try macDB.renameFolder(id: parent.id, name: "Renamed workshop")
        let saved = try macDB.note(id: note.id)
        _ = try macDB.saveNote(id: note.id, title: "Mac edit", bodyHTML: saved.bodyHTML + "<p>Mac addition</p>", createdAtSource: saved.createdAtSource)
        left.refresh()
        try await waitUntil("Mac edit not reviewed") { left.rows.contains { $0.title == "Mac edit" } }
        for row in left.rows where row.key.id == parent.id || row.key.id == note.id { left.toggleSelection(for: row) }
        left.applySelected()
        try await waitUntil("Mac edit was not copied") {
            if left.error != nil || right.error != nil { throw LibraryError.message("\(left.status), \(right.status)") }
            return try !left.isBusy && !right.isBusy && (phone.snapshot().records[.init(kind: .note, id: note.id)]?.content.title == "Mac edit")
        }
        received = try phone.snapshot()
        XCTAssertEqual(received.folderPath(to: child.id), ["Renamed workshop", "Rehearsal"])
        try LibraryFixtureSchema.write("UPDATE notes SET title = 'iPhone edit', body_html = body_html || '<p>Phone addition</p>' WHERE id = '\(note.id)';", to: phone.databaseURL)
        right.refresh()
        try await waitUntil("iPhone edit not reviewed") { right.rows.contains { $0.title == "iPhone edit" } }
        let outgoing = try XCTUnwrap(right.rows.first { $0.key.id == note.id })
        XCTAssertEqual(outgoing.action, .copy(.phone))
        right.toggleSelection(for: outgoing); right.applySelected()
        try await waitUntil("iPhone edit was not copied") {
            if left.error != nil || right.error != nil { throw LibraryError.message("\(left.status), \(right.status)") }
            return try !left.isBusy && !right.isBusy && (macDB.note(id: note.id).title == "iPhone edit")
        }
        XCTAssertTrue(try macDB.note(id: note.id).bodyHTML.contains("Phone addition"))
        XCTAssertNotNil(try macDB.note(id: excluded.id))
        let phoneDB = try LibraryDatabase.open(file: phone.databaseURL)
        try phoneDB.setAudioDisplayName("Phone renamed recording", storagePath: receivedFile.lastPathComponent)
        right.refresh()
        try await waitUntil("Recording rename not reviewed") { right.rows.contains { $0.title == "Phone renamed recording" } }
        let audioEdit = try XCTUnwrap(right.rows.first { $0.title == "Phone renamed recording" })
        XCTAssertEqual(audioEdit.action, .copy(.phone))
        right.toggleSelection(for: audioEdit); right.applySelected()
        try await waitUntil("Recording rename was not copied") {
            if left.error != nil || right.error != nil { throw LibraryError.message("\(left.status), \(right.status)") }
            return try !left.isBusy && !right.isBusy && mac.snapshot().records.values.contains { $0.content.title == "Phone renamed recording" }
        }
        XCTAssertEqual(try Data(contentsOf: receivedFile), wave)
        left.stop(); right.stop()
        let reopened = try NearbyLibrary(device: .phone, databaseURL: phone.databaseURL, audioRoot: phone.audioRoot, audioRoots: phone.audioRoots, name: "iPhone")
        XCTAssertEqual(try reopened.snapshot().verifiedAssets[asset.id], asset)
        XCTAssertEqual(try reopened.snapshot().records[.init(kind: .note, id: note.id)]?.content.title, "iPhone edit")
    }

    func testCorruptAudioAndStaleReviewCannotPublishOrOverwrite() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = try makeLibrary(.mac, in: root)
        let asset = SyncReview.Asset(id: String(repeating: "a", count: 64) + ".wav", digest: String(repeating: "a", count: 64), duration: 1, byteCount: 3)
        try Data([1, 2, 3]).write(to: repository.stagingURL(for: asset))
        XCTAssertThrowsError(try repository.publish(asset))
        XCTAssertFalse(FileManager.default.fileExists(atPath: repository.audioRoot.path))
        let before = try repository.snapshot()
        let database = try LibraryDatabase.open(file: repository.databaseURL)
        _ = try database.createFolder(name: "New local edit")
        XCTAssertThrowsError(try repository.commit(before, expected: before, shared: [:]))
        XCTAssertTrue(try repository.snapshot().records.values.contains { $0.content.title == "New local edit" })
        let observed = try repository.snapshot()
        try repository.commit(observed, expected: observed, shared: [:])
        try LibraryFixtureSchema.write("DELETE FROM folders WHERE name = 'New local edit';", to: repository.databaseURL)
        XCTAssertEqual(try repository.snapshot().records, try repository.snapshot().records,
                       "A pending local removal must not invalidate every subsequent review")
        let unsafe = SyncReview.Asset(id: "../../escape.wav", digest: "x", duration: 0, byteCount: 1)
        XCTAssertThrowsError(try repository.stagingURL(for: unsafe))
    }
}
