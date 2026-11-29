import Foundation
import SwiftUI
import Combine
import Darwin
import ZIPFoundation
import AirliftFFI

private enum RunnerFileError: LocalizedError {
    case unreadableFile(String, Int32)
    case emptyOrInvalidPackage(String)

    var errorDescription: String? {
        switch self {
        case .unreadableFile(let path, let code):
            return "Không đọc được file \(path) (errno: \(code))"
        case .emptyOrInvalidPackage(let reason):
            return "File gói không hợp lệ hoặc rỗng: \(reason)"
        }
    }
}

private enum RunnerSandboxHelper {
    static func candidatePaths(for rawPath: String) -> [String] {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let std = (trimmed as NSString).standardizingPath
        var list: [String] = [std]

        if std.hasPrefix("/private/var/") {
            list.append("/" + String(std.dropFirst("/private/".count)))
        } else if std.hasPrefix("/var/") {
            list.append("/private" + std)
        }

        var unique: [String] = []
        for p in list where !unique.contains(p) {
            unique.append(p)
        }
        return unique
    }

    @discardableResult
    static func grantReadAccess(for path: String) -> String? {
        for p in candidatePaths(for: path) {
            let parent = (p as NSString).deletingLastPathComponent
            if !parent.isEmpty && parent != "/" {
                _ = wq.grantAccess(path: parent, requireWrite: false, allowFsgetpathFallback: true)
            }
            let r = wq.grantAccess(path: p, requireWrite: false, allowFsgetpathFallback: true)
            if r.0 || FileManager.default.isReadableFile(atPath: p) {
                return p
            }
            let (fd, _) = NativeWorseQuery.shared.grantViaFsgetpath(
                targetFile: p,
                requireWrite: false,
                allowRecursiveWq: true
            )
            if fd >= 0 {
                Darwin.close(Int32(truncatingIfNeeded: fd))
                return p
            }
        }
        return candidatePaths(for: path).first
    }

    static func readData(at rawPath: String) throws -> Data {
        let grantedPath = grantReadAccess(for: rawPath) ?? rawPath
        let pathsToTry = candidatePaths(for: grantedPath) + candidatePaths(for: rawPath)
        var lastErrno: Int32 = EACCES

        for path in pathsToTry {
            let fd = Darwin.open(path, O_RDONLY)
            if fd >= 0 {
                defer { Darwin.close(Int32(truncatingIfNeeded: fd)) }
                var st = stat()
                if fstat(fd, &st) == 0, st.st_size >= 0 {
                    let total = Int(st.st_size)
                    if total == 0 {
                        return Data()
                    }
                    var buffer = [UInt8](repeating: 0, count: total)
                    var offset = 0
                    while offset < total {
                        let n = buffer.withUnsafeMutableBytes { rawBuf -> Int in
                            guard let base = rawBuf.baseAddress else { return -1 }
                            return Darwin.read(fd, base.advanced(by: offset), total - offset)
                        }
                        if n > 0 {
                            offset += n
                        } else if n == 0 {
                            break
                        } else {
                            let err = errno
                            if err == EINTR { continue }
                            lastErrno = err
                            break
                        }
                    }
                    if offset == total {
                        return Data(buffer)
                    }
                }
            } else {
                lastErrno = errno
            }

            if let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe), !data.isEmpty {
                return data
            }
        }

