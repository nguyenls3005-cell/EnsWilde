import SwiftUI
import Foundation
import UIKit
import AirliftFFI

private struct ScannedAppItem: Identifiable, Hashable {
    let id: String
    let name: String
    let bundleID: String
    let containerPath: String
    let icon: UIImage?
}

private enum InstalledAppScanner {
    private static let scanLock = NSLock()
    private static var cachedScanResult: [ScannedAppItem] = []

    private static func isValidBundleID(_ bid: String) -> Bool {
        let trimmed = bid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, UUID(uuidString: trimmed) == nil else { return false }
        return trimmed.contains(".")
    }

    private static func isRandomHashOrId(_ token: String) -> Bool {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return true }
        if UUID(uuidString: t) != nil { return true }
        // Toàn số dài (vd: 100083265255011)
        if t.count >= 8 && t.range(of: "^[0-9]+$", options: .regularExpression) != nil {
            return true
        }
        // Chuỗi hex/hash dài có cả chữ và số (vd: 04b9c3e1e1c3a2d707e0dec16f2b1aea, 2kbq6dr4yt)
        if t.count >= 8 && t.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil {
            let hasLetter = t.rangeOfCharacter(from: .letters) != nil
            let hasDigit = t.rangeOfCharacter(from: .decimalDigits) != nil
            if hasLetter && hasDigit {
                return true
            }
            if t.count >= 16 && t.range(of: "^[0-9a-fA-F]+$", options: .regularExpression) != nil {
                return true
            }
        }
        return false
    }

    private static func deriveDisplayName(from bundleID: String, rawName: String?, cachedName: String?) -> String {
        if let c = cachedName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !c.isEmpty, c.caseInsensitiveCompare(bundleID) != .orderedSame, !isRandomHashOrId(c) {
            return c
        }
        if let n = rawName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !n.isEmpty, n.caseInsensitiveCompare(bundleID) != .orderedSame, !isRandomHashOrId(n) {
            return n
        }

        let parts = bundleID.split(separator: ".").map(String.init)
        let skippedWords: Set<String> = [
            "com", "net", "org", "io", "co", "app", "apps", "ios", "mobile", "client",
            "official", "free", "pro", "plus", "widget", "extension", "share", "intent",
            "notification", "remotefeatureflags", "iga", "odvm", "account"
        ]

        // Duyệt từ cuối lên để tìm segment có ý nghĩa, bỏ qua hash / số / suffix chung
        for idx in stride(from: parts.count - 1, through: 0, by: -1) {
            let seg = parts[idx]
            let low = seg.lowercased()
            if skippedWords.contains(low) || isRandomHashOrId(seg) {
                continue
            }
            // Nếu segment này là tên app (vd: Authenticator, a-Shell-mini, bitwarden)
            if seg.contains("-") {
                return seg.split(separator: "-")
                    .map { part in
                        let s = String(part)
                        return s.count <= 2 ? s.uppercased() : s.prefix(1).uppercased() + s.dropFirst()
                    }
                    .joined(separator: "-")
            }
            if seg.count <= 3 && seg == seg.lowercased() {
                return seg.uppercased()
            }
            return seg.prefix(1).uppercased() + seg.dropFirst()
        }

        return parts.first ?? bundleID
    }

    private static func upsertApp(
        into map: inout [String: ScannedAppItem],
        bundleID rawBID: String,
        name rawName: String?,
        containerPath: String,
        icon: UIImage? = nil
    ) {
        let trimmedBID = rawBID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidBundleID(trimmedBID) else { return }

        // Giữ nguyên chữ hoa/thường gốc của Bundle ID (chỉ chuẩn hóa typo con.lemon.lvoverseas)
        let cleanBID = trimmedBID.caseInsensitiveCompare("con.lemon.lvoverseas") == .orderedSame
            ? "com.lemon.lvoverseas"
            : trimmedBID

        let key = cleanBID.lowercased()
        let store = zPatchStore.shared
        let cachedName = store.cachedAppName(for: cleanBID)
        let resolvedName = deriveDisplayName(from: cleanBID, rawName: rawName, cachedName: cachedName)
        let resolvedIcon = icon ?? store.cachedAppIcon(for: cleanBID)
        let normContainer = containerPath.isEmpty ? "" : CSStoreEngine.normalizeVarPath(containerPath)

        if let existing = map[key] {
            let existingIsFallback = isRandomHashOrId(existing.name) || existing.name.caseInsensitiveCompare(existing.bundleID) == .orderedSame
            let newIsBetter = !isRandomHashOrId(resolvedName) && resolvedName.caseInsensitiveCompare(cleanBID) != .orderedSame
            let finalName = (existingIsFallback && newIsBetter) ? resolvedName : existing.name
            let finalContainer = existing.containerPath.isEmpty ? normContainer : existing.containerPath
            map[key] = ScannedAppItem(
                id: existing.id,
                name: finalName,
                bundleID: existing.bundleID,
                containerPath: finalContainer,
                icon: existing.icon ?? resolvedIcon
            )
        } else {
            map[key] = ScannedAppItem(
                id: key,
                name: resolvedName,
                bundleID: cleanBID,
                containerPath: normContainer,
                icon: resolvedIcon
            )
        }

        if !isRandomHashOrId(resolvedName) && resolvedName.caseInsensitiveCompare(cleanBID) != .orderedSame {
            store.registerAppMeta(bundleID: cleanBID, appName: resolvedName, icon: resolvedIcon)
        }
    }

    private static func extractNameFromPlistDict(_ dict: [String: Any]) -> String? {
        let keys = [
            "CFBundleDisplayName",
            "CFBundleName",
            "MCMMetadataDisplayName",
            "AppName",
            "DisplayName"
        ]
        for k in keys {
            if let val = dict[k] as? String {
                let trimmed = val.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, !trimmed.hasPrefix("$("), !isRandomHashOrId(trimmed) {
                    return trimmed
                }
            }
        }
        return nil
    }

    private static func extractContainerInfoFast(dirPath: String, fm: FileManager) -> (bundleID: String?, appName: String?) {
        var detectedBID: String? = nil
        var detectedName: String? = nil

        if let xattrBID = getBIDFromXattr(URL(fileURLWithPath: dirPath)), isValidBundleID(xattrBID) {
            detectedBID = xattrBID
        }

        let metaPath = (dirPath as NSString).appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
        if fm.fileExists(atPath: metaPath),
           let metaData = try? Data(contentsOf: URL(fileURLWithPath: metaPath)),
           metaData.count <= 512_000,
           let plist = try? PropertyListSerialization.propertyList(from: metaData, options: [], format: nil) as? [String: Any] {
            if detectedBID == nil {
                let candidates = [
                    plist["MCMMetadataIdentifier"] as? String,
                    plist["MCMMetadataBundleIdentifier"] as? String,
                    plist["BundleIdentifier"] as? String,
                    plist["CFBundleIdentifier"] as? String
                ]
                detectedBID = candidates.compactMap { $0 }.first(where: { isValidBundleID($0) })
            }
            detectedName = extractNameFromPlistDict(plist)
        }

        // Chỉ đọc đúng 1 file plist trùng Bundle ID nếu chưa có tên
        if detectedName == nil, let bid = detectedBID {
            let appPrefPath = ((dirPath as NSString).appendingPathComponent("Library/Preferences") as NSString)
                .appendingPathComponent("\(bid).plist")
            if fm.fileExists(atPath: appPrefPath),
               let pData = try? Data(contentsOf: URL(fileURLWithPath: appPrefPath)),
               pData.count <= 512_000,
               let pDict = try? PropertyListSerialization.propertyList(from: pData, options: [], format: nil) as? [String: Any] {
                detectedName = extractNameFromPlistDict(pDict)
            }
        }

        return (detectedBID, detectedName)
    }

    private static func scanDataContainers(into map: inout [String: ScannedAppItem]) {
        let root = "/private/var/mobile/Containers/Data/Application"
        let fm = FileManager.default
        _ = wq.grantAccess(path: root, requireWrite: false, allowFsgetpathFallback: true)

        var dirs = fsHandlers.getDirPaths(root, forceRefresh: false)
        if dirs.isEmpty, let names = try? fm.contentsOfDirectory(atPath: root) {
            dirs = names.map { (root as NSString).appendingPathComponent($0) }
        }
        guard !dirs.isEmpty else { return }

        for dirPath in dirs {
            let uuid = (dirPath as NSString).lastPathComponent
            guard UUID(uuidString: uuid) != nil else { continue }

            let normDir = CSStoreEngine.normalizeVarPath(dirPath)
            if let knownBID = zPatchStore.shared.bundleIDForContainerUUID(uuid), isValidBundleID(knownBID) {
                upsertApp(into: &map, bundleID: knownBID, name: nil, containerPath: normDir)
                continue
            }

            let info = extractContainerInfoFast(dirPath: dirPath, fm: fm)
            if let bid = info.bundleID {
                upsertApp(into: &map, bundleID: bid, name: info.appName, containerPath: normDir)
                zPatchStore.shared.registerContainer(bundleID: bid, containerPath: normDir)
            }
        }
    }

    static func scanApps(forceRefresh: Bool = false) -> [ScannedAppItem] {
        scanLock.lock()
        if !forceRefresh && !cachedScanResult.isEmpty {
            let snap = cachedScanResult
            scanLock.unlock()
            return snap
        }
        scanLock.unlock()

        if forceRefresh {
            CSStoreEngine.shared.invalidateCache()
        }

        let store = zPatchStore.shared
        store.ensureLoaded()

        var byLowerBID: [String: ScannedAppItem] = [:]

        for rec in CSStoreEngine.shared.allAppRecords() {
            upsertApp(
                into: &byLowerBID,
                bundleID: rec.bundleID,
                name: rec.name,
                containerPath: rec.dataContainerPath
            )
        }

        scanDataContainers(into: &byLowerBID)

        for patch in store.patches {
            upsertApp(
                into: &byLowerBID,
                bundleID: patch.bundleID,
                name: nil,
                containerPath: patch.cachedDestinationPath ?? ""
            )
        }

        let sorted = byLowerBID.values.sorted { lhs, rhs in
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp == .orderedSame {
                return lhs.bundleID.localizedCaseInsensitiveCompare(rhs.bundleID) == .orderedAscending
            }
            return cmp == .orderedAscending
        }

        scanLock.lock()
        cachedScanResult = sorted
        scanLock.unlock()

        return sorted
    }
}

