import Foundation

struct ModelPolicy: Decodable {
    struct Tier: Decodable {
        let minGiB: Int
        let thinking, coding: String
    }
    struct Model: Decodable {
        let tag: String
        let downloadGB: Double
    }

    let version: Int
    let unified: [Tier]
    let models: [Model]

    static func load(from directory: URL) throws -> ModelPolicy {
        let data = try Data(contentsOf: directory.appendingPathComponent("model-policy.json"))
        let policy = try JSONDecoder().decode(Self.self, from: data)
        guard policy.version == 1, policy.unified.first?.minGiB == 0 else {
            throw SetupError("The installer model policy is invalid.")
        }
        return policy
    }

    func recommended(memoryGiB: Int) -> ModelPair {
        let tier = unified.last { $0.minGiB <= memoryGiB }
        return ModelPair(thinkingModel: tier?.thinking ?? "", codingModel: tier?.coding ?? "")
    }

    func downloadSize(_ tag: String) -> Double? {
        models.first { $0.tag == tag }?.downloadGB
    }
}