        throw RunnerFileError.unreadableFile(rawPath, lastErrno)
    }

    static func extractPackagePayload(from pkgURL: URL) throws -> (payloadData: Data, bundleID: String?, relativeDestPath: String?) {
        let rawData = try readData(at: pkgURL.path)
        guard !rawData.isEmpty else {
            throw RunnerFileError.emptyOrInvalidPackage("Dữ liệu 0 byte")
        }

        let magic3105 = Data("3105PATCH ".utf8)
        if rawData.starts(with: magic3105) {
            let plistData = Data(rawData.dropFirst(magic3105.count))
            guard let plist = try? PropertyListSerialization.propertyList(
                from: plistData,
                options: [],
                format: nil
            ) as? [String: Any] else {
                throw RunnerFileError.emptyOrInvalidPackage("Không đọc được bplist trong gói .3105")
            }

            let pkgID = (plist["packageID"] as? String) ?? "unknown"
            let isProtected = (plist["isPasswordProtected"] as? Bool) ?? false
            let wrappedKey = (plist["wrappedContentKey"] as? Data) ?? Data()
            if isProtected || !wrappedKey.isEmpty {
                throw RunnerFileError.emptyOrInvalidPackage("Gói .3105 (\(pkgID)) được mã hóa khóa và cần khóa giải mã riêng")
            }

            guard let payload = plist["encryptedPayload"] as? Data, !payload.isEmpty else {
                throw RunnerFileError.emptyOrInvalidPackage("Gói .3105 (\(pkgID)) không có dữ liệu payload")
            }

            let bid = (plist["bundleID"] as? String) ?? (plist["bundleId"] as? String)
            let rel = (plist["relativeDestPath"] as? String) ?? (plist["targetFile"] as? String)
            return (payload, bid, rel)
        }

        if let jsonObj = try? JSONSerialization.jsonObject(with: rawData) as? [String: Any],
           let b64 = jsonObj["payloadBase64"] as? String,
           let decodedPayload = Data(base64Encoded: b64),
           !decodedPayload.isEmpty {
            let bid = (jsonObj["bundleID"] as? String) ?? (jsonObj["bundleId"] as? String)
            let rel = (jsonObj["relativeDestPath"] as? String) ?? (jsonObj["targetFile"] as? String) ?? (jsonObj["destPath"] as? String)
            return (decodedPayload, bid, rel)
        }

        let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("pkg_read_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let copiedPkg = tempRoot.appendingPathComponent(pkgURL.lastPathComponent.isEmpty ? "package.ens" : pkgURL.lastPathComponent)
        try rawData.write(to: copiedPkg)

        let unzipDir = tempRoot.appendingPathComponent("unzipped", isDirectory: true)
        if (try? FileManager.default.unzipItem(at: copiedPkg, to: unzipDir)) != nil {
            var detectedBundleID: String?
            var detectedRelPath: String?
            var payloadCandidate: URL?

            let enumerator = FileManager.default.enumerator(at: unzipDir, includingPropertiesForKeys: [.isRegularFileKey])
            while let fileURL = enumerator?.nextObject() as? URL {
                let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
                guard vals?.isRegularFile == true else { continue }

                let lowerName = fileURL.lastPathComponent.lowercased()
                if lowerName.hasSuffix(".json") || lowerName.hasSuffix(".plist") {
                    if let metaData = try? Data(contentsOf: fileURL) {
                        if let json = try? JSONSerialization.jsonObject(with: metaData) as? [String: Any] {
                            detectedBundleID = detectedBundleID ?? (json["bundleID"] as? String) ?? (json["bundleId"] as? String)
                            detectedRelPath = detectedRelPath ?? (json["targetFile"] as? String) ?? (json["relativeDestPath"] as? String) ?? (json["destPath"] as? String)
                        } else if let plist = try? PropertyListSerialization.propertyList(from: metaData, format: nil) as? [String: Any] {
                            detectedBundleID = detectedBundleID ?? (plist["bundleID"] as? String) ?? (plist["bundleId"] as? String)
                            detectedRelPath = detectedRelPath ?? (plist["targetFile"] as? String) ?? (plist["relativeDestPath"] as? String) ?? (plist["destPath"] as? String)
                        }
                    }
                    continue
                }

                if payloadCandidate == nil || lowerName.contains("payload") || lowerName.hasSuffix(".binarycookies") || lowerName.hasSuffix(".plist") {
                    payloadCandidate = fileURL
                }
            }

            if let targetURL = payloadCandidate {
                let payload = try Data(contentsOf: targetURL)
                if !payload.isEmpty {
                    return (payload, detectedBundleID, detectedRelPath)
                }
            }
        }

        return (rawData, nil, nil)
    }
}

@MainActor
class ToolRunner: ObservableObject {
    @Published var state: ToolState = .idle

    private let stepDelayNs: UInt64 = 1_000_000_000

    private func paceStep() async {
        guard !Task.isCancelled else { return }
        try? await Task.sleep(nanoseconds: stepDelayNs)
    }

