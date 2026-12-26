import Foundation
import XCTest

class RunnerTests: XCTestCase {
  private let files = FileManager.default
  private var base: URL!
  private var store: IncomingShareStore!
  private var inbox: URL { base.appendingPathComponent("Runner/incoming_share", isDirectory: true) }
  private var group: URL { base.appendingPathComponent("group", isDirectory: true) }

  override func setUpWithError() throws {
    base = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    store = try IncomingShareStore(root: group)
  }

  override func tearDownWithError() throws {
    if let base = base { try files.removeItem(at: base) }
  }

  func testImportIsAtomicAndNeverMergesOrReplaysShares() throws {
    let source = base.appendingPathComponent("recording.m4a")
    let data = Data([1, 2, 3, 4])
    try data.write(to: source)
    let batch = try store.begin()
    for _ in 0..<2 {
      try batch.add(file: source, suggestedName: "Голос", type: "public.mpeg-4-audio")
    }
    try files.removeItem(at: source) // The provider's URL is now gone.
    XCTAssertTrue(try store.takePending(into: inbox).isEmpty)
    try batch.publish()
    let other = try store.begin()
    try other.add(png: Data([0x89, 0x50, 0x4e, 0x47]), suggestedName: "Preview.jpeg")
    try other.publish()
    let first = try store.takePending(into: inbox)
    let second = try store.takePending(into: inbox)
    XCTAssertEqual([first.count, second.count].sorted(), [1, 2])
    let audio = first.count == 2 ? first : second
    let image = first.count == 1 ? first.first : second.first
    XCTAssertEqual(Set(audio.compactMap { $0["path"] }).count, 2)
    for item in audio {
      let path = try XCTUnwrap(item["path"])
      XCTAssertTrue(path.hasPrefix(inbox.path + "/"))
      XCTAssertEqual(item["name"], "Голос.m4a")
      XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), data)
    }
    XCTAssertEqual(image?["mime"], "image/png")
    XCTAssertEqual(image?["name"], "Preview.png")
    XCTAssertTrue(try store.takePending(into: inbox).isEmpty)
    XCTAssertTrue(try files.contentsOfDirectory(atPath: group.path).isEmpty)
  }

  func testNoPathsFromFilenamesAndRejectLinksDirectoriesAndEmptyFiles() throws {
    let source = base.appendingPathComponent("source.pdf")
    let link = base.appendingPathComponent("link.pdf")
    let batch = try store.begin()
    try Data().write(to: source)
    XCTAssertThrowsError(try batch.add(file: source, suggestedName: nil, type: "public.data"))
    XCTAssertThrowsError(try batch.add(file: base, suggestedName: nil, type: "public.folder"))
    try Data([8]).write(to: source)
    try files.createSymbolicLink(at: link, withDestinationURL: source)
    XCTAssertThrowsError(try batch.add(file: link, suggestedName: nil, type: "public.data"))
    try batch.add(file: source, suggestedName: "../..\\escape.pdf", type: "com.adobe.pdf")
    try batch.publish()
    let item = try XCTUnwrap(store.takePending(into: inbox).first)
    XCTAssertEqual(item["mime"], "application/pdf")
    let path = URL(fileURLWithPath: try XCTUnwrap(item["path"])).standardizedFileURL
    XCTAssertTrue(path.path.hasPrefix(inbox.standardizedFileURL.path + "/"))
    XCTAssertFalse(path.lastPathComponent.contains("\\"))
    XCTAssertEqual(try Data(contentsOf: source), Data([8]))
  }

  func testTemporaryProviderURLUsesTheMediaTypeAndTheExpectedCacheDepth() throws {
    let source = base.appendingPathComponent("temp.tmp")
    try Data([8]).write(to: source)
    let batch = try store.begin()
    try batch.add(file: source, suggestedName: "Семья.2026", type: "public.png")
    try batch.publish()
    let item = try XCTUnwrap(store.takePending(into: inbox).first)
    XCTAssertEqual(item["mime"], "image/png")
    XCTAssertEqual(item["name"], "Семья.2026.png")
    let path = URL(fileURLWithPath: try XCTUnwrap(item["path"]))
    let slot = path.deletingLastPathComponent()
    let root = slot.deletingLastPathComponent().deletingLastPathComponent()
    XCTAssertEqual(slot.lastPathComponent, "0")
    XCTAssertEqual(root.resolvingSymlinksInPath().path, inbox.resolvingSymlinksInPath().path)
  }

  func testRereadsMetadataWhenProviderReusesURL() throws {
    let source = base.appendingPathComponent("incoming.pdf")
    let batch = try store.begin()
    try Data([1]).write(to: source)
    try batch.add(file: source, suggestedName: nil, type: "com.adobe.pdf")
    try Data([2, 3, 4]).write(to: source)
    try batch.add(file: source, suggestedName: nil, type: "com.adobe.pdf")
    try Data().write(to: source)
    XCTAssertThrowsError(try batch.add(file: source, suggestedName: nil, type: "com.adobe.pdf"))
    try batch.publish()
    let items = try store.takePending(into: inbox)
    let copies = try items.map { item -> Data in
      let path = try XCTUnwrap(item["path"])
      return try Data(contentsOf: URL(fileURLWithPath: path))
    }
    XCTAssertEqual(copies, [Data([1]), Data([2, 3, 4])])
  }

  func testCancellationLimitAndStaleCleanup() throws {
    let batch = try store.begin()
    for _ in 0..<IncomingShareStore.maxItems {
      try batch.add(png: Data([1]), suggestedName: nil)
    }
    XCTAssertThrowsError(try batch.add(png: Data([1]), suggestedName: nil))
    batch.discard()
    for prefix in ["pending", "staging"] {
      let old = group.appendingPathComponent("\(prefix)-1000-\(UUID().uuidString)", isDirectory: true)
      try files.createDirectory(at: old, withIntermediateDirectories: false)
    }
    XCTAssertTrue(try store.takePending(into: inbox).isEmpty)
    XCTAssertTrue(try files.contentsOfDirectory(atPath: group.path).isEmpty)
    XCTAssertThrowsError(try store.begin().publish())
  }
}
