import SwiftUI
import Foundation
import UIKit

private struct ScannedAppItem: Identifiable, Hashable {
    let id: String
    let name: String
    let bundleID: String
    let containerPath: String
    let appBundlePath: String
    var icon: UIImage?

    static func == (lhs: ScannedAppItem, rhs: ScannedAppItem) -> Bool {
        lhs.id == rhs.id && lhs.bundleID == rhs.bundleID
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

private enum InstalledAppScanner {
    static func sanitizeBundleID(_ raw: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-_")
        let scalars = raw.unicodeScalars.filter { allowed.contains($0) }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: CharacterSet(charactersIn: "."))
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

    static func resolveBestAppName(bundleID: String, info: [String: Any]?) -> String {
        let cleanBID = sanitizeBundleID(bundleID)
        if let lsName = wq_display_name(cleanBID)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !lsName.isEmpty {
            return lsName
        }

        if let info {
            let candidates = [
                info["CFBundleDisplayName"] as? String,
                info["CFBundleName"] as? String
            ]
            for raw in candidates {
                if let val = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !val.isEmpty,
                   !val.hasPrefix("$(") {
                    return val
                }
            }
        }

        if let cached = zPatchStore.shared.cachedAppName(for: cleanBID)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !cached.isEmpty {
            return cached
        }

        return cleanBID.split(separator: ".").last.map(String.init) ?? cleanBID
    }

    private static func readInfoPlist(at appBundlePath: String) -> [String: Any]? {
        _ = wq.grantAccess(path: appBundlePath, requireWrite: false, allowFsgetpathFallback: true)
        let infoPath = (appBundlePath as NSString).appendingPathComponent("Info.plist")
        _ = wq.grantAccess(path: infoPath, requireWrite: false, allowFsgetpathFallback: true)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: infoPath), options: .mappedIfSafe),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        return plist
    }

