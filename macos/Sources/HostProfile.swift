import Foundation

struct HostProfile {
    let json: String
    let memoryGiB: Int

    init(_ data: Data) throws {
        struct Report: Decodable {
            struct Host: Decodable { let os, status: String; let memoryBytes: UInt64 }
            let version: Int
            let host: Host
        }
        let report = try JSONDecoder().decode(Report.self, from: data)
        guard report.version == 1, report.host.os == "darwin",
              report.host.status == "ready", report.host.memoryBytes > 0,
              data.count <= 256 * 1024 else { throw SetupError("Invalid Mac hardware profile.") }
        json = String(decoding: data, as: UTF8.self)
        memoryGiB = Int(report.host.memoryBytes / (1 << 30))
    }

    static func collect(resources: URL, disk: URL) async throws -> HostProfile {
        try await Task.detached {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [resources.appendingPathComponent("host-profile.sh").path, disk.path]
            process.standardOutput = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw SetupError("Could not collect Mac hardware.") }
            return try HostProfile(data)
        }.value
    }
}
