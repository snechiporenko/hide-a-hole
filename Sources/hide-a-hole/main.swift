import AppKit
import os

func menuBarHeight(screenFrame: CGRect, visibleFrame: CGRect) -> CGFloat {
    max(0, screenFrame.maxY - visibleFrame.maxY)
}

func containsCursor(_ point: CGPoint, in frame: CGRect) -> Bool {
    frame.contains(point) || (frame.width > 0 && frame.height > 0 && point.y == frame.maxY && point.x >= frame.minX && point.x < frame.maxX)
}

func collapsedFrame(_ frame: CGRect) -> CGRect {
    CGRect(x: frame.midX - 0.5, y: frame.minY, width: 1, height: frame.height)
}

func shouldShowBackdrop(for appearance: NSAppearance?, enabled: Bool) -> Bool {
    enabled && appearance?.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
}

final class AppearanceObserverView: NSView {
    var onChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onChange?()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        onChange?()
    }
}

enum MenuBarPlus {
    static let magnification = 3

    static func image(color: NSColor, scale: CGFloat) -> NSImage? {
        let dimension = 3 * magnification
        guard let context = CGContext(data: nil, width: dimension, height: dimension, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let arm = CGFloat(magnification)
        context.setFillColor(color.cgColor)
        context.addRects([CGRect(x: 0, y: arm, width: 3 * arm, height: arm),
                          CGRect(x: arm, y: 0, width: arm, height: 3 * arm)])
        context.fillPath()
        guard let bitmap = context.makeImage() else { return nil }
        let size = CGFloat(dimension) / scale
        let representation = NSBitmapImageRep(cgImage: bitmap)
        representation.size = NSSize(width: size, height: size)
        let image = NSImage(size: representation.size)
        image.addRepresentation(representation)
        image.isTemplate = false
        return image
    }
}

final class BackdropPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var panels: [NSPanel] = []
    private var fullFrames: [NSPanel: CGRect] = [:]
    private var animationGeneration = 0
    private var appearanceItem: NSStatusItem!
    private let backdropMenuItem = NSMenuItem(title: "Disable", action: #selector(toggleBackdrop), keyEquivalent: "")
    private let appearanceObserver = AppearanceObserverView(frame: .zero)
    private var appearanceUpdate: DispatchWorkItem?
    private var mouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var showBackdrop = false
    private var backdropEnabled = true
    private var lastMouseLocation = NSEvent.mouseLocation
    private var cursorColor: GradientColor = .transparent
    private var cursorRadius: CGFloat = 100
    private var lastConfigError: String?
    private var wallpaperAccentEnabled = false
    private var wallpaperColors: [CGDirectDisplayID: (accent: GradientColor?, dominant: GradientColor?)] = [:]
    private var wallpaperTask: Task<Void, Never>?
    private var wallpaperMonitor: WallpaperChangeMonitor?
    private var wallpaperSources: [CGDirectDisplayID: WallpaperAccent.Source] = [:]
    private var wallpaperTimer: Timer?
    private var configMonitor: ConfigurationMonitor?
    private let logger = Logger(subsystem: "com.hide-a-hole.agent", category: "app")
    private let wallpaperDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/com.apple.wallpaper")

    func applicationDidFinishLaunching(_ notification: Notification) {
        appearanceItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        appearanceItem.isVisible = true
        let menu = NSMenu()
        backdropMenuItem.target = self
        menu.addItem(backdropMenuItem)
        appearanceItem.menu = menu
        appearanceObserver.onChange = { [weak self] in self?.scheduleAppearanceUpdate() }
        observeProbe()
        updateMenuBarColor()
        refreshConfiguration()
        scheduleAppearanceUpdate()
        updatePanels()
        configMonitor = ConfigurationMonitor(url: configuration.url) { [weak self] in
            self?.refreshConfiguration()
        }
        let mouseEvents: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseEvents) { [weak self] _ in
            self?.updateMouseLocation()
        }
        localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseEvents) { [weak self] event in
            self?.updateMouseLocation()
            return event
        }
        if mouseMonitor == nil {
            // shortcut: poll if AppKit cannot install a global monitor; remove once monitoring is guaranteed.
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                self?.updateMouseLocation()
            }
            RunLoop.main.add(timer, forMode: .common)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(updatePanels), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    private func updateMouseLocation() {
        guard showBackdrop else { return }
        let location = NSEvent.mouseLocation
        guard location != lastMouseLocation else { return }
        for panel in panels where containsCursor(location, in: panel.frame) || containsCursor(lastMouseLocation, in: panel.frame) {
            if let view = panel.contentView as? BackdropView, view.activeColor != .black {
                view.needsDisplay = true
            }
        }
        lastMouseLocation = location
    }

