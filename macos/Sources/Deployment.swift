import Foundation
import AppKit
import Darwin

struct LocalDocker {
    let executable: URL

    static func locate() -> Self? {
        var candidates: [URL] = []
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.docker.docker") {
            candidates.append(app.appendingPathComponent("Contents/Resources/bin/docker"))
        }
        candidates += ["/Applications/Docker.app/Contents/Resources/bin/docker", NSHomeDirectory() + "/.docker/bin/docker",
                       "/usr/local/bin/docker", "/opt/homebrew/bin/docker"].map(URL.init(fileURLWithPath:))
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }.map(Self.init)
    }

    func run(_ args: [String], at directory: URL? = nil, env: [String: String] = [:], timeout: Double = 20,
             update: (@Sendable (String) -> Void)? = nil) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let process = Process(), pipe = Pipe()
            process.executableURL = executable
            process.arguments = args
            process.currentDirectoryURL = directory
            var vars = ["HOME": NSHomeDirectory(), "PATH": executable.deletingLastPathComponent().path + ":/usr/local/bin:/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin",
                        "LANG": "en_US.UTF-8", "COMPOSE_ANSI": "never"]
            if let directory { vars["PWD"] = directory.path }
            process.environment = vars.merging(env) { _, new in new }
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            try process.run()
            let stop = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
            defer { stop.cancel() }
            var output = Data(), last = Date.distantPast
            while true {
                let chunk = pipe.fileHandleForReading.availableData
                if chunk.isEmpty { break }
                output.append(chunk)
                if output.count > 256_000 { output.removeFirst(output.count - 256_000) }
                if let update, Date().timeIntervalSince(last) >= 0.4,
                   let line = String(decoding: chunk, as: UTF8.self).split(whereSeparator: \.isNewline).last {
                    update(String(line.suffix(180)))
                    last = Date()
                }
            }
            process.waitUntilExit()
            let message = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard process.terminationStatus == 0 else {
                throw SetupError(message.isEmpty ? "Docker did not finish. Check Docker Desktop and retry." : String(message.suffix(1400)))
            }
            return message
        }.value
    }

    func requireLocalEngine() async throws {
        let endpoint = try await run(["context", "inspect", "--format", "{{.Endpoints.docker.Host}}"])
        guard endpoint.hasPrefix("unix://") else { throw SetupError("Select a local Docker context in Docker Desktop.") }
        _ = try await run(["info", "--format", "{{.ServerVersion}}"])
        _ = try await run(["compose", "version", "--short"])
    }

    struct Stack {
        let name, service, state, container, directory, image: String
    }
    func stacks() async throws -> [Stack] {
        let format = #"{{.Label "com.docker.compose.project"}}|{{.Label "com.docker.compose.service"}}|{{.State}}|{{.ID}}|{{.Label "com.docker.compose.project.working_dir"}}|{{.Image}}"#
        let list = try await run(["ps", "-a", "--filter", "label=com.docker.compose.project", "--format", format])
        return list.split(whereSeparator: \.isNewline).compactMap { line in
            let f = line.components(separatedBy: "|")
            guard f.count == 6 else { return nil }
            return Stack(name: f[0], service: f[1], state: f[2], container: f[3], directory: f[4], image: f[5])
        }
    }

    func installations(managedName: String) async throws -> [Stack] {
        let containers = try await stacks()
        let names = Set(containers.filter { item in
            let repository = item.image.split(separator: "@").first?.split(separator: "/").last?.split(separator: ":").first
            return item.name == managedName || item.name == "openmission" || (item.service == "api" && repository == "openmission")
        }.map(\.name))
        return containers.filter { names.contains($0.name) }.sorted { lhs, rhs in
            func rank(_ name: String) -> Int { name == managedName ? 0 : name == "openmission" ? 1 : 2 }
            return (rank(lhs.name), lhs.name) < (rank(rhs.name), rhs.name)
        }
    }

    func verifiedUI(_ stack: Stack) async -> (URL, String)? {
        guard stack.service == "ui", stack.state == "running",
              let ports = try? await run(["port", stack.container]) else { return nil }
        for line in ports.components(separatedBy: .newlines) {
            guard let host = line.components(separatedBy: " -> ").last,
                  let port = Int(host.components(separatedBy: ":").last ?? ""),
                  let url = URL(string: "http://127.0.0.1:\(port)"), let version = await LocalAPI(base: url).runtimeVersion(),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  String(decoding: data, as: UTF8.self).localizedCaseInsensitiveContains("<title>OpenMission") else { continue }
            return (url, version)
        }
        return nil
    }
}

