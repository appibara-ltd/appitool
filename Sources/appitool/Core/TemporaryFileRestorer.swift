import Dispatch
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Captures in-memory snapshots of mutated project files (e.g. `project.pbxproj` and temporary `Info.plist` edits)
/// and restores them cleanly on completion, error, deallocation, or termination signal (`SIGINT`/`SIGTERM`).
final class TemporaryFileRestorer: @unchecked Sendable {
    private let lock = NSLock()
    /// Held while restoring. A command that fails during it, e.g. after Ctrl-C, must not end the program halfway.
    private let restoring = NSLock()
    private var backups: [URL: Data] = [:]
    /// Files and folders made for this run only.
    private var created: Set<URL> = []
    private var signalSources: [any DispatchSourceSignal] = []
    private let signalQueue = DispatchQueue(label: "com.appitool.temporary-file-restorer", qos: .userInitiated)
    private let enableSignalHandlers: Bool

    private static let handledSignals: [Int32] = [SIGINT, SIGTERM]

    init(enableSignalHandlers: Bool = true) {
        self.enableSignalHandlers = enableSignalHandlers
    }

    deinit {
        restoreAll()
    }

    var hasPendingBackups: Bool {
        lock.withLock { !backups.isEmpty || !created.isEmpty }
    }

    /// Snapshots the current on-disk contents of `url` unless a snapshot for it is already recorded.
    func backup(_ url: URL) throws {
        let normalized = url.standardizedFileURL
        let alreadyBackedUp = lock.withLock { backups[normalized] != nil }
        guard !alreadyBackedUp else { return }

        let data = try Data(contentsOf: normalized)
        registerBackup(data, for: normalized)
    }

    /// Registers a pre-read original byte snapshot for `url` (preserving the first recorded snapshot if called repeatedly).
    func registerBackup(_ data: Data, for url: URL) {
        let normalized = url.standardizedFileURL
        lock.withLock {
            if backups[normalized] == nil {
                backups[normalized] = data
            }
            if enableSignalHandlers && signalSources.isEmpty {
                armSignalHandlersLocked()
            }
        }
    }

    /// Deletes `url` with the next restore. Call it before the file or folder is made.
    func removeOnRestore(_ url: URL) {
        lock.withLock {
            created.insert(url.standardizedFileURL)
            if enableSignalHandlers && signalSources.isEmpty { armSignalHandlersLocked() }
        }
    }

    /// Restores all recorded backups atomically, deletes what was made for the run, disarms signal handlers, and returns the restored file URLs.
    @discardableResult
    func restoreAll() -> [URL] {
        restoring.withLock { restore() }
    }

    private func restore() -> [URL] {
        let (pending, temporary): ([URL: Data], Set<URL>) = lock.withLock {
            defer {
                backups.removeAll()
                created.removeAll()
            }
            return (backups, created)
        }

        var restored: [URL] = []
        for (url, data) in pending {
            do {
                try data.write(to: url, options: .atomic)
                restored.append(url)
            } catch {
                // Best-effort restore inside defer/signal paths
            }
        }
        // After the project's own files, because a big folder takes a while.
        for url in temporary { Self.remove(url) }

        // Only now: a second Ctrl-C would end the program halfway. Tools that run appitool, such as doppler, pass on the
        // one it already got from the terminal.
        let sources = lock.withLock {
            guard backups.isEmpty, created.isEmpty else { return [any DispatchSourceSignal]() }
            defer { signalSources.removeAll() }
            return signalSources
        }
        disarmSignalHandlers(sources)
        return restored
    }

    /// A tool that is just being stopped can still write into the folder, so it is tried again for a while.
    private static func remove(_ url: URL) {
        for _ in 0..<10 {
            try? FileManager.default.removeItem(at: url)
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    private func armSignalHandlersLocked() {
        for sig in Self.handledSignals {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: signalQueue)
            source.setEventHandler { [weak self] in
                // Never released: the program ends here, not where the command fails meanwhile.
                self?.restoring.lock()
                _ = self?.restore()
                signal(sig, SIG_DFL)
                raise(sig)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    private func disarmSignalHandlers(_ sources: [any DispatchSourceSignal]) {
        guard !sources.isEmpty else { return }
        for source in sources {
            source.cancel()
        }
        for sig in Self.handledSignals {
            signal(sig, SIG_DFL)
        }
    }
}
