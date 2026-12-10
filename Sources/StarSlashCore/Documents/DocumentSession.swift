import Foundation
import Observation

/// The live text of a document. The app backs it with the editor's NSTextStorage so the editor
/// and the session never hold competing copies (PLAN.md §3).
@MainActor
public protocol TextBuffer: AnyObject {
    var string: String { get }
    func replaceContents(with text: String)
}

@MainActor
public final class StringTextBuffer: TextBuffer {
    public private(set) var string: String
    public init(_ string: String) { self.string = string }
    public func replaceContents(with text: String) { string = text }
}

/// A document opened from disk: identity, format, buffer, revision, dirty state and the last
/// known disk state. Saves are compare-and-write; external changes never overwrite a dirty buffer.
@MainActor
@Observable
public final class DocumentSession: Identifiable {
    public enum Availability: Equatable, Sendable {
        case ready
        case saving
        /// The disk changed while the buffer was dirty. Both versions are retained.
        case externalConflict
        /// The file was deleted or moved away while open.
        case missingOnDisk
        case error(String)
    }

    public let id = UUID()
    public private(set) var url: URL
    public private(set) var format: TextFormat
    public private(set) var base: DiskState?
    public private(set) var revision = 0
    public private(set) var savedRevision = 0
    public private(set) var availability: Availability = .ready
    /// Disk text captured when a conflict was detected.
    public private(set) var externalText: String?
    private var externalState: DiskState?

    @ObservationIgnored public private(set) var buffer: any TextBuffer
    @ObservationIgnored public let undoManager = UndoManager()
    @ObservationIgnored private var presenter: SessionFilePresenter?
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    @ObservationIgnored private var reconcileTask: Task<Void, Never>?

    public var displayName: String { url.lastPathComponent }
    public var isDirty: Bool { revision != savedRevision }
    public var text: String { buffer.string }

    init(url: URL, decoded: DecodedText, base: DiskState?) {
        self.url = url.standardizedFileURL
        self.format = decoded.format
        self.base = base
        self.buffer = StringTextBuffer(decoded.text)
    }

    /// Reads off the main actor; a cloud-only iCloud file is downloaded by the coordinated read.
    public static func open(_ url: URL) async throws -> DocumentSession {
        let (decoded, state) = try await Task.detached(priority: .userInitiated) {
            let (data, state) = try CoordinatedFileIO.read(url)
            return (try TextFileCodec.decode(data), state)
        }.value
        let session = DocumentSession(url: url, decoded: decoded, base: state)
        session.startPresenting()
        return session
    }

    /// Hands the session's text to an editor-owned buffer (e.g. NSTextStorage) that already contains it.
    public func attach(buffer newBuffer: any TextBuffer) {
        buffer = newBuffer
    }

    public func close() {
        recoveryTask?.cancel()
        reconcileTask?.cancel()
        if let presenter { NSFileCoordinator.removeFilePresenter(presenter) }
        presenter = nil
        if !isDirty { RecoveryStore.removeUnsavedBuffer(for: url) }
    }

    // MARK: Editing

    /// Call after every buffer edit.
    public func noteEdited() {
        revision &+= 1
        scheduleRecoverySnapshot()
    }

    /// Replace the whole buffer as one undoable edit made by the app (e.g. restore from recovery).
    public func replaceText(_ text: String) {
        buffer.replaceContents(with: text)
        noteEdited()
    }