    private func refreshConfiguration() {
        do {
            let (color, radiusInPoints, wallpaperEnabled, effectEnabled) = try configuration.load()
            let radius = CGFloat(radiusInPoints)
            lastConfigError = nil
            let effectChanged = effectEnabled != backdropEnabled
            guard color != cursorColor || radius != cursorRadius || wallpaperEnabled != wallpaperAccentEnabled || effectChanged else { return }
            cursorColor = color
            cursorRadius = radius
            backdropEnabled = effectEnabled
            backdropMenuItem.title = effectEnabled ? "Disable" : "Enable"
            if wallpaperEnabled != wallpaperAccentEnabled {
                wallpaperAccentEnabled = wallpaperEnabled
                if wallpaperEnabled {
                    wallpaperMonitor = WallpaperChangeMonitor(directory: wallpaperDirectory.appendingPathComponent("Store")) { [weak self] in
                        self?.wallpaperSourcesChanged()
                    }
                    let timer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
                        guard let self, self.wallpaperTask == nil else { return }
                        self.refreshWallpaper()
                    }
                    timer.tolerance = 5
                    wallpaperTimer = timer
                    RunLoop.main.add(timer, forMode: .common)
                    refreshWallpaper()
                } else {
                    wallpaperMonitor = nil
                    wallpaperTimer?.invalidate()
                    wallpaperTimer = nil
                    wallpaperTask?.cancel()
                    wallpaperTask = nil
                    wallpaperColors.removeAll()
                    wallpaperSources.removeAll()
                }
            }
            updateCursorStyles()
            if effectChanged { refreshAppearance() }
        } catch {
            if lastConfigError != error.localizedDescription {
                logger.error("Configuration error: \(error.localizedDescription, privacy: .public)")
                if isatty(STDERR_FILENO) != 0 {
                    fputs("Configuration error: \(error.localizedDescription)\n", stderr)
                }
                lastConfigError = error.localizedDescription
            }
        }
    }

    @objc private func toggleBackdrop() {
        do {
            let settings = try configuration.load()
            try configuration.setBackdropEnabled(!settings.backdropEnabled)
            refreshConfiguration()
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    private func resolvedColors(for displayID: CGDirectDisplayID?) -> (cursor: GradientColor, fullscreen: GradientColor) {
        let entry = displayID.flatMap { wallpaperColors[$0] } ?? wallpaperColors.values.first
        let cursor = entry?.accent ?? cursorColor
        let fullscreen = entry?.dominant ?? cursor
        return (cursor, fullscreen)
    }

    private func updateCursorStyles() {
        updateMenuBarColor()
        for panel in panels {
            guard let view = panel.contentView as? BackdropView else { continue }
            let colors = resolvedColors(for: view.displayID)
            guard colors.cursor != view.cursorColor || colors.fullscreen != view.fullscreenColor || cursorRadius != view.cursorRadius else { continue }
            view.cursorColor = colors.cursor
            view.fullscreenColor = colors.fullscreen
            view.cursorRadius = cursorRadius
            view.needsDisplay = true
        }
    }

    private func updateMenuBarColor() {
        guard let button = appearanceItem.button else { return }
        let display = button.window?.screen?.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID ?? CGMainDisplayID()
        let color = (wallpaperColors[display] ?? wallpaperColors.values.first)?.dominant?.nsColor ?? .secondaryLabelColor
        let scale = button.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        button.effectiveAppearance.performAsCurrentDrawingAppearance {
            button.image = MenuBarPlus.image(color: color, scale: scale)
        }
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleNone
    }

    @objc private func spaceChanged() {
        scheduleAppearanceUpdate()
        updateFullscreenState()
        wallpaperSourcesChanged()
    }

    @objc private func wallpaperSourcesChanged() {
        refreshWallpaper(after: .seconds(1))
    }

    private func updateFullscreenState() {
        let fullscreenUUIDs = WallpaperAccent.fullscreenDisplayUUIDs()
        for panel in panels {
            guard let view = panel.contentView as? BackdropView,
                  let displayID = view.displayID else { continue }
            let fullscreen = WallpaperAccent.isFullscreen(displayID: displayID, fullscreenUUIDs: fullscreenUUIDs)
            let targetLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + (fullscreen ? 1 : -1))
            if panel.level != targetLevel {
                panel.level = targetLevel
                if panel.isVisible {
                    panel.orderFrontRegardless()
                }
            }
            if view.isFullscreenOverlay != fullscreen {
                view.isFullscreenOverlay = fullscreen
                view.needsDisplay = true
            }
        }
    }

    private func refreshWallpaper(after delay: Duration = .zero) {
        guard wallpaperAccentEnabled else { return }
        wallpaperTask?.cancel()
        wallpaperTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            defer { if !Task.isCancelled { self.wallpaperTask = nil } }

            // Aerials can leave several clips open briefly during a transition.
            for attempt in 0...4 {
                let resolved = WallpaperAccent.sources(in: self.wallpaperDirectory)
                var pending = false
                var sources = self.wallpaperSources.filter { resolved[$0.key] != nil }
                var colors = self.wallpaperColors.filter { resolved[$0.key] != nil }
                for (display, resolution) in resolved {
                    switch resolution {
                    case .file(let file):
                        guard sources[display] != file else { continue }
                        do {
                            colors[display] = try await WallpaperAccent.colors(from: file)
                            sources[display] = file
                        } catch {
                            // Leave the previous source so a later check can retry an incomplete download.
                            continue
                        }
                    case .pending:
                        pending = true
                    case .hidden:
                        // Preserve the normal-space accent while the menu bar is hidden (e.g. fullscreen).
                        continue
                    case .unavailable:
                        sources[display] = nil
                        colors[display] = nil
                    }
                    guard !Task.isCancelled else { return }
                }
                self.wallpaperSources = sources
                self.wallpaperColors = colors
                self.updateCursorStyles()
                guard pending, attempt < 4 else { return }
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
            }
        }
    }

    private func observeProbe() {
        guard let button = appearanceItem.button else { return }
        if appearanceObserver.superview !== button {
            button.addSubview(appearanceObserver)
        }
    }

    private func scheduleAppearanceUpdate() {
        appearanceUpdate?.cancel()
        let update = DispatchWorkItem { [weak self] in self?.refreshAppearance() }
        appearanceUpdate = update
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: update)
    }

    private func refreshAppearance() {
        observeProbe()
        updateMenuBarColor()
        let show = shouldShowBackdrop(for: appearanceItem.button?.effectiveAppearance, enabled: backdropEnabled)
        guard show != showBackdrop else { return }
        showBackdrop = show
        if show {
            refreshWallpaper()
        }
        animationGeneration += 1
        let generation = animationGeneration
        for panel in panels {
            guard let fullFrame = fullFrames[panel], fullFrame.height > 0 else {
                panel.orderOut(nil)
                continue
            }
            if show && !panel.isVisible {
                panel.setFrame(collapsedFrame(fullFrame), display: true)
                panel.orderFrontRegardless()
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.35
                panel.animator().setFrame(show ? fullFrame : collapsedFrame(fullFrame), display: true)
            } completionHandler: { [weak self, weak panel] in
                guard let self, let panel, self.animationGeneration == generation, !self.showBackdrop else { return }
                panel.orderOut(nil)
            }
        }
    }

    @objc private func updatePanels() {
        wallpaperSourcesChanged()
        updateMenuBarColor()
        animationGeneration += 1
        panels.forEach { $0.close() }
        fullFrames.removeAll()
        panels = NSScreen.screens.map { screen in
            let displayID = screen.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID
            let visibleMenuBarHeight = menuBarHeight(screenFrame: screen.frame, visibleFrame: screen.visibleFrame)
            let height = visibleMenuBarHeight > 0 ? visibleMenuBarHeight : max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
            let panel = BackdropPanel(contentRect: NSRect(x: screen.frame.minX, y: screen.frame.maxY - height, width: screen.frame.width, height: height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.backgroundColor = .clear
            panel.isOpaque = false
            fullFrames[panel] = panel.frame
            let view = BackdropView(frame: NSRect(origin: .zero, size: panel.frame.size))
            view.autoresizingMask = [.width, .height]
            view.displayID = displayID
            let colors = resolvedColors(for: displayID)
            view.cursorColor = colors.cursor
            view.fullscreenColor = colors.fullscreen
            view.cursorRadius = cursorRadius
            panel.contentView = view
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            if showBackdrop && height > 0 { panel.orderFrontRegardless() }
            return panel
        }
        updateFullscreenState()
    }
}

final class BackdropView: NSView {
    var displayID: CGDirectDisplayID?
    var cursorColor: GradientColor = .transparent
    var fullscreenColor: GradientColor = .transparent
    var cursorRadius: CGFloat = 100
    var isFullscreenOverlay = false

    var activeColor: GradientColor {
        isFullscreenOverlay ? fullscreenColor : cursorColor
    }

    override func draw(_ dirtyRect: NSRect) {
        if !isFullscreenOverlay {
            NSColor.black.setFill()
            bounds.fill()
        }
        guard activeColor != .black, let window, let context = NSGraphicsContext.current?.cgContext else { return }
        let screenPoint = NSEvent.mouseLocation
        guard containsCursor(screenPoint, in: window.frame) else { return }
        let center = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        drawCursorGradient(in: context, center: center, radius: cursorRadius, color: activeColor, overlayOnly: isFullscreenOverlay)
    }
}

extension GradientColor {
    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat((value >> 24) & 255) / 255,
                green: CGFloat((value >> 16) & 255) / 255,
                blue: CGFloat((value >> 8) & 255) / 255,
                alpha: CGFloat(value & 255) / 255)
    }
}

