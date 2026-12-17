#if NOTES_DEV || NOTES_DEV_TESTS || os(iOS)
import Foundation
import Network
import CryptoKit
import Observation

/// Foreground, explicit sync. Each connection requires code confirmation on both screens.
@MainActor @Observable
final class NearbyReviewSession {
    private struct Manifest: Codable {
        let library: SyncReview.Library
        let shared: [SyncReview.Key: SyncReview.Record]
        let name: String
    }
    private struct Proposal: Codable {
        var id = UUID()
        let before: SyncReview.State
        let after: SyncReview.State
    }
    private enum Message: Codable {
        case commitment(Data), publicKey(Data), confirmed
        case manifest(Manifest), refresh
        case proposal(Proposal), accepted(UUID), request(SyncReview.Asset, Int64)
        case chunk(SyncReview.Asset, Int64, Data), fileComplete(SyncReview.Asset)
        case ready(UUID), committed(UUID), acknowledged(UUID), failure(String)
    }
    private struct SealedMessage: Codable {
        let sequence: UInt64
        let message: Message
    }

    private(set) var state: SyncReview.State?
    private(set) var rows: [SyncReview.Row] = []
    private(set) var selected: [SyncReview.Row.ID: SyncReview.Decision] = [:]
    private(set) var expanded: Set<SyncReview.Row.ID> = []
    private(set) var pending: [SyncReview.Row.ID: String] = [:]
    private(set) var error: String?
    private(set) var status = "Open Review Changes on both devices, then Connect."
    private(set) var code: String?
    private(set) var isConnected = false
    private(set) var isBusy = false
    private(set) var localConfirmed = false
    private(set) var peerName: String?
    private var peerConfirmed = false
    private let repository: NearbyLibrary
    private let beforeAccess: () async throws -> Void
    private let didApply: () throws -> Void
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var connection: NWConnection?
    private var privateKey = Curve25519.KeyAgreement.PrivateKey()
    private var peerCommitment: Data?
    private var sendKey: SymmetricKey?
    private var receiveKey: SymmetricKey?
    private var sentSequence: UInt64 = 0
    private var receivedSequence: UInt64 = 0
    private var transaction: Proposal?
    private var isInitiator = false
    private var incomingAssets: [SyncReview.Asset] = []
    private var buffer = Data()
    private var sendTask: Task<Void, Never>?
    private var transferTask: Task<Void, Never>?
    private var processingTask: Task<Void, Never>?
    private var localManifest: Manifest?
    private var peerManifest: Manifest?
    private static let service = "_swift-notes._tcp"

    init(repository: NearbyLibrary, beforeAccess: @escaping () async throws -> Void = {}, didApply: @escaping () throws -> Void = {}) {
        self.repository = repository; self.beforeAccess = beforeAccess; self.didApply = didApply
    }

    var libraryName: String { repository.name }
    var isReadOnly: Bool { !isConnected }
    var decisionCount: Int { rows.count { !$0.decisions.isEmpty && selected[$0.id] == nil } }
    var firstCopyBytes: Int64? {
        guard let state, state.phone.isEmpty else { return nil }
        let all = Dictionary(uniqueKeysWithValues: rows.filter { $0.action == .copy(.mac) }.map { ($0.id, SyncReview.Decision.apply) })
        return SyncReview.copyBytes(for: all, in: rows, state: state)[.phone, default: 0]
    }
    var selectedBytes: [SyncReview.Device: Int64] {
        guard let state else { return [:] }
        return SyncReview.copyBytes(for: selected, in: rows, state: state)
    }
    var proposedAudioBytes: [SyncReview.Device: Int64] {
        guard let state else { return [:] }
        let all = Dictionary(uniqueKeysWithValues: rows.filter { if case .copy = $0.action { true } else { false } }.map { ($0.id, SyncReview.Decision.apply) })
        return SyncReview.copyBytes(for: all, in: rows, state: state, includingMetadata: false)
    }

