import SomkobDriveCore
import Foundation
import Testing

@Test func renderNameAcceptsPlainFolderNames() {
    for name in ["after", "before", "v2.1", "qa_round-2"] { #expect(RenderName.valid(name)) }
}

@Test func renderNameRejectsPathsAndDots() {
    for name in ["", ".", "..", "../etc", "a/b", "/tmp", "x y", "~", "a\nb"] { #expect(!RenderName.valid(name)) }
}

private func scratch() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("osmodive-render-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
    return url
}

private func keepFile(in folder: URL) throws -> String {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let keep = folder.appendingPathComponent("keep").path
    FileManager.default.createFile(atPath: keep, contents: Data())
    return keep
}

@Test func prepareMakesPrivateFolders() throws {
    let base = try scratch().appendingPathComponent("ui")
    let folder = try RenderName.prepare(base: base, name: "after")
    #expect(folder.lastPathComponent == "after")
    #expect(RenderName.ownedFolder(base.path))
    #expect(RenderName.ownedFolder(folder.path))
}

@Test func prepareRefusesLinkedBase() throws {
    let root = try scratch(), base = root.appendingPathComponent("ui")
    let keep = try keepFile(in: root.appendingPathComponent("target"))
    try FileManager.default.createSymbolicLink(at: base, withDestinationURL: root.appendingPathComponent("target"))
    #expect(throws: RenderName.Refused.self) { try RenderName.prepare(base: base, name: "after") }
    #expect(FileManager.default.fileExists(atPath: keep))
}

@Test func prepareRefusesBaseOpenToOthers() throws {
    let base = try scratch().appendingPathComponent("ui")
    #expect(mkdir(base.path, 0o755) == 0)
    #expect(throws: RenderName.Refused.self) { try RenderName.prepare(base: base, name: "after") }
}

@Test func prepareRemovesOnlyALinkedChild() throws {
    let root = try scratch(), base = root.appendingPathComponent("ui")
    let keep = try keepFile(in: root.appendingPathComponent("target"))
    #expect(mkdir(base.path, 0o700) == 0)
    try FileManager.default.createSymbolicLink(at: base.appendingPathComponent("after"), withDestinationURL: root.appendingPathComponent("target"))
    let folder = try RenderName.prepare(base: base, name: "after")
    #expect(RenderName.ownedFolder(folder.path))
    #expect(FileManager.default.fileExists(atPath: keep))
}
