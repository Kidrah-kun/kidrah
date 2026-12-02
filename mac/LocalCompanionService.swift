import Foundation

@MainActor
final class LocalCompanionService {
    private var owned: Process?

    func startIfNeeded() {
        guard ProcessInfo.processInfo.environment["KIDRAH_MANAGED"] != "1" else { return }
        let workspace = KidrahWorkspace.root
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = ["/opt/homebrew/bin", "/usr/local/bin", environment["PATH"] ?? "/usr/bin:/bin"].joined(separator: ":")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        task.arguments = ["node", workspace.appending(path: "scripts/start.mjs").path, "--server-only", "--with-model"]
        task.currentDirectoryURL = workspace
        task.environment = environment
        task.standardOutput = FileHandle.nullDevice
        let logURL = FileManager.default.temporaryDirectory.appending(path: "dev.kidrah.service.log")
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        let log = try? FileHandle(forWritingTo: logURL)
        _ = try? log?.seekToEnd()
        task.standardError = log ?? FileHandle.nullDevice
        do {
            try task.run()
            owned = task
        } catch {
            try? log?.write(contentsOf: Data((error.localizedDescription + "\n").utf8))
        }
    }

    func stop() {
        if let owned, owned.isRunning { owned.terminate() }
    }
}
