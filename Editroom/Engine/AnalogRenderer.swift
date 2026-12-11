import CoreImage
import Foundation

/// Metal/Core Image port of https://github.com/dmitrykurash/vhs-productions.
/// See VHS-Productions-LICENSE.txt in the app's resources.
enum AnalogRenderer {
    private static let kernels: [String: CIKernel] = {
        do {
            guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib") else {
                throw CocoaError(.fileNoSuchFile)
            }
            let data = try Data(contentsOf: url)
            let names = ["analogSignal", "analogLines", "analogDown", "analogUp", "analogGlow"]
            return try Dictionary(uniqueKeysWithValues: names.map { name in
                (name, try CIKernel(functionName: name, fromMetalLibraryData: data))
            })
        } catch {
            NSLog("Couldn't load the analogue effects: %@", error.localizedDescription)
            return [:]
        }
    }()

    static var available: Bool { kernels.count == 5 }

    static func apply(_ image: CIImage, _ effects: AnalogEffects, time: Double) -> CIImage {
        guard effects.isActive, available else { return image }
        let bounds = image.extent
        guard !bounds.isEmpty, !bounds.isInfinite else { return image }
        // Local coordinates keep the pattern on the picture, including letterboxed sources.
        var out = image.transformed(by: CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
        let rect = out.extent
        let size = CIVector(x: rect.width, y: rect.height)
        let signal = CIVector(x: 1600, y: 1600 * rect.height / rect.width)
        let tape = effects.tape.flatMap { $0.on ? $0 : nil }
        let lag = (effects.colourLag.flatMap { $0.on ? $0.pixels : nil } ?? 0).clamped(to: 0...16)
        let snow = (effects.snow.flatMap { $0.on ? $0.amount : nil } ?? 0).clamped(to: 0...1)
        if tape?.wear ?? 0 > 0 || lag > 0 || snow > 0 {
            // Quantise once in Double: the GPU receives an exact frame even after a seek or a trim.
            let frame = floor(max(0, time) * 30 + 1e-5)
            out = draw("analogSignal", rect, [out.clampedToExtent(), size, signal, frame,
                        (tape?.wear ?? 0).clamped(to: 0...1), (tape?.tracking ?? 0).clamped(to: 0...1),
                        (tape?.hold ?? 2).clamped(to: 1...6).rounded(), lag, snow], input: rect) ?? out
        }
        if let lines = effects.scanLines, lines.on, lines.depth > 0 {
            out = draw("analogLines", rect, [out.clampedToExtent(), size, lines.scale.clamped(to: 1...6), lines.depth.clamped(to: 0...3)], input: rect) ?? out
        }
        if let bloom = effects.bloom, bloom.on, bloom.amount > 0 {
            // The source's seven-level, 13-tap down / 9-tap up pyramid, in linear light.
            let linear = out.applyingFilter("CISRGBToneCurveToLinear")
            var levels: [CIImage] = []
            var from = linear
            for _ in 0..<7 {
                let next = CGRect(x: 0, y: 0, width: max(1, floor(from.extent.width / 2)), height: max(1, floor(from.extent.height / 2)))
                let ratio = CIVector(x: from.extent.width / next.width, y: from.extent.height / next.height)
                guard let down = draw("analogDown", next, [from.clampedToExtent(), ratio], input: from.extent) else { return image }
                levels.append(down)
                from = down
            }
            let amount = bloom.amount.clamped(to: 0...3)
            let centre = log2(max(bloom.radius.clamped(to: 2...120) * rect.width / 1920, 1.5) / 1.5)
            let weights = (0..<7).map { exp(-0.5 * pow((Double($0) - centre) / 1.6, 2)) }
            let sum = weights.reduce(0, +)
            var coarse = levels[6]
            for i in stride(from: 5, through: 0, by: -1) {
                let base = levels[i]
                let ratio = CIVector(x: coarse.extent.width / base.extent.width, y: coarse.extent.height / base.extent.height)
                let coarseWeight = i == 5 ? weights[6] / sum * amount : 1
                guard let up = draw("analogUp", base.extent,
                                    [coarse.clampedToExtent(), base, ratio, weights[i] / sum * amount, coarseWeight], input: rect) else { return image }
                coarse = up
            }
            let ratio = CIVector(x: coarse.extent.width / rect.width, y: coarse.extent.height / rect.height)
            out = draw("analogGlow", rect, [out, linear, coarse.clampedToExtent(), ratio], input: rect) ?? out
        }
        let placed = out.transformed(by: CGAffineTransform(translationX: bounds.minX, y: bounds.minY))
        // A kernel's extent alone doesn't stop its clamped sampler being evaluated outside the picture.
        // Enforce transparent edges, as the compositor does for colour cubes on a letterboxed clip.
        return placed.applyingFilter("CISourceInCompositing", parameters: [
            kCIInputBackgroundImageKey: CIImage(color: .white).cropped(to: bounds),
        ])
    }

    private static func draw(_ name: String, _ rect: CGRect, _ args: [Any], input: CGRect) -> CIImage? {
        kernels[name]?.apply(extent: rect, roiCallback: { _, _ in input }, arguments: args)
    }
}
