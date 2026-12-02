import AppKit
import AVFoundation
import ImageIO

@_silgen_name("CGSMainConnectionID")
private func CGSMainConnectionID() -> Int32

@_silgen_name("CGSCopyManagedDisplaySpaces")
private func CGSCopyManagedDisplaySpaces(_ connection: Int32) -> Unmanaged<CFArray>?

enum WallpaperAccent {
    private struct ColorBin {
        var count = 0
        var red = 0
        var green = 0
        var blue = 0

        var color: GradientColor {
            let r = UInt32((red + count / 2) / count)
            let g = UInt32((green + count / 2) / count)
            let b = UInt32((blue + count / 2) / count)
            return GradientColor(value: r << 24 | g << 16 | b << 8 | 0xFF)
        }
    }

    static func color(in image: CGImage, menuBarFraction: CGFloat, requireDarkTop: Bool = true) -> GradientColor? {
        guard menuBarFraction > 0, menuBarFraction <= 1 else { return nil }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard rendered else { return nil }

        if requireDarkTop {
            // The bitmap starts with the top row. All three channels must be low for a pixel to count as near black.
            let topSamples = width * max(1, Int((CGFloat(height) * menuBarFraction).rounded()))
            var darkSamples = 0
            for i in stride(from: 0, to: topSamples * 4, by: 4) {
                if pixels[i + 3] == 255 && max(pixels[i], pixels[i + 1], pixels[i + 2]) < 24 {
                    darkSamples += 1
                }
            }
            guard darkSamples * 100 >= topSamples * 95 else { return nil }
        }

        var hues = [ColorBin](repeating: ColorBin(), count: 24)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            guard pixels[i + 3] == 255 else { continue }
            let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
            let high = max(r, g, b)
            let span = high - min(r, g, b)
            guard high >= 80, span * 100 >= high * 15 else { continue }
            let component: Int
            if high == r { component = g - b }
            else if high == g { component = 2 * span + b - r }
            else { component = 4 * span + r - g }
            let degrees = 360 + 60 * Double(component) / Double(span)
            let index = Int((degrees + 7.5) / 15) % hues.count
            hues[index].count += 1
            hues[index].red += r
            hues[index].green += g
            hues[index].blue += b
        }
        guard let dominant = hues.max(by: { $0.count < $1.count }),
              dominant.count >= max(1, width * height / 1_000) else { return nil }
        return dominant.color
    }

    struct Source: Equatable {
        let url: URL
        let screenSize: CGSize
        let menuBarFraction: CGFloat
        let scaling: NSImageScaling
        let clips: Bool
        let fillColor: NSColor
    }

    enum Resolution {
        case file(Source)
        case pending
        case hidden
        case unavailable
    }

    static func fullscreenDisplayUUIDs() -> Set<String> {
        guard let spaces = CGSCopyManagedDisplaySpaces(CGSMainConnectionID())?.takeRetainedValue() as? [[String: Any]] else {
            return []
        }
        var result: Set<String> = []
        for entry in spaces {
            guard let uuid = entry["Display Identifier"] as? String,
                  let currentSpace = entry["Current Space"] as? [String: Any],
                  let type = currentSpace["type"] as? Int,
                  type == 4 else { continue }
            result.insert(uuid.uppercased())
        }
        return result
    }

    private static func displayUUIDString(_ display: CGDirectDisplayID) -> String? {
        CGDisplayCreateUUIDFromDisplayID(display).map {
            CFUUIDCreateString(nil, $0.takeRetainedValue()) as String
        }
    }

    static func isFullscreen(displayID: CGDirectDisplayID, fullscreenUUIDs: Set<String>) -> Bool {
        guard !fullscreenUUIDs.isEmpty else { return false }
        if fullscreenUUIDs.contains("MAIN"), NSScreen.screens.count == 1 { return true }
        guard let uuid = displayUUIDString(displayID) else { return false }
        return fullscreenUUIDs.contains(uuid.uppercased())
    }

    static func sources(in wallpaperDirectory: URL) -> [CGDirectDisplayID: Resolution] {
        let screens = NSScreen.screens
        let fullscreenUUIDs = fullscreenDisplayUUIDs()
        let index = wallpaperDirectory.appendingPathComponent("Store/Index.plist")
        let data = try? Data(contentsOf: index)
        let store = data.flatMap {
            (try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil)) as? [String: Any]
        }
        let movieDirectories = AerialMovies.directories(in: wallpaperDirectory)
        let workspace = NSWorkspace.shared
        var sources: [CGDirectDisplayID: Resolution] = [:]

        for screen in screens {
            guard let display = screen.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID else { continue }
            let url = workspace.desktopImageURL(for: screen)
            let options = workspace.desktopImageOptions(for: screen) ?? [:]
            let height = screen.frame.maxY - screen.visibleFrame.maxY
            guard height > 0, !isFullscreen(displayID: display, fullscreenUUIDs: fullscreenUUIDs) else {
                sources[display] = .hidden
                continue
            }

            let optionsScaling = (options[.imageScaling] as? UInt).flatMap(NSImageScaling.init(rawValue:))
            func source(_ url: URL, video: Bool = false) -> Resolution {
                .file(Source(url: url, screenSize: screen.frame.size, menuBarFraction: height / screen.frame.height,
                             scaling: video ? .scaleProportionallyUpOrDown : (optionsScaling ?? .scaleProportionallyUpOrDown),
                             clips: video || ((options[.allowClipping] as? Bool) ?? options.isEmpty),
                             fillColor: options[.fillColor] as? NSColor ?? .black))
            }

            if let url, url.isFileURL, url.path != "/System/Library/CoreServices/DefaultDesktop.heic" {
                sources[display] = source(url)
                continue
            }

            if let store {
                let choice = wallpaperChoice(in: store, displayUUID: displayUUIDString(display))
                if choice?.provider == "com.apple.wallpaper.choice.aerials" {
                    let explicit = choice?.assetID.flatMap(UUID.init(uuidString:))
                        .flatMap { AerialMovies.selectedMovie(id: $0, in: movieDirectories) }
                    // shortcut: an open movie cannot be assigned to a specific display when several are connected.
                    let movie = explicit ?? (screens.count == 1 ? AerialMovies.uniqueOpenMovie(in: movieDirectories) : nil)
                    sources[display] = movie.map { source($0, video: true) } ?? .pending
                    continue
                }
                if choice != nil {
                    sources[display] = .unavailable
                    continue
                }
            }
            sources[display] = url.map { source($0) } ?? .unavailable
        }
        return sources
    }

    // shortcut: the wallpaper store is private; prefer AppKit's URL for Space-specific still images.
    static func wallpaperChoice(in store: [String: Any], displayUUID: String?) -> (provider: String, assetID: String?)? {
        let displays = store["Displays"] as? [String: Any] ?? [:]
        let perDisplay = displayUUID.flatMap { uuid in
            displays.first { $0.key.caseInsensitiveCompare(uuid) == .orderedSame }?.value
        }
        for record in [perDisplay, store["AllSpacesAndDisplays"], store["SystemDefault"]] {
            guard let record = record as? [String: Any] else { continue }
            let role = (record["Desktop"] as? [String: Any]) ?? (record["Linked"] as? [String: Any])
            guard let content = role?["Content"] as? [String: Any],
                  let choices = content["Choices"] as? [[String: Any]],
                  let choice = choices.first,
                  let provider = choice["Provider"] as? String else { continue }
            let config = (choice["Configuration"] as? Data).flatMap {
                (try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil)) as? [String: Any]
            }
            return (provider, config?["assetID"] as? String)
        }
        return nil
    }

    @MainActor
    static func color(from source: Source) async throws -> GradientColor? {
        try await colors(from: source).accent
    }

    @MainActor
    static func colors(from source: Source) async throws -> (accent: GradientColor?, dominant: GradientColor?) {
        let image: CGImage?
        let scale: CGFloat
        if source.url.pathExtension.lowercased() == "mov" {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source.url))
            generator.maximumSize = CGSize(width: 960, height: 960)
            generator.appliesPreferredTrackTransform = true
            image = try await generator.image(at: .zero).image
            scale = 1
        } else if let file = CGImageSourceCreateWithURL(source.url as CFURL, nil) {
            let index = CGImageSourceGetPrimaryImageIndex(file)
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                           kCGImageSourceCreateThumbnailWithTransform: true,
                           kCGImageSourceThumbnailMaxPixelSize: 960] as CFDictionary
            image = CGImageSourceCreateThumbnailAtIndex(file, index, options)
            let properties = CGImageSourceCopyPropertiesAtIndex(file, index, nil) as? [CFString: Any]
            let longestSide = max(properties?[kCGImagePropertyPixelWidth] as? CGFloat ?? 0,
                                  properties?[kCGImagePropertyPixelHeight] as? CGFloat ?? 0)
            scale = max(1, longestSide / 960)
        } else {
            throw CocoaError(.fileReadUnknown)
        }
        try Task.checkCancellation()
        guard let image else { throw CocoaError(.fileReadCorruptFile) }
        guard let displayed = place(image, from: source, scale: scale) else { return (nil, nil) }
        let accent = color(in: displayed, menuBarFraction: source.menuBarFraction, requireDarkTop: true)
        let dominant = accent ?? color(in: displayed, menuBarFraction: source.menuBarFraction, requireDarkTop: false)
        return (accent, dominant)
    }

    static func place(_ image: CGImage, from source: Source, scale: CGFloat) -> CGImage? {
        guard image.width > 0, image.height > 0,
              source.screenSize.width > 0, source.screenSize.height > 0,
              scale > 0 else { return nil }
        let outputScale = 640 / max(source.screenSize.width, source.screenSize.height)
        let width = max(1, Int((source.screenSize.width * outputScale).rounded()))
        let height = max(1, Int((source.screenSize.height * outputScale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let imageSize = CGSize(width: CGFloat(image.width) * scale * outputScale,
                               height: CGFloat(image.height) * scale * outputScale)
        let size: CGSize
        switch source.scaling {
        case .scaleAxesIndependently:
            size = bounds.size
        case .scaleNone:
            size = imageSize
        default:
            let sx = bounds.width / imageSize.width
            let sy = bounds.height / imageSize.height
            let fit = source.clips ? max(sx, sy) : min(sx, sy)
            let ratio = source.scaling == .scaleProportionallyDown ? min(1, fit) : fit
            size = CGSize(width: imageSize.width * ratio, height: imageSize.height * ratio)
        }
        context.setFillColor(source.fillColor.withAlphaComponent(1).cgColor)
        context.fill(bounds)
        context.draw(image, in: CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                                       width: size.width, height: size.height))
        return context.makeImage()
    }
}
