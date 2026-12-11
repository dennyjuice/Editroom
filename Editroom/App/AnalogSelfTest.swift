import AppKit
import AVFoundation
import CoreImage
import Foundation

/// `Editroom --analog-check <outDir>` exercises the analogue effects without the full media test suite.
@MainActor
enum AnalogSelfTest {
    static func runIfRequested() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--analog-check"), args.count > i + 1 {
            let directory = URL(fileURLWithPath: args[i + 1])
            Task { @MainActor in
                let good = await analogCheck(directory)
                exit(good ? 0 : 1)
            }
            return
        }
    }

    /// Focused GPU, project, MCP and export checks, independent of the media-heavy full self-test.
    static func analogCheck(_ directory: URL) async -> Bool {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        await BaseVideo.load()
        var good = true
        func check(_ name: String, _ passes: Bool) { log("ANALOG \(name) \(passes ? "OK" : "FAIL")"); good = good && passes }
        check("Metal kernels", AnalogRenderer.available)
        guard AnalogRenderer.available else { return false }
        let context = TimelineCompositor.context
        let bounds = CGRect(x: 0, y: 0, width: 960, height: 540)
        let gradient = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: 960, y: 540),
            "inputColor0": CIColor(red: 0.02, green: 0.05, blue: 0.12), "inputColor1": CIColor(red: 0.8, green: 0.3, blue: 0.1),
        ])!.outputImage!.cropped(to: bounds)
        let white = CIImage(color: .white).cropped(to: CGRect(x: 440, y: 170, width: 80, height: 200))
        let source = white.composited(over: gradient)
        func pixels(_ image: CIImage) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: Int(bounds.width * bounds.height) * 4)
            context.render(image, toBitmap: &bytes, rowBytes: Int(bounds.width) * 4, bounds: bounds, format: .RGBA8, colorSpace: nil)
            return bytes
        }
        func save(_ name: String, _ image: CIImage) {
            try? context.writePNGRepresentation(of: image, to: directory.appendingPathComponent(name + ".png"), format: .RGBA8, colorSpace: TimelineCompositor.rec709)
        }
        save("original", source)
        let variants: [(String, AnalogEffects)] = [
            ("tape", AnalogEffects(tape: .init())), ("colour-lag", AnalogEffects(colourLag: .init())),
            ("snow", AnalogEffects(snow: .init())), ("scan-lines", AnalogEffects(scanLines: .init())),
            ("bloom", AnalogEffects(bloom: .init())),
        ]
        let original = pixels(source)
        for (name, effect) in variants {
            let image = AnalogRenderer.apply(source, effect, time: 0.25)
            let drawn = pixels(image)
            check(name + " changes picture", drawn != original && image.extent == bounds)
            check(name + " repeatable after seek", drawn == pixels(AnalogRenderer.apply(source, effect, time: 0.25)))
            save(name, image)
        }
        let all = AnalogEffects(tape: .init(), colourLag: .init(), snow: .init(), scanLines: .init(), bloom: .init())
        var off = all
        off.tape?.on = false; off.colourLag?.on = false; off.snow?.on = false; off.scanLines?.on = false; off.bloom?.on = false
        var zero = all
        zero.tape?.wear = 0; zero.colourLag?.pixels = 0; zero.snow?.amount = 0; zero.scanLines?.depth = 0; zero.bloom?.amount = 0
        check("disabled and zero preserve picture", pixels(AnalogRenderer.apply(source, off, time: 1)) == original && pixels(AnalogRenderer.apply(source, zero, time: 1)) == original)
        let tape = variants[0].1
        let t0 = pixels(AnalogRenderer.apply(source, tape, time: 0))
        let t1 = pixels(AnalogRenderer.apply(source, tape, time: 1.0 / 30))
        let t2 = pixels(AnalogRenderer.apply(source, tape, time: 2.0 / 30))
        check("tape hold and new faults", t0 == t1 && t0 != t2)
        check("snow changes with frame", pixels(AnalogRenderer.apply(source, variants[2].1, time: 0)) != pixels(AnalogRenderer.apply(source, variants[2].1, time: 1.0 / 30)))
        let transparent = source.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.5)])
            .cropped(to: CGRect(x: 200, y: 100, width: 560, height: 340))
        let before = pixels(transparent), after = pixels(AnalogRenderer.apply(transparent, all, time: 0.25))
        check("alpha and empty edges", stride(from: 3, to: before.count, by: 4).allSatisfy { before[$0] == after[$0] })

        var project = Project()
        project.width = 960; project.height = 540; project.fps = 24; project.settingsLocked = true
        var clip = Clip(trackID: project.videoTracks[0].id, kind: .solid, start: 0, duration: 0.5)
        clip.analog = all
        project.clips = [clip]
        let saved = try? JSONEncoder().encode(project)
        let reopened = saved.flatMap { try? JSONDecoder().decode(Project.self, from: $0) }
        check("save and reopen", reopened?.clips.first?.analog == all)
        clip.analog = nil
        let oldData = try? JSONEncoder().encode(clip)
        check("older clips", oldData.flatMap { try? JSONDecoder().decode(Clip.self, from: $0) }?.analog == nil)

        let model = EditorModel()
        model.load(project, url: nil)
        let id = project.clips[0].id
        do {
            _ = try await MCPTools.call("set_effects", ["clip_id": id.uuidString, "vhs_tape": ["wear": 0.4, "tracking": 0.6], "bloom": ["amount": 0.8]], model: model, client: nil)
            let edited = model.project.clip(id)?.analog
            check("MCP updates and keeps other settings", edited?.tape?.wear == 0.4 && edited?.tape?.tracking == 0.6 && edited?.tape?.hold == 2 && edited?.bloom?.amount == 0.8 && edited?.snow == all.snow)
            model.undo()
            check("MCP undo", model.project.clip(id)?.analog == all)
            _ = try await MCPTools.call("set_effects", ["clip_id": id.uuidString, "snow": ["remove": true]], model: model, client: nil)
            check("MCP removes one effect", model.project.clip(id)?.analog?.snow == nil && model.project.clip(id)?.analog?.tape == all.tape)
            do {
                _ = try await MCPTools.call("set_effects", ["clip_id": id.uuidString, "bloom": ["radius": Double.nan]], model: model, client: nil)
                check("MCP rejects non-finite numbers", false)
            } catch { check("MCP rejects non-finite numbers", true) }
        } catch { log("ANALOG MCP error \(error)"); good = false }
        model.selection = [id]
        model.resetProperties()
        check("reset keeps effects", model.project.clip(id)?.analog == model.project.clip(id)?.analog?.reset)
        model.removeEffects()
        check("remove all effects", model.project.clip(id)?.analog == nil)

        // Same rendered source through playback's compositor and AVFoundation's export compositor, at two rates.
        let file = directory.appendingPathComponent("original.png")
        let media = MediaStore()
        if let asset = await media.importFile(file) {
            // Import returns metadata before the background image decoder has filled the still cache.
            for _ in 0..<200 {
                if media.still(asset.id) != nil { break }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            check("source image ready", media.still(asset.id) != nil)
            project.assets = [asset]
            project.clips[0].kind = .image
            project.clips[0].assetID = asset.id
            var settings = ExportSettings()
            settings.includeAudio = false
            settings.height = 540
            for fps in [24.0, 60.0] {
                project.fps = fps
                let destination = directory.appendingPathComponent("analog-\(Int(fps)).mp4")
                check("export \(Int(fps)) fps", await export(project, media, settings, to: destination))
                if let built = CompositionBuilder.build(project: project, media: media, renderSize: bounds.size),
                   let image = media.still(asset.id) {
                    let preview = TimelineCompositor.compose(built.scrubInstruction, at: 0.25, output: bounds.size) { _, _ in CIImage(cgImage: image) }
                    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: destination))
                    generator.requestedTimeToleranceBefore = .zero; generator.requestedTimeToleranceAfter = .zero
                    if let frame = try? await generator.image(at: CompositionBuilder.time(0.25)).image {
                        let a = pixels(preview), b = pixels(CIImage(cgImage: frame))
                        let error = zip(a, b).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(a.count)
                        log(String(format: "ANALOG preview/export error %.2f / 255", error))
                        check("preview matches export \(Int(fps)) fps", error < 8)
                    } else { check("read export", false) }
                } else { check("build preview", false) }
            }
        } else { check("import source", false) }
        log("ANALOG \(good ? "ALL OK" : "FAILED")")
        return good
    }

    private static func log(_ text: String) { print(text); fflush(stdout) }

    private static func export(_ project: Project, _ media: MediaStore, _ settings: ExportSettings, to url: URL) async -> Bool {
        let exporter = Exporter()
        exporter.start(project: project, media: media, settings: settings, url: url)
        while exporter.state == .running { try? await Task.sleep(nanoseconds: 50_000_000) }
        if case .done = exporter.state { return true }
        log("ANALOG export failed: \(exporter.state)")
        return false
    }
}