    func start() {
        stop()
        error = nil; status = "Looking for the other app on Wi-Fi…"
        do {
            if repository.device == .mac {
                let listener = try NWListener(using: .tcp)
                listener.service = .init(name: "Notes Dev", type: Self.service)
                listener.newConnectionHandler = { [weak self] connection in
                    Task { @MainActor in
                        guard let self, self.connection == nil else { connection.cancel(); return }
                        self.attach(connection)
                    }
                }
                listener.stateUpdateHandler = { [weak self] state in
                    if case .failed(let error) = state { Task { @MainActor in self?.fail(error) } }
                }
                self.listener = listener; listener.start(queue: .main)
            } else {
                let browser = NWBrowser(for: .bonjour(type: Self.service, domain: nil), using: .tcp)
                browser.browseResultsChangedHandler = { [weak self] results, _ in
                    Task { @MainActor in
                        guard let self, self.connection == nil, let result = results.first else { return }
                        self.attach(NWConnection(to: result.endpoint, using: .tcp))
                    }
                }
                browser.stateUpdateHandler = { [weak self] state in
                    if case .waiting(let error) = state { Task { @MainActor in self?.status = "Check Local Network permission in Settings. \(error.localizedDescription)" } }
                    if case .failed(let error) = state { Task { @MainActor in self?.fail(error) } }
                }
                self.browser = browser; browser.start(queue: .main)
            }
        } catch { fail(error) }
    }

    func stop() {
        connection?.stateUpdateHandler = nil
        connection?.cancel(); connection = nil
        listener?.cancel(); listener = nil
        browser?.cancel(); browser = nil
        sendTask?.cancel(); sendTask = nil
        processingTask?.cancel(); processingTask = nil
        transferTask?.cancel(); transferTask = nil
        privateKey = .init(); sendKey = nil; receiveKey = nil; peerCommitment = nil
        buffer = Data(); code = nil; isConnected = false; localConfirmed = false; peerConfirmed = false
        sentSequence = 0; receivedSequence = 0; isBusy = false; transaction = nil
        localManifest = nil; peerManifest = nil; selected = [:]; state = nil; rows = []
        status = "Disconnected. Connect again to review saved work."
    }

    func confirmCode() {
        guard code != nil, !localConfirmed else { return }
        localConfirmed = true
        enqueue(.confirmed)
        completePairingIfReady()
    }

    func refresh() {
        guard isConnected, !isBusy else { return }
        selected = [:]
        enqueue(.refresh)
        publishManifest()
    }

    func toggleDetails(for row: SyncReview.Row) {
        if expanded.remove(row.id) == nil { expanded.insert(row.id) }
    }
    func toggleSelection(for row: SyncReview.Row) {
        guard !isReadOnly, !isBusy else { return }
        if selected.removeValue(forKey: row.id) == nil {
            if row.decisions.isEmpty { selected[row.id] = .apply } else { expanded.insert(row.id) }
        }
    }
    func select(_ decision: SyncReview.Decision, for row: SyncReview.Row) {
        guard !isReadOnly, !isBusy, row.decisions.contains(decision) else { return }
        selected[row.id] = decision
    }

    func applySelected() {
        guard !isReadOnly, !isBusy, !selected.isEmpty, let state else { return }
        isBusy = true
        Task {
            do {
                try await beforeAccess()
                let fresh = try repository.snapshot()
                guard fresh.records == state[repository.device].records else { throw LibraryError.message("Local edits changed this review. Refresh before applying.") }
                // Deletions need a later recovery UI; never delete in this first-copy/edit trial.
                let allowed = selected.filter { id, _ in
                    guard let row = rows.first(where: { $0.id == id }) else { return false }
                    if case .remove = row.action { return false }
                    return true
                }
                let result = SyncReview.apply(allowed, reviewed: rows, to: state)
                pending = result.pending
                for row in rows where selected[row.id] != nil && allowed[row.id] == nil { pending[row.id] = "Removal stays pending in this trial. Originals are retained." }
                guard !result.applied.isEmpty else { isBusy = false; return }
                let proposal = Proposal(before: state, after: result.state)
                transaction = proposal; isInitiator = true
                status = "Checking the selection on both devices…"
                enqueue(.proposal(proposal))
            } catch { fail(error, disconnect: false) }
        }
    }

