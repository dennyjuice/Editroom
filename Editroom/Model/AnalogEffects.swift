import Foundation

/// Native counterparts of VHS Productions' A02, A08, A13, C05 and E04.
/// Missing entries leave the picture untouched; older projects need no conversion.
struct AnalogEffects: Codable, Hashable {
    struct Tape: Codable, Hashable {
        var on = true
        var wear = 0.9
        var tracking = 0.35
        /// Faults are held on the original engine's 30 fps clock.
        var hold = 2.0
    }
    struct ColourLag: Codable, Hashable {
        var on = true
        /// Pixels in the original 1600-wide signal, independent of preview quality.
        var pixels = 6.0
    }
    struct Snow: Codable, Hashable {
        var on = true
        var amount = 0.3
    }
    struct ScanLines: Codable, Hashable {
        var on = true
        var scale = 1.0
        var depth = 1.0
    }
    struct Bloom: Codable, Hashable {
        var on = true
        var amount = 1.1
        /// Pixels at a 1920-wide render.
        var radius = 34.0
    }

    var tape: Tape?
    var colourLag: ColourLag?
    var snow: Snow?
    var scanLines: ScanLines?
    var bloom: Bloom?

    var isEmpty: Bool { tape == nil && colourLag == nil && snow == nil && scanLines == nil && bloom == nil }
    var isActive: Bool {
        tape.map { $0.on && $0.wear > 0 } ?? false
        || colourLag.map { $0.on && $0.pixels > 0 } ?? false
        || snow.map { $0.on && $0.amount > 0 } ?? false
        || scanLines.map { $0.on && $0.depth > 0 } ?? false
        || bloom.map { $0.on && $0.amount > 0 } ?? false
    }
    var reset: AnalogEffects {
        AnalogEffects(tape: tape.map { _ in Tape() }, colourLag: colourLag.map { _ in ColourLag() },
                      snow: snow.map { _ in Snow() }, scanLines: scanLines.map { _ in ScanLines() },
                      bloom: bloom.map { _ in Bloom() })
    }
}
