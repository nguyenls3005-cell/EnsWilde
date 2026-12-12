//
//  DisableCallRecordingSoundViewModel.swift
//  EnsWilde
//

import Foundation
import SwiftUI
import Combine

private enum CallRecHotd0gBridge {
    private static func asDict(_ raw: Any?) -> [String: Any] {
        guard let dict = raw as? [AnyHashable: Any] else { return [:] }
        var out: [String: Any] = [:]
        out.reserveCapacity(dict.count)
        for (k, v) in dict {
            if let key = k as? String { out[key] = v }
        }
        return out
    }

    static func ensureConnected() throws {
        let conn = asDict(hd_connect())
        guard conn["ok"] as? Bool == true else {
            let err = (conn["error"] as? String)
                ?? (conn["detail"] as? String)
                ?? "hd_connect() trả về ok = false"
            throw NSError(
                domain: "Hotd0g",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "Kết nối hotd0g XPC thất bại: \(err)"]
            )
        }
    }

    private static func normalizedPrivate(_ path: String) -> String {
        let std = URL(fileURLWithPath: path).standardizedFileURL.path
        if std.hasPrefix("/var/") {
            return "/private" + std
        }
        return std
    }

    private static func isMediaOrContainer(_ path: String) -> Bool {
        let priv = normalizedPrivate(path)
        return priv == "/private/var/mobile/Media" ||
               priv.hasPrefix("/private/var/mobile/Media/") ||
               priv.hasPrefix("/private/var/mobile/Containers/")
    }

    private static func trySingleGrant(for candidatePath: String) -> (ok: Bool, resolved: String, detail: String) {
        let grant: [String: Any]
        let resolvedKey: String

        if isMediaOrContainer(candidatePath) {
            grant = asDict(hd_photos_grant(candidatePath))
            resolvedKey = "url"
        } else {
            let fidRes = asDict(hd_fid_grant(candidatePath))
            if fidRes["ok"] as? Bool == true {
                grant = fidRes
                resolvedKey = "resolved"
            } else {
                let bmRes = asDict(hd_grant(candidatePath))
                if bmRes["ok"] as? Bool == true {
                    grant = bmRes
                    resolvedKey = "resolvedPath"
                } else {
                    let fidErr = (fidRes["error"] as? String) ?? (fidRes["detail"] as? String) ?? "fid grant failed"
                    let bmErr = (bmRes["error"] as? String) ?? (bmRes["detail"] as? String) ?? "bookmark grant failed"
                    return (false, candidatePath, "fid: \(fidErr) | bm: \(bmErr)")
                }
            }
        }

        let ok = grant["ok"] as? Bool == true
        let rawResolved = (grant[resolvedKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolved = rawResolved.isEmpty ? candidatePath : rawResolved
        let detail = (grant["error"] as? String) ?? (grant["detail"] as? String) ?? ""
        return (ok, resolved, detail)
    }

    @discardableResult
    static func grantAccess(for targetPath: String) throws -> String {
        try ensureConnected()

        let privTarget = normalizedPrivate(targetPath)
        let chain: [String] = [
            "/private/var/mobile/Library",
            "/private/var/mobile/Library/Caches",
            privTarget
        ]

        var bestResolved = privTarget
        var lastDetail = ""

        for stepPath in chain {
            var granted = false
            let altPath = stepPath.replacingOccurrences(of: "/private/var/", with: "/var/")
            for variant in [stepPath, altPath] {
                let res = trySingleGrant(for: variant)
                if res.ok {
                    granted = true
                    bestResolved = res.resolved
                    break
                } else {
                    lastDetail = res.detail
                }
            }
            if !granted && stepPath == privTarget {
                let fm = FileManager.default
                if fm.fileExists(atPath: privTarget) {
                    return privTarget
                }
                throw NSError(
                    domain: "Hotd0g",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "Cấp quyền qua hotd0g thất bại (\(privTarget)): \(lastDetail)"]
                )
            }
        }

        return bestResolved
    }

    static func readData(at path: String) -> Data? {
        let res = asDict(hd_read(path, 0, UInt64.max))
        if res["ok"] as? Bool == true {
            if let data = res["data"] as? Data { return data }
            if let nsData = res["data"] as? NSData { return Data(referencing: nsData) }
            if let str = res["content"] as? String, let data = str.data(using: .utf8) { return data }
        }
        return try? Data(contentsOf: URL(fileURLWithPath: path))
    }

    static func writeData(_ data: Data, to path: String) throws {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: path)
        let parent = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: parent.path) {
            try? fm.createDirectory(at: parent, withIntermediateDirectories: true)
        }
        if fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: url)
        }
        try data.write(to: url, options: .atomic)
    }
}

