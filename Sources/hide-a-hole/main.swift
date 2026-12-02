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

func shouldShowBackdrop(for appearance: NSAppearance?) -> Bool {
    appearance?.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
}

final class AppearanceObserverView: NSView {
    var onChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onChange?()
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
    private var appearanceUpdate: DispatchWorkItem?
    private var probeSized = false
    private var mouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var showBackdrop = false
    private var lastMouseLocation = NSEvent.mouseLocation
    private var cursorColor: GradientColor = .transparent
    private var cursorRadius: CGFloat = 100
    private var lastConfigError: String?
    private var wallpaperAccentEnabled = false
    private var wallpaperAccents: [CGDirectDisplayID: GradientColor] = [:]
    private var wallpaperDominants: [CGDirectDisplayID: GradientColor] = [:]
    private var wallpaperTask: Task<Void, Never>?
    private var wallpaperMonitor: WallpaperChangeMonitor?
    private var wallpaperSources: [CGDirectDisplayID: WallpaperAccent.Source] = [:]
    private var wallpaperTimer: Timer?
    private var configMonitor: ConfigurationMonitor?
    private let logger = Logger(subsystem: "com.hide-a-hole.agent", category: "app")
    private let wallpaperDirectory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/com.apple.wallpaper")

    func applicationDidFinishLaunching(_ notification: Notification) {
        appearanceItem = NSStatusBar.system.statusItem(withLength: 0)
        appearanceItem.isVisible = true
        if let button = appearanceItem.button {
            let observer = AppearanceObserverView(frame: .zero)
            observer.onChange = { [weak self] in self?.scheduleAppearanceUpdate() }
            button.addSubview(observer)
            if let window = button.window {
                NotificationCenter.default.addObserver(self, selector: #selector(probeWindowResized), name: NSWindow.didResizeNotification, object: window)
            }
        }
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
            if let view = panel.contentView as? BackdropView, view.cursorColor != .black {
                view.needsDisplay = true
            }
        }
        lastMouseLocation = location
    }

    private func refreshConfiguration() {
        do {
            let (color, radiusInPoints, enabled) = try configuration.load()
            let radius = CGFloat(radiusInPoints)
            lastConfigError = nil
            guard color != cursorColor || radius != cursorRadius || enabled != wallpaperAccentEnabled else { return }
            cursorColor = color
            cursorRadius = radius
            if enabled != wallpaperAccentEnabled {
                wallpaperAccentEnabled = enabled
                if enabled {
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
                    wallpaperAccents.removeAll()
                    wallpaperDominants.removeAll()
                    wallpaperSources.removeAll()
                }
            }
            updateCursorStyles()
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

    private func updateCursorStyles() {
        for panel in panels {
            guard let view = panel.contentView as? BackdropView else { continue }
            let color = view.displayID.flatMap { wallpaperAccents[$0] } ?? wallpaperAccents.values.first ?? cursorColor
            let dominant = view.displayID.flatMap { wallpaperDominants[$0] } ?? wallpaperDominants.values.first ?? color
            guard color != view.cursorColor || dominant != view.fullscreenColor || cursorRadius != view.cursorRadius else { continue }
            view.cursorColor = color
            view.fullscreenColor = dominant
            view.cursorRadius = cursorRadius
            view.needsDisplay = true
        }
    }

    @objc private func spaceChanged() {
        updateFullscreenState()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.updateFullscreenState()
        }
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
        guard wallpaperAccentEnabled, showBackdrop else { return }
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
                var accents = self.wallpaperAccents.filter { resolved[$0.key] != nil }
                var dominants = self.wallpaperDominants.filter { resolved[$0.key] != nil }
                for (display, resolution) in resolved {
                    switch resolution {
                    case .file(let file):
                        guard sources[display] != file else { continue }
                        do {
                            let color = try await WallpaperAccent.color(from: file)
                            let dominant: GradientColor?
                            if let color {
                                dominant = color
                            } else {
                                dominant = try await WallpaperAccent.color(from: file, requireDarkTop: false)
                            }
                            sources[display] = file
                            accents[display] = color
                            dominants[display] = dominant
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
                        accents[display] = nil
                        dominants[display] = nil
                    }
                    guard !Task.isCancelled else { return }
                }
                self.wallpaperSources = sources
                self.wallpaperAccents = accents
                self.wallpaperDominants = dominants
                self.updateCursorStyles()
                guard pending, attempt < 4 else { return }
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
            }
        }
    }

    @objc private func probeWindowResized() {
        if !probeSized { scheduleAppearanceUpdate() }
    }

