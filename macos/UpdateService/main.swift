import Foundation

@main
struct OpenMissionUpdateService {
    static func main() async throws {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let root = support.appendingPathComponent("OpenMission")
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent(".env").path),
              let docker = LocalDocker.locate() else { return }
        try await docker.requireLocalEngine()
        let updater = RuntimeUpdater(Deployment(root: root, resources: root), docker)
        try await updater.recover()
        await updater.run()
    }
}
