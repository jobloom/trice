import Foundation

// The test host of `make test` (Scripts/test.sh): a sandboxed app that loads the Mac tests from its
// PlugIns folder and hands over to them. They start Trice in this process and run inside it
// (Tests/TriceMacTests/Host/HostedTests.swift).

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("TriceTestHost: \(message)\n".utf8))
    exit(70)
}

let plugIns = Bundle.main.builtInPlugInsURL ?? Bundle.main.bundleURL
let found = try? FileManager.default.contentsOfDirectory(at: plugIns, includingPropertiesForKeys: nil)
guard let tests = found?.first(where: { $0.pathExtension == "xctest" }).flatMap(Bundle.init(url:)),
      let binary = tests.executableURL else {
    fail("no test bundle in \(plugIns.path)")
}
guard let image = dlopen(binary.path, RTLD_NOW) else {
    fail(dlerror().map { String(cString: $0) } ?? "\(binary.path) did not load")
}
guard let entry = dlsym(image, "trice_run_hosted_tests") else {
    fail("\(binary.lastPathComponent) has no trice_run_hosted_tests")
}
unsafeBitCast(entry, to: (@convention(c) () -> Void).self)()
