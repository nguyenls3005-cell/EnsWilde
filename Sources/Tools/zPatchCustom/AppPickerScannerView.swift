import SwiftUI
import Foundation
import UIKit
import AirliftFFI

private struct ScannedAppItem: Identifiable, Hashable {
    let id: String
    let name: String
    let bundleID: String
    let containerPath: String
    var icon: UIImage?

    static func == (lhs: ScannedAppItem, rhs: ScannedAppItem) -> Bool {
        lhs.id == rhs.id && lhs.bundleID == rhs.bundleID
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

private enum InstalledAppScanner {
    private static let lock = NSLock()
    private static var memoryCache: [ScannedAppItem] = []

    static func sanitizeBundleID(_ raw: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
        let scalars = raw.unicodeScalars.filter { allowed.contains($0) }
        let cleaned = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if cleaned.caseInsensitiveCompare("con.lemon.lvoverseas") == .orderedSame {
            return "com.lemon.lvoverseas"
        }
        return cleaned
    }

    static func isMainAppBundleID(_ bid: String) -> Bool {
        let clean = sanitizeBundleID(bid)
        guard !clean.isEmpty, clean.contains("."), UUID(uuidString: clean) == nil else { return false }
        let low = clean.lowercased()
        if low.hasPrefix("group.") || low.hasPrefix("com.telemetrydeck.") || low.hasPrefix("com.segment.") {
            return false
        }
        return true
    }

    private static func fallbackName(from bundleID: String) -> String {
        let parts = bundleID.split(separator: ".").map(String.init)
        let skipped: Set<String> = [
            "com", "net", "org", "io", "co", "app", "apps", "ios", "mobile", "client",
            "official", "free", "pro", "plus", "widget", "extension", "share", "intent",
            "notification", "remotefeatureflags", "iga", "odvm", "account"
        ]
        for seg in parts.reversed() {
            let low = seg.lowercased()
            if skipped.contains(low) || UUID(uuidString: seg) != nil { continue }
            if seg.count >= 8 && seg.range(of: "^[0-9a-fA-F_-]+$", options: .regularExpression) != nil { continue }
            if seg.count <= 3 && seg == seg.lowercased() { return seg.uppercased() }
            return seg.prefix(1).uppercased() + seg.dropFirst()
        }
        return bundleID
    }

    private static func extractDisplayName(from info: [String: Any], appFolderName: String? = nil) -> String? {
        for key in ["CFBundleDisplayName", "CFBundleName", "MCMMetadataDisplayName"] {
            if let raw = info[key] as? String {
                let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !s.isEmpty, !s.hasPrefix("$(") { return s }
            }
        }
        if let folder = appFolderName, folder.hasSuffix(".app") {
            let base = String(folder.dropLast(4)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !base.isEmpty { return base }
        }
        return nil
    }

    static func upsertApp(
        into map: inout [String: ScannedAppItem],
        bundleID rawBID: String,
        name rawName: String?,
        containerPath: String,
        preferNewName: Bool = false,
        icon: UIImage? = nil
    ) {
        let cleanBID = sanitizeBundleID(rawBID)
        guard isMainAppBundleID(cleanBID) else { return }

        let key = cleanBID.lowercased()
        let store = zPatchStore.shared

        let cleanRawName: String? = {
            guard let n = rawName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !n.isEmpty,
                  n.caseInsensitiveCompare(cleanBID) != .orderedSame else { return nil }
            return n
        }()

        let cachedName: String? = {
            guard let c = store.cachedAppName(for: cleanBID)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !c.isEmpty,
                  c.caseInsensitiveCompare(cleanBID) != .orderedSame else { return nil }
            return c
        }()

        let fb = fallbackName(from: cleanBID)
        let resolvedName = cleanRawName ?? cachedName ?? fb
        let resolvedIcon = icon ?? store.cachedAppIcon(for: cleanBID)
        let normContainer = containerPath.isEmpty ? "" : CSStoreEngine.normalizeVarPath(containerPath)

        if let existing = map[key] {
            let existingIsFallback = existing.name == fb || existing.name.caseInsensitiveCompare(cleanBID) == .orderedSame
            let shouldReplaceName = (cleanRawName != nil) && (existingIsFallback || preferNewName)
            let finalName = shouldReplaceName ? cleanRawName! : existing.name
            let finalContainer = normContainer.isEmpty ? existing.containerPath : normContainer
            map[key] = ScannedAppItem(
                id: key,
                name: finalName,
                bundleID: existing.bundleID,
                containerPath: finalContainer,
                icon: resolvedIcon ?? existing.icon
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

        if let finalItem = map[key], finalItem.name != fb {
            store.registerAppMeta(bundleID: cleanBID, appName: finalItem.name, icon: nil)
        }
    }

    private static func scanInstalledAppBundles(into map: inout [String: ScannedAppItem]) {
        let root = "/private/var/containers/Bundle/Application"
        let fm = FileManager.default
        _ = wq.grantAccess(path: root, requireWrite: false, allowFsgetpathFallback: true)

        guard let uuidNames = try? fm.contentsOfDirectory(atPath: root) else { return }

        for uuid in uuidNames {
            autoreleasepool {
                guard UUID(uuidString: uuid) != nil else { return }
                let uuidPath = (root as NSString).appendingPathComponent(uuid)
                guard let items = try? fm.contentsOfDirectory(atPath: uuidPath),
                      let appFolder = items.first(where: { $0.hasSuffix(".app") }) else { return }

                let infoPath = ((uuidPath as NSString).appendingPathComponent(appFolder) as NSString)
                    .appendingPathComponent("Info.plist")

                guard let data = try? Data(contentsOf: URL(fileURLWithPath: infoPath)),
                      let info = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                      let bid = info["CFBundleIdentifier"] as? String else { return }

                let realName = extractDisplayName(from: info, appFolderName: appFolder)
                upsertApp(into: &map, bundleID: bid, name: realName, containerPath: "", preferNewName: true)
            }
        }
    }

    private static func scanDataContainers(into map: inout [String: ScannedAppItem]) {
        let root = "/private/var/mobile/Containers/Data/Application"
        let fm = FileManager.default
        _ = wq.grantAccess(path: root, requireWrite: false, allowFsgetpathFallback: true)

        var dirs = fsHandlers.getDirPaths(root, forceRefresh: false)
        if dirs.isEmpty, let names = try? fm.contentsOfDirectory(atPath: root) {
            dirs = names.map { (root as NSString).appendingPathComponent($0) }
        }

        for dirPath in dirs {
            autoreleasepool {
                let uuid = (dirPath as NSString).lastPathComponent
                guard UUID(uuidString: uuid) != nil else { return }

                let normDir = CSStoreEngine.normalizeVarPath(dirPath)
                if let knownBID = zPatchStore.shared.bundleIDForContainerUUID(uuid) {
                    upsertApp(into: &map, bundleID: knownBID, name: nil, containerPath: normDir, preferNewName: false)
                    return
                }

                var detectedBID: String? = getBIDFromXattr(URL(fileURLWithPath: dirPath))
                var detectedName: String? = nil

                if detectedBID == nil || !isMainAppBundleID(detectedBID!) {
                    let metaPath = (dirPath as NSString).appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
                    if let data = try? Data(contentsOf: URL(fileURLWithPath: metaPath)),
                       data.count <= 262_144,
                       let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] {
                        detectedBID = [
                            plist["MCMMetadataIdentifier"] as? String,
                            plist["MCMMetadataBundleIdentifier"] as? String,
                            plist["CFBundleIdentifier"] as? String
                        ].compactMap { $0 }.first(where: { isMainAppBundleID($0) })
                        detectedName = extractDisplayName(from: plist)
                    }
                }

                if let bid = detectedBID, isMainAppBundleID(bid) {
                    upsertApp(into: &map, bundleID: bid, name: detectedName, containerPath: normDir, preferNewName: false)
                    zPatchStore.shared.registerContainer(bundleID: sanitizeBundleID(bid), containerPath: normDir)
                }
            }
        }
    }

    static func quickSnapshot() -> [ScannedAppItem] {
        lock.lock()
        if !memoryCache.isEmpty {
            let snap = memoryCache
            lock.unlock()
            return snap
        }
        lock.unlock()
        return []
    }

    static func scanBase() -> [ScannedAppItem] {
        if memoryCache.isEmpty == false {
            return memoryCache
        }

        if let cached = UserDefaults.standard.array(forKey: "cachedAppList") as? [Data] {
            // Nếu cần cache dạng Data, có thể thêm sau. Ở đây quét trực tiếp cho tươi mới.
        }

        let store = zPatchStore.shared
        store.ensureLoaded()

        var byLowerBID: [String: ScannedAppItem] = [:]

        autoreleasepool {
            for rec in CSStoreEngine.shared.allAppRecords() {
                upsertApp(into: &byLowerBID, bundleID: rec.bundleID, name: rec.name, containerPath: rec.dataContainerPath)
            }
        }

        scanInstalledAppBundles(into: &byLowerBID)
        scanDataContainers(into: &byLowerBID)

        for patch in store.patches {
            upsertApp(into: &byLowerBID, bundleID: patch.bundleID, name: nil, containerPath: patch.cachedDestinationPath ?? "")
        }

        let sorted = byLowerBID.values.sorted { lhs, rhs in
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp == .orderedSame {
                return lhs.bundleID.localizedCaseInsensitiveCompare(rhs.bundleID) == .orderedAscending
            }
            return cmp == .orderedAscending
        }

        lock.lock()
        memoryCache = sorted
        lock.unlock()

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
                        Text("Đang tải danh sách app...")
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
                                // Lazy Load Icon: Hiển thị placeholder, tự load khi cuộn tới
                                LazyAppIconView(bundleID: app.bundleID, initialIcon: app.icon)
                                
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
                let snap = InstalledAppScanner.quickSnapshot()
                if !snap.isEmpty {
                    apps = snap
                }
                loadApps(forceRefresh: false)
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
        Task {
            // 1. Quét Base (FileManager + CSStore) ở background an toàn
            var baseApps = await Task.detached(priority: .userInitiated) {
                return autoreleasepool {
                    InstalledAppScanner.scanBase()
                }
            }.value
            
            // 2. Gọi JIT 1 lần duy nhất để lấy App Hệ Thống & App Ẩn (đúng luồng, không văng)
            if let jitApps = try? await Task.detached(priority: .userInitiated, operation: {
                try JITEnableContext.shared.getAllAppsInfo() as? [String: [String: Any]]
            }).value {
                
                var existingBIDs = Set(baseApps.map { $0.bundleID.lowercased() })
                
                for (bid, info) in jitApps {
                    autoreleasepool {
                        let cleanBID = InstalledAppScanner.sanitizeBundleID(bid)
                        guard InstalledAppScanner.isMainAppBundleID(cleanBID) else { return }
                        let key = cleanBID.lowercased()
                        
                        if !existingBIDs.contains(key) {
                            let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? cleanBID
                            let rawContainer = (info["Container"] as? String) ?? ""
                            let normContainer = rawContainer.isEmpty ? "" : CSStoreEngine.normalizeVarPath((rawContainer.replacingOccurrences(of: "file://", with: "") as NSString).standardizingPath)
                            
                            baseApps.append(ScannedAppItem(id: key, name: name, bundleID: cleanBID, containerPath: normContainer, icon: nil))
                            existingBIDs.insert(key)
                        }
                    }
                }
                
                // Sort lại danh sách sau khi merge JIT
                baseApps.sort { lhs, rhs in
                    let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
                    if cmp == .orderedSame {
                        return lhs.bundleID.localizedCaseInsensitiveCompare(rhs.bundleID) == .orderedAscending
                    }
                    return cmp == .orderedAscending
                }
            }
            
            // Lưu cache ngầm
            let finalApps = baseApps
            await MainActor.run {
                self.apps = finalApps
                self.isLoading = false
            }
        }
    }
}

// Lazy Icon View: Không load icon trong lúc quét, tránh tràn RAM gây văng app
private struct LazyAppIconView: View {
    let bundleID: String
    let initialIcon: UIImage?
    @State private var loadedIcon: UIImage?
    
    var body: some View {
        Group {
            if let img = initialIcon ?? loadedIcon {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "app.fill")
                    .resizable()
                    .scaledToFit()
                    .padding(6)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 34, height: 34)
        .background(Color(UIColor.tertiarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onAppear {
            guard (initialIcon ?? loadedIcon) == nil else { return }
            if let cached = zPatchStore.shared.cachedAppIcon(for: bundleID) {
                self.loadedIcon = cached
                return
            }
            // Load Icon thông qua JIT cực nhanh và an toàn
            DispatchQueue.global(qos: .background).async {
                if let icon = try? JITEnableContext.shared.getAppIcon(withBundleId: bundleID) {
                    zPatchStore.shared.registerAppMeta(bundleID: bundleID, appName: nil, icon: icon)
                    DispatchQueue.main.async {
                        self.loadedIcon = icon
                    }
                }
            }
        }
    }
}