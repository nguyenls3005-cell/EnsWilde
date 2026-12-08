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
                                // Dùng Lazy load icon để không bị OOM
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
        
        // Chạy ngầm để không đơ UI
        DispatchQueue.global(qos: .userInitiated).async {
            // 1. Gọi thẳng vào CSStoreEngine để lấy dữ liệu chuẩn từ hệ thống
            if forceRefresh {
                CSStoreEngine.shared.invalidateCache()
            }
            
            let records = CSStoreEngine.shared.allAppRecords()
            var items: [ScannedAppItem] = []
            
            for rec in records {
                let cleanBID = zPatchItem.normalizedBundleID(rec.bundleID)
                guard !cleanBID.isEmpty, cleanBID.contains(".") else { continue }
                
                items.append(ScannedAppItem(
                    id: cleanBID.lowercased(),
                    name: rec.name.isEmpty ? cleanBID : rec.name,
                    bundleID: cleanBID,
                    containerPath: rec.dataContainerPath,
                    icon: nil
                ))
                
                // Cập nhật ngầm cache cho app này
                if !rec.dataContainerPath.isEmpty {
                    zPatchStore.shared.registerContainer(bundleID: cleanBID, containerPath: rec.dataContainerPath)
                }
                zPatchStore.shared.registerAppMeta(bundleID: cleanBID, appName: rec.name, icon: nil)
            }
            
            // Sắp xếp theo tên A-Z
            items.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            
            DispatchQueue.main.async {
                self.apps = items
                self.isLoading = false
            }
        }
    }
}

// Icon Lazy Load: Dùng CSStore để lấy đường dẫn app, load file PNG (Không JIT)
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
            
            // Lấy từ cache trước
            if let cached = zPatchStore.shared.cachedAppIcon(for: bundleID) {
                self.loadedIcon = cached
                return
            }
            
            // Nếu chưa có, đọc từ Bundle
            DispatchQueue.global(qos: .background).async {
                if let appBundlePath = CSStoreEngine.shared.record(forBundleID: bundleID)?.appBundlePath,
                   !appBundlePath.isEmpty {
                    _ = wq.grantAccess(path: appBundlePath, requireWrite: false, allowFsgetpathFallback: true)
                    
                    // Các tên icon phổ biến
                    let names = ["AppIcon60x60@3x.png", "AppIcon60x60@2x.png", "AppIcon60x60.png", "Icon@3x.png", "Icon@2x.png", "Icon.png"]
                    for name in names {
                        let p = (appBundlePath as NSString).appendingPathComponent(name)
                        if let img = UIImage(contentsOfFile: p) {
                            zPatchStore.shared.registerAppMeta(bundleID: bundleID, appName: nil, icon: img)
                            DispatchQueue.main.async {
                                self.loadedIcon = img
                            }
                            break
                        }
                    }
                }
            }
        }
    }
}