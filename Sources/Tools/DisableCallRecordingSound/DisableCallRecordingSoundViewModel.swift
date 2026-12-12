import Foundation
import Darwin

@MainActor
final class DisableCallRecordingSoundViewModel: ObservableObject {

    // MARK: - Published state
    @Published private(set) var isProcessing: Bool = false

    /// Toggle "tweak đang bật". CHỈ false khi:
    ///   - Chưa Apply lần nào (không có backup)
    ///   - User xoá backup / mất backup
    /// KHÔNG bị tắt sau Restore -> vẫn cho phép Apply lại.
    @Published private(set) var isTweakActive: Bool = false

    @Published private(set) var isChecking: Bool = false

    /// Trạng thái THỰC TẾ của 3 file tone trên máy
    @Published private(set) var isToneSilenced: Bool = false

    // Trả KEY để View tự dịch qua L()
    @Published private(set) var toneStatusKey: String = "unknown"
    @Published private(set) var backupStatusKey: String = "checking"
    @Published private(set) var isBackupReady: Bool = false

    // MARK: - Hằng số
    private let targetDirectory = "/var/mobile/Library/CallServices/Greetings/default"
    private let githubBaseURL = "https://raw.githubusercontent.com/nguyenls3005-cell/EnsWilde/main/Resources/"

    var backupDirectory: URL {
        URL.documentsDirectory.appendingPathComponent("AirBeepBackups", isDirectory: true)
    }

    private struct ToneFile {
        let originalName: String
        let silentName: String
    }

    private let toneFiles: [ToneFile] = [
        ToneFile(originalName: "StartDisclosureWithTone.m4a", silentName: "AirBeepStartSilence.m4a"),
        ToneFile(originalName: "StartDisclosure.caf",         silentName: "AirBeepStartSilence.caf"),
        ToneFile(originalName: "StopDisclosure.caf",          silentName: "AirBeepStopSilence.caf")
    ]

    // MARK: - Init
    init() {
        refreshBackupState()
        if isBackupReady {
            isTweakActive = true
            isToneSilenced = true
            toneStatusKey = "silenced_tweak_active"
        } else {
            isTweakActive = false
            isToneSilenced = false
            toneStatusKey = "original"
        }
    }

    // MARK: - Backup state
    private func refreshBackupState() {
        let fm = FileManager.default
        let backupCount: Int
        if fm.fileExists(atPath: backupDirectory.path) {
            backupCount = (try? fm.contentsOfDirectory(atPath: backupDirectory.path).count) ?? 0
        } else {
            backupCount = 0
        }

        let ready = backupCount >= toneFiles.count
        backupStatusKey = ready ? "backup_ready" : "no_backup_found"
        isBackupReady = ready

        if !ready {
            isTweakActive = false
        }
    }

    func checkStatus()       { refreshBackupState() }
    func checkBackupStatus() { refreshBackupState() }

    // MARK: - Tone status — DETECT thực tế qua hotd0g
    func checkToneStatus() async {
        isChecking = true
        defer { isChecking = false }

        refreshBackupState()

        if let detected = await detectToneSilenceState() {
            isToneSilenced = detected
            if isBackupReady {
                isTweakActive = true
            }
        }

        toneStatusKey = isToneSilenced ? "silenced_tweak_active" : "original"
    }

    // MARK: - Detect state bằng cách đọc file thực tế qua hotd0g
    private func detectToneSilenceState() async -> Bool? {
        let fm = FileManager.default
        var silencedCount = 0
        var originalCount = 0

        for tone in toneFiles {
            let backupURL = backupDirectory.appendingPathComponent(tone.originalName)
            guard fm.fileExists(atPath: backupURL.path),
                  let backupData = try? Data(contentsOf: backupURL) else {
                continue
            }

            let remotePath = "\(targetDirectory)/\(tone.originalName)"
            guard let currentData = await readRemoteFileViaHotd0g(remotePath: remotePath) else {
                continue
            }

            if currentData == backupData {
                originalCount += 1
            } else {
                silencedCount += 1
            }
        }

        if silencedCount > 0 && originalCount == 0 { return true }
        if originalCount > 0 && silencedCount == 0 { return false }
        return nil
    }

