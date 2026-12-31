import Foundation

// One full-attention transformer sequence, with separate key and value tensors.
// Quantization tables and runtime workspace vary by format and inference engine.
struct ModelBudget: Equatable {
    let weights: Double
    let cache: Double
    let extra: Double
    var total: Double { weights + cache + extra }

    init?(billions: Double, weightBits: Int, tokens: Int, layers: Int, heads: Int, dimension: Int,
          cacheBits: Int, overheadPercent: Double, workspace: Double) {
        guard (0.001...10_000).contains(billions), (1...32).contains(weightBits),
              (1...16_777_216).contains(tokens), (1...1024).contains(layers),
              (1...1024).contains(heads), (1...4096).contains(dimension),
              [4,8,16,32].contains(cacheBits), (0...100).contains(overheadPercent),
              (0...4096).contains(workspace) else { return nil }
        weights = billions * 1e9 * Double(weightBits) / 8 / RAM.gib
        cache = 2 * Double(layers) * Double(heads) * Double(dimension) * Double(tokens) * Double(cacheBits) / 8 / RAM.gib
        extra = workspace + weights * overheadPercent / 100
    }
}

struct ModelInputs {
    var billions = "70"
    var weightBits = 4
    var tokens = "8192"
    var layers = "80"
    var heads = "8"
    var dimension = "128"
    var cacheBits = 16
    var overhead = "10"
    var workspace = "2"

    var estimate: ModelBudget? {
        func decimal(_ text: String) -> Double? { Double(text.replacingOccurrences(of: ",", with: ".")) }
        guard let b = decimal(billions), let t = Int(tokens), let l = Int(layers),
              let h = Int(heads), let d = Int(dimension), let o = decimal(overhead),
              let w = decimal(workspace) else { return nil }
        return ModelBudget(billions: b, weightBits: weightBits, tokens: t, layers: l,
                           heads: h, dimension: d, cacheBits: cacheBits, overheadPercent: o, workspace: w)
    }
}
