import SwiftUI
import Foundation
import Darwin
import UIKit
import AirliftFFI

private struct ScannedAppItem: Identifiable, Hashable {
    let id: String
    let name: String
    let bundleID: String
    let containerPath: String
    let icon: UIImage?
    let isContainerUUIDOnly: Bool
}

private enum InstalledAppScanner {
    private static let fm = FileManager.default
    private static let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
    private static let primaryRoot = "/var/mobile/Containers/Data/Application"
    private static let fallbackRoot = "/private/var/mobile/Containers/Data/Application"
    private static var sessionCache: [ScannedAppItem]?

    private static func resolveProviderPointer() -> UnsafeMutableRawPointer? {
        guard let rtld = rtldDefault else { return nil }
        for symName in ["gIdeviceProvider", "ideviceProvider", "providerHandle"] {
            if let sym = dlsym(rtld, symName) {
                let ptr = sym.assumingMemoryBound(to: UnsafeMutableRawPointer?.self).pointee
                if ptr != nil { return ptr }
            }
        }
        return nil
    }

    private static func queryAppListDictionaries() -> [[String: String]] {
        var dicts: [[String: String]] = []
        guard let rtld = rtldDefault,
              let provider = resolveProviderPointer() else { return dicts }

        typealias ListFn = @convention(c) (
            UnsafeMutableRawPointer?,
            AutoreleasingUnsafeMutablePointer<NSString?>?
        ) -> NSDictionary?

        for fnName in ["list_all_apps", "list_installed_apps", "list_hidden_system_apps"] {
            guard let sym = dlsym(rtld, fnName) else { continue }
            let fn = unsafeBitCast(sym, to: ListFn.self)
            var errStr: NSString?
            if let rawDict = fn(provider, &errStr) as? [AnyHashable: Any] {
                var converted: [String: String] = [:]
                for (k, v) in rawDict {
                    let bid = String(describing: k).trimmingCharacters(in: .whitespacesAndNewlines)
                    let appName = String(describing: v).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !bid.isEmpty {
                        converted[bid] = appName
                    }
                }
                if !converted.isEmpty {
                    dicts.append(converted)
                }
            }
        }
        return dicts
    }

    private static func queryAppIcon(bundleID: String) -> UIImage? {
        guard let rtld = rtldDefault,
              let provider = resolveProviderPointer(),
              let sym = dlsym(rtld, "getAppIcon") else { return nil }

        typealias IconFn = @convention(c) (
            UnsafeMutableRawPointer?,
            NSString?,
            AutoreleasingUnsafeMutablePointer<NSString?>?
        ) -> UIImage?

        let fn = unsafeBitCast(sym, to: IconFn.self)
        var errStr: NSString?
        return fn(provider, bundleID as NSString, &errStr)
    }

    private static func extractUUID(from path: String) -> String? {
        for comp in path.components(separatedBy: "/").reversed() {
            let trimmed = comp.trimmingCharacters(in: .whitespacesAndNewlines)
            if UUID(uuidString: trimmed) != nil {
                return trimmed.uppercased()
            }
        }
        return nil
    }

