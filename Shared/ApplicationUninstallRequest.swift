import Foundation

struct ApplicationUninstallRequest: Identifiable {
  let id = UUID()
  let applicationURL: URL

  /// Keep the original file-open URL, including any access granted by macOS.
  /// Opening a file can only start a review, never approve a deletion.
  init(applicationURL url: URL) throws {
    guard Self.isLocalAppURL(url),
      url.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL
    else { throw ApplicationScanError.notAnApplication }
    applicationURL = url
  }

  static func isLocalAppURL(_ url: URL) -> Bool {
    url.isFileURL && ["", "localhost"].contains(url.host?.lowercased() ?? "")
      && url.user == nil && url.password == nil && url.port == nil
      && url.query == nil && url.fragment == nil && url.path.hasPrefix("/")
      && url.pathExtension.caseInsensitiveCompare("app") == .orderedSame
  }
}

enum ApplicationUninstallMenuPolicy {
  static func isFinder(callerIsFinder: Bool?, frontmost: String?) -> Bool {
    callerIsFinder ?? (frontmost == "com.apple.finder")
  }

  /// Menu construction must not inspect the file system. Finder Sync can be
  /// asked for menus by open/save panels hosted by other applications, and a
  /// resource-value lookup there can trigger an unrelated privacy prompt.
  static func shouldOffer(
    for selectedURLs: [URL],
    inFinder: Bool
  ) -> Bool {
    inFinder && selectedURLs.count == 1
      && ApplicationUninstallRequest.isLocalAppURL(selectedURLs[0])
  }
}