    nonisolated static func normalizeRelativePath(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix("/") {
            cleaned.removeFirst()
        }
        let parts = cleaned.components(separatedBy: "/").filter { !$0.isEmpty }
        var result: [String] = []
        var i = 0
        while i < parts.count {
            if i + 3 < parts.count,
               parts[i] == parts[i + 2],
               parts[i + 1] == parts[i + 3] {
                result.append(parts[i])
                result.append(parts[i + 1])
                i += 4
            } else if i + 1 < parts.count,
                      parts[i] == parts[i + 1] {
                result.append(parts[i])
                i += 2
            } else {
                result.append(parts[i])
                i += 1
            }
        }
        return result.joined(separator: "/")
    }

    nonisolated static func normalizeFullDestinationPath(_ fullPath: String) -> String {
        let std = (fullPath as NSString).standardizingPath
        let parts = std.components(separatedBy: "/")
        var result: [String] = []
        var i = 0
        while i < parts.count {
            if i + 3 < parts.count,
               !parts[i].isEmpty,
               parts[i] == parts[i + 2],
               parts[i + 1] == parts[i + 3] {
                result.append(parts[i])
                result.append(parts[i + 1])
                i += 4
            } else if i + 1 < parts.count,
                      !parts[i].isEmpty,
                      parts[i] == parts[i + 1] {
                result.append(parts[i])
                i += 2
            } else {
                result.append(parts[i])
                i += 1
            }
        }
        let joined = result.joined(separator: "/")
        return std.hasPrefix("/") && !joined.hasPrefix("/") ? "/" + joined : joined
    }

    func applyAll(
        isSystemReady: Bool,
        store: ToolStore,
        walletStore: AppleWalletStore,
        themeStore: PasscodeThemeStore,
        featureFlagsStore: FeatureFlagsStore,
        onLogUpdate: @escaping (String) -> Void
    ) async {
        GLOBAL_LOG.beginNewSession(header: "=== Phiên chạy mới: \(DateFormatter.localizedString(from: Date(), dateStyle: .short, timeStyle: .medium)) ===")

        guard isSystemReady else {
            let msg = "System not ready. Check Pairing & VPN."
            state = .failed(msg)
            onLogUpdate("Chạy không thành công")
            onLogUpdate("Chi tiết lỗi: \(msg)")
            return
        }

        state = .running
        onLogUpdate("Starting tweaks...")
        await paceStep()

        do {
            if store.replaceMobileGestaltEnabled {
                onLogUpdate(">> Applying MobileGestalt...")
                try await MobileGestaltApplyTask.applyGestalt(store: GestaltStore.shared, onLogUpdate: onLogUpdate)
                onLogUpdate(">> MobileGestalt Done.")
                await paceStep()
            }

            if themeStore.passcodeThemeEnabled {
                onLogUpdate(">> Applying Passcode Theme...")
                let selectedTheme = themeStore.getSelectedTheme() ?? PasscodeTheme(name: "Default")
                let vm = PasscodeThemeViewModel(store: themeStore)
                try await vm.applyTheme(selectedTheme, store: store, onLogUpdate: onLogUpdate)
                onLogUpdate(">> Passcode Theme Done.")
                await paceStep()
            }

            if walletStore.appleWalletEnabled {
                onLogUpdate(">> Applying Apple Wallet...")
                try await AppleWalletTask.run(store: store, walletStore: walletStore, onLogUpdate: onLogUpdate)
                onLogUpdate(">> Wallet Done.")
                await paceStep()
            }

            if store.configTweaksEnabled {
                onLogUpdate(">> Applying Config Tweaks...")
                try await ConfigTweaksApplyTask.apply(store: store, onLogUpdate: onLogUpdate)
                onLogUpdate(">> Config Tweaks Done.")
                await paceStep()
            }

            if store.disableCallRecordingSoundEnabled {
                onLogUpdate(">> Applying Disable Call Recording Sound...")
                let vm = DisableCallRecordingSoundViewModel()
                try await vm.apply(store: store, onLogUpdate: onLogUpdate)
                onLogUpdate(">> Disable Call Recording Sound Done.")
                await paceStep()
            }

            let zPatch = zPatchStore.shared
            if zPatch.isTweakEnabled || zPatch.pendingApply || zPatch.patches.contains(where: { $0.pendingRevert }) {
                onLogUpdate(">> Applying zPatch Custom...")
                try applyZPatchDirectly(store: zPatch, onLog: onLogUpdate)
                onLogUpdate(">> zPatch Custom Done.")
                await paceStep()
            }

            state = .success
            onLogUpdate("All tweaks applied successfully.")

        } catch {
            let reason = error.localizedDescription.isEmpty ? "Lỗi không xác định" : error.localizedDescription
            state = .failed(reason)
            onLogUpdate("Chạy không thành công")
            onLogUpdate("Chi tiết lỗi: \(reason)")
        }
    }

