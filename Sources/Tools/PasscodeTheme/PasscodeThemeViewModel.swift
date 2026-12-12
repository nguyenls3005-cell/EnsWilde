//
//  PasscodeThemeViewModel.swift
//  EnsWilde
//

import Foundation
import SwiftUI
import UIKit
import ZIPFoundation

// MARK: - Preset tốc độ
enum SpeedPreset: String, CaseIterable {
    case safe
    case balanced
    case fast
    case turbo
    case ferrari

    var displayName: String {
        switch self {
        case .safe:     return "Safe"
        case .balanced: return "Balanced"
        case .fast:     return "Fast (default)"
        case .turbo:    return "Turbo"
        case .ferrari:  return "Ferrari 🏎"
        }
    }

    var description: String {
        switch self {
        case .safe:     return "Verify cả 3 version, reboot 800ms. An toàn tối đa."
        case .balanced: return "Verify version cuối, reboot 500ms."
        case .fast:     return "Verify version cuối, reboot 400ms. Cân bằng."
        case .turbo:    return "Không verify, reboot 300ms. Nhanh hơn ~600ms."
        case .ferrari:  return "Không verify, reboot 200ms, retry 1. Nhanh nhất có thể."
        }
    }

    var config: (verify: Bool, verifyAll: Bool, rebootMs: Int, retries: Int, logLevel: LogLevel) {
        switch self {
        case .safe:     return (true,  true,  800, 3, .normal)
        case .balanced: return (true,  false, 500, 3, .normal)
        case .fast:     return (true,  false, 400, 3, .normal)
        case .turbo:    return (false, false, 300, 2, .normal)
        case .ferrari:  return (false, false, 200, 1, .silent)
        }
    }
}

enum LogLevel: Int {
    case silent  = 0
    case normal  = 1
    case verbose = 2
}

// MARK: - Bridge cấp quyền hotd0g cho Passcode Theme
private enum PasscodeHotd0gBridge {
    private static var loggerInstalled = false
    private static var activeLogSink: ((String) -> Void)?

    private static func asDict(_ raw: Any?) -> [String: Any] {
        guard let dict = raw as? [AnyHashable: Any] else { return [:] }
        var out: [String: Any] = [:]
        out.reserveCapacity(dict.count)
        for (k, v) in dict {
            if let key = k as? String { out[key] = v }
        }
        return out
    }

    static func installLogger(_ sink: ((String) -> Void)?) {
        activeLogSink = sink
        guard !loggerInstalled else { return }
        loggerInstalled = true
        hd_set_logger { line in
            let text = (line ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            if let cb = activeLogSink {
                DispatchQueue.main.async {
                    cb("  [hotd0g] \(text)")
                }
            }
        }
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
        let std = (path as NSString).standardizingPath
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

    private static func trySingleGrant(for candidatePath: String) -> (ok: Bool, resolved: String, tokenClass: String, detail: String) {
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
                    let tClass = (fidRes["tokenClass"] as? String) ?? (bmRes["tokenClass"] as? String) ?? "none"
                    return (false, candidatePath, tClass, "fid: \(fidErr) | bm: \(bmErr)")
                }
            }
        }

        let ok = grant["ok"] as? Bool == true
        let rawResolved = (grant[resolvedKey] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolved = rawResolved.isEmpty ? candidatePath : rawResolved
        let tokenClass = (grant["tokenClass"] as? String) ?? "unknown"
        let detail = (grant["error"] as? String) ?? (grant["detail"] as? String) ?? ""
        return (ok, resolved, tokenClass, detail)
    }

