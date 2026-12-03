import Foundation
import Darwin

// Register once for this user's installation. launchd owns the process independently of Studio's window.
enum UpdateServiceRegistration {
    static let label = "com.openmission.runtime-updater"

    static func ensureRunning(for deployment: Deployment) async throws {
        try await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let executable = deployment.root.appendingPathComponent("OpenMissionUpdateService")
            let source = deployment.resources.appendingPathComponent(executable.lastPathComponent)
            if !fm.fileExists(atPath: executable.path) {
                let temporary = deployment.root.appendingPathComponent(".update-service-" + UUID().uuidString)
                defer { try? fm.removeItem(at: temporary) }
                try fm.copyItem(at: source, to: temporary)
                if !fm.fileExists(atPath: executable.path) { try fm.moveItem(at: temporary, to: executable) }
            }
            let directory = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0].appendingPathComponent("LaunchAgents")
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let plist = directory.appendingPathComponent(label + ".plist")
            let job: [String: Any] = [
                "Label": label, "ProgramArguments": [executable.path],
                "RunAtLoad": true, "KeepAlive": true, "ThrottleInterval": 60
            ]
            let contents = try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0)
            if (try? Data(contentsOf: plist)) != contents { try contents.write(to: plist, options: .atomic) }
            let domain = "gui/" + String(getuid())
            let launchctl = LocalDocker(executable: URL(fileURLWithPath: "/bin/launchctl"))
            if (try? await launchctl.run(["print", domain + "/" + label])) == nil {
                _ = try await launchctl.run(["bootstrap", domain, plist.path])
            }
        }.value
    }
}