    private func applyZPatchDirectly(store: zPatchStore, onLog: @escaping (String) -> Void) throws {
        let fm = FileManager.default
        let activeIndices = store.patches.indices.filter { store.patches[$0].isEnabled || store.patches[$0].pendingRevert }

        guard !activeIndices.isEmpty else {
            onLog("[zPatch] Không có patch nào đang bật.")
            return
        }

        var updatedPatches = store.patches

        for idx in activeIndices {
            var patch = updatedPatches[idx]
            let cleanRel = Self.normalizeRelativePath(patch.relativeDestPath)
            patch.relativeDestPath = cleanRel

            let containerPath = resolveContainerPath(for: patch, onLog: onLog)
            guard !containerPath.isEmpty else {
                throw NSError(
                    domain: "zPatchCustom",
                    code: -51,
                    userInfo: [NSLocalizedDescriptionKey: "[zPatch] Không tìm thấy thư mục container cho \(patch.bundleID)"]
                )
            }

            let rawDest = (containerPath as NSString).appendingPathComponent(cleanRel)
            let destPath = Self.normalizeFullDestinationPath(rawDest)
            let destDir = (destPath as NSString).deletingLastPathComponent
            patch.cachedDestinationPath = destPath

            if patch.pendingRevert {
                guard let backupPath = patch.backupPath, fm.fileExists(atPath: backupPath) else {
                    throw NSError(
                        domain: "zPatchCustom",
                        code: -52,
                        userInfo: [NSLocalizedDescriptionKey: "[zPatch] Không có file backup để Revert cho \(patch.bundleID)"]
                    )
                }
                let backupData = try RunnerSandboxHelper.readData(at: backupPath)
                try overwriteFileViaPwrite(data: backupData, destPath: destPath, destDir: destDir)
                patch.pendingRevert = false
                updatedPatches[idx] = patch
                onLog("[zPatch] Đã Revert thành công: \(destPath) (\(backupData.count) bytes)")
                continue
            }

            guard !patch.sourcePath.isEmpty else {
                throw NSError(
                    domain: "zPatchCustom",
                    code: -53,
                    userInfo: [NSLocalizedDescriptionKey: "[zPatch] Chưa chọn file nguồn cho \(patch.bundleID)"]
                )
            }

            let ext = URL(fileURLWithPath: patch.sourcePath).pathExtension.lowercased()
            let sourceData: Data
            if ext == "ens" || ext == "3105" {
                let extracted = try RunnerSandboxHelper.extractPackagePayload(from: URL(fileURLWithPath: patch.sourcePath))
                sourceData = extracted.payloadData
            } else {
                sourceData = try RunnerSandboxHelper.readData(at: patch.sourcePath)
            }

            guard !sourceData.isEmpty else {
                throw NSError(
                    domain: "zPatchCustom",
                    code: -54,
                    userInfo: [NSLocalizedDescriptionKey: "[zPatch] Dữ liệu nguồn rỗng cho \(patch.bundleID)"]
                )
            }

            if !patch.hasInitialBackup {
                if let origData = try? RunnerSandboxHelper.readData(at: destPath), !origData.isEmpty {
                    let backupDir = URL.documentsDirectory.appendingPathComponent("zPatchBackups", isDirectory: true)
                    try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
                    let backupURL = backupDir.appendingPathComponent("\(patch.id.uuidString)_backup.bin")
                    try origData.write(to: backupURL, options: .atomic)
                    patch.backupPath = backupURL.path
                    patch.hasInitialBackup = true
                }
            }

            try overwriteFileViaPwrite(data: sourceData, destPath: destPath, destDir: destDir)
            updatedPatches[idx] = patch
            onLog("[zPatch] Ghi đè thành công: \(destPath) (\(sourceData.count) bytes)")
        }

        store.patches = updatedPatches
        store.pendingApply = false
        store.savePatches()
    }

