import Foundation
import Darwin

enum Hotd0gBridge {
    private static let lock = NSLock()
    private static var lastNoReplyUptime: TimeInterval = 0
    private static var lastConnectedUptime: TimeInterval = 0
    private static var grantedDirs = Set<String>()
    private static let noReplyCooldown: TimeInterval = 15
    private static let connectCacheTTL: TimeInterval = 5

    private static func asDict(_ raw: Any?) -> [AnyHashable: Any]? {
        return raw as? [AnyHashable: Any]
    }

    static func isInCooldown() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return (ProcessInfo.processInfo.systemUptime - lastNoReplyUptime) < noReplyCooldown
    }

    static func markNoReply() {
        lock.lock()
        lastNoReplyUptime = ProcessInfo.processInfo.systemUptime
        lastConnectedUptime = 0
        lock.unlock()
    }

    static func resetCooldown() {
        lock.lock()
        lastNoReplyUptime = 0
        grantedDirs.removeAll()
        lock.unlock()
    }

    private static func isNoReplyMessage(_ dict: [AnyHashable: Any]?) -> Bool {
        guard let err = dict?["error"] as? String else { return false }
        let lower = err.lowercased()
        return lower.contains("did not reply") || lower.contains("no reply")
    }

    @discardableResult
    static func connectIfNeeded(force: Bool = false, onLog: ((String) -> Void)? = nil) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let inCooldown = (now - lastNoReplyUptime) < noReplyCooldown
        let recentlyConnected = !force && ((now - lastConnectedUptime) < connectCacheTTL)
        lock.unlock()

        if inCooldown && !force {
            onLog?("[hotd0g] Tạm bỏ qua do XPC chưa phản hồi trước đó.")
            return false
        }
        if recentlyConnected {
            return true
        }

        let info = asDict(hd_connect())
        let ok = (info?["ok"] as? Bool) ?? false
        if ok {
            lock.lock()
            lastConnectedUptime = ProcessInfo.processInfo.systemUptime
            lastNoReplyUptime = 0
            lock.unlock()
            return true
        }

        if isNoReplyMessage(info) {
            markNoReply()
        }
        if let err = info?["error"] as? String, !err.isEmpty {
            onLog?("[hotd0g] \(err)")
        }
        return false
    }

    @discardableResult
    static func grantAccess(for path: String, requireWrite: Bool = true) -> Bool {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        guard !std.isEmpty, std != "/" else { return false }

        installWQGrantCallbackIfNeeded()
        let wqOK = wq.grantAccess(path: std, requireWrite: requireWrite, allowFsgetpathFallback: true).0

        let fm = FileManager.default
        var isDirFlag: ObjCBool = false
        let exists = fm.fileExists(atPath: std, isDirectory: &isDirFlag)
        let isDir = exists
            ? isDirFlag.boolValue
            : ((try? URL(fileURLWithPath: std).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false)
        let targetDir = isDir ? std : URL(fileURLWithPath: std).deletingLastPathComponent().path

        lock.lock()
        let alreadyGrantedDir = grantedDirs.contains(targetDir)
        let inCooldown = (ProcessInfo.processInfo.systemUptime - lastNoReplyUptime) < noReplyCooldown
        lock.unlock()

        if alreadyGrantedDir || inCooldown {
            return wqOK || alreadyGrantedDir
        }

        _ = connectIfNeeded()

        let isMediaOrContainer =
            targetDir.hasPrefix("/var/mobile/Media/") ||
            targetDir.hasPrefix("/private/var/mobile/Media/") ||
            targetDir.hasPrefix("/var/mobile/Containers/") ||
            targetDir.hasPrefix("/private/var/mobile/Containers/")

        var hotd0gOK = false
        if isMediaOrContainer {
            let res = asDict(hd_photos_grant(targetDir))
            if isNoReplyMessage(res) { markNoReply() }
            hotd0gOK = (res?["ok"] as? Bool) == true
        } else {
            let r1 = asDict(hd_fid_grant(targetDir))
            if isNoReplyMessage(r1) { markNoReply() }
            let r2 = (r1?["ok"] as? Bool) == true ? r1 : asDict(hd_grant(targetDir))
            if isNoReplyMessage(r2) { markNoReply() }
            hotd0gOK = (r1?["ok"] as? Bool) == true || (r2?["ok"] as? Bool) == true
        }

        if hotd0gOK {
            lock.lock()
            grantedDirs.insert(targetDir)
            lock.unlock()
        }

        return wqOK || hotd0gOK
    }

    static func readData(at path: String) -> Data? {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        _ = grantAccess(for: std, requireWrite: false)

        if !isInCooldown() {
            let chunkSize: UInt64 = 131072
            var offset: UInt64 = 0
            var result = Data()
            var ok = false

            while true {
                guard let res = asDict(hd_read(std, offset, chunkSize)) else { break }
                if isNoReplyMessage(res) {
                    markNoReply()
                    break
                }
                guard (res["ok"] as? Bool) == true else { break }
                ok = true
                if let chunk = res["data"] as? Data, !chunk.isEmpty {
                    result.append(chunk)
                    offset += UInt64(chunk.count)
                    if UInt64(chunk.count) < chunkSize { break }
                } else if let nsChunk = res["data"] as? NSData, nsChunk.length > 0 {
                    let dataChunk = Data(referencing: nsChunk)
                    result.append(dataChunk)
                    offset += UInt64(dataChunk.count)
                    if UInt64(dataChunk.count) < chunkSize { break }
                } else {
                    break
                }
            }

            if ok {
                return result
            }
        }

        return try? Data(contentsOf: URL(fileURLWithPath: std), options: .mappedIfSafe)
    }

    @discardableResult
    static func writeData(_ data: Data, to path: String) -> Bool {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        guard !std.isEmpty else { return false }

        _ = grantAccess(for: std, requireWrite: true)

        let url = URL(fileURLWithPath: std)
        let dirURL = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        if ((try? data.write(to: url, options: .atomic)) != nil) {
            return true
        }

        let fd = Darwin.open(std, O_RDWR | O_CREAT | O_TRUNC, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var totalWritten = 0
        while totalWritten < data.count {
            let n = data.withUnsafeBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.write(fd, base.advanced(by: totalWritten), data.count - totalWritten)
            }
            if n > 0 {
                totalWritten += n
            } else {
                return false
            }
        }
        _ = Darwin.fsync(fd)
        return totalWritten == data.count
    }
}
