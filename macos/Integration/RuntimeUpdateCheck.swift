import CryptoKit
import Foundation

// Real Docker, Studio, release images and disk journal; only the release feed is a fixture.
private final class ReleaseFeed: URLProtocol {
  static var files = [String: Data]()
  override class func canInit(with request: URLRequest) -> Bool { files[request.url!.path] != nil }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func startLoading() {
    let url = request.url!
    client!.urlProtocol(
      self,
      didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
      cacheStoragePolicy: .notAllowed)
    client!.urlProtocol(self, didLoad: Self.files[url.path]!)
    client!.urlProtocolDidFinishLoading(self)
  }
  override func stopLoading() {}
}

@main struct RuntimeUpdateCheck {
  static func main() async throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    let docker = LocalDocker.locate()!
    let port = Int(CommandLine.arguments[2])!
    let install = Deployment(
      root: root, resources: root, name: root.lastPathComponent.lowercased(),
      ports: [port, 0, 0, 0])
    let data = root.appendingPathComponent("data")
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [ReleaseFeed.self]
    let updater = RuntimeUpdater(install, docker, session: URLSession(configuration: config))
    let runtime = LocalAPI(base: install.ui)
    func waitFor(_ phase: String) async throws {
      for _ in 0..<1200 {
        if let raw = try? Data(contentsOf: data.appendingPathComponent(".mac-update-status")),
          let state = try JSONSerialization.jsonObject(with: raw) as? [String: String]
        {
          if state["phase"] == phase { return }
          if state["phase"] == "error" { throw SetupError(state["message"]!) }
        }
        try await Task.sleep(for: .milliseconds(250))
      }
      throw SetupError("Timed out waiting for " + phase)
    }
    var worker: Task<Void, Never>?
    defer { worker?.cancel() }
    for (version, previous) in [("0.1.5", "0.1.3"), ("0.1.6", "0.1.5")] {
      let compose = try String(
        contentsOf: root.appendingPathComponent("next.yaml"), encoding: .utf8)
      let images = compose.components(separatedBy: "\n").filter { $0.hasPrefix("    image: ") }.map
      { String($0.dropFirst(11)) }
      let manifest: [String: Any] = [
        "version": version, "compose": compose, "images": images,
        "sha256": SHA256.hash(data: Data(compose.utf8)).map { String(format: "%02x", $0) }.joined(),
        "minimumLauncherProtocol": 1, "rollbackCompatibleFrom": [previous],
      ]
      ReleaseFeed.files["/repos/CharlieKuharski/openmission-deploy/releases/latest"] =
        try JSONSerialization.data(withJSONObject: [
          "tag_name": "v" + version, "assets": [["name": "mac-runtime.json"]],
        ])
      ReleaseFeed.files[
        "/CharlieKuharski/openmission-deploy/releases/download/v" + version + "/mac-runtime.json"] =
        try JSONSerialization.data(withJSONObject: manifest)
      if version == "0.1.5" {
        worker = Task { await updater.run() }
      } else {
        try Data().write(to: data.appendingPathComponent(".mac-update-check"))
      }
      try await waitFor("ready")
      let old = await runtime.runtimeVersion()
      guard old == previous else { throw SetupError("Staging interrupted old Studio.") }
      try Data(version.utf8).write(
        to: data.appendingPathComponent(".mac-update-restart"), options: .atomic)
      try await waitFor(version == "0.1.5" ? "current" : "restored")
      let active = await runtime.runtimeVersion()
      guard active == "0.1.5" else { throw SetupError("Unexpected version after switch.") }
    }
    // Reopen after an interruption between switching the configuration and verifying health.
    let journal = root.appendingPathComponent(".runtime-rollback")
    try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: false)
    for name in [".env", "compose.yaml", ".installed-runtime"] {
      try FileManager.default.copyItem(
        at: root.appendingPathComponent(name), to: journal.appendingPathComponent(name))
    }
    try Data("invalid compose".utf8).write(to: root.appendingPathComponent("compose.yaml"))
    try await updater.recover()
    guard !FileManager.default.fileExists(atPath: journal.path),
      await runtime.runtimeVersion() == "0.1.5"
    else { throw SetupError("Recovery failed.") }
    print(
      "Real Compose switch, failed target verification, rollback and interrupted-update recovery passed."
    )
  }
}