    private func resolveContainerPath(for patch: zPatchItem, onLog: @escaping (String) -> Void) -> String {
        let rawInput = patch.bundleID.trimmingCharacters(in: .whitespacesAndNewlines)

        if rawInput.hasPrefix("/") {
            let norm = Self.normalizeFullDestinationPath(rawInput)
            let comps = norm.components(separatedBy: "/")
            if let appIdx = comps.firstIndex(of: "Application"), appIdx + 1 < comps.count {
                let uuid = comps[appIdx + 1]
                if UUID(uuidString: uuid) != nil {
                    return "/private/var/mobile/Containers/Data/Application/\(uuid)"
                }
            }
        }

        let bid = zPatchItem.normalizedBundleID(rawInput)

        if UUID(uuidString: bid) != nil {
            return "/private/var/mobile/Containers/Data/Application/\(bid.uppercased())"
        }

        if let cached = patch.cachedDestinationPath, !cached.isEmpty {
            let norm = Self.normalizeFullDestinationPath(cached)
            let comps = norm.components(separatedBy: "/")
            if let appIdx = comps.firstIndex(of: "Application"), appIdx + 1 < comps.count {
                let uuid = comps[appIdx + 1]
                if UUID(uuidString: uuid) != nil {
                    return "/private/var/mobile/Containers/Data/Application/\(uuid)"
                }
            }
        }

        if let rec = CSStoreEngine.shared.allAppRecords().first(where: {
            zPatchItem.normalizedBundleID($0.bundleID).caseInsensitiveCompare(bid) == .orderedSame && !$0.dataContainerPath.isEmpty
        }) {
            return CSStoreEngine.normalizeVarPath(rec.dataContainerPath)
        }

        if !bid.isEmpty {
            onLog("[zPatch] Đang dò container cho \(bid)...")
            if let foundPath = findDataContainerByScanningMetadata(targetBundleID: bid, relativeDestPath: patch.relativeDestPath) {
                zPatchStore.shared.registerContainer(bundleID: bid, containerPath: foundPath)
                onLog("[zPatch] Đã tìm thấy container: \(foundPath)")
                return foundPath
            }
        }

        return ""
    }

    private func findDataContainerByScanningMetadata(targetBundleID: String, relativeDestPath: String) -> String? {
        let fm = FileManager.default
        let roots = [
            "/private/var/mobile/Containers/Data/Application",
            "/var/mobile/Containers/Data/Application",
            "/private/var/containers/Data/Application"
        ]

        let cleanRel = Self.normalizeRelativePath(relativeDestPath)
        var fallbackByPreferenceMatch: String?

        for root in roots {
            _ = RunnerSandboxHelper.grantReadAccess(for: root)
            var subDirs = fsHandlers.getDirPaths(root, forceRefresh: false)
            if subDirs.isEmpty, let names = try? fm.contentsOfDirectory(atPath: root) {
                subDirs = names.map { (root as NSString).appendingPathComponent($0) }
            }
            guard !subDirs.isEmpty else { continue }

            for dirPath in subDirs {
                let uuid = (dirPath as NSString).lastPathComponent
                guard UUID(uuidString: uuid) != nil else { continue }

                if let xattrBid = getBIDFromXattr(URL(fileURLWithPath: dirPath)) {
                    let normXattr = zPatchItem.normalizedBundleID(xattrBid)
                    if normXattr.caseInsensitiveCompare(targetBundleID) == .orderedSame {
                        return dirPath
                    }
                }

                let metaPath = (dirPath as NSString).appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
                if let metaData = try? RunnerSandboxHelper.readData(at: metaPath),
                   let plist = try? PropertyListSerialization.propertyList(from: metaData, options: [], format: nil) as? [String: Any],
                   let mcmBid = plist["MCMMetadataIdentifier"] as? String {
                    let normMcm = zPatchItem.normalizedBundleID(mcmBid)
                    if normMcm.caseInsensitiveCompare(targetBundleID) == .orderedSame {
                        return dirPath
                    }
                }

                let prefPlistPath = (dirPath as NSString).appendingPathComponent("Library/Preferences/\(targetBundleID).plist")
                if RunnerSandboxHelper.grantReadAccess(for: prefPlistPath) != nil,
                   (fm.fileExists(atPath: prefPlistPath) || (try? RunnerSandboxHelper.readData(at: prefPlistPath)) != nil) {
                    if cleanRel.isEmpty {
                        return dirPath
                    }
                    let probeDest = (dirPath as NSString).appendingPathComponent(cleanRel)
                    let probeDir = (probeDest as NSString).deletingLastPathComponent
                    _ = RunnerSandboxHelper.grantReadAccess(for: probeDir)
                    if fm.fileExists(atPath: probeDest) || fm.fileExists(atPath: probeDir) {
                        return dirPath
                    }
                    fallbackByPreferenceMatch = dirPath
                }
            }
        }

        return fallbackByPreferenceMatch
    }