    private func scheduleAppearanceUpdate() {
        appearanceUpdate?.cancel()
        let update = DispatchWorkItem { [weak self] in self?.refreshAppearance() }
        appearanceUpdate = update
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: update)
    }

    private func refreshAppearance() {
        if !probeSized, let window = appearanceItem.button?.window, window.frame.height > 0, let content = window.contentView,
           let constraint = content.constraintsAffectingLayout(for: .horizontal).first(where: {
               $0.firstItem as? NSView === content && $0.firstAttribute == .width && $0.secondAttribute == .width && $0.constant == 16
           }) {
            // shortcut: AppKit's status-item padding constraint may change, then the probe occupies its normal width.
            probeSized = true
            constraint.isActive = false
            window.setContentSize(NSSize(width: 1, height: window.frame.height))
        }
        let show = shouldShowBackdrop(for: appearanceItem.button?.effectiveAppearance)
        guard show != showBackdrop else { return }
        showBackdrop = show
        if show {
            refreshWallpaper()
        } else {
            wallpaperTask?.cancel()
            wallpaperTask = nil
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
        animationGeneration += 1
        panels.forEach { $0.close() }
        fullFrames.removeAll()
        let fullscreenUUIDs = WallpaperAccent.fullscreenDisplayUUIDs()
        panels = NSScreen.screens.map { screen in
            let displayID = screen.deviceDescription[.init("NSScreenNumber")] as? CGDirectDisplayID
            let visibleMenuBarHeight = menuBarHeight(screenFrame: screen.frame, visibleFrame: screen.visibleFrame)
            let fullscreen = visibleMenuBarHeight == 0 || (displayID.map { WallpaperAccent.isFullscreen(displayID: $0, fullscreenUUIDs: fullscreenUUIDs) } ?? false)
            let height = visibleMenuBarHeight > 0 ? visibleMenuBarHeight : max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
            let panel = BackdropPanel(contentRect: NSRect(x: screen.frame.minX, y: screen.frame.maxY - height, width: screen.frame.width, height: height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + (fullscreen ? 1 : -1))
            panel.backgroundColor = .clear
            panel.isOpaque = false
            fullFrames[panel] = panel.frame
            let view = BackdropView(frame: NSRect(origin: .zero, size: panel.frame.size))
            view.autoresizingMask = [.width, .height]
            view.displayID = displayID
            let color = displayID.flatMap { wallpaperAccents[$0] } ?? wallpaperAccents.values.first ?? cursorColor
            view.cursorColor = color
            view.fullscreenColor = displayID.flatMap { wallpaperDominants[$0] } ?? wallpaperDominants.values.first ?? color
            view.cursorRadius = cursorRadius
            view.isFullscreenOverlay = fullscreen
            panel.contentView = view
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            if showBackdrop && height > 0 { panel.orderFrontRegardless() }
            return panel
        }
    }
}

final class BackdropView: NSView {
    var displayID: CGDirectDisplayID?
    var cursorColor: GradientColor = .transparent
    var fullscreenColor: GradientColor = .transparent
    var cursorRadius: CGFloat = 100
    var isFullscreenOverlay = false

    override func draw(_ dirtyRect: NSRect) {
        if !isFullscreenOverlay {
            NSColor.black.setFill()
            bounds.fill()
        }
        let activeColor = isFullscreenOverlay ? fullscreenColor : cursorColor
        guard activeColor != .black, let window, let context = NSGraphicsContext.current?.cgContext else { return }
        let screenPoint = NSEvent.mouseLocation
        guard containsCursor(screenPoint, in: window.frame) else { return }
        let center = convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        drawCursorGradient(in: context, center: center, radius: cursorRadius, color: activeColor, overlayOnly: isFullscreenOverlay)
    }
}

func drawCursorGradient(in context: CGContext, center: CGPoint, radius: CGFloat, color: GradientColor, overlayOnly: Bool = false) {
    let value = color.value
    let r = CGFloat((value >> 24) & 255) / 255
    let g = CGFloat((value >> 16) & 255) / 255
    let b = CGFloat((value >> 8) & 255) / 255
    let a = CGFloat(value & 255) / 255
    let centerAlpha = overlayOnly ? min(a, 0.45) : a
    if overlayOnly && centerAlpha == 0 { return }
    let centerColor = NSColor(srgbRed: r, green: g, blue: b, alpha: centerAlpha)
    let edgeColor = overlayOnly ? NSColor(srgbRed: r, green: g, blue: b, alpha: 0) : NSColor.black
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
