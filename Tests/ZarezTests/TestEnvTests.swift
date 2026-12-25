import XCTest
@testable import Zarez

/// Kontrola samotného testovacího prostředí: najde projekt, zdrojáky i testovací data na každém Macu.
final class TestEnvTests: XCTestCase {
    func testFindsProjectAndSources() {
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: TestEnv.packageRoot.appendingPathComponent("Package.swift").path))
        XCTAssertTrue(fm.fileExists(atPath: TestEnv.sources.appendingPathComponent("App.swift").path))
        XCTAssertFalse(TestEnv.appVersion.isEmpty)
        XCTAssertNotEqual(TestEnv.appVersion, "0.0.0")
    }

    func testFixturesAreBundled() throws {
        let readme = try TestEnv.fixture("README.md")
        XCTAssertTrue(try String(contentsOf: readme, encoding: .utf8).contains("Testovací data"))
    }

    func testScratchIsEmptyAndRemovedAfterwards() throws {
        let dir = try TestEnv.scratch("env", for: self)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [])
        XCTAssertTrue(dir.path.hasPrefix(FileManager.default.temporaryDirectory.path))
    }
}
