import Foundation
import Testing
@testable import Cippenheimer

/// Regression tests for the local-data permission hardening.
struct SecurityHardeningTests {
    @Test func ensureDirectoryIsOwnerOnly() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CippenheimerPermissions-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        try AppPaths.ensureDirectory(directory)

        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        #expect(permissions == 0o700)
    }

    @Test func existingDirectoryIsTightened() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CippenheimerPermissions-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)

        try AppPaths.ensureDirectory(directory)

        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue
        #expect(permissions == 0o700)
    }
}