struct AppPickerScannerView: View {
    @Binding var bundleID: String
    @Binding var relativeDestPath: String
    @Binding var sourcePath: String
    var onSavePatch: (() -> Void)? = nil
    var onSelectBundleID: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    @State private var apps: [ScannedAppItem] = []
    @State private var searchText: String = ""
    @State private var isLoading: Bool = false

    init(
        bundleID: Binding<String> = .constant(""),
        relativeDestPath: Binding<String> = .constant(""),
        sourcePath: Binding<String> = .constant(""),
        onSavePatch: (() -> Void)? = nil,
        onSelectBundleID: ((String) -> Void)? = nil
    ) {
        self._bundleID = bundleID
        self._relativeDestPath = relativeDestPath
        self._sourcePath = sourcePath
        self.onSavePatch = onSavePatch
        self.onSelectBundleID = onSelectBundleID
    }

    init(
        selectedBundleID: Binding<String>,
        relativeDestPath: Binding<String> = .constant(""),
        sourcePath: Binding<String> = .constant(""),
        onSavePatch: (() -> Void)? = nil,
        onSelectBundleID: ((String) -> Void)? = nil
    ) {
        self._bundleID = selectedBundleID
        self._relativeDestPath = relativeDestPath
        self._sourcePath = sourcePath
        self.onSavePatch = onSavePatch
        self.onSelectBundleID = onSelectBundleID
    }