    private func overwriteFileViaPwrite(data: Data, destPath: String, destDir: String) throws {
        var leasedPaths: [String] = []

        let (okDir, _, _) = wq.grantAccess(path: destDir, requireWrite: true, allowFsgetpathFallback: true)
        if okDir { leasedPaths.append(destDir) }

        let (okFile, _, _) = wq.grantAccess(path: destPath, requireWrite: true, allowFsgetpathFallback: true)
        if okFile { leasedPaths.append(destPath) }

        let (fsFd, _) = NativeWorseQuery.shared.grantViaFsgetpath(
            targetFile: destPath,
            requireWrite: true,
            allowRecursiveWq: true
        )
        if fsFd >= 0 {
            Darwin.close(Int32(truncatingIfNeeded: fsFd))
        }

        defer {
            for p in leasedPaths.reversed() {
                wq.releaseAccess(path: p)
            }
        }

        var st = stat()
        if stat(destPath, &st) == 0, (st.st_flags & UInt32(UF_IMMUTABLE)) != 0 {
            _ = chflags(destPath, st.st_flags & ~UInt32(UF_IMMUTABLE))
        }

        let fd = Darwin.open(destPath, O_RDWR | O_CREAT, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        guard fd >= 0 else {
            let err = errno
            throw NSError(
                domain: "zPatchCustom",
                code: Int(err),
                userInfo: [NSLocalizedDescriptionKey: "[zPatch] Ghi đè thất bại (\(destPath)): Không mở được file (errno: \(err))"]
            )
        }
        defer { Darwin.close(Int32(truncatingIfNeeded: fd)) }

        var totalWritten = 0
        while totalWritten < data.count {
            let n = data.withUnsafeBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return pwrite(fd, base.advanced(by: totalWritten), data.count - totalWritten, off_t(totalWritten))
            }
            if n > 0 {
                totalWritten += n
            } else if n == 0 {
                break
            } else {
                let err = errno
                if err == EINTR { continue }
                throw NSError(
                    domain: "zPatchCustom",
                    code: Int(err),
                    userInfo: [NSLocalizedDescriptionKey: "[zPatch] Ghi đè thất bại (\(destPath)): pwrite lỗi (errno: \(err))"]
                )
            }
        }

        guard totalWritten == data.count else {
            throw NSError(
                domain: "zPatchCustom",
                code: -55,
                userInfo: [NSLocalizedDescriptionKey: "[zPatch] Ghi đè thiếu byte (\(destPath)): \(totalWritten)/\(data.count)"]
            )
        }

        _ = ftruncate(fd, off_t(data.count))
        if fcntl(fd, F_FULLFSYNC) == -1 {
            fsync(fd)
        }
    }
}

enum ToolState: Equatable {
    case idle
    case running
    case success
    case failed(String)
}
