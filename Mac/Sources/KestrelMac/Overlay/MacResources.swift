import AppKit
import CoreText
import SwiftUI

/// Palette matching Kestrel for iPhone (`iOS/App/FlightStyle.swift`).
enum MacFlightPalette {
    static let ink = Color(red: 0.078, green: 0.149, blue: 0.212)
    static let paper = Color(red: 0.969, green: 0.957, blue: 0.918)
    static let detail = Color(red: 0.290, green: 0.345, blue: 0.392)
    /// The logo's blue.
    static let action = Color(red: 0.043, green: 0.345, blue: 0.812)
    /// The meadow, for what is in order.
    static let good = Color(red: 0.255, green: 0.353, blue: 0.129)
    static let skyBase = Color(red: 0.36, green: 0.48, blue: 0.67)
    static let danger = Color(red: 0.78, green: 0.22, blue: 0.19)
}

/// Locates bundled art, fonts, and Metal shaders, falling back to repo paths when run via `swift run`.
enum MacResources {
    private static let repoRoot: URL? = {
        #if DEBUG
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<8 {
            let probe = dir.appendingPathComponent("iOS/App/Art/bird.webp")
            if FileManager.default.fileExists(atPath: probe.path) { return dir }
            dir.deleteLastPathComponent()
        }
        #endif
        return nil
    }()

    static func url(forResource name: String, withExtension ext: String) -> URL? {
        if let bundled = Bundle.main.url(forResource: name, withExtension: ext) {
            return bundled
        }
        let fileName = ext.isEmpty ? name : "\(name).\(ext)"
        if let root = repoRoot {
            let candidates = [
                root.appendingPathComponent("Mac/Resources/\(fileName)"),
                root.appendingPathComponent("iOS/App/Art/\(fileName)"),
                root.appendingPathComponent("iOS/App/Fonts/\(fileName)"),
                root.appendingPathComponent("iOS/App/\(fileName)"),
            ]
            for url in candidates where FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    /// Template menu bar icon derived from the real photographed kestrel silhouette.
    static func menuBarBirdImage() -> NSImage? {
        if let url2x = url(forResource: "MenuBarBird@2x", withExtension: "png"),
           let data2x = try? Data(contentsOf: url2x),
           let rep2x = NSBitmapImageRep(data: data2x) {
            let image = NSImage(size: NSSize(width: 24, height: 18))
            rep2x.size = NSSize(width: 24, height: 18)
            image.addRepresentation(rep2x)
            if let url1x = url(forResource: "MenuBarBird", withExtension: "png"),
               let data1x = try? Data(contentsOf: url1x),
               let rep1x = NSBitmapImageRep(data: data1x) {
                rep1x.size = NSSize(width: 24, height: 18)
                image.addRepresentation(rep1x)
            }
            image.isTemplate = true
            return image
        }
        // Fallback: derive silhouette directly from bird.webp if MenuBarBird PNG is absent.
        return silhouetteFromBirdPhoto()
    }

    private static func silhouetteFromBirdPhoto() -> NSImage? {
        guard let url = url(forResource: "bird", withExtension: "webp"),
              let ns = NSImage(contentsOf: url),
              let cg = ns.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = cg.width, halfH = cg.height / 2
        guard let whole = cg.cropping(to: CGRect(x: 0, y: halfH, width: w, height: halfH)) else { return nil }
        let outW = 48, outH = 36
        let cs = CGColorSpaceCreateDeviceRGB()
        var buf = [UInt8](repeating: 0, count: outW * outH * 4)
        guard let ctx = CGContext(
            data: &buf, width: outW, height: outH, bitsPerComponent: 8,
            bytesPerRow: outW * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        let scale = min(CGFloat(outW - 4) / CGFloat(w), CGFloat(outH - 6) / CGFloat(halfH))
        let dw = CGFloat(w) * scale, dh = CGFloat(halfH) * scale
        ctx.draw(whole, in: CGRect(x: (CGFloat(outW) - dw) / 2, y: (CGFloat(outH) - dh) / 2, width: dw, height: dh))
        for i in stride(from: 0, to: buf.count, by: 4) {
            buf[i] = 0; buf[i + 1] = 0; buf[i + 2] = 0
        }
        guard let out = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: out)
        rep.size = NSSize(width: 24, height: 18)
        let image = NSImage(size: NSSize(width: 24, height: 18))
        image.addRepresentation(rep)
        image.isTemplate = true
        return image
    }
}

/// Registers Kestrel's bundled serif and Inter faces once per process.
enum MacFlightFont {
    private static let registered: Bool = {
        let names = ["KestrelRobotoSerif-Regular", "KestrelInter-Bold", "KestrelInter-SemiBold"]
        let urls = names.compactMap { MacResources.url(forResource: $0, withExtension: "ttf") }
        guard !urls.isEmpty else { return false }
        CTFontManagerRegisterFontURLs(urls as CFArray, .process, true, nil)
        return true
    }()

    static func serif(_ size: CGFloat) -> Font {
        if registered { return .custom("KestrelRobotoSerif-Regular", size: size) }
        return .system(size: size, weight: .regular, design: .serif)
    }

    static func mark(_ size: CGFloat) -> Font {
        if registered { return .custom("KestrelInter-Bold", size: size) }
        return .system(size: size, weight: .bold)
    }

    static func button(_ size: CGFloat) -> Font {
        if registered { return .custom("KestrelInter-SemiBold", size: size) }
        return .system(size: size, weight: .semibold)
    }
}
