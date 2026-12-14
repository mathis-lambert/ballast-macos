import ActivityKit
import Foundation
import Testing

@testable import SourceSupport

@Suite struct RepositoryFinderTests {
    @Test func repositoriesAreFoundUpToTwoLevelsDownButNotInToolsFolders() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "finder-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for folder in [
            "hybird-api/.git", "clients/ellie/.git", "clients/ellie/vendor/lib/.git", "deep/a/b/.git",
            "node_modules/pkg/.git", ".hidden/repo/.git", "notes",
        ] {
            try FileManager.default.createDirectory(
                at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        let found = RepositoryFinder.repositories(in: WorkFolder(path: root.path)).map {
            String($0.dropFirst(root.path.count + 1))
        }
        #expect(found == ["clients/ellie", "hybird-api"])
    }

    @Test func aFolderThatIsARepositoryIsTheOnlyOne() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "finder-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appending(path: ".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appending(path: "sub/.git"), withIntermediateDirectories: true)
        #expect(RepositoryFinder.repositories(in: WorkFolder(path: root.path)) == [root.path])
    }
}
