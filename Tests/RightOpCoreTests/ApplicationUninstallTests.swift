import Foundation
import Testing

@testable import RightOpCore

struct ApplicationUninstallTests {
  private let scanner = ApplicationUninstallScanner()

  @Test
  func bundleIdentifierMatchingUsesBoundaries() {
    let match = scanner.match(
      fileName: "com.example.product.savedState",
      bundleIdentifier: "com.example.product",
      identifiers: ["Product"]
    )

    #expect(match?.confidence == .exact)
  }

  @Test
  func partialBundleIdentifierDoesNotMatch() {
    let match = scanner.match(
      fileName: "com.example.productivity.plist",
      bundleIdentifier: "com.example.product",
      identifiers: ["Product"]
    )

    #expect(match == nil)
  }

  @Test
  func nameSuggestionsRequireBoundaries() {
    let exactName = scanner.match(
      fileName: "My Editor",
      bundleIdentifier: "com.example.editor",
      identifiers: ["My Editor"]
    )
    let unrelated = scanner.match(
      fileName: "My Editorial Archive",
      bundleIdentifier: "com.example.editor",
      identifiers: ["My Editor"]
    )

    #expect(exactName?.confidence == .likely)
    #expect(unrelated == nil)
  }

  @Test
  func unsafeBundleIdentifiersAreRejected() {
    #expect(ApplicationUninstallScanner.isSafeBundleIdentifier("com.example.editor"))
    #expect(ApplicationUninstallScanner.isSafeBundleIdentifier("com.example.my-app"))
    #expect(!ApplicationUninstallScanner.isSafeBundleIdentifier("../../Documents"))
    #expect(!ApplicationUninstallScanner.isSafeBundleIdentifier("com.example/escape"))
    #expect(!ApplicationUninstallScanner.isSafeBundleIdentifier("com..example"))
  }

