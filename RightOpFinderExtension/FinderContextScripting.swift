import Foundation

/// Executes the Finder context script through Apple events. Requires the
/// com.apple.security.automation.apple-events entitlement; the first run asks
/// the user to allow controlling Finder (Privacy & Security > Automation).
enum FinderContextScripting {
  enum ScriptError: Error {
    case notPermitted
    case failed(String)
  }

  private static let compiledScript = NSAppleScript(
    source: FinderScriptedContext.appleScriptSource
  )

  /// Synchronous and main-thread only: NSAppleScript is not thread-safe, and
  /// the consent prompt can block until the user responds. Never call this
  /// from menu(for:) — Finder is waiting on that reply and cannot answer the
  /// Apple event, so the two would deadlock until the event times out.
  static func resolve() -> Result<FinderScriptedContext, ScriptError> {
    guard let compiledScript else {
      return .failure(.failed("The Finder context script could not be compiled."))
    }

    var errorInfo: NSDictionary?
    let descriptor = compiledScript.executeAndReturnError(&errorInfo)

    if let errorInfo {
      let errorNumber = errorInfo[NSAppleScript.errorNumber] as? Int
      // errAEEventNotPermitted / errAEEventWouldRequireUserConsent
      if errorNumber == -1743 || errorNumber == -1744 {
        return .failure(.notPermitted)
      }
      let message =
        errorInfo[NSAppleScript.errorMessage] as? String
        ?? "Finder did not answer (error \(errorNumber.map(String.init) ?? "unknown"))."
      return .failure(.failed(message))
    }

    return .success(FinderScriptedContext.parse(descriptor.stringValue ?? ""))
  }
}
