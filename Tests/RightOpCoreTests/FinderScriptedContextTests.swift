import Foundation
import Testing

@testable import RightOpCore

struct FinderScriptedContextTests {
  @Test
  func testParseReadsSelectionAndTarget() {
    let context = FinderScriptedContext.parse(
      """
      F\t/Users/ada/Cloud/report.xlsx
      D\t/Users/ada/Cloud/archive/
      T\t/Users/ada/Cloud/
      """
    )

    #expect(context.selectedItems.count == 2)
    #expect(context.selectedItems[0].url.path == "/Users/ada/Cloud/report.xlsx")
    #expect(context.selectedItems[0].isDirectory == false)
    #expect(context.selectedItems[1].url.path == "/Users/ada/Cloud/archive")
    #expect(context.selectedItems[1].isDirectory == true)
    #expect(context.targetURL?.path == "/Users/ada/Cloud")
  }

  @Test
  func testParseSplitsOnFirstTabOnly() {
    let context = FinderScriptedContext.parse("F\t/Users/ada/odd\tname.txt\n")

    #expect(context.selectedURLs.map(\.path) == ["/Users/ada/odd\tname.txt"])
  }

  @Test
  func testParseIgnoresMalformedLinesAndUnknownMarkers() {
    let context = FinderScriptedContext.parse(
      """
      no tab here
      X\t/Users/ada/ignored.txt
      T\t
      F\t/Users/ada/kept.txt
      """
    )

    #expect(context.selectedURLs.map(\.path) == ["/Users/ada/kept.txt"])
    #expect(context.targetURL == nil)
  }

  @Test
  func testParseEmptyOutputYieldsEmptyContext() {
    let context = FinderScriptedContext.parse("")

    #expect(context.selectedItems.isEmpty)
    #expect(context.targetURL == nil)
    #expect(context.uniqueDirectories.isEmpty)
    #expect(context.contextDirectory == nil)
  }

  @Test
  func testUniqueDirectoriesUsesFinderClassificationWithoutDuplicates() {
    let context = FinderScriptedContext.parse(
      """
      F\t/Users/ada/Cloud/a.txt
      F\t/Users/ada/Cloud/b.txt
      D\t/Users/ada/Cloud/nested/
      T\t/Users/ada/Cloud/
      """
    )

    #expect(
      context.uniqueDirectories.map(\.path) == [
        "/Users/ada/Cloud",
        "/Users/ada/Cloud/nested",
      ]
    )
  }

  @Test
  func testUniqueDirectoriesFallsBackToTargetWhenNothingSelected() {
    let context = FinderScriptedContext.parse("T\t/Users/ada/Cloud/\n")

    #expect(context.uniqueDirectories.map(\.path) == ["/Users/ada/Cloud"])
  }

  @Test
  func testContextDirectoryPrefersSelectionOverTarget() {
    let fileContext = FinderScriptedContext.parse(
      """
      F\t/Users/ada/Cloud/nested/a.txt
      T\t/Users/ada/Cloud/
      """
    )
    let folderContext = FinderScriptedContext.parse(
      """
      D\t/Users/ada/Cloud/nested/
      T\t/Users/ada/Cloud/
      """
    )
    let targetOnlyContext = FinderScriptedContext.parse("T\t/Users/ada/Cloud/\n")

    #expect(fileContext.contextDirectory?.path == "/Users/ada/Cloud/nested")
    #expect(folderContext.contextDirectory?.path == "/Users/ada/Cloud/nested")
    #expect(targetOnlyContext.contextDirectory?.path == "/Users/ada/Cloud")
  }
}