    static func scanApps() -> [ScannedAppItem] {
        installWQGrantCallbackIfNeeded()
        wq_load_display_names()

        var byLowerBID: [String: ScannedAppItem] = [:]
        let fm = FileManager.default

        func upsertApp(bundleID: String, rawName: String?, appBundlePath: String, containerPath: String) {
            let cleanBID = sanitizeBundleID(bundleID)
            guard isMainAppBundleID(cleanBID) else { return }

            let key = cleanBID.lowercased()
            let plist = !appBundlePath.isEmpty ? readInfoPlist(at: appBundlePath) : nil
            var resolvedName = resolveBestAppName(bundleID: cleanBID, info: plist)
            if resolvedName == cleanBID,
               let hint = rawName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !hint.isEmpty,
               !hint.hasPrefix("$(") {
                resolvedName = hint
            }

            let resolvedAppPath: String = {
                if !appBundlePath.isEmpty { return appBundlePath }
                return wq_bundle_path_for_id(cleanBID) ?? ""
            }()

            let resolvedContainer: String = {
                if !containerPath.isEmpty { return containerPath }
                return zPatchStore.shared.cachedContainer(for: cleanBID) ?? ""
            }()

            let existing = byLowerBID[key]
            let finalName = (existing?.name.isEmpty == false && existing?.name != existing?.bundleID && resolvedName == cleanBID)
                ? existing!.name
                : resolvedName

            let item = ScannedAppItem(
                id: key,
                name: finalName,
                bundleID: cleanBID,
                containerPath: resolvedContainer.isEmpty ? (existing?.containerPath ?? "") : resolvedContainer,
                appBundlePath: resolvedAppPath.isEmpty ? (existing?.appBundlePath ?? "") : resolvedAppPath,
                icon: existing?.icon
            )
            byLowerBID[key] = item

            if !item.containerPath.isEmpty {
                zPatchStore.shared.registerContainer(bundleID: cleanBID, containerPath: item.containerPath)
            }
            zPatchStore.shared.registerAppMeta(bundleID: cleanBID, appName: finalName, icon: nil)
        }

        // 1. Đọc từ CSStoreEngine trước để có cả Bundle ID, tên app và Data Container
        for rec in CSStoreEngine.shared.allAppRecords() {
            let bid = sanitizeBundleID(rec.bundleID)
            guard isMainAppBundleID(bid) else { continue }
            let container = rec.dataContainerPath.isEmpty ? "" : CSStoreEngine.normalizeVarPath(rec.dataContainerPath)
            upsertApp(
                bundleID: bid,
                rawName: rec.displayName.isEmpty ? nil : rec.displayName,
                appBundlePath: rec.appBundlePath,
                containerPath: container
            )
        }

        // 2. Quét trực tiếp các thư mục Bundle / Applications
        let roots = [
            "/private/var/containers/Bundle/Application",
            "/Applications",
            "/System/Applications"
        ]

        for root in roots {
            _ = wq.grantAccess(path: root, requireWrite: false, allowFsgetpathFallback: true)
            guard let names = try? fm.contentsOfDirectory(atPath: root) else { continue }

            for name in names {
                autoreleasepool {
                    let itemPath = (root as NSString).appendingPathComponent(name)
                    var appPath: String? = nil

                    if UUID(uuidString: name) != nil {
                        _ = wq.grantAccess(path: itemPath, requireWrite: false, allowFsgetpathFallback: true)
                        if let items = try? fm.contentsOfDirectory(atPath: itemPath),
                           let appFolder = items.first(where: { $0.hasSuffix(".app") }) {
                            appPath = (itemPath as NSString).appendingPathComponent(appFolder)
                        }
                    } else if name.hasSuffix(".app") {
                        appPath = itemPath
                    }

                    guard let appBundle = appPath else { return }
                    let info = readInfoPlist(at: appBundle)
                    let bidFromPlist = info?["CFBundleIdentifier"] as? String
                    let bidFromLS = wq_bundle_id_for_container(itemPath)
                    let bid = bidFromPlist ?? bidFromLS ?? ""

                    upsertApp(
                        bundleID: bid,
                        rawName: nil,
                        appBundlePath: appBundle,
                        containerPath: ""
                    )
                }
            }
        }

        return byLowerBID.values.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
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

    private var filteredApps: [ScannedAppItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return apps }
        return apps.filter { $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q) }
    }

    private var canUseTypedBundleID: Bool {
        let clean = zPatchItem.normalizedBundleID(searchText)
        return clean.contains(".") && UUID(uuidString: clean) == nil
    }

    var body: some View {
        NavigationStack {
            List {
                if canUseTypedBundleID {
                    let cleanBID = zPatchItem.normalizedBundleID(searchText)
                    let previewName = InstalledAppScanner.resolveBestAppName(bundleID: cleanBID, info: nil)
                    Section {
                        Button {
                            selectBundleID(cleanBID, appName: previewName, containerPath: "")
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Dùng Bundle ID này (\(previewName))").font(.subheadline.weight(.semibold))
                                    Text(cleanBID).font(.caption.monospaced()).foregroundStyle(.secondary)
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
                        Text("Đang tải danh sách app...").font(.subheadline).foregroundStyle(.secondary)
                    }
                } else if filteredApps.isEmpty {
                    Text("Không có app khớp. Gõ Bundle ID vào ô tìm kiếm để chọn nhanh.")
                        .font(.subheadline).foregroundStyle(.secondary)
                } else {
                    ForEach(filteredApps) { app in
                        let isSelected = bundleID.caseInsensitiveCompare(app.bundleID) == .orderedSame
                        Button {
                            selectBundleID(
                                app.bundleID,
                                appName: app.name,
                                containerPath: app.containerPath,
                                appBundlePath: app.appBundlePath,
                                icon: app.icon
                            )
                        } label: {
                            HStack(spacing: 12) {
                                LazyAppIconView(bundleID: app.bundleID, appBundlePath: app.appBundlePath)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.name).font(.subheadline.weight(.semibold)).foregroundStyle(.primary).lineLimit(1)
                                    Text(app.bundleID).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                if isSelected {
                                    Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold)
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
                ToolbarItem(placement: .topBarLeading) { Button("Đóng") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { loadApps() } label: { Image(systemName: "arrow.clockwise") }
                }
            }
            .onAppear {
                if apps.isEmpty { loadApps() }
            }
        }
    }

    private func selectBundleID(
        _ selected: String,
        appName: String?,
        containerPath: String,
        appBundlePath: String = "",
        icon: UIImage? = nil
    ) {
        let clean = zPatchItem.normalizedBundleID(selected)
        guard !clean.isEmpty else { return }
        bundleID = clean
        if !containerPath.isEmpty {
            zPatchStore.shared.registerContainer(bundleID: clean, containerPath: containerPath)
        }
        let finalName = (appName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? appName!
            : InstalledAppScanner.resolveBestAppName(bundleID: clean, info: nil)
        zPatchStore.shared.registerAppMeta(bundleID: clean, appName: finalName, icon: icon)
        if !appBundlePath.isEmpty {
            _ = appBundlePath
        }
        onSelectBundleID?(clean)
        dismiss()
    }

    private func loadApps() {
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let found = autoreleasepool { InstalledAppScanner.scanApps() }
            DispatchQueue.main.async {
                self.apps = found
                self.isLoading = false
            }
        }
    }
}

private struct LazyAppIconView: View {
    let bundleID: String
    let appBundlePath: String
    @State private var icon: UIImage?

    var body: some View {
        Group {
            if let img = icon {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                Image(systemName: "app.fill").resizable().scaledToFit().padding(6).foregroundStyle(.secondary)
            }
        }
        .frame(width: 34, height: 34)
        .background(Color(UIColor.tertiarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onAppear {
            guard icon == nil else { return }
            if let cached = zPatchStore.shared.cachedAppIcon(for: bundleID) {
                self.icon = cached
                return
            }
            DispatchQueue.global(qos: .background).async {
                var loadedIcon: UIImage? = nil
                let candidateBundle = !appBundlePath.isEmpty
                    ? appBundlePath
                    : (CSStoreEngine.shared.record(forBundleID: bundleID)?.appBundlePath ?? wq_bundle_path_for_id(bundleID) ?? "")

                if !candidateBundle.isEmpty {
                    _ = wq.grantAccess(path: candidateBundle, requireWrite: false, allowFsgetpathFallback: true)
                    let names = [
                        "AppIcon60x60@3x.png",
                        "AppIcon60x60@2x.png",
                        "AppIcon60x60.png",
                        "AppIcon76x76@2x~ipad.png",
                        "Icon@3x.png",
                        "Icon@2x.png",
                        "Icon.png"
                    ]
                    for n in names {
                        let p = (candidateBundle as NSString).appendingPathComponent(n)
                        if let img = UIImage(contentsOfFile: p) {
                            loadedIcon = img
                            break
                        }
                    }
                }
                if let img = loadedIcon {
                    zPatchStore.shared.registerAppMeta(bundleID: bundleID, appName: nil, icon: img)
                    DispatchQueue.main.async { self.icon = img }
                }
            }
        }
    }
}
