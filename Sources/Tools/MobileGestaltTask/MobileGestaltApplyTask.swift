import Foundation
import UIKit
import Darwin
import CryptoKit

enum MobileGestaltApplyTask {
    static var onDeviceMGPath: String { MGURL.fsGestaltURL.path }

    private static func emitStep(_ message: String, onLogUpdate: @escaping (String) -> Void) async {
        await MainActor.run {
            GLOBAL_LOG.step(message)
            onLogUpdate(message)
        }
    }

    private static func emitDetail(_ message: String, onLogUpdate: @escaping (String) -> Void) async {
        await MainActor.run {
            GLOBAL_LOG.step(message)
            onLogUpdate(message)
        }
    }

    private static func mgAuthError(path: String, errNo: Int32, note: String) -> NSError {
        let errDesc = errNo > 0 ? "errno \(errNo) (\(String(cString: strerror(errNo))))" : note
        return NSError(
            domain: "MG",
            code: errNo > 0 ? Int(errNo) : -1,
            userInfo: [
                NSLocalizedDescriptionKey: "Chứng chỉ ký thiếu quyền (entitlements) hoặc ký sai / Sandbox từ chối quyền tại \(path) [\(errDesc)]."
            ]
        )
    }

    private static func ensureAccess() throws {
        installWQGrantCallbackIfNeeded()
        let path = MGURL.fsGestaltURL.path
        let dir = MGURL.fsGestaltURL.deletingLastPathComponent().path

        if !wq.hasActiveAccess(path: dir) {
            _ = wq.grantAccess(path: dir, requireWrite: true, allowFsgetpathFallback: true)
        }
        let (okFile, _, msg) = wq.grantAccess(path: path, requireWrite: true, allowFsgetpathFallback: true)
        if !okFile && !FileManager.default.isReadableFile(atPath: path) {
            throw mgAuthError(path: path, errNo: EACCES, note: msg.isEmpty ? "Worse Query không cấp được quyền" : msg)
        }
    }

    private static func openMGFile(at path: String, createIfMissing: Bool) throws -> Int32 {
        let std = (path as NSString).standardizingPath
        let parent = (std as NSString).deletingLastPathComponent
        _ = wq.grantAccess(path: parent, requireWrite: true, allowFsgetpathFallback: true)
        _ = wq.grantAccess(path: std, requireWrite: true, allowFsgetpathFallback: true)

        let flags: Int32 = createIfMissing ? (O_RDWR | O_CREAT) : O_RDWR
        let mode: mode_t = S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH
        var fd = createIfMissing ? Darwin.open(std, flags, mode) : Darwin.open(std, flags)
        if fd < 0 {
            let (fsFd, _) = NativeWorseQuery.shared.grantViaFsgetpath(targetFile: std, requireWrite: true, allowRecursiveWq: true)
            if fsFd >= 0 { Darwin.close(Int32(truncatingIfNeeded: fsFd)) }
            fd = createIfMissing ? Darwin.open(std, flags, mode) : Darwin.open(std, flags)
        }
        guard fd >= 0 else {
            throw mgAuthError(path: std, errNo: errno, note: "open thất bại")
        }
        return fd
    }

    private static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func saveVerifiedBackup(data: Data, to url: URL, shaURL: URL? = nil) throws {
        try data.write(to: url, options: .atomic)
        let digest = sha256Hex(data)
        let readback = try Data(contentsOf: url)
        guard readback == data, sha256Hex(readback) == digest else {
            throw NSError(domain: "MG", code: -10, userInfo: [NSLocalizedDescriptionKey: L("mg_verify_failed")])
        }
        if let shaURL {
            try Data(digest.utf8).write(to: shaURL, options: .atomic)
        }
    }

