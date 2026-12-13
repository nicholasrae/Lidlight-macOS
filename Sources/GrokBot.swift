import Darwin
import Foundation

/// Grok Bot's local execution daemon writes a heartbeat about every two seconds.
/// A zero count means no local tools are running. Cloud work and requests for
/// approval are not represented in this file.
enum GrokBot {
    private struct Heartbeat: Decodable {
        let servingAt: Int64
        let inflightCount: Int
    }

    static func read(home: URL, now: Date = Date()) -> (AgentState, Date)? {
        guard home.isFileURL else { return nil }
        // Open each component relative to its parent so neither a renamed
        // directory nor a symbolic link can redirect the read.
        let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
        let root = open(home.path, flags | O_DIRECTORY)
        guard root >= 0 else { return nil }
        defer { close(root) }
        let directory = openat(root, ".grokbot", flags | O_DIRECTORY)
        guard directory >= 0 else { return nil }
        defer { close(directory) }
        let file = openat(directory, "local-exec-daemon.json", flags)
        guard file >= 0 else { return nil }
        defer { close(file) }

        let limit = 4096
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1,
              info.st_size > 0, info.st_size <= limit else { return nil }
        var data = Data(count: limit + 1)
        let count = data.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, $0.count) }
        guard count == info.st_size else { return nil }
        data.count = count
        guard let pulse = try? JSONDecoder().decode(Heartbeat.self, from: data),
              pulse.inflightCount >= 0, pulse.servingAt > 0 else { return nil }
        let timestamp = Date(timeIntervalSince1970: Double(pulse.servingAt) / 1000)
        guard (-2...8).contains(now.timeIntervalSince(timestamp)) else { return nil }
        return (pulse.inflightCount > 0 ? .working : .waiting, timestamp)
    }
}