func drawCursorGradient(in context: CGContext, center: CGPoint, radius: CGFloat, color: GradientColor, overlayOnly: Bool = false) {
    let baseColor = color.nsColor
    let centerAlpha = overlayOnly ? min(baseColor.alphaComponent, 0.45) : baseColor.alphaComponent
    guard !overlayOnly || centerAlpha > 0 else { return }
    let centerColor = baseColor.withAlphaComponent(centerAlpha)
    let edgeColor = overlayOnly ? baseColor.withAlphaComponent(0) : NSColor.black
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [centerColor.cgColor, edgeColor.cgColor] as CFArray, locations: [0, 1])!
    context.saveGState()
    context.setBlendMode(.copy)
    context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: .drawsAfterEndLocation)
    context.restoreGState()
}

let label = "com.hide-a-hole.agent"
let fileManager = FileManager.default
let home = fileManager.homeDirectoryForCurrentUser
let agentURL = home.appendingPathComponent("Library/LaunchAgents/\(label).plist")
let binaryURL = home.appendingPathComponent("Library/Application Support/hide-a-hole/hide-a-hole")
let configuration = Configuration(url: binaryURL.deletingLastPathComponent().appendingPathComponent("config.json"))
let oldBinaryURL = binaryURL.deletingLastPathComponent().appendingPathComponent("HideAHole")
let domain = "gui/\(getuid())"

