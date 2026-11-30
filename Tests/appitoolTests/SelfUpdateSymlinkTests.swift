import Foundation
import Testing
@testable import appitool

@Suite("SelfUpdateCommand symlink management")
struct SelfUpdateSymlinkTests {
    @Test("ensureSymlink: creates, updates appitool symlinks, preserves foreign symlinks and regular files/dirs, and skips same name")
    func ensureSymlink() throws {
        let dir = try TestFiles.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fm = FileManager.default
        let executable = dir.appendingPathComponent("appitool")
        try Data("#!/bin/sh\n".utf8).write(to: executable)
        let symlinkURL = dir.appendingPathComponent("aptl", isDirectory: false)

        // 1. Creates symlink when missing
        let created = try SelfUpdateCommand.ensureSymlink(for: executable)
        #expect(created == .created(symlinkURL))
        #expect(try fm.destinationOfSymbolicLink(atPath: symlinkURL.path) == "appitool")

        // 2. Leaves matching symlink unchanged
        let unchanged = try SelfUpdateCommand.ensureSymlink(for: executable)
        #expect(unchanged == .unchanged(symlinkURL))

        // 3. Updates symlink pointing to an old/absolute appitool path
        try fm.removeItem(at: symlinkURL)
        try fm.createSymbolicLink(atPath: symlinkURL.path, withDestinationPath: "/old/path/appitool")
        let updatedOldPath = try SelfUpdateCommand.ensureSymlink(for: executable)
        #expect(updatedOldPath == .updated(symlinkURL, previousDestination: "/old/path/appitool"))
        #expect(try fm.destinationOfSymbolicLink(atPath: symlinkURL.path) == "appitool")

        // 4. Updates dangling symlink pointing to a missing appitool path
        try fm.removeItem(at: symlinkURL)
        try fm.createSymbolicLink(atPath: symlinkURL.path, withDestinationPath: "/nonexistent/bin/appitool")
        let updatedDanglingAppitool = try SelfUpdateCommand.ensureSymlink(for: executable)
        #expect(updatedDanglingAppitool == .updated(symlinkURL, previousDestination: "/nonexistent/bin/appitool"))
        #expect(try fm.destinationOfSymbolicLink(atPath: symlinkURL.path) == "appitool")

        // 5. Skips foreign symlink pointing to another tool
        try fm.removeItem(at: symlinkURL)
        try fm.createSymbolicLink(atPath: symlinkURL.path, withDestinationPath: "/usr/local/bin/other-tool")
        let skippedForeign = try SelfUpdateCommand.ensureSymlink(for: executable)
        #expect(skippedForeign == .skippedForeignSymlink(symlinkURL, destination: "/usr/local/bin/other-tool"))
        #expect(try fm.destinationOfSymbolicLink(atPath: symlinkURL.path) == "/usr/local/bin/other-tool")

        // 6. Skips dangling symlink pointing to another tool
        try fm.removeItem(at: symlinkURL)
        try fm.createSymbolicLink(atPath: symlinkURL.path, withDestinationPath: "missing-other")
        let skippedDanglingForeign = try SelfUpdateCommand.ensureSymlink(for: executable)
        #expect(skippedDanglingForeign == .skippedForeignSymlink(symlinkURL, destination: "missing-other"))
        #expect(try fm.destinationOfSymbolicLink(atPath: symlinkURL.path) == "missing-other")

        // 7. Skips regular file without overwriting
        try fm.removeItem(at: symlinkURL)
        let customData = Data("do not overwrite".utf8)
        try customData.write(to: symlinkURL)
        let skippedFile = try SelfUpdateCommand.ensureSymlink(for: executable)
        #expect(skippedFile == .skippedNonSymlink(symlinkURL))
        #expect(try Data(contentsOf: symlinkURL) == customData)

        // 8. Skips directory without overwriting
        try fm.removeItem(at: symlinkURL)
        try fm.createDirectory(at: symlinkURL, withIntermediateDirectories: true)
        let skippedDir = try SelfUpdateCommand.ensureSymlink(for: executable)
        #expect(skippedDir == .skippedNonSymlink(symlinkURL))
        var isDir: ObjCBool = false
        #expect(fm.fileExists(atPath: symlinkURL.path, isDirectory: &isDir) && isDir.boolValue)

        // 9. Skips when executable itself is named like the alias
        let aliasExecutable = dir.appendingPathComponent("aptl")
        let sameName = try SelfUpdateCommand.ensureSymlink(for: aliasExecutable)
        #expect(sameName == .skippedSameName)
    }
}