    /// Xin quyền lần lượt từ thư mục cha tới thư mục đích để mở đường dẫn Caches/TelephonyUI-*
    @discardableResult
    static func grantAccess(for targetPath: String, onLogUpdate: ((String) -> Void)? = nil) throws -> String {
        try ensureConnected()

        let privTarget = normalizedPrivate(targetPath)
        let chain: [String] = [
            "/private/var/mobile/Library",
            "/private/var/mobile/Library/Caches",
            privTarget
        ]

        var bestResolved = privTarget
        var lastFailureDetail = ""

        for stepPath in chain {
            var stepGranted = false
            let altPath = stepPath.replacingOccurrences(of: "/private/var/", with: "/var/")
            for variant in [stepPath, altPath] {
                let res = trySingleGrant(for: variant)
                if res.ok {
                    stepGranted = true
                    bestResolved = res.resolved
                    if res.tokenClass == "read" {
                        onLogUpdate?("  ⚠️ Token tại \(variant) chỉ là 'read' (có thể không ghi được file mới)")
                    }
                    break
                } else {
                    lastFailureDetail = res.detail
                }
            }
            if !stepGranted && stepPath == privTarget {
                // Nếu đã mở được thư mục cha Caches, thử tự tạo thư mục đích nếu chưa tồn tại
                let fm = FileManager.default
                if !fm.fileExists(atPath: privTarget) {
                    try? fm.createDirectory(atPath: privTarget, withIntermediateDirectories: true)
                }
                if fm.fileExists(atPath: privTarget) {
                    return privTarget
                }
                throw NSError(
                    domain: "Hotd0g",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: "Cấp quyền qua hotd0g thất bại (\(privTarget)): \(lastFailureDetail)"]
                )
            }
        }

        return bestResolved
    }

    static func verifyFileExists(at remotePath: String) -> Bool {
        let res = asDict(hd_read(remotePath, 0, 16))
        if res["ok"] as? Bool == true {
            if let data = res["data"] as? Data, !data.isEmpty { return true }
            if let bytes = res["bytes"] as? Int, bytes > 0 { return true }
        }
        return FileManager.default.fileExists(atPath: remotePath)
    }
}

@MainActor
class PasscodeThemeViewModel: ObservableObject {

    @Published var isProcessing = false
    private var activeTaskID: UUID?
    private let store: PasscodeThemeStore

    // MARK: - KNOBS
    var speedPreset: SpeedPreset = .fast {
        didSet { applyPreset(speedPreset) }
    }
    var verifyAfterWrite: Bool = true
    var verifyAllVersions: Bool = false
    var rebootDelayMs: Int = 400
    var retryAttempts: Int = 3
    var logLevel: LogLevel = .normal

    // MARK: - Init
    init(store: PasscodeThemeStore) {
        self.store = store
        applyPreset(.fast)
    }

    private func applyPreset(_ preset: SpeedPreset) {
        let c = preset.config
        verifyAfterWrite = c.verify
        verifyAllVersions = c.verifyAll
        rebootDelayMs = c.rebootMs
        retryAttempts = c.retries
        logLevel = c.logLevel
    }

    // MARK: - Ước lượng thời gian
    func estimateDurationSec(language: PasscodeTheme.PrefixLanguage,
                             telephony: PasscodeTheme.TelephonyVersion) -> Double {
        let localeMultiplier: Double = {
            switch language {
            case .universal: return 16.0
            case .other:     return 1.0
            default:         return 2.0
            }
        }()
        let estFilesPerVersion = 10.0 * localeMultiplier
        let versionCount = Double(telephony.targetFolders.count)
        let totalFiles = estFilesPerVersion * versionCount
        let writeSec = totalFiles * 0.002
        let overhead = 0.25 + versionCount * 0.03
        return writeSec + overhead + Double(rebootDelayMs) / 1000
    }

