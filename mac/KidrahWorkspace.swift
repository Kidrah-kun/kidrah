import Foundation

enum KidrahWorkspace {
    static let root: URL = {
        let buildFolder = Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent()
        if buildFolder.lastPathComponent == ".build" {
            return buildFolder.deletingLastPathComponent()
        }
        if let resource = Bundle.main.url(forResource: "WorkspacePath", withExtension: "txt"),
           let path = try? String(contentsOf: resource, encoding: .utf8), path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return buildFolder.deletingLastPathComponent()
    }()

    static var build: URL { root.appending(path: ".build", directoryHint: .isDirectory) }
}
