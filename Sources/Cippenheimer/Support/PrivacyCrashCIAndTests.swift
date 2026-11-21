import AppKit
import Darwin
import Foundation

/// Local, privacy-preserving crash logging.
///
/// The reporter only writes plain-text log files into the application support
/// directory. It never uploads anything, never asks for permissions and never
/// presents UI. Logs contain the exception name, reason, call stack symbols and
/// the terminating signal, but no clipboard contents or other user data.
///
/// Integration: call `CrashReporter.install()` once during early startup, for
/// example at the top of `applicationDidFinishLaunching(_:)` before any other
/// component is created. The call is idempotent and cheap; repeating it is safe.
///
/// The signal path deliberately avoids Swift allocation, `String` creation and
/// Foundation APIs. The crash log path and its header are prepared when the
/// handlers are installed, and the handlers only use `open(2)`, `write(2)`,
/// `close(2)`, `signal(2)` and `raise(2)`, all of which are async-signal-safe.
enum CrashReporter {
    /// Directory that receives crash logs:
    /// `~/Library/Application Support/Cippenheimer/crashes`.
    static let crashDirectory: URL = AppPaths.applicationSupport
        .appendingPathComponent("crashes", isDirectory: true)

    /// File name prefix shared by every log produced by this reporter.
    static let logFilePrefix = "crash-"

    /// File extension used for crash logs.
    static let logFileExtension = "log"

    /// Signals that are recorded by the reporter. `SIGKILL` and `SIGSTOP`
    /// cannot be caught and are intentionally absent.
    static let fatalSignals: [Int32] = [SIGABRT, SIGSEGV, SIGILL, SIGFPE, SIGBUS]

    private static let lock = NSLock()
    private static var installed = false

    /// Raw C strings kept alive for the lifetime of the process and read by the
    /// signal handlers. They are allocated before any handler can run.
    private static var signalLogPath: UnsafeMutablePointer<CChar>?
    private static var signalLogHeader: UnsafeMutablePointer<CChar>?
    private static var signalEpochBuffer: UnsafeMutablePointer<CChar>?

