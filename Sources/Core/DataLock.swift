import Foundation

/// One copy of the app for each data folder. Two on the same board would send two agents into the same worktree and
/// write over each other's records.
nonisolated enum DataLock {
    /// true when this copy may use the folder. The lock goes away with the process, also after a crash.
    static func take(_ folder: URL) -> Bool {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Closed in programs this one starts, or an agent that outlives a crash would keep the lock
        let file = open(folder.appending(path: "lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        // A folder nobody can write in has a message of its own
        guard file >= 0 else { return true }
        if flock(file, LOCK_EX | LOCK_NB) == 0 { return true }
        let isTaken = errno == EWOULDBLOCK
        close(file)
        return !isTaken
    }
}
