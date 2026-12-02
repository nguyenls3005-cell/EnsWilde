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

    private static func cleanFallbackName(from bundleID: String) -> String {
        let parts = bundleID.split(separator: ".").map(String.init)
        let ignored: Set<String> = [
            "app", "ios", "mobile", "client", "official", "free", "pro", "plus",
            "widget", "extension", "share", "intent", "notification", "remotefeatureflags", "iga", "odvm"
        ]
        for token in parts.reversed() {
            let low = token.lowercased()
            let isHashOrTeam = token.count >= 8 && (token.rangeOfCharacter(from: .decimalDigits) != nil || token.count >= 12)
            if !ignored.contains(low) && !isHashOrTeam && UUID(uuidString: token) == nil {
                return token.count <= 3 ? token.uppercased() : token.capitalized
            }
        }
        return bundleID
    }

    private static func upsertApp(
        into map: inout [String: ScannedAppItem],
        bundleID rawBID: String,
        name rawName: String?,
        containerPath: String,
        icon: UIImage? = nil
    ) {
        let cleanBID = zPatchItem.normalizedBundleID(rawBID)
        guard isValidBundleID(cleanBID) else { return }

        let key = cleanBID.lowercased()
        let store = zPatchStore.shared
        let cachedName = store.cachedAppName(for: cleanBID)

        let resolvedName: String = {
            if let n = rawName?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty, n != cleanBID {
                return n
            }
            if let c = cachedName?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty, c != cleanBID {
                return c
            }
            return cleanFallbackName(from: cleanBID)
        }()

        let resolvedIcon = icon ?? store.cachedAppIcon(for: cleanBID)
        let normContainer = containerPath.isEmpty ? "" : CSStoreEngine.normalizeVarPath(containerPath)

        if let existing = map[key] {
            let existingIsFallback = existing.name == cleanFallbackName(from: cleanBID) || existing.name == cleanBID
            let newIsReal = resolvedName != cleanFallbackName(from: cleanBID) && resolvedName != cleanBID
            let finalName = (existingIsFallback && newIsReal) ? resolvedName : existing.name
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

        if resolvedName != cleanBID {
            store.registerAppMeta(bundleID: cleanBID, appName: resolvedName, icon: resolvedIcon)
        }
    }

    // 1. Quét Bundle Container để đọc Info.plist lấy tên thật + Bundle ID
    private static func scanAppBundles(into map: inout [String: ScannedAppItem]) {
        let bundleRoots = [
            "/private/var/containers/Bundle/Application",
            "/var/containers/Bundle/Application"
        ]
        let fm = FileManager.default

        for root in bundleRoots {
            _ = wq.grantAccess(path: root, requireWrite: false, allowFsgetpathFallback: true)
            var uuidDirs = fsHandlers.getDirPaths(root, forceRefresh: false)
            if uuidDirs.isEmpty, let names = try? fm.contentsOfDirectory(atPath: root) {
                uuidDirs = names.map { (root as NSString).appendingPathComponent($0) }
            }
            guard !uuidDirs.isEmpty else { continue }

            for uuidDir in uuidDirs {
                let folderName = (uuidDir as NSString).lastPathComponent
                guard UUID(uuidString: folderName) != nil else { continue }

                _ = wq.grantAccess(path: uuidDir, requireWrite: false, allowFsgetpathFallback: true)
                guard let subItems = try? fm.contentsOfDirectory(atPath: uuidDir),
                      let appFolder = subItems.first(where: { $0.hasSuffix(".app") }) else { continue }

                let appBundlePath = (uuidDir as NSString).appendingPathComponent(appFolder)
                let infoPlistPath = (appBundlePath as NSString).appendingPathComponent("Info.plist")

                _ = wq.grantAccess(path: infoPlistPath, requireWrite: false, allowFsgetpathFallback: true)
                guard let data = try? Data(contentsOf: URL(fileURLWithPath: infoPlistPath)),
                      let info = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                      let bid = info["CFBundleIdentifier"] as? String,
                      isValidBundleID(bid) else { continue }

                // Ưu tiên tên đã dịch (lproj) nếu có, sau đó lấy trong Info.plist
                var displayName = (info["CFBundleDisplayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                if displayName == nil || displayName!.isEmpty {
                    displayName = (info["CFBundleName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                }

                // Kiểm tra InfoPlist.strings (tiếng Việt hoặc tiếng Anh) nếu tên vẫn trống hoặc dạng biến
                if displayName == nil || displayName!.isEmpty || displayName!.hasPrefix("$(") {
                    for lproj in ["vi.lproj", "en.lproj", "Base.lproj"] {
                        let stringsPath = ((appBundlePath as NSString).appendingPathComponent(lproj) as NSString).appendingPathComponent("InfoPlist.strings")
                        _ = wq.grantAccess(path: stringsPath, requireWrite: false, allowFsgetpathFallback: true)
                        if let sData = try? Data(contentsOf: URL(fileURLWithPath: stringsPath)),
                           let sDict = try? PropertyListSerialization.propertyList(from: sData, options: [], format: nil) as? [String: Any] {
                            let locName = (sDict["CFBundleDisplayName"] as? String) ?? (sDict["CFBundleName"] as? String)
                            if let cleanLoc = locName?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanLoc.isEmpty {
                                displayName = cleanLoc
                                break
                            }
                        }
                    }
                }

                upsertApp(into: &map, bundleID: bid, name: displayName, containerPath: "")
            }
            break // Đã quét xong 1 root hợp lệ thì dừng
        }
    }

    // 2. Quét Data Container để lấy đường dẫn dữ liệu (/var/mobile/Containers/Data/Application/<UUID>)
    private static func scanDataContainers(into map: inout [String: ScannedAppItem]) {
        let dataRoots = [
            "/private/var/mobile/Containers/Data/Application",
            "/var/mobile/Containers/Data/Application"
        ]
        let fm = FileManager.default

        for root in dataRoots {
            _ = wq.grantAccess(path: root, requireWrite: false, allowFsgetpathFallback: true)
            var dirs = fsHandlers.getDirPaths(root, forceRefresh: false)
            if dirs.isEmpty, let names = try? fm.contentsOfDirectory(atPath: root) {
                dirs = names.map { (root as NSString).appendingPathComponent($0) }
            }
            guard !dirs.isEmpty else { continue }

            for dirPath in dirs {
                let uuid = (dirPath as NSString).lastPathComponent
                guard UUID(uuidString: uuid) != nil else { continue }

                let normDir = CSStoreEngine.normalizeVarPath(dirPath)
                if let knownBID = zPatchStore.shared.bundleIDForContainerUUID(uuid), isValidBundleID(knownBID) {
                    upsertApp(into: &map, bundleID: knownBID, name: nil, containerPath: normDir)
                    continue
                }

                var detectedBID: String? = nil
                if let xattrBID = getBIDFromXattr(URL(fileURLWithPath: dirPath)), isValidBundleID(xattrBID) {
                    detectedBID = xattrBID
                }

                if detectedBID == nil {
                    let metaPath = (dirPath as NSString).appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
                    _ = wq.grantAccess(path: metaPath, requireWrite: false, allowFsgetpathFallback: true)
                    if let metaData = try? Data(contentsOf: URL(fileURLWithPath: metaPath)),
                       let plist = try? PropertyListSerialization.propertyList(from: metaData, options: [], format: nil) as? [String: Any] {
                        detectedBID = [
                            plist["MCMMetadataIdentifier"] as? String,
                            plist["MCMMetadataBundleIdentifier"] as? String,
                            plist["CFBundleIdentifier"] as? String
                        ].compactMap { $0 }.first(where: { isValidBundleID($0) })
                    }
                }

                if let bid = detectedBID {
                    upsertApp(into: &map, bundleID: bid, name: nil, containerPath: normDir)
                    zPatchStore.shared.registerContainer(bundleID: bid, containerPath: normDir)
                }
            }
            break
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

        // Nguồn 1: CSStoreEngine
        for rec in CSStoreEngine.shared.allAppRecords() {
            upsertApp(
                into: &byLowerBID,
                bundleID: rec.bundleID,
                name: rec.name,
                containerPath: rec.dataContainerPath
            )
        }

        // Nguồn 2: Đọc Info.plist từ /var/containers/Bundle/Application để lấy tên hiển thị gốc
        scanAppBundles(into: &byLowerBID)

        // Nguồn 3: Map đường dẫn Data Container từ /var/mobile/Containers/Data/Application
        scanDataContainers(into: &byLowerBID)

        // Nguồn 4: Các patch đã lưu trong store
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