    /// Đọc 1 file đích qua hotd0g (ưu tiên hd_read sau khi cấp quyền qua hotd0g).
    private func readRemoteFileViaHotd0g(remotePath: String) async -> Data? {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let data = Self.readPathWithHotd0g(remotePath)
                cont.resume(returning: data)
            }
        }
    }

    // MARK: - Import backup thủ công
    func importBackupFile(url: URL, fileName: String) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: backupDirectory.path) {
            try fm.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        }
        let destURL = backupDirectory.appendingPathComponent(fileName)
        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }
        try fm.copyItem(at: url, to: destURL)
        refreshBackupState()
    }

    // MARK: - Apply / Restore qua hotd0g
    func apply(store: ToolStore,
               isRestore: Bool = false,
               onLogUpdate: @escaping (String) -> Void) async throws {
        isProcessing = true
        defer { isProcessing = false }

        onLogUpdate("Đang kết nối hotd0g...")
        Self.ensureHotd0gConnected(onLog: onLogUpdate)

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Hotd0gTones_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stagingDir) }

        if isRestore {
            try await stageRestore(into: stagingDir, onLogUpdate: onLogUpdate)
        } else {
            try await autoBackupIfNeeded(onLogUpdate: onLogUpdate)
            try await stageSilentFiles(into: stagingDir, onLogUpdate: onLogUpdate)
        }

        onLogUpdate("Đang ghi đè âm thanh qua hotd0g...")
        try await writeDirectoryViaHotd0g(sourceDir: stagingDir.path,
                                           onLogUpdate: onLogUpdate)

        if isRestore {
            isToneSilenced = false
            toneStatusKey  = "original"
            isTweakActive  = true
        } else {
            isToneSilenced = true
            toneStatusKey  = "silenced_tweak_active"
            isTweakActive  = true
        }

        onLogUpdate("✅ Đã \(isRestore ? "khôi phục" : "tắt tiếng") âm thanh qua hotd0g.")
        refreshBackupState()

        if let detected = await detectToneSilenceState() {
            isToneSilenced = detected
            toneStatusKey = detected ? "silenced_tweak_active" : "original"
        }
        if isBackupReady {
            isTweakActive = true
        }
    }

    private func stageRestore(into stagingDir: URL,
                              onLogUpdate: @escaping (String) -> Void) async throws {
        onLogUpdate("Đang lấy file gốc từ bộ nhớ Backup của App...")
        refreshBackupState()
        guard isBackupReady else {
            throw Self.makeError(code: -2,
                msg: "Chưa có Backup. Hãy Apply lần đầu để App tự động sao lưu.")
        }

        let fm = FileManager.default
        for tone in toneFiles {
            let src  = backupDirectory.appendingPathComponent(tone.originalName)
            let dest = stagingDir.appendingPathComponent(tone.originalName)
            guard fm.fileExists(atPath: src.path) else { continue }
            try fm.copyItem(at: src, to: dest)
        }
    }

    private func stageSilentFiles(into stagingDir: URL,
                                  onLogUpdate: @escaping (String) -> Void) async throws {
        onLogUpdate("Đang tải file âm thanh im lặng từ GitHub...")
        for tone in toneFiles {
            guard let url = URL(string: githubBaseURL + tone.silentName) else {
                throw Self.makeError(code: -2, msg: "URL không hợp lệ cho \(tone.silentName)")
            }
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw Self.makeError(code: -2, msg: "Không thể tải \(tone.silentName) từ GitHub.")
            }
            try data.write(to: stagingDir.appendingPathComponent(tone.originalName))
        }
    }

    private func autoBackupIfNeeded(onLogUpdate: @escaping (String) -> Void) async throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: backupDirectory.path) {
            try fm.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        }

        for tone in toneFiles {
            let backupURL = backupDirectory.appendingPathComponent(tone.originalName)
            if fm.fileExists(atPath: backupURL.path) { continue }

            let remotePath = "\(targetDirectory)/\(tone.originalName)"
            onLogUpdate("[Backup] Đang trích xuất \(tone.originalName) qua hotd0g...")

            if let data = await readRemoteFileViaHotd0g(remotePath: remotePath), !data.isEmpty {
                try data.write(to: backupURL)
                onLogUpdate("[Backup] ✅ Đã sao lưu \(tone.originalName) (\(data.count) bytes)")
            } else {
                onLogUpdate("⚠️ Không thể đọc \(tone.originalName) để backup")
            }
        }
    }

    private func writeDirectoryViaHotd0g(sourceDir: String,
                                         onLogUpdate: @escaping (String) -> Void) async throws {
        let targetDir = self.targetDirectory

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                Self.ensureHotd0gConnected(onLog: onLogUpdate)
                _ = Self.grantPathWithHotd0g(targetDir)

                let fm = FileManager.default
                guard let items = try? fm.contentsOfDirectory(atPath: sourceDir) else {
                    cont.resume(throwing: Self.makeError(code: -4, msg: "Không đọc được thư mục staging: \(sourceDir)"))
                    return
                }

                for name in items {
                    let srcFile = (sourceDir as NSString).appendingPathComponent(name)
                    let dstFile = (targetDir as NSString).appendingPathComponent(name)
                    guard let payload = try? Data(contentsOf: URL(fileURLWithPath: srcFile)) else {
                        cont.resume(throwing: Self.makeError(code: -5, msg: "Không đọc được file nguồn: \(srcFile)"))
                        return
                    }

                    _ = Self.grantPathWithHotd0g(dstFile)
                    if !Self.writeBytesWithHotd0g(payload, to: dstFile) {
                        cont.resume(throwing: Self.makeError(code: -6, msg: "hotd0g ghi thất bại: \(dstFile)"))
                        return
                    }
                    onLogUpdate("[hotd0g] Đã ghi \(name) -> \(dstFile)")
                }

                cont.resume()
            }
        }
    }

    // MARK: - hotd0g Helpers
    nonisolated static func ensureHotd0gConnected(onLog: ((String) -> Void)? = nil) {
        let rc = hd_connect()
        if rc == 0 {
            onLog?("[hotd0g] Đã kết nối thành công.")
        } else {
            onLog?("[hotd0g] hd_connect trả về \(rc), tiếp tục thử grant/đọc.")
        }
    }

    nonisolated static func grantPathWithHotd0g(_ path: String) -> Bool {
        let std = (path as NSString).standardizingPath
        guard !std.isEmpty else { return false }

        var parts = std.components(separatedBy: "/").filter { !$0.isEmpty }
        var cur = ""
        var anyGranted = false

        if parts.count > 1 {
            for i in 0..<(parts.count - 1) {
                cur += "/" + parts[i]
                let granted: Int32 = cur.withCString { cstr in
                    if std.hasPrefix("/var/mobile/Media/") || std.hasPrefix("/private/var/mobile/Media/") || std.hasPrefix("/var/mobile/Containers/") || std.hasPrefix("/private/var/mobile/Containers/") {
                        return hd_photos_grant(cstr)
                    }
                    return hd_fid_grant(cstr)
                }
                if granted == 0 { anyGranted = true }
            }
        }

        let finalGrant: Int32 = std.withCString { cstr in
            if std.hasPrefix("/var/mobile/Media/") || std.hasPrefix("/private/var/mobile/Media/") || std.hasPrefix("/var/mobile/Containers/") || std.hasPrefix("/private/var/mobile/Containers/") {
                return hd_photos_grant(cstr)
            }
            let fidRes = hd_fid_grant(cstr)
            if fidRes == 0 { return 0 }
            return hd_grant(cstr)
        }

        return anyGranted || finalGrant == 0
    }

    nonisolated static func readPathWithHotd0g(_ path: String) -> Data? {
        _ = grantPathWithHotd0g(path)

        let chunkSize = 65536
        var offset: Int64 = 0
        var collected = Data()
        var readSucceeded = false

        while true {
            var buf = [UInt8](repeating: 0, count: chunkSize)
            let n: Int64 = path.withCString { cstr in
                buf.withUnsafeMutableBytes { raw in
                    guard let base = raw.baseAddress else { return -1 }
                    return hd_read(cstr, Int64(offset), Int64(chunkSize), base)
                }
            }
            if n > 0 {
                readSucceeded = true
                collected.append(buf, count: Int(n))
                offset += n
                if n < Int64(chunkSize) { break }
            } else if n == 0 {
                readSucceeded = true
                break
            } else {
                break
            }
        }

        if readSucceeded {
            return collected
        }

        return try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
    }

    nonisolated static func writeBytesWithHotd0g(_ data: Data, to path: String) -> Bool {
        _ = grantPathWithHotd0g(path)
        let url = URL(fileURLWithPath: path)
        let dirURL = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

        if ((try? data.write(to: url, options: .atomic)) != nil) {
            return true
        }

        let fd = Darwin.open(path, O_RDWR | O_CREAT | O_TRUNC, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var written = 0
        while written < data.count {
            let n = data.withUnsafeBytes { ptr -> Int in
                guard let base = ptr.baseAddress else { return -1 }
                return Darwin.write(fd, base.advanced(by: written), data.count - written)
            }
            if n > 0 {
                written += n
            } else {
                return false
            }
        }
        return written == data.count
    }

    private nonisolated static func makeError(code: Int, msg: String) -> NSError {
        NSError(domain: "hotd0g", code: code, userInfo: [NSLocalizedDescriptionKey: msg])
    }
}
