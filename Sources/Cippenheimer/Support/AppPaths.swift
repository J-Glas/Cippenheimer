import Foundation

/// Canonical filesystem locations for the application.
enum AppPaths {
    static let applicationSupport: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Cippenheimer", isDirectory: true)
    }()

    /// Isolated storage used exclusively by the `--e2e-test` runner.
    static let e2eDirectory: URL = applicationSupport.appendingPathComponent("E2E", isDirectory: true)

    static func ensureDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
}
