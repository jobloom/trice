import AppKit
import Foundation
import Testing
@testable import Trice

// `make test` runs the Mac tests inside a sandboxed app, as Xcode runs them inside Trice: some need
// the app itself, with its menu bar, its key monitor and its sandbox (MenuBarTests,
// TextEditingKeysTests, SandboxTests).
//
// TriceTestHost (Sources/TriceTestHost) is that app. It loads this bundle and calls
// `trice_run_hosted_tests`, which starts Trice; once Trice has finished launching, the tests run in
// it and the host quits with their result. Scripts/test.sh sets XCTestConfigurationFilePath, as Xcode
// does, so Trice doesn't open a library (`LibraryModel.isHostingUnitTests`).

@_cdecl("trice_run_hosted_tests")
func runHostedTests() {
    MainActor.assumeIsolated {
        _ = NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification,
                                                   object: nil, queue: .main) { _ in
            Task { @MainActor in exit(await __swiftPMEntryPoint(passing: hostedTestArguments())) }
        }
        TriceMacApp.main()
    }
}

/// One test at a time, as CI runs them, and only those TRICE_TEST_FILTER names, a regular expression
/// such as "MenuBarTests|SandboxTests", if it is set.
private func hostedTestArguments() -> __CommandLineArguments_v0 {
    var arguments = __CommandLineArguments_v0()
    arguments.parallel = false
    if let filter = ProcessInfo.processInfo.environment["TRICE_TEST_FILTER"], !filter.isEmpty {
        arguments.filter = [filter]
    }
    return arguments
}