    static func applyGestalt(store: GestaltStore, onLogUpdate: @escaping (String) -> Void) async throws {
        try ensureAccess()

        let liveURL = MGURL.fsGestaltURL
        guard FileManager.default.fileExists(atPath: liveURL.path) else {
            let msg = L("mg_err_cache_missing")
            await MainActor.run { GLOBAL_LOG.error(msg) }
            throw NSError(domain: "MG", code: -404, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        await emitStep(L("mg_log_reading"), onLogUpdate: onLogUpdate)
        let liveData = try Data(contentsOf: liveURL)
        guard let liveDict = try PropertyListSerialization.propertyList(
            from: liveData,
            options: [.mutableContainersAndLeaves],
            format: nil
        ) as? NSMutableDictionary else {
            let msg = L("mg_err_parse_failed")
            await MainActor.run { GLOBAL_LOG.error(msg) }
            throw NSError(domain: "MG", code: -8, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        try saveVerifiedBackup(data: liveData, to: MGURL.preApplyGestaltURL)
        _ = try mgEnsureOriginalBackupWithVault(liveData: liveData)

        let candidateDict = NSMutableDictionary(dictionary: liveDict)

        await emitStep(L("mg_log_syncing_cachedata"), onLogUpdate: onLogUpdate)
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
            await emitDetail(String(format: L("mg_log_patched_bytes"), patchedBytes), onLogUpdate: onLogUpdate)
        } else {
            await emitDetail(L("mg_log_cache_size_mismatch"), onLogUpdate: onLogUpdate)
        }

        await emitStep(L("mg_log_syncing_cacheextra"), onLogUpdate: onLogUpdate)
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
            let msg = L("mg_err_parse_failed")
            await MainActor.run { GLOBAL_LOG.error(msg) }
            throw NSError(domain: "MG", code: -9, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        let finalData = try PropertyListSerialization.data(fromPropertyList: candidateDict, format: .binary, options: 0)
        await emitDetail(String(format: L("mg_log_new_size"), finalData.count, liveData.count), onLogUpdate: onLogUpdate)

        await emitStep(L("mg_log_writing"), onLogUpdate: onLogUpdate)
        let fd = try openMGFile(at: onDeviceMGPath, createIfMissing: false)
        defer { Darwin.close(fd) }

        let oldSize = Darwin.lseek(fd, 0, SEEK_END)
        let written = finalData.withUnsafeBytes { ptr -> Int in
            guard let base = ptr.baseAddress else { return -1 }
            return Darwin.pwrite(fd, base, finalData.count, 0)
        }
        guard written == finalData.count else {
            let msg = String(format: L("mg_err_pwrite_failed"), written, finalData.count)
            await MainActor.run { GLOBAL_LOG.error(msg) }
            throw NSError(domain: "MG", code: -21, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        if oldSize > off_t(finalData.count) {
            Darwin.ftruncate(fd, off_t(finalData.count))
        }
        if Darwin.fcntl(fd, F_FULLFSYNC) == -1 {
            Darwin.fsync(fd)
            await emitDetail(L("mg_log_fullfsync_failed"), onLogUpdate: onLogUpdate)
        } else {
            await emitDetail(L("mg_log_fullfsync_success"), onLogUpdate: onLogUpdate)
        }

        let readback = try Data(contentsOf: liveURL)
        guard readback == finalData else {
            let msg = L("mg_verify_failed")
            await MainActor.run { GLOBAL_LOG.error(msg) }
            throw NSError(domain: "MG", code: -22, userInfo: [NSLocalizedDescriptionKey: msg])
        }

        store.mgCurrentDict = NSMutableDictionary(dictionary: candidateDict)

        let doneMsg = L("mg_log_write_success")
        await MainActor.run {
            GLOBAL_LOG.success(doneMsg)
            onLogUpdate(doneMsg)
        }
    }

    static func restoreGestalt(onLogUpdate: @escaping (String) -> Void) async throws {
        try ensureAccess()

        let liveURL = MGURL.fsGestaltURL
        if !FileManager.default.fileExists(atPath: MGURL.savedGestaltURL.path),
           mgHasSyncedSystemVault(),
           let vaultData = try? Data(contentsOf: MGURL.systemVaultGestaltURL) {
            try? mgSaveOriginalBackupWithDigest(vaultData)
        }

        if FileManager.default.fileExists(atPath: MGURL.savedGestaltURL.path) {
            await emitStep(L("mg_log_reading"), onLogUpdate: onLogUpdate)
            let savedData = try Data(contentsOf: MGURL.savedGestaltURL)
            if let shaData = try? Data(contentsOf: MGURL.savedGestaltSHA256URL),
               let expectedHash = String(data: shaData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !expectedHash.isEmpty {
                guard sha256Hex(savedData) == expectedHash else {
                    let msg = L("mg_verify_failed")
                    await MainActor.run { GLOBAL_LOG.error(msg) }
                    throw NSError(domain: "MG", code: -30, userInfo: [NSLocalizedDescriptionKey: msg])
                }
            }

            await emitStep(L("mg_log_writing"), onLogUpdate: onLogUpdate)
            let fd = try openMGFile(at: onDeviceMGPath, createIfMissing: true)
            defer { Darwin.close(fd) }

            let oldSize = Darwin.lseek(fd, 0, SEEK_END)
            let written = savedData.withUnsafeBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.pwrite(fd, base, savedData.count, 0)
            }
            guard written == savedData.count else {
                let msg = String(format: L("mg_err_pwrite_failed"), written, savedData.count)
                await MainActor.run { GLOBAL_LOG.error(msg) }
                throw NSError(domain: "MG", code: -32, userInfo: [NSLocalizedDescriptionKey: msg])
            }
            if oldSize > off_t(savedData.count) {
                Darwin.ftruncate(fd, off_t(savedData.count))
            }
            if Darwin.fcntl(fd, F_FULLFSYNC) == -1 {
                Darwin.fsync(fd)
            }

            let readback = try Data(contentsOf: liveURL)
            guard readback == savedData else {
                let msg = L("mg_verify_failed")
                await MainActor.run { GLOBAL_LOG.error(msg) }
                throw NSError(domain: "MG", code: -33, userInfo: [NSLocalizedDescriptionKey: msg])
            }

            if let dict = try? PropertyListSerialization.propertyList(
                from: savedData,
                options: [.mutableContainersAndLeaves],
                format: nil
            ) as? NSMutableDictionary {
                GestaltStore.shared.mgCurrentDict = dict
            }

            let doneMsg = L("mg_log_restored")
            await MainActor.run {
                GLOBAL_LOG.success(doneMsg)
                onLogUpdate(doneMsg)
            }
            return
        }

        if FileManager.default.fileExists(atPath: onDeviceMGPath) {
            try FileManager.default.removeItem(atPath: onDeviceMGPath)
            let doneMsg = L("mg_log_restored")
            await MainActor.run {
                GLOBAL_LOG.success(doneMsg)
                onLogUpdate(doneMsg)
            }
        }
    }
}
