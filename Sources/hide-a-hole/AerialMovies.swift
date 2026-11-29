import Foundation
import Darwin

enum AerialMovies {
    private static let extensions: Set<String> = [
        "WallpaperAerialsExtension", "WallpaperAerialExtension", "WallpaperVideoExtension"
    ]

    static func directories(in wallpaperDirectory: URL) -> [URL] {
        let legacy = URL(fileURLWithPath: "/Library/Application Support/com.apple.idleassetsd/Customer", isDirectory: true)
        return [wallpaperDirectory.appendingPathComponent("aerials/videos"),
                legacy.appendingPathComponent("4KSDR240FPS"), legacy.appendingPathComponent("2KSDR240FPS")]
    }

    static func selectedMovie(id: UUID, in directories: [URL]) -> URL? {
        directories.map { $0.appendingPathComponent(id.uuidString + ".mov") }
            .first { FileManager.default.isReadableFile(atPath: $0.path) }
    }

    static func uniqueOpenMovie(in directories: [URL]) -> URL? {
        let uid = getuid()
        let capacity = Int(proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)) / MemoryLayout<pid_t>.stride + 32
        var pids = [pid_t](repeating: 0, count: capacity)
        let pidBytes = pids.withUnsafeMutableBytes {
            proc_listpids(UInt32(PROC_UID_ONLY), uid, $0.baseAddress, Int32($0.count))
        }
        var movies = Set<URL>()
        for pid in pids.prefix(Int(pidBytes) / MemoryLayout<pid_t>.stride) where pid > 0 {
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
            let executable = String(cString: path)
            guard executable.hasPrefix("/System/Library/"),
                  extensions.contains((executable as NSString).lastPathComponent) else { continue }
            for url in openFiles(in: pid) where url.pathExtension == "mov" &&
                UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil &&
                directories.contains(where: { $0.path == url.deletingLastPathComponent().path }) {
                movies.insert(url)
            }
        }
        return movies.count == 1 ? movies.first : nil
    }

    private static func openFiles(in pid: pid_t) -> [URL] {
        let stride = MemoryLayout<proc_fdinfo>.stride
        let capacity = Int(proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)) / stride + 16
        var files = [proc_fdinfo](repeating: proc_fdinfo(), count: capacity)
        let fileBytes = files.withUnsafeMutableBytes {
            proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count))
        }
        return files.prefix(Int(fileBytes) / stride).compactMap { file in
            guard file.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return nil }
            var info = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { return nil }
            return withUnsafeBytes(of: &info.pvip.vip_path) { bytes in
                guard let path = String(bytes: bytes.prefix(while: { $0 != 0 }), encoding: .utf8) else { return nil }
                return URL(fileURLWithPath: path)
            }
        }
    }
}
