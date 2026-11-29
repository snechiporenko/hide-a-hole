import Foundation

final class WallpaperChangeMonitor {
    private let source: DispatchSourceFileSystemObject

    init?(directory: URL, onChange: @escaping () -> Void) {
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return nil }

        // shortcut: macOS uses atomic replacements of this index; revisit if its persistence changes.
        let index = directory.appendingPathComponent("Index.plist")
        var lastContents = try? Data(contentsOf: index)
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setCancelHandler { close(fd) }
        source.setEventHandler {
            guard let contents = try? Data(contentsOf: index), contents != lastContents else { return }
            lastContents = contents
            onChange()
        }
        source.resume()
    }

    deinit {
        source.cancel()
    }
}