struct Deployment {
    let root, resources: URL
    var name = "openmission-mac"
    var ports = [15173, 18080, 18642, 19119]
    var ui: URL { URL(string: "http://127.0.0.1:\(ports[0])")! }
    var pending: URL { root.appendingPathComponent("model-selection.json") }
    private var fm: FileManager { .default }

    func choice() throws -> ModelPair? {
        guard fm.fileExists(atPath: pending.path) else { return nil }
        return try JSONDecoder().decode(ModelPair.self, from: Data(contentsOf: pending))
    }

    func initialize(_ pair: ModelPair) throws {
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let dotEnv = root.appendingPathComponent(".env")
        if !fm.fileExists(atPath: dotEnv.path) {
            var lines = try String(contentsOf: resources.appendingPathComponent("release.env"), encoding: .utf8)
                .components(separatedBy: .newlines)
            let secretKeys = ["HERMES_API_KEY", "BROWSERLESS_TOKEN", "HERMES_DASHBOARD_BASIC_AUTH_PASSWORD"]
            for i in lines.indices {
                let key = String(lines[i].prefix { $0 != "=" })
                if secretKeys.contains(key) { lines[i] = key + "=" + UUID().uuidString + UUID().uuidString }
                if key == "OPENMISSION_CHAT_MODEL" { lines[i] = key + "=" + pair.thinkingModel }
                if ["OPENMISSION_CODE_GEN_MODEL", "OPENMISSION_OLLAMA_MODEL"].contains(key) { lines[i] = key + "=" + pair.codingModel }
            }
            lines.append("OPENMISSION_HOST_OS=darwin")
            try Data(lines.joined(separator: "\n").utf8).write(to: dotEnv, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dotEnv.path)
        }
        for sub in ["workspace", "data", "searxng"] {
            try fm.createDirectory(at: root.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
        for file in ["compose.yaml", "searxng/settings.yml"] {
            let target = root.appendingPathComponent(file)
            if !fm.fileExists(atPath: target.path) {
                try Data(contentsOf: resources.appendingPathComponent(file)).write(to: target, options: .atomic)
            }
        }
        try JSONEncoder().encode(pair).write(to: pending, options: .atomic)
    }

    func finish() throws { if fm.fileExists(atPath: pending.path) { try fm.removeItem(at: pending) } }

    func compose(_ docker: LocalDocker, _ args: [String], update: (@Sendable (String) -> Void)? = nil) async throws {
        let keys = ["OPENMISSION_UI_PORT", "OPENMISSION_API_PORT", "HERMES_GATEWAY_PORT", "HERMES_DASHBOARD_PORT"]
        var env = Dictionary(uniqueKeysWithValues: zip(keys, ports.map(String.init)))
        env["COMPOSE_PROJECT_NAME"] = name
        env["OPENMISSION_HOST_WORKSPACE_ROOT"] = root.appendingPathComponent("workspace").path
        env["OPENMISSION_DATA_ROOT"] = root.appendingPathComponent("data").path
        _ = try await docker.run(["compose", "-p", name, "--env-file", ".env", "-f", "compose.yaml"] + args,
                                 at: root, env: env, timeout: 3600, update: update)
    }

    func start(_ docker: LocalDocker, profile: HostProfile?, updating: Bool = false, progress: @escaping @Sendable (String) -> Void) async throws -> String? {
        let prepared = root.appendingPathComponent(".runtime-prepared")
        let stacks = try await docker.stacks()
        let active = stacks.contains { $0.name == name && $0.state == "running" }
        if !active || updating { try updateStoppedRelease() }
        if updating {
            progress("Downloading the release images…")
            try await compose(docker, ["pull"], update: progress)
        }
        if !fm.fileExists(atPath: prepared.path) {
            guard !active else {
                throw SetupError("The installation has running services. Stop its workspace writers before preparing storage.")
            }
            progress("Downloading the release images…")
            try await compose(docker, ["pull"], update: progress)
            progress("Preparing project storage…")
            try await compose(docker, ["run", "--rm", "--no-deps", "--user", "0", "api", "/app/openmission-api", "prepare-runtime"])
            try Data().write(to: prepared, options: .atomic)
        }
        progress("Starting OpenMission and waiting for its services…")
        // An active build must keep its containers. For a stopped installation,
        // let Compose reconcile the saved release, including after an interrupted update.
        let flags = active && !updating ? ["--no-recreate"] : []
        try await compose(docker, ["up", "-d"] + flags + ["--wait", "--wait-timeout", "240"], update: progress)
        let expected = try bundledVersion()
        let actual = await LocalAPI(base: ui).runtimeVersion()
        guard actual == expected else { throw SetupError("Expected Studio \(expected), but the API reported \(actual ?? "no version"). Check the installation before opening Studio.") }
        let leftovers = await removeUnusedReleaseImages(docker, candidates: previousReleaseImages(stacks, before: expected))
        let profileWarning = await refreshProfile(docker, profile: profile)
        if leftovers.isEmpty { return profileWarning }
        return ([profileWarning].compactMap { $0 } + ["Studio updated. Docker could not clean up: " + leftovers.joined(separator: ", ")]).joined(separator: " ")

    }

    // Only consider numbered release tags from this installation's original containers.
    func previousReleaseImages(_ stacks: [LocalDocker.Stack], before target: String) -> [String] {
        let repositories = ["api": "openmission", "ui": "openmission-ui", "hermes-gateway": "openmission-hermes"]
        var refs = Set<String>()
        for stack in stacks where stack.name == name && stack.directory == root.path {
            guard let repo = repositories[stack.service] else { continue }
            let parts = stack.image.split(separator: ":")
            guard parts.count == 2, parts[0].split(separator: "/").last == Substring(repo) else { continue }
            let version = String(parts[1])
            guard version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
                  version.compare(target, options: .numeric) == .orderedAscending else { continue }
            refs.insert(stack.image)
        }
        return refs.sorted()
    }

    func removeUnusedReleaseImages(_ docker: LocalDocker, candidates: [String]) async -> [String] {
        var leftovers = [String]()
        for image in candidates {
            do {
                let users = try await docker.run(["ps", "-aq", "--filter", "ancestor=" + image])
                if users.isEmpty { _ = try await docker.run(["image", "rm", image]) }
            } catch { leftovers.append(image) }
        }
        return leftovers
    }

    func bundledVersion() throws -> String {
        let env = try String(contentsOf: resources.appendingPathComponent("release.env"), encoding: .utf8)
        guard let line = env.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("OPENMISSION_VERSION=") }),
              let version = line.split(separator: "=").last, version.first?.isNumber == true else {
            throw SetupError("Missing installer release version.")
        }
        return String(version)
    }

