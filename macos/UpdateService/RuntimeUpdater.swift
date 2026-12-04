import CryptoKit
import Darwin
import Foundation

private struct RuntimeManifest: Codable {
  let version, compose, sha256: String
  let images, rollbackCompatibleFrom: [String]
  let minimumLauncherProtocol: Int
}

private struct RuntimeProgress: Codable {
  let phase, version, message: String
}

// The API can request a check or consent to the already-staged version.
// Only launcher-private files supply Compose configuration and rollback data.
actor RuntimeUpdater {
  let deployment: Deployment
  let docker: LocalDocker
  private let fm = FileManager.default
  private var lastCheck = Date.distantPast
  private var retryAfter: TimeInterval = 86400
  private var staged: RuntimeManifest?
  private let repo = "https://github.com/CharlieKuharski/openmission-deploy"
  private let session: URLSession
  init(_ deployment: Deployment, _ docker: LocalDocker, session: URLSession = .shared) {
    self.session = session
    self.deployment = deployment
    self.docker = docker
  }
  private func path(_ name: String) -> URL { deployment.root.appendingPathComponent(name) }
  private func shared(_ name: String) -> URL { path("data/.mac-update-" + name) }
  private func status(_ phase: String, _ version: String = "", _ message: String = "") throws {
    try JSONEncoder().encode(RuntimeProgress(phase: phase, version: version, message: message))
      .write(to: shared("status"), options: .atomic)
  }
  private func exists(_ url: URL) -> Bool { fm.fileExists(atPath: url.path) }
  private func remove(_ url: URL) throws { if exists(url) { try fm.removeItem(at: url) } }
  private func fetch(_ url: URL) async throws -> Data {
    let (data, response) = try await session.data(from: url)
    guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https" else {
      throw SetupError("Could not download the update metadata.")
    }
    return data
  }
  private func check() async throws {
    struct Latest: Decodable {
      struct Asset: Decodable { let name: String }
      let tag_name: String, assets: [Asset]
    }
    let latest = try JSONDecoder().decode(
      Latest.self,
      from: await fetch(
        URL(
          string: "https://api.github.com/repos/CharlieKuharski/openmission-deploy/releases/latest")!
      ))
    guard
      latest.tag_name.range(of: #"^v[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil,
      let current = await LocalAPI(base: deployment.ui).runtimeVersion()
    else { throw SetupError("Could not verify Studio's version.") }
    let version = String(latest.tag_name.dropFirst())
    if version.compare(current, options: .numeric) != .orderedDescending {
      staged = nil
      try status("current")
      return
    }
    guard latest.assets.contains(where: { $0.name == "mac-runtime.json" }) else {
      staged = nil
      try status("unavailable", version, "This release has no runtime update package.")
      return
    }
    let url = URL(string: repo + "/releases/download/" + latest.tag_name + "/mac-runtime.json")!
    let manifest = try JSONDecoder().decode(RuntimeManifest.self, from: await fetch(url))
    guard manifest.version == version, manifest.rollbackCompatibleFrom.contains(current),
      manifest.minimumLauncherProtocol <= 1
    else {
      staged = nil
      try status("unavailable", version, "This release has no compatible runtime update for the installed version.")
      return
    }
    let digest = SHA256.hash(data: Data(manifest.compose.utf8)).map { String(format: "%02x", $0) }
      .joined()
    let composeImages = manifest.compose.components(separatedBy: "\n").filter {
      $0.hasPrefix("    image: ")
    }.map { String($0.dropFirst(11)) }
    guard digest == manifest.sha256, !manifest.images.isEmpty, composeImages == manifest.images,
      manifest.images.allSatisfy({
        $0.range(of: #"^[a-z0-9./:_-]+@sha256:[a-f0-9]{64}$"#, options: .regularExpression) != nil
      })
    else {
      throw SetupError("Release image verification failed.")
    }
    for (index, image) in manifest.images.enumerated() {
      try status("downloading", version, "Image \(index + 1) of \(manifest.images.count)")
      if (try? await docker.run(["image", "inspect", "--format", "{{.Id}}", image])) == nil {
        _ = try await docker.run(["pull", image], timeout: 3600)
      }
    }
    staged = manifest
    try status("ready", version)
  }
  private var journal: URL { path(".runtime-rollback") }
  private let backupFiles = [".env", "compose.yaml", ".installed-runtime"]
  private func backup() throws {
    let temp = path(".runtime-backup-" + UUID().uuidString)
    try fm.createDirectory(
      at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? remove(temp) }
    for name in backupFiles where exists(path(name)) {
      try fm.copyItem(at: path(name), to: temp.appendingPathComponent(name))
    }
    try fm.moveItem(at: temp, to: journal)
  }
  private func up(_ expected: String) async throws {
    try await deployment.compose(
      docker, ["up", "-d", "--pull", "never", "--wait", "--wait-timeout", "240"]
    ) { _ in }
    guard await LocalAPI(base: deployment.ui).runtimeVersion() == expected else {
      throw SetupError("Studio version verification failed.")
    }
  }
  private func installed() throws -> String {
    let env = try String(contentsOf: path(".env"), encoding: .utf8)
    guard
      let line = env.components(separatedBy: "\n").first(where: {
        $0.hasPrefix("OPENMISSION_VERSION=")
      })
    else { throw SetupError("Missing installed version.") }
    return String(line.dropFirst("OPENMISSION_VERSION=".count))
  }
  private func rollback() async throws {
    for name in backupFiles {
      let old = journal.appendingPathComponent(name)
      if exists(old) {
        try Data(contentsOf: old).write(to: path(name), options: .atomic)
      } else {
        try remove(path(name))
      }
    }
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path(".env").path)
    let version = try installed()
    try await up(version)
    try remove(shared("restart"))
    try status("restored", version, "Update failed · restored " + version)
    try remove(journal)
  }
  private func acquireLock() throws -> Int32 {
    let fd = Darwin.open(path(".setup.lock").path, O_CREAT | O_RDWR, 0o600)
    guard fd >= 0 else { throw SetupError("Could not lock installation.") }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      close(fd)
      throw SetupError("Installation is busy.")
    }
    return fd
  }
  func recover() async throws {
    guard exists(journal) else { return }
    let fd = try acquireLock()
    defer { close(fd) }
    let stacks = try await docker.stacks()
    guard !stacks.contains(where: { $0.name == deployment.name && $0.directory != deployment.root.path }) else {
      throw SetupError("A different workspace owns this Compose project. Recovery stopped.")
    }
    try await rollback()
  }
  private func apply(_ manifest: RuntimeManifest) async throws {
    let fd = try acquireLock()
    defer { close(fd) }
    let current = try installed()
    let stacks = try await docker.stacks()
    guard
      stacks.contains(where: {
        $0.name == deployment.name && $0.directory == deployment.root.path && $0.service == "api"
      }),
      manifest.rollbackCompatibleFrom.contains(current),
      await LocalAPI(base: deployment.ui).runtimeVersion() == current
    else {
      throw SetupError("The installation changed. Check for updates again.")
    }
    try backup()
    do {
      try status("applying", manifest.version)
      try Data(manifest.compose.utf8).write(to: path("compose.yaml"), options: .atomic)
      var env = try String(contentsOf: path(".env"), encoding: .utf8).components(separatedBy: "\n")
      guard let i = env.firstIndex(of: "OPENMISSION_VERSION=" + current) else {
        throw SetupError("Installed version changed.")
      }
      env[i] = "OPENMISSION_VERSION=" + manifest.version
      let temp = journal.appendingPathComponent("next.env")
      guard
        fm.createFile(
          atPath: temp.path, contents: Data(env.joined(separator: "\n").utf8),
          attributes: [.posixPermissions: 0o600]),
        Darwin.rename(temp.path, path(".env").path) == 0
      else { throw SetupError("Could not activate the staged release.") }
      try await up(manifest.version)
      try Data(manifest.version.utf8).write(to: path(".installed-runtime"), options: .atomic)
      try remove(shared("restart"))
      try status("current", manifest.version)
      try remove(journal)
    } catch {
      try await rollback()
      return
    }
    _ = await deployment.removeUnusedReleaseImages(
      docker, candidates: deployment.previousReleaseImages(stacks, before: manifest.version))
  }
  func run() async {
    let heartbeat = shared("heartbeat")
    let pulse = Task {
      while !Task.isCancelled {
        try? Data().write(to: heartbeat, options: .atomic)
        try? await Task.sleep(for: .seconds(5))
      }
    }
    defer { pulse.cancel() }
    do {
      try remove(shared("restart"))
      try status("checking")
    } catch { return }
    while !Task.isCancelled {
      do {
        if exists(shared("restart")) {
          let requested = try String(contentsOf: shared("restart"), encoding: .utf8)
          if let manifest = staged, requested == manifest.version {
            try await apply(manifest)
            staged = nil
          }
          try remove(shared("restart"))
        } else if exists(shared("check")) || Date().timeIntervalSince(lastCheck) >= retryAfter {
          try remove(shared("check"))
          lastCheck = Date()
          try await check()
          retryAfter = 86400
        }
      } catch {
        staged = nil
        retryAfter = 300
        try? status("error", "", error.localizedDescription)
        if exists(journal) {
          try? status("recovery", "", "OpenMission will retry recovery.")
          return
        }  // Recovery must finish before admitting another update.
        try? remove(shared("restart"))
      }
      try? await Task.sleep(for: .seconds(2))
    }
  }
}
