import Foundation

/// Finder window context resolved by scripting Finder directly. Used when the
/// Finder Sync APIs report no target or selection, which happens inside File
/// Provider volumes (~/Library/CloudStorage) and virtual locations like
/// Recents, where macOS never routes Finder Sync callbacks.
struct FinderScriptedContext: Equatable {
  struct Item: Equatable {
    let url: URL
    let isDirectory: Bool
  }

  let selectedItems: [Item]
  let targetURL: URL?

  var selectedURLs: [URL] {
    selectedItems.map(\.url)
  }

  /// Containing directories of the selection, in order and without
  /// duplicates; falls back to the window target when nothing is selected.
  /// Mirrors PathFormatting.uniqueDirectories without touching the
  /// filesystem, which the sandbox may forbid in these locations.
  var uniqueDirectories: [URL] {
    guard !selectedItems.isEmpty else {
      return targetURL.map { [$0] } ?? []
    }

    var seen = Set<String>()
    return selectedItems.compactMap { item in
      let directory = item.isDirectory ? item.url : item.url.deletingLastPathComponent()
      return seen.insert(directory.standardizedFileURL.path).inserted ? directory : nil
    }
  }

  /// Directory a folder-scoped action (New File, Open in Terminal) should use.
  var contextDirectory: URL? {
    if let item = selectedItems.first {
      return item.isDirectory ? item.url : item.url.deletingLastPathComponent()
    }
    return targetURL
  }

  /// Asks Finder for the front window's selection and target folder. Each
  /// output line is "<marker><TAB><POSIX path>": D = selected folder,
  /// F = selected non-folder, T = window target. The try blocks keep partial
  /// answers usable (Recents has a selection but no insertion location).
  static let appleScriptSource = """
    tell application "Finder"
      set output to ""
      try
        repeat with anItem in (get selection)
          set itemKind to "F"
          if class of anItem is folder then set itemKind to "D"
          set output to output & itemKind & tab & (POSIX path of (anItem as alias)) & linefeed
        end repeat
      end try
      try
        set output to output & "T" & tab & (POSIX path of (insertion location as alias)) & linefeed
      end try
      return output
    end tell
    """

  static func parse(_ scriptOutput: String) -> FinderScriptedContext {
    var items = [Item]()
    var targetURL: URL?

    for line in scriptOutput.split(separator: "\n") {
      guard let separator = line.firstIndex(of: "\t") else { continue }
      let marker = line[line.startIndex..<separator]
      let path = String(line[line.index(after: separator)...])
      guard !path.isEmpty else { continue }

      switch marker {
      case "D":
        items.append(Item(url: url(for: path, isDirectory: true), isDirectory: true))
      case "F":
        items.append(Item(url: url(for: path, isDirectory: false), isDirectory: false))
      case "T":
        targetURL = url(for: path, isDirectory: true)
      default:
        continue
      }
    }

    return FinderScriptedContext(selectedItems: items, targetURL: targetURL)
  }

  private static func url(for path: String, isDirectory: Bool) -> URL {
    URL(fileURLWithPath: path, isDirectory: isDirectory).standardizedFileURL
  }
}