    // MARK: - Loại file
    nonisolated static func isSupportedPasscodeThemeFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ["zip", "passthm", "3105pass"].contains(ext)
    }

    nonisolated static func describeFileType(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "passthm": return "Passcode Theme (.passthm)"
        case "3105pass": return "Legacy Theme (.3105pass)"
        case "zip": return "ZIP Archive (.zip)"
        default: return "Unknown (.\(url.pathExtension))"
        }
    }

    // MARK: - Import
    func importTheme(from sourceURL: URL, name: String) async throws {
        guard activeTaskID == nil else { return }
        let myID = UUID()
        activeTaskID = myID
        isProcessing = true
        defer {
            if activeTaskID == myID { activeTaskID = nil }
            isProcessing = false
        }

        guard PasscodeThemeViewModel.isSupportedPasscodeThemeFile(sourceURL) else {
            throw PasscodeThemeError.invalidFormat
        }

        let result = try await Task.detached(priority: .userInitiated) {
            () -> (PasscodeTheme, PasscodeTheme.DetectedSize) in
            let accessing = sourceURL.startAccessingSecurityScopedResource()
            defer { if accessing { sourceURL.stopAccessingSecurityScopedResource() } }

            let fm = FileManager.default
            let tempFileURL = fm.temporaryDirectory
                .appendingPathComponent("\(UUID().uuidString).zip")
            defer { try? fm.removeItem(at: tempFileURL) }

            try? fm.removeItem(at: tempFileURL)
            try fm.copyItem(at: sourceURL, to: tempFileURL)

            let newTheme = PasscodeTheme(name: name)
            let themeFolder = newTheme.themeFolderURL
            try? fm.createDirectory(at: themeFolder, withIntermediateDirectories: true)

            let detectedSize = PasscodeThemeViewModel.detectSizeFromZIP(at: tempFileURL)
            do {
                try fm.unzipItem(at: tempFileURL, to: themeFolder)
            } catch {
                try? fm.removeItem(at: themeFolder)
                throw PasscodeThemeError.invalidFormat
            }
            try PasscodeThemeViewModel.extractImagesRecursively(themeFolder: themeFolder)
            return (newTheme, detectedSize)
        }.value

        var themeWithSize = result.0
        themeWithSize.detectedSize = result.1
        if result.1 == .big { themeWithSize.keySize = .big }
        self.store.addTheme(themeWithSize)
    }

    func importDefaultPasscode(from sourceURL: URL, name: String, themeStore: PasscodeThemeStore) async throws {
        try await importTheme(from: sourceURL, name: name)
    }

    // MARK: - detectSizeFromZIP
    nonisolated static private func detectSizeFromZIP(at zipURL: URL) -> PasscodeTheme.DetectedSize {
        do {
            let archive = try Archive(url: zipURL, accessMode: .read)
            for entry in archive {
                let lower = entry.path.lowercased()
                if lower.hasSuffix("_big") || lower.contains("_big/") { return .big }
                if lower.hasSuffix("_small") || lower.contains("_small/") { return .small }
            }
            return .unknown
        } catch { return .unknown }
    }

    // MARK: - extractImagesRecursively
    nonisolated static func extractImagesRecursively(themeFolder: URL) throws {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(atPath: themeFolder.path) else { return }
        var movedDigits = Set<String>()
        var filesToMove: [(src: URL, destName: String)] = []

        while let rel = enumerator.nextObject() as? String {
            if rel.hasPrefix(".") || rel.contains("__MACOSX") { continue }
            let fullURL = themeFolder.appendingPathComponent(rel)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: fullURL.path, isDirectory: &isDir), !isDir.boolValue else { continue }
            let ext = (rel as NSString).pathExtension.lowercased()
            guard ext == "png" || ext == "jpg" || ext == "jpeg" else { continue }
            let filename = (rel as NSString).lastPathComponent
            guard let digit = extractDigitStatic(from: filename) else { continue }
            guard movedDigits.insert(digit).inserted else { continue }
            filesToMove.append((fullURL, "\(digit).png"))
        }

        for item in filesToMove {
            let destURL = themeFolder.appendingPathComponent(item.destName)
            try? fm.removeItem(at: destURL)
            if (try? fm.moveItem(at: item.src, to: destURL)) == nil {
                try? fm.copyItem(at: item.src, to: destURL)
            }
        }

        if let contents = try? fm.contentsOfDirectory(atPath: themeFolder.path) {
            for item in contents {
                let fullURL = themeFolder.appendingPathComponent(item)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: fullURL.path, isDirectory: &isDir), isDir.boolValue {
                    try? fm.removeItem(at: fullURL)
                }
            }
        }
    }

    // MARK: - Regex static
    nonisolated private static let digitRegex: NSRegularExpression? = {
        try? NSRegularExpression(pattern: #"(?:^[a-zA-Z]+-)?([0-9*#])"#, options: .caseInsensitive)
    }()

    nonisolated static func extractDigitStatic(from filename: String) -> String? {
        let stem = (filename as NSString).deletingPathExtension
            .replacingOccurrences(of: "--white", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "-white", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "@2x", with: "")
            .replacingOccurrences(of: "@3x", with: "")
        if let regex = Self.digitRegex {
            let nsString = stem as NSString
            if let match = regex.firstMatch(in: stem, range: NSRange(location: 0, length: nsString.length)),
               match.numberOfRanges > 1 {
                let range = match.range(at: 1)
                if range.location != NSNotFound {
                    let d = nsString.substring(with: range)
                    if "0123456789".contains(d) { return d }
                }
            }
        }
        for ch in stem { if "0123456789".contains(ch) { return String(ch) } }
        return nil
    }

    nonisolated private static func extractVersionNumber(_ name: String) -> Int {
        if let last = name.split(separator: "-").last, let n = Int(last) { return n }
        return 0
    }

    // MARK: - processThemeFiles
    nonisolated func processThemeFiles(
        theme: PasscodeTheme,
        language: PasscodeTheme.PrefixLanguage,
        boldMode: PasscodeTheme.BoldMode
    ) throws -> [(filename: String, sourceURL: URL, digit: String, needsResize: Bool)] {

        let imageFiles = theme.getImageFiles()
        guard !imageFiles.isEmpty else { throw PasscodeThemeError.noImagesFound }

        let allLocales = ["en", "other", "ru", "uk", "es", "fr", "de", "it", "pt", "tr", "pl", "nl", "ja", "ko", "zh", "ar", "he"]
        let locales: [String]
        if language == .universal { locales = allLocales }
        else if language == .other { locales = ["other"] }
        else { locales = [language.rawValue, "other"] }

        let subtexts: [String: String] = [
            "0": "+", "1": "", "2": "A B C", "3": "D E F", "4": "G H I", "5": "J K L",
            "6": "M N O", "7": "P Q R S", "8": "T U V", "9": "W X Y Z"
        ]
        let ruSubtexts: [String: String] = [
            "2": "А Б В Г", "3": "Д Е Ж З", "4": "И Й К Л", "5": "М Н О П",
            "6": "Р С Т У", "7": "Ф Х Ц Ч", "8": "Ш Щ Ъ Ы", "9": "Ь Э Ю Я"
        ]
        let ukSubtexts: [String: String] = [
            "2": "А Б В Г", "3": "Д Е Ж З", "4": "І Ї Й К", "5": "Л М Н О",
            "6": "П Р С Т", "7": "У Ф Х Ц", "8": "Ч Ш Щ Ь", "9": "Ю Я"
        ]
        let boldSuffixes: [String]
        switch boldMode {
        case .regular: boldSuffixes = [""]
        case .bold: boldSuffixes = ["-bold"]
        case .both: boldSuffixes = ["", "-bold"]
        }

        let needsResize = (theme.detectedSize == .small && theme.keySize == .big) ||
                          (theme.detectedSize == .big && theme.keySize == .small)
        let folderURL = theme.themeFolderURL

        var perImageLists = [[(String, URL, String, Bool)]](repeating: [], count: imageFiles.count)

        DispatchQueue.concurrentPerform(iterations: imageFiles.count) { i in
            autoreleasepool {
                let filename = imageFiles[i]
                let sourceURL = folderURL.appendingPathComponent(filename)
                guard let digit = PasscodeThemeViewModel.extractDigitStatic(from: filename) else { return }

                let stdSub = subtexts[digit] ?? ""
                let stdNoSpace = stdSub.isEmpty ? nil : stdSub.replacingOccurrences(of: " ", with: "")
                let ruSub = ruSubtexts[digit]
                let ukSub = ukSubtexts[digit]

                var generated: [(String, URL, String, Bool)] = []
                generated.reserveCapacity(locales.count * boldSuffixes.count * 5)
                for lang in locales {
                    for bld in boldSuffixes {
                        generated.append(("\(lang)-\(digit)---white\(bld).png", sourceURL, digit, needsResize))
                        if !stdSub.isEmpty {
                            generated.append(("\(lang)-\(digit)-\(stdSub)--white\(bld).png", sourceURL, digit, needsResize))
                            if let noSpace = stdNoSpace, noSpace != stdSub {
                                generated.append(("\(lang)-\(digit)-\(noSpace)--white\(bld).png", sourceURL, digit, needsResize))
                            }
                        }
                        if lang == "ru" || language == .universal, let sub = ruSub {
                            generated.append(("\(lang)-\(digit)-\(sub)--white\(bld).png", sourceURL, digit, needsResize))
                        }
                        if lang == "uk" || language == .universal, let sub = ukSub {
                            generated.append(("\(lang)-\(digit)-\(sub)--white\(bld).png", sourceURL, digit, needsResize))
                        }
                    }
                }
                perImageLists[i] = generated
            }
        }

        var processedFiles: [(String, URL, String, Bool)] = []
        var seenNames = Set<String>()
        for list in perImageLists where !list.isEmpty {
            processedFiles.reserveCapacity(processedFiles.count + list.count)
            seenNames.reserveCapacity(seenNames.count + list.count)
            for entry in list where seenNames.insert(entry.0).inserted {
                processedFiles.append(entry)
            }
        }
        return processedFiles
    }

    // MARK: - resizeImage
    nonisolated static private func resizeImage(
        _ image: UIImage,
        for keySize: PasscodeTheme.KeySize,
        detectedSize: PasscodeTheme.DetectedSize
    ) -> UIImage {
        let sizeMultiplier: CGFloat
        if detectedSize == .small && keySize == .big { sizeMultiplier = 287.0 / 202.0 }
        else if detectedSize == .big && keySize == .small { sizeMultiplier = 202.0 / 287.0 }
        else { return image }
        let currentSize = image.size
        guard currentSize.width > 0 && currentSize.height > 0 else { return image }
        let targetPixelSize = CGSize(
            width: currentSize.width * sizeMultiplier * image.scale,
            height: currentSize.height * sizeMultiplier * image.scale
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: targetPixelSize, format: format)
        return renderer.image { _ in image.draw(in: CGRect(origin: .zero, size: targetPixelSize)) }
    }

    // MARK: - fastStage
    nonisolated private func fastStage(
        processedFiles: [(filename: String, sourceURL: URL, digit: String, needsResize: Bool)],
        theme: PasscodeTheme,
        stageDir: URL
    ) throws -> Int {
        let fm = FileManager.default
        let n = processedFiles.count
        guard n > 0 else { return 0 }

        fm.createFile(atPath: stageDir.appendingPathComponent("_big").path, contents: nil)

        var primaryIndices: [Int] = []
        primaryIndices.reserveCapacity(16)
        var primaryURLByDigit: [String: URL] = [:]
        primaryURLByDigit.reserveCapacity(16)
        var nonPrimaryIndices: [Int] = []
        nonPrimaryIndices.reserveCapacity(n)

        for i in 0..<n {
            let p = processedFiles[i]
            if primaryURLByDigit[p.digit] == nil {
                primaryIndices.append(i)
                primaryURLByDigit[p.digit] = stageDir.appendingPathComponent(p.filename)
            } else {
                nonPrimaryIndices.append(i)
            }
        }

        if !primaryIndices.isEmpty {
            DispatchQueue.concurrentPerform(iterations: primaryIndices.count) { idx in
                autoreleasepool {
                    let p = processedFiles[primaryIndices[idx]]
                    guard let dest = primaryURLByDigit[p.digit] else { return }
                    if p.needsResize {
                        guard let image = UIImage(contentsOfFile: p.sourceURL.path) else { return }
                        let processed = PasscodeThemeViewModel.resizeImage(
                            image,
                            for: theme.keySize,
                            detectedSize: theme.detectedSize
                        )
                        guard let data = processed.pngData() else { return }
                        try? data.write(to: dest)
                    } else {
                        if (try? fm.linkItem(at: p.sourceURL, to: dest)) == nil {
                            try? fm.copyItem(at: p.sourceURL, to: dest)
                        }
                    }
                }
            }
        }

        if !nonPrimaryIndices.isEmpty {
            DispatchQueue.concurrentPerform(iterations: nonPrimaryIndices.count) { idx in
                autoreleasepool {
                    let p = processedFiles[nonPrimaryIndices[idx]]
                    guard let src = primaryURLByDigit[p.digit] else { return }
                    let dest = stageDir.appendingPathComponent(p.filename)
                    if (try? fm.linkItem(at: src, to: dest)) == nil {
                        try? fm.copyItem(at: src, to: dest)
                    }
                }
            }
        }

        return n + 1
    }

    // MARK: - Ghi trực tiếp qua sandbox token hotd0g
    nonisolated private func copyStageToTargetWithHotd0g(
        stageDir: URL,
        targetDir: String,
        totalPerVersion: Int,
        logLevel: LogLevel,
        onLogUpdate: @escaping (String) -> Void
    ) throws {
        let fm = FileManager.default
        let resolvedTargetDir = try PasscodeHotd0gBridge.grantAccess(for: targetDir, onLogUpdate: onLogUpdate)

        if fm.fileExists(atPath: resolvedTargetDir) {
            try? fm.removeItem(atPath: resolvedTargetDir)
        }
        try fm.createDirectory(atPath: resolvedTargetDir, withIntermediateDirectories: true)

        let items = try fm.contentsOfDirectory(atPath: stageDir.path)
        let logBatch: Int = {
            switch logLevel {
            case .silent:  return 999_999
            case .normal:  return 200
            case .verbose: return 1
            }
        }()

        let targetBaseURL = URL(fileURLWithPath: resolvedTargetDir, isDirectory: true)
        for (idx, item) in items.enumerated() {
            let srcURL = stageDir.appendingPathComponent(item)
            let dstURL = targetBaseURL.appendingPathComponent(item)
            if fm.fileExists(atPath: dstURL.path) {
                try? fm.removeItem(at: dstURL)
            }
            try fm.copyItem(at: srcURL, to: dstURL)

            let current = idx + 1
            if current % logBatch == 0 || current == totalPerVersion {
                let msg = "  \(current)/\(totalPerVersion): write file \(item)"
                DispatchQueue.main.async { onLogUpdate(msg) }
            }
        }
    }

    // MARK: - writeOneVersion (hotd0g PoC)
    nonisolated private func writeOneVersion(
        versionName: String,
        targetPath: String,
        stageDir: URL,
        sampleFile: String,
        totalPerVersion: Int,
        shouldVerify: Bool,
        logLevel: LogLevel,
        retryAttempts: Int,
        onLogUpdate: @escaping (String) -> Void
    ) async throws {
        let maxAttempts = max(1, min(3, retryAttempts))
        var lastError: Error?

        for attempt in 1...maxAttempts {
            do {
                try copyStageToTargetWithHotd0g(
                    stageDir: stageDir,
                    targetDir: targetPath,
                    totalPerVersion: totalPerVersion,
                    logLevel: logLevel,
                    onLogUpdate: onLogUpdate
                )

                guard shouldVerify else { return }

                let resolvedDir = (try? PasscodeHotd0gBridge.grantAccess(for: targetPath, onLogUpdate: nil)) ?? targetPath
                let samplePath = (resolvedDir as NSString).appendingPathComponent(sampleFile)
                let ok = PasscodeHotd0gBridge.verifyFileExists(at: samplePath)
                if ok { return }

                DispatchQueue.main.async {
                    onLogUpdate("  ⚠️ Attempt \(attempt)/\(maxAttempts) verify FAIL, retry...")
                }
            } catch {
                lastError = error
                DispatchQueue.main.async {
                    onLogUpdate("  ⚠️ Attempt \(attempt)/\(maxAttempts) error: \(error.localizedDescription)")
                }
                if attempt < maxAttempts {
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
        }

        throw NSError(
            domain: "Hotd0g",
            code: -40,
            userInfo: [NSLocalizedDescriptionKey: "Ghi \(versionName) thất bại sau \(maxAttempts) lần. Lỗi cuối: \(lastError?.localizedDescription ?? "verify fail")"]
        )
    }

    // MARK: - Apply Theme
    func applyTheme(
        _ theme: PasscodeTheme,
        store: ToolStore,
        onLogUpdate: @escaping (String) -> Void
    ) async throws {
        guard activeTaskID == nil else { return }
        let myID = UUID()
        activeTaskID = myID
        isProcessing = true
        defer {
            if activeTaskID == myID { activeTaskID = nil }
            isProcessing = false
        }

        PasscodeHotd0gBridge.installLogger(onLogUpdate)

        let startTime = Date()
        let language = self.store.globalCustomPrefix
        let boldMode = self.store.globalBoldMode
        let telephony = self.store.globalTelephonyVersion

        var seenVersions = Set<String>()
        let rawVersions = telephony.targetFolders
        let versions = rawVersions
            .filter { seenVersions.insert($0).inserted }
            .sorted {
                PasscodeThemeViewModel.extractVersionNumber($0) < PasscodeThemeViewModel.extractVersionNumber($1)
            }
        let totalVersions = versions.count

        onLogUpdate("[1/5] Prepare: Lang=\(language.displayName), Bold=\(boldMode.rawValue), Ver=\(telephony.displayName)")
        onLogUpdate("  → Backend: hotd0g XPC · Preset: \(speedPreset.displayName) · verify=\(verifyAfterWrite ? (verifyAllVersions ? "all" : "last") : "off") · retry=\(retryAttempts)")
        onLogUpdate("  → Sẽ ghi \(totalVersions) folder: \(versions.joined(separator: " → "))")

        try PasscodeHotd0gBridge.ensureConnected()
        onLogUpdate("[2/5] hotd0g VoiceShortcuts XPC connected")

        let tProcess = Date()
        let processedFiles = try processThemeFiles(theme: theme, language: language, boldMode: boldMode)
        let processMs = Int(Date().timeIntervalSince(tProcess) * 1000)
        guard !processedFiles.isEmpty else { throw PasscodeThemeError.noImagesProcessed }

        let fm = FileManager.default
        let stageDir = fm.temporaryDirectory
            .appendingPathComponent("hotd0g_passthm_\(UUID().uuidString)")
        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stageDir) }

        let tStage = Date()
        let totalPerVersion = try fastStage(processedFiles: processedFiles, theme: theme, stageDir: stageDir)
        let stageMs = Int(Date().timeIntervalSince(tStage) * 1000)

        onLogUpdate("[3/5] Matrix: \(totalPerVersion) file/version × \(totalVersions) = \(totalPerVersion * totalVersions) file (process \(processMs)ms, stage \(stageMs)ms)")

        let sampleFile = processedFiles.first!.filename
        var perVersionTimes: [(String, Int)] = []
        perVersionTimes.reserveCapacity(totalVersions)
        let tWrite = Date()

        for (idx, versionName) in versions.enumerated() {
            let targetPath = "/private/var/mobile/Library/Caches/\(versionName)"
            let tVer = Date()
            let isLastVersion = (idx == totalVersions - 1)
            let shouldVerify = verifyAfterWrite && (verifyAllVersions || isLastVersion)
            onLogUpdate("[4/5] Version \(idx+1)/\(totalVersions): \(versionName)\(shouldVerify ? " (verify)" : "")")

            try await writeOneVersion(
                versionName: versionName,
                targetPath: targetPath,
                stageDir: stageDir,
                sampleFile: sampleFile,
                totalPerVersion: totalPerVersion,
                shouldVerify: shouldVerify,
                logLevel: logLevel,
                retryAttempts: retryAttempts,
                onLogUpdate: onLogUpdate
            )

            let ms = Int(Date().timeIntervalSince(tVer) * 1000)
            perVersionTimes.append((versionName, ms))
            let runningTotal = Int(Date().timeIntervalSince(startTime) * 1000)
            onLogUpdate(String(format: "  ✅ %@: %@ (%dms) — tổng %.2fs",
                               versionName,
                               shouldVerify ? "verified" : "done",
                               ms,
                               Double(runningTotal) / 1000))
        }

        let writeMs = Int(Date().timeIntervalSince(tWrite) * 1000)
        let totalMs = Int(Date().timeIntervalSince(startTime) * 1000)

        onLogUpdate("[5/5] Done")
        onLogUpdate("  Tổng file: \(totalPerVersion * totalVersions)")
        for (name, ms) in perVersionTimes {
            onLogUpdate("  • \(name): \(ms)ms")
        }
        onLogUpdate("  Write: \(writeMs)ms")
        onLogUpdate(String(format: "  ⏱ Elapsed (từ lúc ấn Apply): %.2fs", Double(totalMs) / 1000))
        onLogUpdate("  → Reboot / Respring để áp dụng Passcode Theme")
    }

    // MARK: - Reset (hotd0g PoC)
    func resetTheme(store: ToolStore, onLogUpdate: @escaping (String) -> Void) async throws {
        guard activeTaskID == nil else { return }
        let myID = UUID()
        activeTaskID = myID
        isProcessing = true
        defer {
            if activeTaskID == myID { activeTaskID = nil }
            isProcessing = false
        }

        PasscodeHotd0gBridge.installLogger(onLogUpdate)

        let telephony = self.store.globalTelephonyVersion
        var seen = Set<String>()
        let versions = telephony.targetFolders.filter { seen.insert($0).inserted }
        let cacheDirs = versions.map { "/private/var/mobile/Library/Caches/\($0)" }

        try PasscodeHotd0gBridge.ensureConnected()
        let fm = FileManager.default
        for dir in cacheDirs {
            let resolved = try PasscodeHotd0gBridge.grantAccess(for: dir, onLogUpdate: onLogUpdate)
            if fm.fileExists(atPath: resolved) {
                try? fm.removeItem(atPath: resolved)
            }
            try? fm.createDirectory(atPath: resolved, withIntermediateDirectories: true)
        }

        onLogUpdate("Đã xoá Passcode Theme qua hotd0g (\(versions.count) folder: \(versions.joined(separator: ", ")))")
        onLogUpdate("Đang khởi động lại...")
        try await Task.sleep(nanoseconds: UInt64(rebootDelayMs) * 1_000_000)
        RebootHelper.rebootDevice()
    }
}

enum PasscodeThemeError: LocalizedError {
    case accessDenied, noImagesFound, noImagesProcessed, invalidFormat
    var errorDescription: String? {
        switch self {
        case .accessDenied:      return "Không có quyền truy cập file."
        case .noImagesFound:     return "Không tìm thấy ảnh."
        case .noImagesProcessed: return "Không xử lý được ảnh."
        case .invalidFormat:     return "Định dạng theme không hợp lệ (chỉ hỗ trợ .zip, .passthm, .3105pass)."
        }
    }
}