@MainActor
class DisableCallRecordingSoundViewModel: ObservableObject {
    @Published var isProcessing = false
    @Published var isMuted = false
    @Published var backupFileExists = false
    @Published var showAlert = false
    @Published var alertTitle = ""
    @Published var alertMessage = ""

    private let backupDir: URL
    private let backupFileURL: URL
    private let targetDir = "/private/var/mobile/Library/Caches/com.apple.coreaudio.avfaudio"
    private let targetFileName = "recording_tone.caf"
    private let targetFilePath = "/private/var/mobile/Library/Caches/com.apple.coreaudio.avfaudio/recording_tone.caf"
    private let emptyCAFData = Data([
        0x63, 0x61, 0x66, 0x66, 0x00, 0x01, 0x00, 0x00,
        0x64, 0x65, 0x73, 0x63, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20,
        0x40, 0x57, 0x77, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x6c, 0x70, 0x63, 0x6d, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x10,
        0x64, 0x61, 0x74, 0x61, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00
    ])

    init() {
        let docsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.backupDir = docsURL.appendingPathComponent("AirBeepBackups", isDirectory: true)
        self.backupFileURL = backupDir.appendingPathComponent("recording_tone.caf.backup")

        let fm = FileManager.default
        if !fm.fileExists(atPath: backupDir.path) {
            try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        }
        checkStatus()
    }

    static func ensureHotd0gConnected() throws {
        try CallRecHotd0gBridge.ensureConnected()
    }

    func ensureHotd0gConnected() throws {
        try Self.ensureHotd0gConnected()
    }

    func apply() async {
        await toggleMuteSound()
    }

    func checkStatus() {
        let fm = FileManager.default
        backupFileExists = fm.fileExists(atPath: backupFileURL.path)

        if let data = CallRecHotd0gBridge.readData(at: targetFilePath) {
            isMuted = data.count <= 128
        } else {
            isMuted = false
        }
    }

    func toggleMuteSound() async {
        guard !isProcessing else { return }
        isProcessing = true
        defer { isProcessing = false }

        do {
            try CallRecHotd0gBridge.ensureConnected()
            let resolvedDir = try CallRecHotd0gBridge.grantAccess(for: targetDir)
            let resolvedFile = URL(fileURLWithPath: resolvedDir).appendingPathComponent(targetFileName).path

            let fm = FileManager.default
            if !fm.fileExists(atPath: backupDir.path) {
                try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
            }

            if !fm.fileExists(atPath: backupFileURL.path),
               let currentData = CallRecHotd0gBridge.readData(at: resolvedFile),
               currentData.count > 128 {
                try currentData.write(to: backupFileURL, options: .atomic)
                backupFileExists = true
            }

            try CallRecHotd0gBridge.writeData(emptyCAFData, to: resolvedFile)

            isMuted = true
            alertTitle = "Thành công"
            alertMessage = "Đã tắt tiếng thông báo ghi âm cuộc gọi qua hotd0g. Vui lòng khởi động lại (Reboot) để áp dụng."
            showAlert = true
        } catch {
            alertTitle = "Lỗi"
            alertMessage = "Không thể tắt tiếng thông báo ghi âm: \(error.localizedDescription)"
            showAlert = true
        }
    }

    func restoreOriginalSound() async {
        guard !isProcessing else { return }
        isProcessing = true
        defer { isProcessing = false }

        do {
            try CallRecHotd0gBridge.ensureConnected()
            let resolvedDir = try CallRecHotd0gBridge.grantAccess(for: targetDir)
            let resolvedFile = URL(fileURLWithPath: resolvedDir).appendingPathComponent(targetFileName).path

            let fm = FileManager.default
            guard fm.fileExists(atPath: backupFileURL.path) else {
                alertTitle = "Không tìm thấy bản sao lưu"
                alertMessage = "Không có tệp sao lưu âm thanh gốc trong AirBeepBackups."
                showAlert = true
                return
            }

            let backupData = try Data(contentsOf: backupFileURL)
            try CallRecHotd0gBridge.writeData(backupData, to: resolvedFile)

            isMuted = false
            alertTitle = "Đã khôi phục"
            alertMessage = "Đã khôi phục âm thanh thông báo ghi âm cuộc gọi gốc qua hotd0g. Vui lòng khởi động lại (Reboot) để áp dụng."
            showAlert = true
        } catch {
            alertTitle = "Lỗi"
            alertMessage = "Không thể khôi phục âm thanh gốc: \(error.localizedDescription)"
            showAlert = true
        }
    }
}
