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
    private static func isValidBundleID(_ bid: String) -> Bool {
        let trimmed = bid.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, UUID(uuidString: trimmed) == nil else { return false }
        return trimmed.contains(".")
    }

    private static func bestAppName(rawName: String?, bundleID: String, cachedName: String?) -> String {
        if let c = cachedName?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty, c != bundleID {
            return c
        }
        if let n = rawName?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty, n != bundleID {
            return n
        }
        let parts = bundleID.split(separator: ".").map(String.init)
        if let last = parts.last, !last.isEmpty {
            let genericSuffixes = ["app", "ios", "mobile", "client", "official", "free", "pro", "plus"]
            if genericSuffixes.contains(last.lowercased()), parts.count >= 2 {
                return parts[parts.count - 2].capitalized
            }
            return last.capitalized
        }
        return bundleID
    }

    private static func upsertApp(
        into map: inout [String: ScannedAppItem],
        bundleID rawBID: String,
        name rawName: String?,
        containerPath: String
    ) {
        let cleanBID = zPatchItem.normalizedBundleID(rawBID)
        guard isValidBundleID(cleanBID) else { return }

        let key = cleanBID.lowercased()
        let store = zPatchStore.shared
        let cachedName = store.cachedAppName(for: cleanBID)
        let resolvedName = bestAppName(rawName: rawName, bundleID: cleanBID, cachedName: cachedName)
        let resolvedIcon = store.cachedAppIcon(for: cleanBID)
        let normContainer = CSStoreEngine.normalizeVarPath(containerPath)

        if let existing = map[key] {
            let hasRealExistingName = !existing.name.isEmpty && existing.name != existing.bundleID
            let finalName = hasRealExistingName ? existing.name : resolvedName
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
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }

    private static func extractBundleIDAndName(fromContainer dirPath: String) -> (bundleID: String?, appName: String?) {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: dirPath)
        var detectedBID: String? = nil
        var detectedName: String? = nil

        if let xattrBID = getBIDFromXattr(url), isValidBundleID(xattrBID) {
            detectedBID = xattrBID
        }

        let metaPath = (dirPath as NSString).appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
        _ = wq.grantAccess(path: metaPath, requireWrite: false, allowFsgetpathFallback: true)
        if let metaData = try? Data(contentsOf: URL(fileURLWithPath: metaPath)),
           let plist = try? PropertyListSerialization.propertyList(from: metaData, options: [], format: nil) as? [String: Any] {
            let candidates = [
                plist["MCMMetadataIdentifier"] as? String,
                plist["MCMMetadataBundleIdentifier"] as? String,
                plist["BundleIdentifier"] as? String,
                plist["CFBundleIdentifier"] as? String
            ]
            if detectedBID == nil {
                detectedBID = candidates.compactMap { $0 }.first(where: { isValidBundleID($0) })
            }
            detectedName = extractNameFromPlistDict(plist)
        }

        let prefsDir = (dirPath as NSString).appendingPathComponent("Library/Preferences")
        _ = wq.grantAccess(path: prefsDir, requireWrite: false, allowFsgetpathFallback: true)
        if let prefItems = try? fm.contentsOfDirectory(atPath: prefsDir) {
            if detectedBID == nil {
                for item in prefItems where item.hasSuffix(".plist") {
                    let bidCandidate = String(item.dropLast(".plist".count))
                    if isValidBundleID(bidCandidate) && !bidCandidate.hasPrefix("com.apple.") {
                        detectedBID = bidCandidate
                        break
                    }
                }
            }

            if detectedName == nil, let bid = detectedBID {
                let appPrefPath = (prefsDir as NSString).appendingPathComponent("\(bid).plist")
                _ = wq.grantAccess(path: appPrefPath, requireWrite: false, allowFsgetpathFallback: true)
                if let pData = try? Data(contentsOf: URL(fileURLWithPath: appPrefPath)),
                   let pDict = try? PropertyListSerialization.propertyList(from: pData, options: [], format: nil) as? [String: Any] {
                    detectedName = extractNameFromPlistDict(pDict)
                }
            }

            if detectedName == nil {
                for item in prefItems.prefix(20) where item.hasSuffix(".plist") && !item.hasPrefix("com.apple.") {
                    let pPath = (prefsDir as NSString).appendingPathComponent(item)
                    _ = wq.grantAccess(path: pPath, requireWrite: false, allowFsgetpathFallback: true)
                    if let pData = try? Data(contentsOf: URL(fileURLWithPath: pPath)),
                       let pDict = try? PropertyListSerialization.propertyList(from: pData, options: [], format: nil) as? [String: Any],
                       let n = extractNameFromPlistDict(pDict) {
                        detectedName = n
                        break
                    }
                }
            }
        }

        return (detectedBID, detectedName)
    }

    private static func scanFromJITContext(into map: inout [String: ScannedAppItem]) {
        guard let allApps = try? JITEnableContext.shared.getAllAppsInfo() as? [String: Any] else { return }
        var dictToCache: [String: [String: Any]] = [:]

        for (rawBID, rawVal) in allApps {
            guard isValidBundleID(rawBID) else { continue }
            var displayName: String? = nil
            var containerStr = ""

            if let info = rawVal as? [String: Any] {
                dictToCache[rawBID] = info
                displayName = extractNameFromPlistDict(info) ?? (info["Name"] as? String)
                containerStr = (info["Container"] as? String) ?? ""
            }

            upsertApp(
                into: &map,
                bundleID: rawBID,
                name: displayName,
                containerPath: containerStr
            )
        }

        if !dictToCache.isEmpty {
            zPatchStore.shared.updateContainerCache(from: dictToCache)
        }
    }

    private static func scanDataContainers(into map: inout [String: ScannedAppItem]) {
        let roots = [
            "/private/var/mobile/Containers/Data/Application",
            "/var/mobile/Containers/Data/Application"
        ]
        let fm = FileManager.default

        for root in roots {
            _ = wq.grantAccess(path: root, requireWrite: false, allowFsgetpathFallback: true)
            var dirs = fsHandlers.getDirPaths(root, forceRefresh: false)
            if dirs.isEmpty, let names = try? fm.contentsOfDirectory(atPath: root) {
                dirs = names.map { (root as NSString).appendingPathComponent($0) }
            }
            guard !dirs.isEmpty else { continue }

            for dirPath in dirs {
                let uuid = (dirPath as NSString).lastPathComponent
                guard UUID(uuidString: uuid) != nil else { continue }

                let info = extractBundleIDAndName(fromContainer: dirPath)
                if let bid = info.bundleID {
                    let normDir = CSStoreEngine.normalizeVarPath(dirPath)
                    upsertApp(
                        into: &map,
                        bundleID: bid,
                        name: info.appName,
                        containerPath: normDir
                    )
                    zPatchStore.shared.registerContainer(bundleID: bid, containerPath: normDir)
                }
            }
        }
    }

    static func scanApps(forceRefresh: Bool = false) -> [ScannedAppItem] {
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

        scanFromJITContext(into: &byLowerBID)
        scanDataContainers(into: &byLowerBID)

        for patch in store.patches {
            upsertApp(
                into: &byLowerBID,
                bundleID: patch.bundleID,
                name: nil,
                containerPath: patch.cachedDestinationPath ?? ""
            )
        }

        return byLowerBID.values.sorted { lhs, rhs in
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp == .orderedSame {
                return lhs.bundleID.localizedCaseInsensitiveCompare(rhs.bundleID) == .orderedAscending
            }
            return cmp == .orderedAscending
        }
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
