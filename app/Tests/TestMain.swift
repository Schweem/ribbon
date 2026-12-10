import Foundation

@main
@MainActor
struct TestMain {
    static func main() throws {
        guard let rootPath = ProcessInfo.processInfo.environment["TBC_ROOT"] else {
            fputs("FAIL: TBC_ROOT environment variable is not set\n", stderr)
            exit(1)
        }
        let repoRoot = URL(fileURLWithPath: rootPath)

        try ConfigTests.run(repoRoot: repoRoot)
        print("[PASS] ConfigTests")

        StateManagerTests.run()
        print("[PASS] StateManagerTests")

        try TelemetryTests.run()
        print("[PASS] TelemetryTests")

        try CatalogAndSystemTests.run()
        print("[PASS] CatalogAndSystemTests")

        Pass5Tests.run()
        print("[PASS] Pass5Tests")

        try IPCTests.run()
        print("[PASS] IPCTests")

        try Pass7Tests.run(repoRoot: repoRoot)
        print("[PASS] Pass7Tests")

        print("All TouchBar Canvas unit checks passed.")
    }
}
