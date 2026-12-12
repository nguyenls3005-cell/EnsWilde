import Foundation
import UIKit
import Darwin
import CryptoKit

enum MGWorseQueryError: LocalizedError {
    case missingCacheFile
    case parseFailed
    case worseQueryDenied(path: String, errnoValue: Int32, detail: String)
    case writeFailed(path: String, written: Int, expected: Int, errnoValue: Int32?)
    case verifyFailed(detail: String)

    var errorDescription: String? {
        switch self {
        case .missingCacheFile:
            return "Không tìm thấy file MobileGestalt trên thiết bị."
        case .parseFailed:
            return "Không thể phân tích hoặc đóng gói dữ liệu Plist MobileGestalt."
        case .worseQueryDenied(let path, let err, let detail):
            let errText = err > 0 ? "errno \(err) (\(String(cString: strerror(err))))" : detail
            return "Worse Query từ chối quyền ghi tại \(path) [\(errText)]. Kiểm tra lại chứng chỉ/entitlements hoặc quyền truy cập sandbox."
        case .writeFailed(let path, let written, let expected, let err):
            if let err, err > 0 {
                return "Ghi \(path) thất bại (\(written)/\(expected) bytes) — errno \(err): \(String(cString: strerror(err)))."
            }
            return "Ghi \(path) thất bại (\(written)/\(expected) bytes)."
        case .verifyFailed(let detail):
            return "Kiểm tra sau khi ghi thất bại: \(detail)."
        }
    }
}

enum MobileGestaltApplyTask {
    static var onDeviceMGPath: String { MGURL.fsGestaltURL.path }

    private static func emitLog(_ message: String, onLogUpdate: @escaping (String) -> Void) async {
        await MainActor.run {
            GLOBAL_LOG.step(message)
            onLogUpdate(message)
        }
    }

    @discardableResult
    private static func grantViaWorseQuery(path: String, requireWrite: Bool) -> Bool {
        installWQGrantCallbackIfNeeded()
        let std = (path as NSString).standardizingPath
        let parent = (std as NSString).deletingLastPathComponent

        if !parent.isEmpty && parent != "/" {
            let (okParent, _, _) = wq.grantAccess(path: parent, requireWrite: requireWrite, allowFsgetpathFallback: true)
            if !okParent && requireWrite {
                let (pFd, _) = NativeWorseQuery.shared.grantViaFsgetpath(
                    targetFile: parent,
                    requireWrite: true,
                    allowRecursiveWq: true
                )
                if pFd >= 0 { Darwin.close(Int32(truncatingIfNeeded: pFd)) }
            }
        }

        let (okTarget, _, _) = wq.grantAccess(path: std, requireWrite: requireWrite, allowFsgetpathFallback: true)
        if okTarget {
            return true
        }

        if requireWrite {
            let (fd, _) = NativeWorseQuery.shared.grantViaFsgetpath(
                targetFile: std,
                requireWrite: true,
                allowRecursiveWq: true
            )
            if fd >= 0 {
                Darwin.close(Int32(truncatingIfNeeded: fd))
                return true
            }
        }

        return false
    }

    private static func ensureAccess(includeTargetFile: Bool = true) throws {
        let targetURL = MGURL.fsGestaltURL
        let dir = targetURL.deletingLastPathComponent().path

        let dirGranted = grantViaWorseQuery(path: dir, requireWrite: true) || wq.hasActiveAccess(path: dir)
        if includeTargetFile {
            let fileGranted = grantViaWorseQuery(path: targetURL.path, requireWrite: true)
            if !dirGranted && !fileGranted && !FileManager.default.isReadableFile(atPath: targetURL.path) {
                throw MGWorseQueryError.worseQueryDenied(
                    path: targetURL.path,
                    errnoValue: EACCES,
                    detail: "không xin được quyền qua Worse Query"
                )
            }
        } else if !dirGranted && !FileManager.default.isReadableFile(atPath: dir) {
            throw MGWorseQueryError.worseQueryDenied(
                path: dir,
                errnoValue: EACCES,
                detail: "không xin được quyền thư mục qua Worse Query"
            )
        }
    }

