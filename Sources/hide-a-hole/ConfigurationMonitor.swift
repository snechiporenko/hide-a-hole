import Foundation

final class ConfigurationMonitor {
    private let url: URL
    private let onChange: () -> Void
    private let directorySource: DispatchSourceFileSystemObject
    private var fileSource: DispatchSourceFileSystemObject?
    private var lastContents: Data?

    init?(url: URL, onChange: @escaping () -> Void) {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let dirFD = open(directory.path, O_EVTONLY)
        guard dirFD >= 0 else { return nil }

        self.url = url
        self.onChange = onChange
        self.lastContents = try? Data(contentsOf: url)

        directorySource = DispatchSource.makeFileSystemObjectSource(fileDescriptor: dirFD, eventMask: .write, queue: .main)
        directorySource.setCancelHandler { close(dirFD) }
        directorySource.setEventHandler { [weak self] in
            self?.handleDirectoryEvent()
        }
        directorySource.resume()

        watchFile()
    }

    private func watchFile() {
        fileSource?.cancel()
        fileSource = nil

        let fileFD = open(url.path, O_EVTONLY)
        guard fileFD >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fileFD,
            eventMask: [.write, .delete, .rename],
            queue: .main
        )
        source.setCancelHandler { close(fileFD) }
        source.setEventHandler { [weak self] in
            self?.handleFileEvent()
        }
        source.resume()
        fileSource = source
    }

    private func handleDirectoryEvent() {
        watchFile()
        checkForChange()
    }

    private func handleFileEvent() {
        if let events = fileSource?.data, !events.isDisjoint(with: [.delete, .rename]) {
            watchFile()
        }
        checkForChange()
    }

    private func checkForChange() {
        let contents = try? Data(contentsOf: url)
        guard contents != lastContents else { return }
        lastContents = contents
        onChange()
    }

    deinit {
        directorySource.cancel()
        fileSource?.cancel()
    }
}