    #if NOTES_DEV_TESTS
    var listeningPortForTests: UInt16? { listener?.port?.rawValue }
    func connectForTests(port: UInt16) {
        attach(NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp))
    }
    #endif

    private func attach(_ connection: NWConnection) {
        self.connection = connection
        status = "Establishing a private connection…"
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            Task { @MainActor in
                guard let self, self.connection === connection else { return }
                switch state {
                case .ready:
                    self.enqueue(.commitment(Data(SHA256.hash(data: self.privateKey.publicKey.rawRepresentation))), plaintext: true)
                    self.receive()
                case .failed(let error): self.fail(error)
                case .cancelled: self.stop()
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    private func completePairingIfReady() {
        guard localConfirmed, peerConfirmed, !isConnected else { return }
        isConnected = true; code = nil
        status = "Connected. Comparing saved libraries…"
        publishManifest()
    }

    private func publishManifest() {
        Task {
            do {
                try await beforeAccess()
                let manifest = Manifest(library: try repository.snapshot(), shared: try repository.checkpoint(), name: repository.name)
                localManifest = manifest
                enqueue(.manifest(manifest))
                updateReview()
            } catch { fail(error, disconnect: false) }
        }
    }

    private func updateReview() {
        guard let local = localManifest, let peer = peerManifest else { return }
        var shared = local.shared
        // A checkpoint is shared only when both durable acknowledgements agree.
        shared = shared.filter { peer.shared[$0.key]?.revision == $0.value.revision }
        var state = SyncReview.State(mac: .init(freeBytes: 0), phone: .init(freeBytes: 0), shared: shared)
        state[repository.device] = local.library; state[repository.device.other] = peer.library
        state.receipts = receipts
        self.state = state; rows = SyncReview.rows(in: state); selected = [:]
        peerName = peer.name
        status = "\(repository.name) ↔ \(peer.name) · \(rows.count) pending"
        error = nil
    }

    private func enqueue(_ message: Message, plaintext: Bool = false) {
        let previous = sendTask
        let connection = self.connection
        sendTask = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, let connection, self.connection === connection else { return }
            do { try await self.send(message, on: connection, plaintext: plaintext) }
            catch { self.fail(error) }
        }
    }

    private func send(_ message: Message, on connection: NWConnection, plaintext: Bool = false) async throws {
        let data: Data
        if plaintext {
            data = try JSONEncoder().encode(message)
        } else {
            guard let key = sendKey else { throw LibraryError.message("Confirm the pairing code first.") }
            let payload = SealedMessage(sequence: sentSequence, message: message); sentSequence += 1
            data = try AES.GCM.seal(JSONEncoder().encode(payload), using: key).combined!
        }
        guard data.count <= 32 * 1024 * 1024 else { throw LibraryError.message("This sync message is too large.") }
        var size = UInt32(data.count).bigEndian
        var frame = withUnsafeBytes(of: &size) { Data($0) }; frame.append(data)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    private func receive() {
        guard let connection else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self, weak connection] data, _, complete, error in
            Task { @MainActor in
                guard let self, self.connection === connection else { return }
                if let error { self.fail(error); return }
                if complete { self.fail(LibraryError.message("Disconnected. Saved items remain; reconnect and refresh to retry pending work.")); return }
                if let data { self.buffer.append(data) }
                do {
                    while self.buffer.count >= 4 {
                        let count = self.buffer.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
                        guard count > 0, count <= 32 * 1024 * 1024 else { throw LibraryError.message("Invalid sync frame.") }
                        guard self.buffer.count >= count + 4 else { break }
                        let frame = Data(self.buffer.dropFirst(4).prefix(count))
                        self.buffer.removeFirst(count + 4)
                        let message: Message
                        if let key = self.receiveKey {
                            let clear = try AES.GCM.open(AES.GCM.SealedBox(combined: frame), using: key)
                            let envelope = try JSONDecoder().decode(SealedMessage.self, from: clear)
                            guard envelope.sequence == self.receivedSequence else { throw LibraryError.message("Invalid sync message sequence.") }
                            self.receivedSequence += 1; message = envelope.message
                        } else { message = try JSONDecoder().decode(Message.self, from: frame) }
                        let previous = self.processingTask
                        self.processingTask = Task { @MainActor in
                            await previous?.value
                            guard !Task.isCancelled else { return }
                            do { try await self.handle(message) } catch {
                                self.enqueue(.failure(error.localizedDescription))
                                self.fail(error, disconnect: false)
                            }
                        }
                        // Handshake frames must be processed before decoding the next frame.
                        await self.processingTask?.value
                    }
                    self.receive()
                } catch { self.fail(error) }
            }
        }
    }

    private func handle(_ message: Message) async throws {
        switch message {
        case .commitment(let data):
            guard peerCommitment == nil, data.count == 32, receiveKey == nil else { throw LibraryError.message("Invalid pairing handshake.") }
            peerCommitment = data
            enqueue(.publicKey(privateKey.publicKey.rawRepresentation), plaintext: true)
        case .publicKey(let data):
            guard receiveKey == nil, let commitment = peerCommitment, Data(SHA256.hash(data: data)) == commitment else { throw LibraryError.message("Pairing identity changed. Reconnect.") }
            let secret = try privateKey.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: data))
            let local = privateKey.publicKey.rawRepresentation
            let transcript = repository.device == .mac ? local + data : data + local
            func key(_ direction: String) -> SymmetricKey {
                secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: transcript, sharedInfo: Data(("SwiftNotes-v1-" + direction).utf8), outputByteCount: 32)
            }
            sendKey = key(repository.device.rawValue)
            receiveKey = key(repository.device.other.rawValue)
            let auth = HMAC<SHA256>.authenticationCode(for: transcript, using: key("code"))
            let number = auth.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } % 1_000_000
            code = String(format: "%06u", number)
            status = "Compare this code on Mac and iPhone. Confirm on both screens."
        case .confirmed:
            guard code != nil else { throw LibraryError.message("Pairing confirmation arrived too early.") }
            peerConfirmed = true; completePairingIfReady()
        default:
            guard isConnected else { throw LibraryError.message("Both devices must confirm the code before sharing library data.") }
            try await handleTrusted(message)
        }
    }

    private func handleTrusted(_ message: Message) async throws {
        switch message {
        case .manifest(let manifest):
            guard !isBusy, manifest.library.hasValidHierarchy,
                  manifest.library.records.count <= 100_000,
                  manifest.library.records.allSatisfy({ $0.key.kind == $0.value.content.kind }) else { return }
            peerManifest = manifest; updateReview()
        case .refresh:
            guard !isBusy else { return }; publishManifest()
        case .proposal(let proposal):
            guard !isBusy else { throw LibraryError.message("Another selection is already being applied. Refresh when it finishes.") }
            try await beforeAccess()
            let current = try repository.snapshot()
            guard current.records == proposal.before[repository.device].records,
                  proposal.after.mac.hasValidHierarchy, proposal.after.phone.hasValidHierarchy else { throw LibraryError.message("The library changed since preview. Refresh the review.") }
            transaction = proposal; isInitiator = false; isBusy = true
            status = "Receiving the selected changes…"
            enqueue(.accepted(proposal.id))
            try requestIncomingAssets()
        case .accepted(let id):
            guard transaction?.id == id, isInitiator else { throw LibraryError.message("Unknown sync selection.") }
            try requestIncomingAssets()
        case .request(let asset, let offset):
            guard let proposal = transaction,
                  proposal.after[repository.device.other].verifiedAssets[asset.id] == asset,
                  proposal.before[repository.device].verifiedAssets[asset.id] == asset else { throw LibraryError.message("Recording was not selected.") }
            try NearbyLibrary.validate(asset)
            guard offset >= 0, offset <= asset.byteCount else { throw LibraryError.message("Invalid resume offset.") }
            guard transferTask == nil else { throw LibraryError.message("A recording is already being sent.") }
            transferTask = Task {
                defer { transferTask = nil }
                do {
                    let file = try FileHandle(forReadingFrom: repository.file(for: asset)); defer { try? file.close() }
                    try file.seek(toOffset: UInt64(offset))
                    var cursor = offset
                    while cursor < asset.byteCount {
                        try Task.checkCancellation()
                        guard let data = try file.read(upToCount: Int(min(256 * 1024, asset.byteCount - cursor))), !data.isEmpty else { throw LibraryError.message("The recording changed during transfer.") }
                        guard let connection else { throw LibraryError.message("Disconnected during transfer.") }
                        // Respect the send queue, with bounded file reads and TCP backpressure.
                        await sendTask?.value
                        try await send(.chunk(asset, cursor, data), on: connection)
                        cursor += Int64(data.count)
                    }
                    enqueue(.fileComplete(asset))
                } catch { enqueue(.failure(error.localizedDescription)); fail(error, disconnect: false) }
            }
        case .chunk(let asset, let offset, let data):
            guard incomingAssets.first == asset, data.count <= 256 * 1024 else { throw LibraryError.message("Unexpected recording chunk.") }
            let url = try repository.stagingURL(for: asset)
            let file = try FileHandle(forWritingTo: url); defer { try? file.close() }
            let size = try file.seekToEnd()
            guard size == offset, Int64(data.count) <= asset.byteCount - offset else { throw LibraryError.message("Recording resume offset changed.") }
            try file.write(contentsOf: data)
            status = "Receiving \(asset.id.prefix(8))… \(ByteCountFormatter.string(fromByteCount: offset + Int64(data.count), countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: asset.byteCount, countStyle: .file))"
        case .fileComplete(let asset):
            guard incomingAssets.first == asset else { throw LibraryError.message("Unexpected recording completion.") }
            try repository.publish(asset)
            incomingAssets.removeFirst()
            try requestNextAsset()
        case .ready(let id):
            guard let proposal = transaction, proposal.id == id, isInitiator, incomingAssets.isEmpty else {
                // The receiver can finish its incoming assets before the initiator finishes downloading.
                if transaction?.id == id { peerReady = true; return }
                throw LibraryError.message("Unknown sync receipt.")
            }
            peerReady = true
            try await commitInitiator(proposal)
        case .committed(let id):
            guard let proposal = transaction, proposal.id == id, !isInitiator else { throw LibraryError.message("Unknown sync commit.") }
            try await beforeAccess()
            try repository.commit(proposal.after[repository.device], expected: proposal.before[repository.device], shared: proposal.after.shared)
            try didApply()
            enqueue(.acknowledged(id))
            try repository.acknowledge(proposal.after.shared)
            finish()
        case .acknowledged(let id):
            guard let proposal = transaction, proposal.id == id, isInitiator else { return }
            try repository.acknowledge(proposal.after.shared)
            finish()
        case .failure(let message):
            fail(LibraryError.message(message), disconnect: false)
        default: throw LibraryError.message("Unexpected sync message.")
        }
    }

    private var receipts: [SyncReview.Receipt] = []
    private var peerReady = false
    private func requestIncomingAssets() throws {
        guard let proposal = transaction else { return }
        peerReady = false
        let local = proposal.before[repository.device].verifiedAssets
        incomingAssets = proposal.after[repository.device].verifiedAssets.values.filter { local[$0.id] != $0 }.sorted { $0.id < $1.id }
        try requestNextAsset()
    }
    private func requestNextAsset() throws {
        guard let proposal = transaction else { return }
        if let asset = incomingAssets.first {
            let url = try repository.stagingURL(for: asset)
            if !FileManager.default.fileExists(atPath: url.path) { FileManager.default.createFile(atPath: url.path, contents: nil) }
            let size = Int64((try url.resourceValues(forKeys: [.fileSizeKey])).fileSize ?? 0)
            if size > asset.byteCount { try Data().write(to: url) }
            enqueue(.request(asset, size > asset.byteCount ? 0 : size))
        } else if !isInitiator { enqueue(.ready(proposal.id)) }
        else if peerReady {
            Task { do { try await commitInitiator(proposal) } catch { fail(error, disconnect: false) } }
        }
    }
    private func commitInitiator(_ proposal: Proposal) async throws {
        try await beforeAccess()
        try repository.commit(proposal.after[repository.device], expected: proposal.before[repository.device], shared: proposal.after.shared)
        try didApply()
        status = "Saved here. Waiting for the other device’s durable receipt…"
        enqueue(.committed(proposal.id))
    }
    private func finish() {
        if let after = transaction?.after {
            receipts = after.receipts.map { receipt in
                let asset = after.shared.values.compactMap { record -> SyncReview.Asset? in
                    if case .recording(let recording) = record.content, recording.name == receipt.title { return recording.asset }
                    return nil
                }.first
                guard let asset else { return receipt }
                return SyncReview.Receipt(title: receipt.title,
                    result: "Verified on both devices · \(asset.byteCount) bytes · SHA-256 \(asset.digest)")
            }
        }
        transaction = nil; isBusy = false; selected = [:]; incomingAssets = []
        status = "Selected changes saved on both devices. Refresh to compare again."
        publishManifest()
        enqueue(.refresh)
    }
    private func fail(_ error: Error, disconnect: Bool = true) {
        let message = error.localizedDescription
        if disconnect { stop() }
        else { isBusy = false; transaction = nil }
        self.error = message; status = message
    }
}
#endif
