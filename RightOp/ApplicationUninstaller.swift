import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
private func moveToTrash(_ url: URL) async throws {
  try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
    NSWorkspace.shared.recycle([url]) { movedURLs, error in
      if !movedURLs.isEmpty {
        continuation.resume()
      } else {
        continuation.resume(throwing: error ?? CocoaError(.fileWriteNoPermission))
      }
    }
  }
}

@MainActor
final class ApplicationUninstaller: ObservableObject {
  enum Phase: Equatable {
    case scanning
    case ready
    case deleting
    case finished
    case failed
  }

  @Published private(set) var phase: Phase = .scanning
  @Published private(set) var result: ApplicationScanResult?
  @Published var items: [ApplicationCleanupItem] = []
  @Published private(set) var report: ApplicationDeletionReport?
  @Published private(set) var errorMessage: String?
  @Published var showingConfirmation = false
  @Published private(set) var isTargetRunning = false

  private let request: ApplicationUninstallRequest
  private let scanner = ApplicationUninstallScanner()
  private let authorizedFolders: [URL]
  private var securityScopedURLs: [URL] = []
  private var didStart = false

  init(request: ApplicationUninstallRequest, authorizedFolders: [URL]) {
    self.request = request
    self.authorizedFolders = authorizedFolders
  }

  deinit {
    for url in securityScopedURLs {
      url.stopAccessingSecurityScopedResource()
    }
  }

  var selectedItems: [ApplicationCleanupItem] {
    items.filter(\.isSelected)
  }

  var selectedCount: Int {
    selectedItems.count
  }

  var selectedSize: Int64 {
    selectedItems.reduce(0) { $0 + $1.allocatedSize }
  }

  var reviewCount: Int {
    items.filter { $0.confidence == .likely }.count
  }

  func start() {
    guard !didStart else { return }
    didStart = true
    let userLibrary = beginSecurityScopedAccess()

    Task {
      do {
        let scan = try await scanner.scan(
          applicationAt: request.applicationURL, userLibrary: userLibrary)
        result = scan
        items = scan.items
        refreshRunningState()
        phase = .ready
      } catch {
        errorMessage = error.localizedDescription
        phase = .failed
      }
    }
  }

  func setSelected(_ selected: Bool, for id: ApplicationCleanupItem.ID) {
    guard
      let index = items.firstIndex(where: { $0.id == id }),
      !items[index].isApplication
    else { return }
    items[index].isSelected = selected
  }

  func selectExactMatches() {
    for index in items.indices {
      items[index].isSelected =
        items[index].isApplication || items[index].confidence == .exact
    }
  }

  func selectEverything() {
    for index in items.indices {
      items[index].isSelected = true
    }
  }

  func requestDeletion() {
    refreshRunningState()
    guard !isTargetRunning, !selectedItems.isEmpty else { return }
    showingConfirmation = true
  }

  func deleteSelectedItems() {
    showingConfirmation = false
    refreshRunningState()
    let deletionPlan = selectedItems
    guard phase == .ready, !isTargetRunning,
      let app = deletionPlan.first(where: \.isApplication)
    else {
      return
    }
    phase = .deleting
    errorMessage = nil
    Task {
      var cancelled = false
      let outcome = await ApplicationDeletionReport.execute(deletionPlan) { url in
        do {
          try await moveToTrash(url)
        } catch let error as CocoaError where error.code == .fileWriteNoPermission {
          guard app.url == url else { throw error }
          guard try await self.requestAppAccessAndRetry(app) else {
            cancelled = true
            throw CocoaError(.userCancelled)
          }
        }
      }
      report = cancelled ? nil : outcome
      phase = cancelled ? .ready : .finished
    }
  }

  // A file-open event can grant read-only access. Ask for just the reviewed
  // bundle, only after confirmation and an actual sandbox denial. Never save
  // this grant or allow the panel to substitute another target.
  private func requestAppAccessAndRetry(_ item: ApplicationCleanupItem) async throws -> Bool {
    let panel = NSOpenPanel()
    panel.title = "Allow Move to Trash"
    panel.message =
      "Select “\(item.url.lastPathComponent)” to allow RightOp to move it to the Trash."
    panel.prompt = "Allow Move to Trash"
    panel.directoryURL = item.url.deletingLastPathComponent()
    panel.allowedContentTypes = [.applicationBundle]
    panel.allowsMultipleSelection = false
    panel.resolvesAliases = false
    guard await panel.begin() == .OK, let url = panel.url else { return false }
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    refreshRunningState()
    guard !isTargetRunning else { return false }
    guard item.stillMatches(url) else { throw ApplicationScanError.itemChanged }
    try await moveToTrash(url)
    return true
  }

  func retryFailures() {
    guard phase == .finished, let failures = report?.failures, !failures.isEmpty else { return }
    refreshRunningState()
    if report?.removed.isEmpty == true {
      // The app itself failed. Review the whole selection again before retrying.
      phase = .ready
      return
    }
    guard !isTargetRunning else { return }
    let paths = Set(failures.map { $0.url.standardizedFileURL.path })
    let retryItems = items.compactMap { item -> ApplicationCleanupItem? in
      guard paths.contains(item.url.standardizedFileURL.path) else { return nil }
      var selected = item
      selected.isSelected = true
      return selected
    }
    guard !retryItems.isEmpty else { return }

    let priorRemoved = report?.removed ?? []
    phase = .deleting
    Task {
      let retryReport = await ApplicationDeletionReport.execute(retryItems, recycle: moveToTrash)
      let removedByPath = Dictionary(
        (priorRemoved + retryReport.removed).map { ($0.standardizedFileURL.path, $0) },
        uniquingKeysWith: { first, _ in first }
      )
      report = ApplicationDeletionReport(
        removed: Array(removedByPath.values),
        failures: retryReport.failures
      )
      phase = .finished
    }
  }

  func quitTargetApplication() {
    guard let bundleIdentifier = result?.application.bundleIdentifier else { return }
    for application in NSRunningApplication.runningApplications(
      withBundleIdentifier: bundleIdentifier
    ) {
      application.terminate()
    }

    Task {
      try? await Task.sleep(nanoseconds: 900_000_000)
      refreshRunningState()
    }
  }

  func reveal(_ url: URL) {
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }

  private func refreshRunningState() {
    guard let bundleIdentifier = result?.application.bundleIdentifier else {
      isTargetRunning = false
      return
    }
    isTargetRunning = !NSRunningApplication.runningApplications(
      withBundleIdentifier: bundleIdentifier
    ).isEmpty
  }

  private func beginSecurityScopedAccess() -> URL? {
    let app = request.applicationURL
    if app.startAccessingSecurityScopedResource() {
      securityScopedURLs.append(app)
    }

    // In the sandbox, homeDirectoryForCurrentUser points inside RightOp's
    // own container. Only scan the user's Library under an existing grant.
    guard let home = FileManager.default.homeDirectory(forUser: NSUserName()) else { return nil }
    let library = home.appendingPathComponent("Library", isDirectory: true)
    var authorizedLibrary: URL?
    for folder in authorizedFolders {
      let path = folder.standardizedFileURL.path
      let coversLibrary = path == library.path || path == home.path
      guard coversLibrary || app.path.hasPrefix(path + "/") else { continue }
      if folder.startAccessingSecurityScopedResource() {
        securityScopedURLs.append(folder)
        if coversLibrary { authorizedLibrary = library }
      }
    }
    return authorizedLibrary
  }
}