    func updateStoppedRelease() throws {
        let key = "OPENMISSION_VERSION="
        let shipped = try String(contentsOf: resources.appendingPathComponent("release.env"), encoding: .utf8)
        let env = root.appendingPathComponent(".env")
        var lines = try String(contentsOf: env, encoding: .utf8).components(separatedBy: .newlines)
        guard let version = shipped.components(separatedBy: .newlines).first(where: { $0.hasPrefix(key) }),
              version.count > key.count, let index = lines.firstIndex(where: { $0.hasPrefix(key) }) else {
            throw SetupError("The release image version is missing.")
        }
        guard lines[index] != version else { return }
        try Data(contentsOf: resources.appendingPathComponent("compose.yaml"))
            .write(to: root.appendingPathComponent("compose.yaml"), options: .atomic)
        lines[index] = version
        // Stage with restrictive permissions before replacing the file containing secrets.
        let temp = root.appendingPathComponent(".env-" + UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        guard fm.createFile(atPath: temp.path, contents: Data(lines.joined(separator: "\n").utf8),
                            attributes: [.posixPermissions: 0o600]) else { throw SetupError("Could not stage release settings.") }
        guard Darwin.rename(temp.path, env.path) == 0 else { throw SetupError("Could not update the release image version.") }
    }

    func refreshProfile(_ docker: LocalDocker, profile: HostProfile?) async -> String? {
        guard let profile else { return "Hardware collection failed. Any previous profile was kept." }
        let save = #"f=$(mktemp /data/.hardware.XXXXXX); trap 'rm -f "$f"' EXIT; printf '%s' "$1" > "$f"; mv "$f" /data/host-capabilities.json"#
        do {
            try await compose(docker, ["exec", "-T", "api", "sh", "-ec", save, "sh", profile.json])
            return nil
        } catch { return "Could not update the saved hardware profile." }
    }

    func checkAvailablePorts() throws {
        for port in ports {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { throw SetupError("Could not check port \(port).") }
            defer { close(fd) }
            // Accepted connections can linger briefly after Docker releases a listening port.
            var reuse: Int32 = 1
            guard setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout.size(ofValue: reuse))) == 0 else {
                throw SetupError("Could not check port \(port).")
            }
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = UInt16(port).bigEndian
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            let result = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard result == 0, listen(fd, 1) == 0 else { throw SetupError("Port \(port) is already in use. Free it and retry.") }
        }
    }
}
