import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import hide_a_hole

final class HideAHoleTests: XCTestCase {
    // MARK: - Configuration

    func testWallpaperAccentIsOptInAndPreservesCursorSettings() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = Configuration(url: directory.appendingPathComponent("config.json"))
        defer { try? FileManager.default.removeItem(at: directory) }

        XCTAssertFalse(try config.load().wallpaperAccentEnabled)
        try config.setCursorColor(try GradientColor("#FF000080"))
        try config.setCursorRadius(70)
        try config.setWallpaperAccentEnabled(true)
        let settings = try config.load()
        XCTAssertTrue(settings.wallpaperAccentEnabled)
        XCTAssertEqual(settings.cursorRadius, 70)
        XCTAssertEqual(settings.cursorColor.hex, "#FF000080")
        try config.setWallpaperAccentEnabled(false)
        XCTAssertFalse(try config.load().wallpaperAccentEnabled)
    }

    func testBackdropCanBeDisabledAndEnabledWithoutChangingOtherSettings() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = Configuration(url: directory.appendingPathComponent("config.json"))
        defer { try? FileManager.default.removeItem(at: directory) }

        XCTAssertTrue(try config.load().backdropEnabled)
        try config.setCursorRadius(70)
        try config.setWallpaperAccentEnabled(true)
        try config.setBackdropEnabled(false)
        let settings = try config.load()
        XCTAssertFalse(settings.backdropEnabled)
        XCTAssertEqual(settings.cursorRadius, 70)
        XCTAssertTrue(settings.wallpaperAccentEnabled)
        try config.setBackdropEnabled(true)
        XCTAssertTrue(try config.load().backdropEnabled)
        let invalid = Data("{\"backdropEnabled\":1}".utf8)
        try invalid.write(to: config.url)
        XCTAssertThrowsError(try config.load())
        XCTAssertThrowsError(try config.setBackdropEnabled(false))
        XCTAssertEqual(try Data(contentsOf: config.url), invalid)
    }

    func testColorsAndLegacySettings() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = directory.appendingPathComponent("config.json")
        let config = Configuration(url: url)
        defer { try? FileManager.default.removeItem(at: directory) }

        XCTAssertEqual(try config.load().cursorColor, .transparent)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{\"holeEnabled\":false,\"other\":42}".utf8).write(to: url)
        XCTAssertEqual(try config.load().cursorColor, .black)
        try config.setCursorColor(try GradientColor("#ff000080"))
        XCTAssertEqual(try config.load().cursorColor.hex, "#FF000080")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        XCTAssertEqual(object["other"] as? Int, 42)
        XCTAssertNil(object["holeEnabled"])
        XCTAssertThrowsError(try GradientColor("#123456"))
        XCTAssertThrowsError(try GradientColor("#FF0000GG"))
        let invalid = Data("{\"cursorColor\":1}".utf8)
        try invalid.write(to: url)
        XCTAssertThrowsError(try config.setCursorColor(.black))
        XCTAssertEqual(try Data(contentsOf: url), invalid)
        try Data("{".utf8).write(to: url)
        XCTAssertThrowsError(try config.load())
    }

    func testRadius() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = directory.appendingPathComponent("config.json")
        let config = Configuration(url: url)
        defer { try? FileManager.default.removeItem(at: directory) }
        XCTAssertEqual(try config.load().cursorRadius, 100)
        try config.setCursorColor(try GradientColor("#FF000080"))
        try config.setCursorRadius(37.5)
        XCTAssertEqual(try config.load().cursorRadius, 37.5)
        XCTAssertEqual(try config.load().cursorColor.hex, "#FF000080")
        XCTAssertThrowsError(try config.setCursorRadius(0))
        XCTAssertThrowsError(try config.setCursorRadius(.infinity))
        XCTAssertEqual(try config.load().cursorRadius, 37.5)
        try Data("{\"cursorRadius\":true}".utf8).write(to: url)
        XCTAssertThrowsError(try config.load())
    }

    // MARK: - Menu Bar

    func testBackdropOnlyAppearsForDarkMenuBarAppearance() {
        XCTAssertTrue(shouldShowBackdrop(for: NSAppearance(named: .darkAqua), enabled: true))
        XCTAssertFalse(shouldShowBackdrop(for: NSAppearance(named: .darkAqua), enabled: false))
        XCTAssertFalse(shouldShowBackdrop(for: NSAppearance(named: .aqua), enabled: true))
        XCTAssertFalse(shouldShowBackdrop(for: nil, enabled: true))
    }

    func testCollapsedFramePreservesCenterAndHeight() {
        let frame = CGRect(x: -1512, y: 949, width: 1512, height: 33)
        let collapsed = collapsedFrame(frame)
        XCTAssertEqual(collapsed.midX, frame.midX)
        XCTAssertEqual(collapsed.width, 1)
        XCTAssertEqual(collapsed.minY, frame.minY)
        XCTAssertEqual(collapsed.height, frame.height)
    }

    func testAppearanceObserverNotifiesOnChange() {
        let view = AppearanceObserverView(frame: .zero)
        var changes = 0
        view.onChange = { changes += 1 }
        view.viewDidChangeEffectiveAppearance()
        XCTAssertEqual(changes, 1)
    }

    func testMenuBarPlusUsesMagnifiedAccentColoredBackingPixels() throws {
        let color = try GradientColor("#C39E48FF")
        for scale in [1, 2] {
            let image = try XCTUnwrap(MenuBarPlus.image(color: color.nsColor, scale: CGFloat(scale)))
            XCTAssertEqual(image.size, NSSize(width: 9 / CGFloat(scale), height: 9 / CGFloat(scale)))
            XCTAssertFalse(image.isTemplate)
            let representation = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
            let bitmap = try XCTUnwrap(representation.cgImage)
            XCTAssertEqual(bitmap.width, 9)
            XCTAssertEqual(bitmap.height, 9)
            let pixels = try XCTUnwrap(bitmap.dataProvider?.data) as Data
            for y in 0..<9 {
                for x in 0..<9 {
                    let offset = y * bitmap.bytesPerRow + x * 4
                    let expected: [UInt8] = (3..<6).contains(x) || (3..<6).contains(y) ? [195, 158, 72, 255] : [0, 0, 0, 0]
                    XCTAssertEqual(Array(pixels[offset..<(offset + 4)]), expected)
                }
            }
        }
    }

    func testTopEdgeIsIncludedWithoutExpandingOtherEdges() {
        let frame = CGRect(x: 10, y: 949, width: 100, height: 33)
        XCTAssertTrue(containsCursor(CGPoint(x: 20, y: 982), in: frame))
        XCTAssertTrue(containsCursor(CGPoint(x: 20, y: 981.5), in: frame))
        XCTAssertFalse(containsCursor(CGPoint(x: 20, y: 982.5), in: frame))
        XCTAssertFalse(containsCursor(CGPoint(x: 110, y: 982), in: frame))
        XCTAssertFalse(containsCursor(CGPoint(x: 20, y: 949), in: CGRect(x: 10, y: 949, width: 100, height: 0)))
    }

    func testGradientEndsAtOpaqueBlackWithoutAClipEdge() throws {
        let width = 120
        let height = 120
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(NSColor.black.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            drawCursorGradient(in: context, center: CGPoint(x: 60.25, y: 60.25), radius: 30, color: .transparent)
        }
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let i = y * bytesPerRow + x * 4
            return Array(pixels[i..<(i + 4)])
        }
        XCTAssertLessThan(pixel(60, 60)[3], 20)
        for x in 92...110 { XCTAssertEqual(pixel(x, 60), [0, 0, 0, 255]) }
        for y in 92...110 { XCTAssertEqual(pixel(60, y), [0, 0, 0, 255]) }
    }

    // MARK: - Wallpaper

    func testAccentUsesTheWholeWallpaperWhenTheTopIsDark() throws {
        let black: [UInt8] = [4, 2, 1, 255]
        let gold: [UInt8] = [195, 158, 72, 255]
        let green: [UInt8] = [23, 191, 68, 255]
        let rows = [black, black, black, black, gold, gold, green, black]
        let image = try makeImage(rows)
        XCTAssertEqual(WallpaperAccent.color(in: image, menuBarFraction: 0.25)?.hex, "#C39E48FF")
        XCTAssertNil(WallpaperAccent.color(in: try makeImage([gold] + rows), menuBarFraction: 0.25))
        XCTAssertNil(WallpaperAccent.color(in: try makeImage([black, black]), menuBarFraction: 0.5))
    }

    func testSaturatedRedAndBlueCanBeAccents() throws {
        let black: [UInt8] = [0, 0, 0, 255]
        let red: [UInt8] = [255, 0, 0, 255]
        let blue: [UInt8] = [0, 0, 255, 255]
        XCTAssertEqual(WallpaperAccent.color(in: try makeImage([black, red]), menuBarFraction: 0.5)?.hex, "#FF0000FF")
        XCTAssertEqual(WallpaperAccent.color(in: try makeImage([black, blue]), menuBarFraction: 0.5)?.hex, "#0000FFFF")
    }

    func testSaturatedBlueMenuBarIsNotNearlyBlack() throws {
        let blue: [UInt8] = [0, 0, 255, 255]
        let gold: [UInt8] = [195, 158, 72, 255]
        XCTAssertNil(WallpaperAccent.color(in: try makeImage([blue, gold]), menuBarFraction: 0.5))
    }

    func testWallpaperStoreResolvesTheDisplayAndPreservesShuffle() throws {
        let provider = "com.apple.wallpaper.choice.aerials"
        func record(asset: String, role: String) throws -> [String: Any] {
            let config = try PropertyListSerialization.data(fromPropertyList: ["assetID": asset], format: .binary, options: 0)
            return [role: ["Content": ["Choices": [["Provider": provider, "Configuration": config]]]]]
        }
        let store: [String: Any] = [
            "AllSpacesAndDisplays": "$null",
            "SystemDefault": try record(asset: "shuffle-all-aerials", role: "Linked"),
            "Displays": ["ABCD": try record(asset: "2F72BC1E-3D76-456C-81EB-842EBA488C27", role: "Desktop")]
        ]
        XCTAssertEqual(WallpaperAccent.wallpaperChoice(in: store, displayUUID: "abcd")?.assetID,
                       "2F72BC1E-3D76-456C-81EB-842EBA488C27")
        XCTAssertEqual(WallpaperAccent.wallpaperChoice(in: store, displayUUID: "other")?.assetID, "shuffle-all-aerials")
    }

    @MainActor
    func testAccentReadsAStandaloneImageFile() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        let blackRows = Array(repeating: [UInt8(0), 0, 0, 255], count: 320)
        let goldRows = Array(repeating: [UInt8(195), 158, 72, 255], count: 320)
        let image = try makeImage(blackRows + goldRows)
        let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        let source = WallpaperAccent.Source(url: url, screenSize: CGSize(width: 1, height: 4), menuBarFraction: 0.25,
                                            scaling: .scaleAxesIndependently, clips: false, fillColor: .black)
        let result = try await WallpaperAccent.color(from: source)
        let color = try XCTUnwrap(result).value
        XCTAssertEqual(Int((color >> 24) & 255), 195, accuracy: 8)
        XCTAssertEqual(Int((color >> 16) & 255), 158, accuracy: 8)
        XCTAssertEqual(Int((color >> 8) & 255), 72, accuracy: 8)
        XCTAssertEqual(color & 255, 255)
    }

    private func makeImage(_ rows: [[UInt8]]) throws -> CGImage {
        let data = Data(rows.flatMap { $0 }) as CFData
        return try XCTUnwrap(CGImage(width: 1, height: rows.count, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                     provider: CGDataProvider(data: data)!, decode: nil,
                                     shouldInterpolate: false, intent: .defaultIntent))
    }

    func testOnlyChangedIndexTriggersRefresh() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let index = directory.appendingPathComponent("Index.plist")
        try Data("original".utf8).write(to: index)

        let changed = expectation(description: "Index was replaced with a different selection")
        let duplicate = expectation(description: "Identical selection or unrelated file was reported")
        duplicate.isInverted = true
        var changes = 0
        let monitor = try XCTUnwrap(WallpaperChangeMonitor(directory: directory) {
            changes += 1
            if changes == 1 { changed.fulfill() } else { duplicate.fulfill() }
        })

        let newSelection = Data("different".utf8)
        try newSelection.write(to: index, options: .atomic)
        wait(for: [changed], timeout: 2)

        try newSelection.write(to: index, options: .atomic)
        try newSelection.write(to: directory.appendingPathComponent("Other.plist"), options: .atomic)
        wait(for: [duplicate], timeout: 0.25)
        withExtendedLifetime(monitor) {}
    }

    func testConfigurationMonitorDetectsCreateAtomicInPlaceAndDelete() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configURL = directory.appendingPathComponent("config.json")

        let created = expectation(description: "Config created")
        let atomicUpdated = expectation(description: "Config atomically updated")
        let inPlaceUpdated = expectation(description: "Config updated in place")
        let deleted = expectation(description: "Config deleted")
        let unexpected = expectation(description: "Unchanged or unrelated write should not trigger")
        unexpected.isInverted = true

        var changes = 0
        let monitor = try XCTUnwrap(ConfigurationMonitor(url: configURL) {
            changes += 1
            switch changes {
            case 1: created.fulfill()
            case 2: atomicUpdated.fulfill()
            case 3: inPlaceUpdated.fulfill()
            case 4: deleted.fulfill()
            default: unexpected.fulfill()
            }
        })

        let initial = Data("{\"cursorRadius\":100}".utf8)
        try initial.write(to: configURL, options: .atomic)
        wait(for: [created], timeout: 2)

        let updated = Data("{\"cursorRadius\":150}".utf8)
        try updated.write(to: configURL, options: .atomic)
        wait(for: [atomicUpdated], timeout: 2)

        let handle = try FileHandle(forWritingTo: configURL)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data("{\"cursorRadius\":200}".utf8))
        try handle.close()
        wait(for: [inPlaceUpdated], timeout: 2)

        try Data("{\"cursorRadius\":200}".utf8).write(to: configURL, options: .atomic)
        try Data("other".utf8).write(to: directory.appendingPathComponent("other.json"), options: .atomic)
        wait(for: [unexpected], timeout: 0.25)

        try FileManager.default.removeItem(at: configURL)
        wait(for: [deleted], timeout: 2)
        withExtendedLifetime(monitor) {}
    }

    func testMenuBarHeightAndZeroDimensionGuards() throws {
        XCTAssertEqual(menuBarHeight(screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                     visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 867)), 33)
        XCTAssertEqual(menuBarHeight(screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                     visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)), 0)
        XCTAssertEqual(menuBarHeight(screenFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                     visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 910)), 0)

        let image = try makeImage([[0, 0, 0, 255]])
        let url = URL(fileURLWithPath: "/tmp/test.png")
        XCTAssertNil(WallpaperAccent.place(image, from: WallpaperAccent.Source(
            url: url, screenSize: .zero, menuBarFraction: 0.25,
            scaling: .scaleProportionallyUpOrDown, clips: true, fillColor: .black
        ), scale: 1))
        XCTAssertNil(WallpaperAccent.place(image, from: WallpaperAccent.Source(
            url: url, screenSize: CGSize(width: 1440, height: 900), menuBarFraction: 0.25,
            scaling: .scaleProportionallyUpOrDown, clips: true, fillColor: .black
        ), scale: 0))
    }

    func testFullscreenOverlayGradientFadesToClearAndPanelKeepsFrame() throws {
        let width = 120
        let height = 120
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            drawCursorGradient(in: context, center: CGPoint(x: 60, y: 60), radius: 30, color: GradientColor(value: 0xFF0000FF), overlayOnly: true)
        }
        let centerAlpha = pixels[(60 * width + 60) * 4 + 3]
        let edgeAlpha = pixels[(60 * width + 95) * 4 + 3]
        XCTAssertGreaterThan(centerAlpha, 100)
        XCTAssertLessThanOrEqual(centerAlpha, 120)
        XCTAssertEqual(edgeAlpha, 0)

        let panel = BackdropPanel(contentRect: NSRect(x: 0, y: 0, width: 100, height: 33), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let target = NSRect(x: 0, y: 949, width: 1512, height: 33)
        XCTAssertEqual(panel.constrainFrameRect(target, to: NSScreen.main), target)
    }

}