    /// `true` once the exception and signal handlers have been installed.
    static var isInstalled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return installed
    }

    // MARK: - Installation

    /// Installs the uncaught exception handler and the fatal signal handlers.
    ///
    /// Safe to call multiple times; only the first call has an effect. The crash
    /// directory is created eagerly so the signal path never has to create it.
    static func install() {
        lock.lock()
        defer { lock.unlock() }
        guard !installed else { return }

        guard ensureCrashDirectory() else {
            NSLog("Cippenheimer: crash logs disabled, cannot create \(crashDirectory.path)")
            return
        }

        prepareSignalReport()

        NSSetUncaughtExceptionHandler { exception in
            CrashReporter.recordException(exception)
        }

        // Referencing the static handler here forces its lazy initialization
        // before a signal can arrive, keeping the signal path free of `swift_once`.
        let handler = signalHandler
        for number in fatalSignals {
            signal(number, handler)
        }

        installed = true
        NSLog("Cippenheimer: crash reporter installed (\(crashDirectory.path))")
    }

    /// Creates the crash directory if needed. Returns `true` when it exists and
    /// is writable by the current process.
    @discardableResult
    static func ensureCrashDirectory() -> Bool {
        if !FileManager.default.fileExists(atPath: crashDirectory.path) {
            do {
                try AppPaths.ensureDirectory(crashDirectory)
            } catch {
                NSLog("Cippenheimer: failed to create crash directory: \(error)")
                return false
            }
        }
        // Tighten permissions on directories and logs created by older versions
        // (0755 directories / 0644 logs) so other local users cannot read them.
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: crashDirectory.path)
        let logs = (try? FileManager.default.contentsOfDirectory(at: crashDirectory, includingPropertiesForKeys: nil)) ?? []
        for log in logs where log.pathExtension == logFileExtension {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: log.path)
        }
        return FileManager.default.isWritableFile(atPath: crashDirectory.path)
    }

    /// Returns crash logs, newest first. Only the app's own directory is read.
    static func crashLogs(limit: Int = 20) -> [URL] {
        guard limit > 0 else { return [] }
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: crashDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        let logs = entries.filter {
            $0.lastPathComponent.hasPrefix(logFilePrefix)
                && $0.pathExtension == logFileExtension
        }
        let sorted = logs.sorted { lhs, rhs in
            let left = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? .distantPast
            let right = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate) ?? .distantPast
            if left != right { return left > right }
            return lhs.lastPathComponent > rhs.lastPathComponent
        }
        return Array(sorted.prefix(limit))
    }

    // MARK: - Exception path

    /// Writes an Objective-C exception report. This path may allocate and use
    /// Foundation because it runs before the process is terminated by the
    /// runtime, not inside a signal handler.
    private static func recordException(_ exception: NSException) {
        guard ensureCrashDirectory() else { return }

        let lines = ["Cippenheimer crash report"]
            + exceptionHeaderLines()
            + [
                "type: uncaught exception",
                "exception: \(exception.name.rawValue)",
                "reason: \(exception.reason ?? "<none>")"
            ]
            + ["", "call stack:"]
            + exception.callStackSymbols

        let body = lines.joined(separator: "\n") + "\n"
        let url = crashDirectory.appendingPathComponent(exceptionLogFileName())
        do {
            try body.write(to: url, atomically: true, encoding: .utf8)
            // Crash reports can contain exception reasons and stack symbols; keep
            // them readable only by the current user.
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            NSLog("Cippenheimer: failed to write crash report: \(error)")
        }
    }

    private static func exceptionHeaderLines() -> [String] {
        [
            "timestamp: \(iso8601Stamp(Date()))",
            "pid: \(ProcessInfo.processInfo.processIdentifier)",
            "process: \(ProcessInfo.processInfo.processName)"
        ]
    }

    private static func exceptionLogFileName() -> String {
        let stamp = sanitizedTimestamp(Date())
        return "\(logFilePrefix)\(stamp)-\(ProcessInfo.processInfo.processIdentifier)-exception.\(logFileExtension)"
    }

    private static func iso8601Stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    /// ISO 8601 timestamps contain colons, which Finder displays as slashes.
    /// Replacing them keeps the file name portable and sortable.
    private static func sanitizedTimestamp(_ date: Date) -> String {
        iso8601Stamp(date)
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "+", with: "-")
    }

    // MARK: - Signal path

    /// Snapshot of the state a signal handler is allowed to touch.
    ///
    /// The path and header are allocated with `strdup` at installation time so
    /// the handler only dereferences stable pointers.
    private static let signalHandler: @convention(c) (Int32) -> Void = { number in
        CrashReporter.writeSignalReport(number)
        // Restore the default disposition and re-raise so the OS still
        // produces its own crash report and terminates the process.
        signal(number, SIG_DFL)
        raise(number)
    }

    /// Prepares the path and header used by the signal handlers.
    private static func prepareSignalReport() {
        let path = crashDirectory
            .appendingPathComponent(
                "\(logFilePrefix)\(sanitizedTimestamp(Date()))-\(ProcessInfo.processInfo.processIdentifier)-signal.\(logFileExtension)"
            )
            .path
        signalLogPath = strdup(path)

        let header = "Cippenheimer crash report\n"
            + "timestamp: \(iso8601Stamp(Date()))\n"
            + "pid: \(ProcessInfo.processInfo.processIdentifier)\n"
            + "type: fatal signal\n"
        signalLogHeader = strdup(header)

        // Scratch space for the epoch seconds written at crash time.
        signalEpochBuffer = UnsafeMutablePointer<CChar>.allocate(capacity: 24)
        signalEpochBuffer?.initialize(repeating: 0, count: 24)
    }

    /// Signal-safe report writer. No allocation, no `String`, no Foundation.
    private static func writeSignalReport(_ number: Int32) {
        guard let path = signalLogPath else { return }
        let descriptor = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard descriptor >= 0 else { return }

        if let header = signalLogHeader {
            writeCString(descriptor, header)
        }
        writeSignalTimestamp(descriptor)

        switch number {
        case SIGABRT:
            writeCString(descriptor, "signal: SIGABRT (6)\n")
        case SIGSEGV:
            writeCString(descriptor, "signal: SIGSEGV (11)\n")
        case SIGILL:
            writeCString(descriptor, "signal: SIGILL (4)\n")
        case SIGFPE:
            writeCString(descriptor, "signal: SIGFPE (8)\n")
        case SIGBUS:
            writeCString(descriptor, "signal: SIGBUS (10)\n")
        case SIGTRAP:
            writeCString(descriptor, "signal: SIGTRAP (5)\n")
        default:
            writeCString(descriptor, "signal: unknown\n")
        }

        close(descriptor)
    }

    /// Writes the wall-clock crash time as Unix epoch seconds using only
    /// async-signal-safe primitives. The install-time ISO 8601 stamp above stays
    /// readable, while this line pinpoints the actual crash.
    private static func writeSignalTimestamp(_ descriptor: Int32) {
        guard let buffer = signalEpochBuffer else { return }
        var value = Int(time(nil))
        if value < 0 { value = 0 }

        var index = 22
        buffer[index] = 0
        if value == 0 {
            index -= 1
            buffer[index] = 48 // "0"
        } else {
            while value > 0 && index > 0 {
                index -= 1
                buffer[index] = CChar(48 + Int32(value % 10))
                value /= 10
            }
        }

        writeCString(descriptor, "crash-timestamp-epoch: ")
        writeCString(descriptor, buffer + index)
        writeCString(descriptor, "\n")
    }

    /// Writes a NUL-terminated C string byte by byte.
    private static func writeCString(_ descriptor: Int32, _ text: UnsafePointer<CChar>) {
        var offset = 0
        while text[offset] != 0 {
            let written = write(descriptor, text + offset, 1)
            guard written > 0 else { return }
            offset += Int(written)
        }
    }
}