@discardableResult
func launchctl(_ arguments: [String], quiet: Bool = false) throws -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    process.arguments = arguments
    if quiet {
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
    }
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
}

func manageService(_ command: String) throws {
    switch command {
    case "help", "--help", "-h":
        print("""
        Usage: hide-a-hole [command]

        Without a command, run in the foreground until Ctrl+C.

        Commands:
          help, --help, -h       Show this help
          install                Install and start the login service
          uninstall              Stop and remove the login service
          status                 Check service registration
          cursor-color #RRGGBBAA Set gradient center color and opacity
          cursor-radius NUMBER   Set radius in macOS points (1–10000, default: 100)
          wallpaper-accent on|off  Use a wallpaper accent when the top is nearly black (default: off)

        Color examples: '#00000000' transparent, '#FF000080' semi-transparent red,
                        '#000000FF' solid black (no visible effect).
        Configuration: ~/Library/Application Support/hide-a-hole/config.json
        Changes apply within one second; uninstall preserves the configuration.
        """)
    case "install":
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.resolvingSymlinksInPath()
        try fileManager.createDirectory(at: agentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: binaryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if try launchctl(["print", "\(domain)/\(label)"], quiet: true) == 0 {
            guard try launchctl(["bootout", "\(domain)/\(label)"]) == 0 else {
                throw ServiceError("Could not stop the existing service.")
            }
        }
        if executable != binaryURL {
            let data = try Data(contentsOf: executable)
            try data.write(to: binaryURL, options: .atomic)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binaryURL.path)
        }
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [binaryURL.path],
            "RunAtLoad": true,
            "KeepAlive": true
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: agentURL, options: .atomic)
        guard try launchctl(["bootstrap", domain, agentURL.path]) == 0 else {
            try fileManager.removeItem(at: agentURL)
            throw ServiceError("Could not start the service. Run this command in a macOS graphical session.")
        }
        if fileManager.fileExists(atPath: oldBinaryURL.path) { try fileManager.removeItem(at: oldBinaryURL) }
        print("Service installed and started. It will start at login.")
    case "uninstall":
        if try launchctl(["print", "\(domain)/\(label)"], quiet: true) == 0 {
            guard try launchctl(["bootout", "\(domain)/\(label)"]) == 0 else {
                throw ServiceError("Could not stop the service.")
            }
        }
        if fileManager.fileExists(atPath: agentURL.path) { try fileManager.removeItem(at: agentURL) }
        if fileManager.fileExists(atPath: binaryURL.path) { try fileManager.removeItem(at: binaryURL) }
        if fileManager.fileExists(atPath: oldBinaryURL.path) { try fileManager.removeItem(at: oldBinaryURL) }
        print("Service removed.")
    case "status":
        if try launchctl(["print", "\(domain)/\(label)"], quiet: true) == 0 {
            print("Service is registered in the current session.")
        } else {
            print("Service is not registered in the current session.")
            exit(1)
        }
    default:
        throw ServiceError("Usage: hide-a-hole [help|install|uninstall|status|cursor-color #RRGGBBAA|cursor-radius NUMBER|wallpaper-accent on|off]")
    }
}

struct ServiceError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

if CommandLine.arguments.count > 1 {
    do {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.count == 2 && args[0] == "cursor-color" {
            let color = try GradientColor(args[1])
            try configuration.setCursorColor(color)
            print("Cursor color: \(color.hex).")
        } else if args.count == 2 && args[0] == "cursor-radius" {
            guard let radius = Double(args[1]) else { throw ServiceError("Radius must be a number between 1 and 10000.") }
            try configuration.setCursorRadius(radius)
            print("Cursor radius: \(radius) pt.")
        } else if args.count == 2 && args[0] == "wallpaper-accent" {
            guard args[1] == "on" || args[1] == "off" else {
                throw ServiceError("Usage: hide-a-hole wallpaper-accent on|off")
            }
            let enabled = args[1] == "on"
            try configuration.setWallpaperAccentEnabled(enabled)
            print("Wallpaper accent: \(args[1]).")
        } else if args.count == 1 {
            try manageService(args[0])
        } else {
            throw ServiceError("Usage: hide-a-hole [help|install|uninstall|status|cursor-color #RRGGBBAA|cursor-radius NUMBER|wallpaper-accent on|off]")
        }
        exit(0)
    } catch {
        fputs("\(error.localizedDescription)\n", stderr)
        exit(1)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