    private var trimmedQuery: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredApps: [ScannedAppItem] {
        let q = trimmedQuery.lowercased()
        guard !q.isEmpty else { return apps }
        return apps.filter {
            $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q)
        }
    }

    private var canUseTypedBundleID: Bool {
        let clean = zPatchItem.normalizedBundleID(trimmedQuery)
        return clean.contains(".") && UUID(uuidString: clean) == nil
    }

    var body: some View {
        NavigationStack {
            List {
                if canUseTypedBundleID {
                    let cleanBID = zPatchItem.normalizedBundleID(trimmedQuery)
                    Section {
                        Button {
                            selectBundleID(cleanBID, appName: nil, containerPath: "")
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Dùng Bundle ID này")
                                        .font(.subheadline.weight(.semibold))
                                    Text(cleanBID)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "arrow.up.forward.app")
                            }
                        }
                    }
                }

                if isLoading && apps.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Đang quét danh sách app...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if filteredApps.isEmpty {
                    Text("Không có app khớp. Gõ Bundle ID vào ô tìm kiếm để chọn nhanh.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filteredApps) { app in
                        let isSelected = bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame
                        Button {
                            selectBundleID(app.bundleID, appName: app.name, containerPath: app.containerPath, icon: app.icon)
                        } label: {
                            HStack(spacing: 12) {
                                if let icon = app.icon {
                                    Image(uiImage: icon)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 34, height: 34)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(app.bundleID)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(.tint)
                                        .fontWeight(.semibold)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Tìm tên app hoặc nhập Bundle ID")
            .navigationTitle("Chọn app")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Đóng") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        loadApps(forceRefresh: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .onAppear {
                if apps.isEmpty {
                    loadApps(forceRefresh: false)
                }
            }
        }
    }

    private func selectBundleID(
        _ selected: String,
        appName: String?,
        containerPath: String,
        icon: UIImage? = nil
    ) {
        let clean = zPatchItem.normalizedBundleID(selected)
        guard !clean.isEmpty else { return }
        bundleID = clean
        if !containerPath.isEmpty {
            zPatchStore.shared.registerContainer(bundleID: clean, containerPath: containerPath)
        }
        if let appName, !appName.isEmpty {
            zPatchStore.shared.registerAppMeta(bundleID: clean, appName: appName, icon: icon)
        }
        onSelectBundleID?(clean)
        dismiss()
    }

    private func loadApps(forceRefresh: Bool) {
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let found = InstalledAppScanner.scanApps(forceRefresh: forceRefresh)
            DispatchQueue.main.async {
                self.apps = found
                self.isLoading = false
            }
        }
    }
}
