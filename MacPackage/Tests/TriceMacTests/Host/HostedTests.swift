import AppKit
import Foundation
import ObjectiveC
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
    NSSetUncaughtExceptionHandler { exception in HostedTestExceptions.stop(at: exception) }
    MainActor.assumeIsolated {
        _ = NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification,
                                                   object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { HostedTestExceptions.install() }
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

/// AppKit logs an exception that reaches its event loop and carries on. A test that raised one never
/// finishes, so the run would wait for it until Scripts/test.sh gives up. In the test host such an
/// exception ends the run at once instead, saying which it was, and without a crash report.
private final class HostedTestExceptions: NSObject {
    /// Has NSApp report exceptions through `report(_:)` in place of AppKit's own method.
    @MainActor static func install() {
        let selector = #selector(NSApplication.reportException(_:))
        guard let app = NSApp, let original = class_getInstanceMethod(type(of: app), selector),
              let replacement = class_getInstanceMethod(Self.self, #selector(report(_:))) else { return }
        class_replaceMethod(type(of: app), selector, method_getImplementation(replacement),
                            method_getTypeEncoding(original))
    }

    static func stop(at exception: NSException) -> Never {
        let reason = exception.reason.map { ": \($0)" } ?? ""
        FileHandle.standardError.write(Data("TriceTestHost: a test raised \(exception.name.rawValue)\(reason)\n".utf8))
        exit(70)
    }

    /// Runs as NSApplication's `reportException(_:)`, so `self` is NSApp.
    @objc func report(_ exception: NSException) { Self.stop(at: exception) }
}