    private static func bestAppName(rawName: String?, bundleID: String, cachedName: String?) -> String {
        if let n = rawName?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
            return n
        }
        if let c = cachedName?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty {
            return c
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

    @discardableResult
    private static func ensureRootAccess(_ root: String) -> Bool {
        let std = (root as NSString).standardizingPath
        if fm.isReadableFile(atPath: std) {
            return true
        }
        let (ok, _, _) = wq.grantAccess(path: std, requireWrite: false, allowFsgetpathFallback: true)
        if ok || fm.isReadableFile(atPath: std) {
            return true
        }
        let (fd, _) = NativeWorseQuery.shared.grantViaFsgetpath(
            targetFile: std,
            requireWrite: false,
            allowRecursiveWq: false
        )
        if fd >= 0 {
            Darwin.close(Int32(truncatingIfNeeded: fd))
            return true
        }
        return false
    }

    private static func listContainerDirs(forceRefresh: Bool) -> [String] {
        for root in [primaryRoot, fallbackRoot] {
            _ = ensureRootAccess(root)
            var paths = fsHandlers.getDirPaths(root, forceRefresh: forceRefresh)
            if paths.isEmpty, let names = try? fm.contentsOfDirectory(atPath: root), !names.isEmpty {
                paths = names.map { (root as NSString).appendingPathComponent($0) }
            }
            if !paths.isEmpty {
                return paths
            }
        }
        return []
    }

    static func scanApps(forceRefresh: Bool = false) -> [ScannedAppItem] {
        if !forceRefresh, let cached = sessionCache, !cached.isEmpty {
            return cached
        }

        if forceRefresh {
            CSStoreEngine.shared.invalidateCache()
            fsHandlers.invalidateCache()
        }

        let store = zPatchStore.shared
        store.ensureLoaded()

        var byLowerBID: [String: ScannedAppItem] = [:]
        var uuidToRecord: [String: (bid: String, name: String, containerPath: String)] = [:]

        // 1. Từ applist (nếu có provider pointer tại runtime)
        for dict in queryAppListDictionaries() {
            for (rawBID, rawName) in dict {
                let cleanBID = zPatchItem.normalizedBundleID(rawBID)
                guard !cleanBID.isEmpty else { continue }
                let key = cleanBID.lowercased()
                let cachedName = store.cachedAppName(for: cleanBID)
                let displayName = bestAppName(rawName: rawName, bundleID: cleanBID, cachedName: cachedName)
                let icon = store.cachedAppIcon(for: cleanBID) ?? queryAppIcon(bundleID: cleanBID)
                let container = CSStoreEngine.shared.lookupAppContainer(forBundleID: cleanBID).1
                    .map { CSStoreEngine.normalizeVarPath($0) } ?? ""

                byLowerBID[key] = ScannedAppItem(
                    id: key,
                    name: displayName,
                    bundleID: cleanBID,
                    containerPath: container,
                    icon: icon,
                    isContainerUUIDOnly: false
                )

                if !container.isEmpty, let uuid = extractUUID(from: container) {
                    uuidToRecord[uuid] = (bid: cleanBID, name: displayName, containerPath: container)
                }
            }
        }

        // 2. Từ CSStoreEngine
        for rec in CSStoreEngine.shared.allAppRecords() {
            let cleanBID = zPatchItem.normalizedBundleID(rec.bundleID)
            guard !cleanBID.isEmpty else { continue }
            let key = cleanBID.lowercased()
            let cachedName = store.cachedAppName(for: cleanBID)
            let displayName = bestAppName(rawName: rec.name, bundleID: cleanBID, cachedName: cachedName)
            let normDataPath = CSStoreEngine.normalizeVarPath(rec.dataContainerPath)
            let icon = byLowerBID[key]?.icon ?? store.cachedAppIcon(for: cleanBID)

            if let existing = byLowerBID[key] {
                byLowerBID[key] = ScannedAppItem(
                    id: existing.id,
                    name: existing.name.isEmpty ? displayName : existing.name,
                    bundleID: existing.bundleID,
                    containerPath: existing.containerPath.isEmpty ? normDataPath : existing.containerPath,
                    icon: icon,
                    isContainerUUIDOnly: false
                )
            } else {
                byLowerBID[key] = ScannedAppItem(
                    id: key,
                    name: displayName,
                    bundleID: cleanBID,
                    containerPath: normDataPath,
                    icon: icon,
                    isContainerUUIDOnly: false
                )
            }

            if !normDataPath.isEmpty, let uuid = extractUUID(from: normDataPath) {
                uuidToRecord[uuid] = (bid: cleanBID, name: displayName, containerPath: normDataPath)
            }
        }

        // 3. Từ zPatchStore patches
        for patch in store.patches {
            let cleanBID = zPatchItem.normalizedBundleID(patch.bundleID)
            guard !cleanBID.isEmpty else { continue }
            let key = cleanBID.lowercased()
            let normCachedPath = CSStoreEngine.normalizeVarPath(patch.cachedDestinationPath ?? "")
            let displayName = bestAppName(
                rawName: nil,
                bundleID: cleanBID,
                cachedName: store.cachedAppName(for: cleanBID)
            )
            let icon = byLowerBID[key]?.icon ?? store.cachedAppIcon(for: cleanBID)

            if let existing = byLowerBID[key] {
                if existing.containerPath.isEmpty && !normCachedPath.isEmpty {
                    byLowerBID[key] = ScannedAppItem(
                        id: existing.id,
                        name: existing.name,
                        bundleID: existing.bundleID,
                        containerPath: normCachedPath,
                        icon: icon,
                        isContainerUUIDOnly: false
                    )
                }
            } else {
                byLowerBID[key] = ScannedAppItem(
                    id: key,
                    name: displayName,
                    bundleID: cleanBID,
                    containerPath: normCachedPath,
                    icon: icon,
                    isContainerUUIDOnly: false
                )
            }

            if !normCachedPath.isEmpty, let uuid = extractUUID(from: normCachedPath) {
                if uuidToRecord[uuid] == nil {
                    uuidToRecord[uuid] = (bid: cleanBID, name: displayName, containerPath: normCachedPath)
                }
            }
        }

        // 4. Quét thư mục container /var/mobile/Containers/Data/Application (1 lần/phiên)
        let rawDirs = listContainerDirs(forceRefresh: forceRefresh)
        var seenUUIDs = Set<String>()

        for rawPath in rawDirs {
            let stdPath = CSStoreEngine.normalizeVarPath((rawPath as NSString).standardizingPath)
            guard let uuid = extractUUID(from: stdPath), !seenUUIDs.contains(uuid) else { continue }
            seenUUIDs.insert(uuid)

            if let matched = uuidToRecord[uuid] {
                let key = matched.bid.lowercased()
                if let existing = byLowerBID[key], existing.containerPath.isEmpty {
                    byLowerBID[key] = ScannedAppItem(
                        id: existing.id,
                        name: existing.name,
                        bundleID: existing.bundleID,
                        containerPath: stdPath,
                        icon: existing.icon,
                        isContainerUUIDOnly: false
                    )
                }
                continue
            }

            if let rawXattrBID = getBIDFromXattr(URL(fileURLWithPath: stdPath)) {
                let cleanBID = zPatchItem.normalizedBundleID(rawXattrBID)
                if !cleanBID.isEmpty {
                    let key = cleanBID.lowercased()
                    let displayName = bestAppName(
                        rawName: nil,
                        bundleID: cleanBID,
                        cachedName: store.cachedAppName(for: cleanBID)
                    )
                    if byLowerBID[key] == nil {
                        byLowerBID[key] = ScannedAppItem(
                            id: key,
                            name: displayName,
                            bundleID: cleanBID,
                            containerPath: stdPath,
                            icon: store.cachedAppIcon(for: cleanBID) ?? queryAppIcon(bundleID: cleanBID),
                            isContainerUUIDOnly: false
                        )
                    }
                    continue
                }
            }

            let uuidKey = "uuid_\(uuid.lowercased())"
            if byLowerBID[uuidKey] == nil {
                byLowerBID[uuidKey] = ScannedAppItem(
                    id: uuidKey,
                    name: "Container \(uuid.prefix(8))",
                    bundleID: uuid,
                    containerPath: stdPath,
                    icon: nil,
                    isContainerUUIDOnly: true
                )
            }
        }

        let sorted = byLowerBID.values.sorted { lhs, rhs in
            if lhs.isContainerUUIDOnly != rhs.isContainerUUIDOnly {
                return !lhs.isContainerUUIDOnly
            }
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp == .orderedSame {
                return lhs.bundleID.localizedCaseInsensitiveCompare(rhs.bundleID) == .orderedAscending
            }
            return cmp == .orderedAscending
        }

        if !sorted.isEmpty {
            sessionCache = sorted
        }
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

    private var filteredApps: [ScannedAppItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return apps }
        return apps.filter {
            $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if isLoading && apps.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Đang tải danh sách app...")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else if filteredApps.isEmpty {
                    Text("Không tìm thấy app nào")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(filteredApps) { app in
                        let isSelected = bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame
                        Button {
                            bundleID = app.bundleID
                            if !app.isContainerUUIDOnly {
                                if !app.containerPath.isEmpty {
                                    zPatchStore.shared.registerContainer(bundleID: app.bundleID, containerPath: app.containerPath)
                                }
                                zPatchStore.shared.registerAppMeta(bundleID: app.bundleID, appName: app.name, icon: app.icon)
                            }
                            onSelectBundleID?(app.bundleID)
                            dismiss()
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
            .searchable(text: $searchText, prompt: "Tìm tên app hoặc Bundle ID")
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