    private func scheduleRecoverySnapshot() {
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled, self.isDirty else { return }
            let text = self.text, url = self.url
            await Task.detached(priority: .utility) {
                _ = try? RecoveryStore.save(text, for: url, kind: .unsavedBuffer)
            }.value
        }
    }

    // MARK: Saving

    public enum SaveResult: Sendable { case saved, conflict, failed(String) }

    @discardableResult
    public func save() async -> SaveResult {
        guard availability != .saving else { return .failed("A save is already in progress.") }
        if availability == .externalConflict { return .conflict }
        let snapshotRevision = revision
        // An explicit save of a file that was deleted on disk recreates it; the write still refuses
        // to replace anything that has appeared at that path in the meantime.
        let expected = availability == .missingOnDisk ? nil : self.base
        let text = self.text, format = self.format, url = self.url
        let presenter = self.presenter
        availability = .saving

        let outcome: Result<DiskState, any Error> = await Task.detached(priority: .userInitiated) {
            Result {
                let data = try TextFileCodec.encode(text, format: format)
                return try CoordinatedFileIO.write(data, to: url, expectedBase: expected, presenter: presenter)
            }
        }.value

        switch outcome {
        case .success(let state):
            base = state
            savedRevision = snapshotRevision
            availability = .ready
            if !isDirty { RecoveryStore.removeUnsavedBuffer(for: url) }
            return .saved
        case .failure(FileIOError.conflict(let current, let state)):
            availability = .ready
            if let current, let state {
                recordConflict(diskData: current, state: state)
            } else {
                availability = .missingOnDisk
                _ = try? RecoveryStore.save(text, for: url, kind: .unsavedBuffer)
            }
            return .conflict
        case .failure(let error):
            availability = .error(error.localizedDescription)
            return .failed(error.localizedDescription)
        }
    }

    // MARK: External changes

    /// Compare the disk with the last known base. Safe to call often (presenter events, app activation).
    public func reconcileWithDisk() {
        reconcileTask?.cancel()
        reconcileTask = Task { [weak self] in
            guard let self else { return }
            let url = self.url
            let baseAtStart = self.base?.digest
            let read: Result<(Data, DiskState)?, any Error> = await Task.detached(priority: .utility) {
                Result { try CoordinatedFileIO.currentState(url) }
            }.value
            guard !Task.isCancelled, self.availability != .saving else { return }
            // A save (or conflict resolution) changed the base while we were reading: the bytes we read
            // may predate it, and reloading them would revert the buffer. Look again.
            guard self.base?.digest == baseAtStart, self.url == url else { self.reconcileWithDisk(); return }
            switch read {
            case .success(nil):
                self.availability = .missingOnDisk
            case .success(let (data, state)?):
                if self.availability == .missingOnDisk { self.availability = .ready }
                if case .error = self.availability { self.availability = .ready }
                guard state.digest != self.base?.digest else {
                    // The external version went away again (e.g. reverted); the disk matches our base,
                    // so there is nothing left to resolve. The external version stays in recovery.
                    if self.availability == .externalConflict { self.clearConflict() }
                    return
                }
                if self.isDirty || self.availability == .externalConflict {
                    self.recordConflict(diskData: data, state: state)
                } else if let decoded = try? TextFileCodec.decode(data) {
                    self.buffer.replaceContents(with: decoded.text)
                    self.format = decoded.format
                    self.base = state
                    self.revision &+= 1
                    self.savedRevision = self.revision
                }
            case .failure(let error):
                self.availability = .error(error.localizedDescription)
            }
        }
    }

    private func recordConflict(diskData: Data, state: DiskState) {
        guard state.digest != externalState?.digest else { availability = .externalConflict; return }
        let text = (try? TextFileCodec.decode(diskData).text) ?? String(decoding: diskData, as: UTF8.self)
        externalText = text
        externalState = state
        availability = .externalConflict
        _ = try? RecoveryStore.save(text, for: url, kind: .externalVersion)
        _ = try? RecoveryStore.save(self.text, for: url, kind: .unsavedBuffer)
    }

    /// Keep the editor's text; the next save intentionally replaces the external version
    /// (which remains in the recovery store).
    public func resolveConflictKeepingLocal() {
        guard availability == .externalConflict, let externalState else { return }
        base = externalState
        clearConflict()
        if !isDirty { revision &+= 1 }
    }

    /// Load the disk version; the local text is kept in the recovery store first.
    public func resolveConflictUsingDisk() {
        guard availability == .externalConflict, let externalText, let externalState else { return }
        _ = try? RecoveryStore.save(text, for: url, kind: .discardedLocal)
        buffer.replaceContents(with: externalText)
        base = externalState
        revision &+= 1
        savedRevision = revision
        clearConflict()
        RecoveryStore.removeUnsavedBuffer(for: url)
    }

    private func clearConflict() {
        externalText = nil
        externalState = nil
        availability = .ready
    }

    // MARK: File presenter

    private func startPresenting() {
        let presenter = SessionFilePresenter(url: url) { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        self.presenter = presenter
        NSFileCoordinator.addFilePresenter(presenter)
    }

    private func handle(_ event: SessionFilePresenter.Event) {
        switch event {
        case .changed:
            reconcileWithDisk()
        case .moved(let newURL):
            url = newURL.standardizedFileURL
        case .deleted:
            availability = .missingOnDisk
        }
    }
}

/// NSFilePresenter callbacks arrive on its own queue; they are forwarded to the main actor.
final class SessionFilePresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    enum Event: Sendable { case changed, moved(URL), deleted }

    private let lock = NSLock()
    private var _url: URL
    private let onEvent: @Sendable (Event) -> Void
    let presentedItemOperationQueue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .utility
        return q
    }()

    init(url: URL, onEvent: @escaping @Sendable (Event) -> Void) {
        _url = url
        self.onEvent = onEvent
    }

    var presentedItemURL: URL? { lock.withLock { _url } }

    func presentedItemDidChange() { onEvent(.changed) }

    func presentedItemDidMove(to newURL: URL) {
        lock.withLock { _url = newURL }
        onEvent(.moved(newURL))
    }

    func accommodatePresentedItemDeletion(completionHandler: @escaping @Sendable ((any Error)?) -> Void) {
        onEvent(.deleted)
        completionHandler(nil)
    }

    func presentedItemDidGain(_ version: NSFileVersion) { onEvent(.changed) }
    func presentedItemDidResolveConflict(_ version: NSFileVersion) { onEvent(.changed) }
}
