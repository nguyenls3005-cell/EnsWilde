import SwiftUI
import Foundation
import UIKit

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

    static func scanApps() -> [ScannedAppItem] {
        var byLowerBID: [String: ScannedAppItem] = [:]
        let fm = FileManager.default
        
        // Quét cả thư mục App thường và App hệ thống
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
                        if let items = try? fm.contentsOfDirectory(atPath: itemPath),
                           let appFolder = items.first(where: { $0.hasSuffix(".app") }) {
                            appPath = (itemPath as NSString).appendingPathComponent(appFolder)
                        }
                    } else if name.hasSuffix(".app") {
                        appPath = itemPath
                    }
                    
                    guard let appBundle = appPath else { return }
                    let infoPath = (appBundle as NSString).appendingPathComponent("Info.plist")
                    
                    guard let data = try? Data(contentsOf: URL(fileURLWithPath: infoPath)),
                          let info = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                          let bid = info["CFBundleIdentifier"] as? String,
                          isMainAppBundleID(bid) else { return }

                    let cleanBID = sanitizeBundleID(bid)
                    let key = cleanBID.lowercased()
                    
                    var name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? cleanBID
                    name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if name.isEmpty || name.hasPrefix("$(") {
                        name = cleanBID.split(separator: ".").last.map(String.init) ?? cleanBID
                    }
                    
                    byLowerBID[key] = ScannedAppItem(
                        id: key,
                        name: name,
                        bundleID: cleanBID,
                        containerPath: "",
                        icon: nil
                    )
                    
                    zPatchStore.shared.registerAppMeta(bundleID: cleanBID, appName: name, icon: nil)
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
                    Section {
                        Button {
                            selectBundleID(cleanBID, appName: nil, containerPath: "")
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Dùng Bundle ID này").font(.subheadline.weight(.semibold))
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
                            selectBundleID(app.bundleID, appName: app.name, containerPath: app.containerPath, icon: app.icon)
                        } label: {
                            HStack(spacing: 12) {
                                LazyAppIconView(bundleID: app.bundleID)
                                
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

    private func selectBundleID(_ selected: String, appName: String?, containerPath: String, icon: UIImage? = nil) {
        let clean = zPatchItem.normalizedBundleID(selected)
        guard !clean.isEmpty else { return }
        bundleID = clean
        if !containerPath.isEmpty { zPatchStore.shared.registerContainer(bundleID: clean, containerPath: containerPath) }
        if let appName, !appName.isEmpty { zPatchStore.shared.registerAppMeta(bundleID: clean, appName: appName, icon: icon) }
        onSelectBundleID?(clean)
        dismiss()
    }

    private func loadApps() {
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async {
            // Chạy quét trong autoreleasepool, không dùng JIT, không treo
            let found = autoreleasepool { InstalledAppScanner.scanApps() }
            DispatchQueue.main.async {
                self.apps = found
                self.isLoading = false
            }
        }
    }
}

// Lazy load icon (Thuần FileManager, đọc từ Info.plist)
private struct LazyAppIconView: View {
    let bundleID: String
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
                if let appPath = CSStoreEngine.shared.record(forBundleID: bundleID)?.appBundlePath, !appPath.isEmpty {
                    _ = wq.grantAccess(path: appPath, requireWrite: false, allowFsgetpathFallback: true)
                    let names = ["AppIcon60x60@3x.png", "AppIcon60x60@2x.png", "AppIcon60x60.png", "Icon@3x.png", "Icon@2x.png", "Icon.png"]
                    for n in names {
                        let p = (appPath as NSString).appendingPathComponent(n)
                        if let img = UIImage(contentsOfFile: p) { loadedIcon = img; break }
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