    private static func openWritableMGFileDescriptor(at path: String, createIfMissing: Bool = false) -> (fd: Int32, errnoValue: Int32) {
        let stdPath = (path as NSString).standardizingPath
        _ = grantViaWorseQuery(path: stdPath, requireWrite: true)

        let flags: Int32 = createIfMissing ? (O_RDWR | O_CREAT) : O_RDWR
        let mode: mode_t = S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH

        let fd = createIfMissing ? Darwin.open(stdPath, flags, mode) : Darwin.open(stdPath, flags)
        let errNo: Int32 = fd >= 0 ? 0 : errno
        return (fd, errNo)
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func saveVerifiedBackup(data: Data, to url: URL, shaURL: URL? = nil) throws {
        try data.write(to: url, options: .atomic)
        let digest = sha256Hex(data)
        let readback = try Data(contentsOf: url)
        guard readback == data, sha256Hex(readback) == digest else {
            throw MGWorseQueryError.verifyFailed(detail: "backup không khớp SHA-256")
        }
        if let shaURL {
            try Data(digest.utf8).write(to: shaURL, options: .atomic)
        }
    }

    static func applyGestalt(store: GestaltStore, onLogUpdate: @escaping (String) -> Void) async throws {
        try ensureAccess(includeTargetFile: true)

        let liveURL = MGURL.fsGestaltURL
        guard FileManager.default.fileExists(atPath: liveURL.path) else {
            throw MGWorseQueryError.missingCacheFile
        }

        await emitLog(L("mg_log_reading"), onLogUpdate: onLogUpdate)
        let liveData: Data
        do {
            liveData = try Data(contentsOf: liveURL)
        } catch {
            let nsErr = error as NSError
            throw MGWorseQueryError.worseQueryDenied(
                path: liveURL.path,
                errnoValue: Int32(nsErr.code),
                detail: nsErr.localizedDescription
            )
        }

        guard let liveDict = try PropertyListSerialization.propertyList(
            from: liveData,
            options: [.mutableContainersAndLeaves],
            format: nil
        ) as? NSMutableDictionary else {
            throw MGWorseQueryError.parseFailed
        }

        try saveVerifiedBackup(data: liveData, to: MGURL.preApplyGestaltURL)
        _ = try mgEnsureOriginalBackupWithVault(liveData: liveData)

        let candidateDict = NSMutableDictionary(dictionary: liveDict)

        if let liveCacheData = liveDict["CacheData"] as? Data,
           let storeCacheData = store.mgCurrentDict["CacheData"] as? Data,
           liveCacheData.count == storeCacheData.count {
            var patchedData = liveCacheData
            var patchedBytes = 0
            patchedData.withUnsafeMutableBytes { dstBuf in
                storeCacheData.withUnsafeBytes { srcBuf in
                    guard let dst = dstBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let src = srcBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                    let byteCount = min(dstBuf.count, srcBuf.count)
                    for i in 0..<byteCount where dst[i] != src[i] {
                        dst[i] = src[i]
                        patchedBytes += 1
                    }
                }
            }
            candidateDict["CacheData"] = patchedData
            await emitLog(String(format: L("mg_log_patched_bytes"), patchedBytes), onLogUpdate: onLogUpdate)
        }

        let liveExtra: NSMutableDictionary = {
            if let existing = liveDict["CacheExtra"] as? NSMutableDictionary { return existing }
            if let dict = liveDict["CacheExtra"] as? [String: Any] { return NSMutableDictionary(dictionary: dict) }
            return NSMutableDictionary()
        }()

        if let storeExtra = store.mgCurrentDict["CacheExtra"] as? NSDictionary {
            let allowedExtraKeys: [String] = [
                MGKey.artwork, MGKey.island,
                MGKey.productType, MGKey.regionCode, MGKey.regionSysconfig,
                MGKey.regModelNumber, MGKey.modelNameOuter1, MGKey.modelNameOuter2,
                MGKey.liquidGlassLowPower, MGKey.AOTime, MGKey.AOD,
                MGKey.AODVibrancy, MGKey.chargeLim, MGKey.bootChime, MGKey.intInstall,
                MGKey.intBuild, MGKey.srd, MGKey.crashDet, MGKey.pwm, MGKey.appPencil,
                MGKey.camButton, MGKey.grapPefr, MGKey.actButton, MGKey.tapToWake,
                MGKey.stageMgr,
                "A62OafQ85EJAiiqKn4agtg", "a3n5T9sFtlyQ74NEp9ESxg", "O/7gbXWA5X2IRPVtDRU+bw",
                "rb2tKZxlj0Gm2tBmUQSLqQ", "M1n2sAqf33NAOgZRGxQYBA", "XNCjqOupLM/S8fNyxRNQTA",
                "YgYIIViDt1kgzyIsIV61vA", "U+73bmG4kBGj6kpreQXUTQ",
                "h63QSdBCiT/z0WU6rdQv6Q", "yK+xavymRGZ3xWc1tb8XDg"
            ] + MGKey.ipadosCacheEx

            for key in allowedExtraKeys {
                if let newVal = storeExtra[key] {
                    liveExtra[key] = newVal
                } else {
                    liveExtra.removeObject(forKey: key)
                }
            }
        }

        for blocked in ["RegionInfo", "green-tea", "not-green-tea", "wapi"] {
            liveExtra.removeObject(forKey: blocked)
        }
        candidateDict["CacheExtra"] = liveExtra

        guard PropertyListSerialization.propertyList(candidateDict, isValidFor: .binary) else {
            throw MGWorseQueryError.parseFailed
        }
        let finalData = try PropertyListSerialization.data(fromPropertyList: candidateDict, format: .binary, options: 0)

        await emitLog(L("mg_log_writing"), onLogUpdate: onLogUpdate)
        let opened = openWritableMGFileDescriptor(at: onDeviceMGPath, createIfMissing: false)
        guard opened.fd >= 0 else {
            throw MGWorseQueryError.worseQueryDenied(
                path: onDeviceMGPath,
                errnoValue: opened.errnoValue,
                detail: "không mở được file để ghi qua Worse Query"
            )
        }
        let fd = opened.fd
        defer { Darwin.close(fd) }

        let oldSize = Darwin.lseek(fd, 0, SEEK_END)
        let written = finalData.withUnsafeBytes { ptr -> Int in
            guard let base = ptr.baseAddress else { return -1 }
            return Darwin.pwrite(fd, base, finalData.count, 0)
        }
        guard written == finalData.count else {
            throw MGWorseQueryError.writeFailed(
                path: onDeviceMGPath,
                written: written,
                expected: finalData.count,
                errnoValue: errno
            )
        }

        if oldSize > off_t(finalData.count) {
            Darwin.ftruncate(fd, off_t(finalData.count))
        }
        if Darwin.fcntl(fd, F_FULLFSYNC) == -1 {
            Darwin.fsync(fd)
        }

        let readback = try Data(contentsOf: liveURL)
        guard readback == finalData else {
            throw MGWorseQueryError.verifyFailed(detail: "dữ liệu đọc lại không khớp")
        }

        store.mgCurrentDict = NSMutableDictionary(dictionary: candidateDict)
        await emitLog(L("mg_log_write_success"), onLogUpdate: onLogUpdate)
    }

    static func restoreGestalt(onLogUpdate: @escaping (String) -> Void) async throws {
        try ensureAccess(includeTargetFile: true)

        let liveURL = MGURL.fsGestaltURL
        if !FileManager.default.fileExists(atPath: MGURL.savedGestaltURL.path),
           mgHasSyncedSystemVault(),
           let vaultData = try? Data(contentsOf: MGURL.systemVaultGestaltURL) {
            try? mgSaveOriginalBackupWithDigest(vaultData)
        }

        if FileManager.default.fileExists(atPath: MGURL.savedGestaltURL.path) {
            await emitLog(L("mg_log_reading"), onLogUpdate: onLogUpdate)
            let savedData = try Data(contentsOf: MGURL.savedGestaltURL)
            if let shaData = try? Data(contentsOf: MGURL.savedGestaltSHA256URL),
               let expectedHash = String(data: shaData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !expectedHash.isEmpty,
               sha256Hex(savedData) != expectedHash {
                throw MGWorseQueryError.verifyFailed(detail: "SHA-256 file backup không khớp")
            }

            await emitLog(L("mg_log_writing"), onLogUpdate: onLogUpdate)
            let opened = openWritableMGFileDescriptor(at: onDeviceMGPath, createIfMissing: true)
            guard opened.fd >= 0 else {
                throw MGWorseQueryError.worseQueryDenied(
                    path: onDeviceMGPath,
                    errnoValue: opened.errnoValue,
                    detail: "không mở được file để khôi phục qua Worse Query"
                )
            }
            let fd = opened.fd
            defer { Darwin.close(fd) }

            let oldSize = Darwin.lseek(fd, 0, SEEK_END)
            let written = savedData.withUnsafeBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.pwrite(fd, base, savedData.count, 0)
            }
            guard written == savedData.count else {
                throw MGWorseQueryError.writeFailed(
                    path: onDeviceMGPath,
                    written: written,
                    expected: savedData.count,
                    errnoValue: errno
                )
            }

            if oldSize > off_t(savedData.count) {
                Darwin.ftruncate(fd, off_t(savedData.count))
            }
            if Darwin.fcntl(fd, F_FULLFSYNC) == -1 {
                Darwin.fsync(fd)
            }

            let readback = try Data(contentsOf: liveURL)
            guard readback == savedData else {
                throw MGWorseQueryError.verifyFailed(detail: "dữ liệu khôi phục đọc lại không khớp")
            }

            if let dict = try? PropertyListSerialization.propertyList(
                from: savedData,
                options: [.mutableContainersAndLeaves],
                format: nil
            ) as? NSMutableDictionary {
                GestaltStore.shared.mgCurrentDict = dict
            }

            await emitLog(L("mg_log_restored"), onLogUpdate: onLogUpdate)
            return
        }

        if FileManager.default.fileExists(atPath: onDeviceMGPath) {
            try FileManager.default.removeItem(atPath: onDeviceMGPath)
            await emitLog(L("mg_log_restored"), onLogUpdate: onLogUpdate)
        }
    }
}