  @Test
  func nestedCleanupPathsCollapseToTheirParent() {
    let urls = [
      URL(fileURLWithPath: "/tmp/RightOp/App"),
      URL(fileURLWithPath: "/tmp/RightOp/App/Contents/file"),
      URL(fileURLWithPath: "/tmp/RightOp/Other"),
    ]

    #expect(
      ApplicationUninstallScanner.collapsedURLs(urls).map(\.path).sorted() == [
        "/tmp/RightOp/App",
        "/tmp/RightOp/Other",
      ])
  }

  @Test
  func fileHandoffIsRepeatableAndDoesNotNeedAPendingRequest() throws {
    let app = URL(fileURLWithPath: "/Applications/测试 # 50%.app", isDirectory: true)
    let first = try ApplicationUninstallRequest(applicationURL: app)
    let second = try ApplicationUninstallRequest(applicationURL: app)
    #expect(first.applicationURL == app)
    #expect(second.applicationURL == app)
    #expect(first.id != second.id)
  }

  @Test
  func rejectsInvalidHandoffs() {
    for value in [
      "rightop://uninstall/\(UUID().uuidString)", "https://example.com/Example.app",
      "file://remote/Applications/Example.app", "file:///Applications/Example.app?remove=true",
      "file:///Applications/Example.app#remove", "file:///Applications/Document.txt",
    ] {
      #expect(throws: ApplicationScanError.self) {
        try ApplicationUninstallRequest(applicationURL: URL(string: value)!)
      }
    }
  }

  @Test
  func uninstallMenuIsFinderOnlyAndDoesNotRequireFileSystemAccess() {
    typealias Policy = ApplicationUninstallMenuPolicy
    let finder = "com.apple.finder"
    let panel = "com.apple.appkit.xpc.openAndSavePanelService"
    #expect(Policy.isFinder(callerIsFinder: true, frontmost: panel))
    #expect(Policy.isFinder(callerIsFinder: nil, frontmost: finder))
    #expect(!Policy.isFinder(callerIsFinder: false, frontmost: finder))
    #expect(!Policy.isFinder(callerIsFinder: nil, frontmost: panel))
    #expect(!Policy.isFinder(callerIsFinder: nil, frontmost: nil))
    let app = URL(fileURLWithPath: "/Applications/Does Not Exist.app", isDirectory: true)
    #expect(Policy.shouldOffer(for: [app], inFinder: true))
    #expect(!Policy.shouldOffer(for: [app], inFinder: false))
    #expect(!Policy.shouldOffer(for: [], inFinder: true))
    #expect(!Policy.shouldOffer(for: [app, app], inFinder: true))
    #expect(!Policy.shouldOffer(for: [app.deletingPathExtension()], inFinder: true))
  }

  @Test
  func scanRejectsNonAppsAndSymbolicLinks() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("Empty.app")
    let file = root.appendingPathComponent("Document.app")
    let link = root.appendingPathComponent("Link.app")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data().write(to: file)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: directory)
    for url in [file, link, directory] {
      await #expect(throws: ApplicationScanError.self) {
        try await scanner.scan(applicationAt: url, userLibrary: nil, systemLibrary: root)
      }
    }
  }

  @Test
  @MainActor
  func reviewUsesOnlyGrantedRootsAndTrashesTheAppFirst() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let app = root.appendingPathComponent("Sample #50%.app", isDirectory: true)
    let contents = app.appendingPathComponent("Contents", isDirectory: true)
    let library = root.appendingPathComponent("UserLibrary", isDirectory: true)
    let system = root.appendingPathComponent("SystemLibrary", isDirectory: true)
    let caches = library.appendingPathComponent("Caches", isDirectory: true)
    let cache = caches.appendingPathComponent("dev.rightop.sample")
    let beta = caches.appendingPathComponent("dev.rightop.sample.beta")
    try fm.createDirectory(at: contents, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: caches, withIntermediateDirectories: true)
    try Data().write(to: cache)
    try Data().write(to: beta)
    let metadata = ["CFBundleIdentifier": "dev.rightop.sample", "CFBundlePackageType": "APPL"]
    try PropertyListSerialization.data(fromPropertyList: metadata, format: .xml, options: 0)
      .write(to: contents.appendingPathComponent("Info.plist"))

    let limited = try await scanner.scan(
      applicationAt: app, userLibrary: nil, systemLibrary: system)
    #expect(limited.items.map(\.url) == [app])
    let scan = try await scanner.scan(
      applicationAt: app, userLibrary: library, systemLibrary: system)
    #expect(scan.items.filter(\.isSelected).map(\.url) == [app, cache])
    let suggestions = scan.items.filter { !$0.isSelected }
    #expect(
      suggestions.map { $0.url.resolvingSymlinksInPath() } == [beta.resolvingSymlinksInPath()])
    let reviewed = try #require(scan.items.first)
    #expect(reviewed.isApplication)
    #expect(reviewed.stillMatches(app))
    #expect(!reviewed.stillMatches(cache))

    var attempts: [URL] = []
    let failed = await ApplicationDeletionReport.execute(scan.items.reversed()) { url in
      attempts.append(url)
      throw CocoaError(.fileWriteNoPermission)
    }
    #expect(attempts == [app])
    #expect(failed.failures.map(\.url) == [app])
    #expect(failed.removed.isEmpty)

    let success = await ApplicationDeletionReport.execute(scan.items.reversed()) { _ in }
    #expect(success.removed == [app, cache])
    #expect(success.failures.isEmpty)

    try fm.moveItem(at: app, to: root.appendingPathComponent("Moved.app"))
    try fm.createDirectory(at: app, withIntermediateDirectories: true)
    let changed = await ApplicationDeletionReport.execute(scan.items) { _ in
      Issue.record("A replacement app must not be trashed")
    }
    #expect(changed.failures.map(\.url) == [app])
    #expect(changed.removed.isEmpty)
  }

  @Test
  func existingPreferencesEnableNewUninstallActionOnce() {
    let suiteName = "RightOpCoreTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    defaults.set([RightOpAction.copyFileName.rawValue], forKey: PreferenceKey.enabledActions)

    let migrated = PreferencesSnapshot(defaults: defaults)
    #expect(migrated.isEnabled(.uninstallApplication))

    defaults.set(
      [RightOpAction.copyFileName.rawValue],
      forKey: PreferenceKey.enabledActions
    )
    let afterUserDisablesIt = PreferencesSnapshot(defaults: defaults)
    #expect(!afterUserDisablesIt.isEnabled(.uninstallApplication))
  }

}
