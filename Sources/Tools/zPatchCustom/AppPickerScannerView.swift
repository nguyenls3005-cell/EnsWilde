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
                                // Lazy Icon như AppListView của bạn
                                LazyAppIconView(bundleID: app.bundleID)
                                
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
                        loadApps()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
            }
            .onAppear {
                if apps.isEmpty {
                    loadApps()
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

    private func loadApps() {
        isLoading = true
        Task {
            do {
                // BÊ NGUYÊN LOGIC TỪ APPLISTVIEW CỦA BẠN
                let loaded = try await Task.detached(priority: .userInitiated) {
                    try JITEnableContext.shared.getAllAppsInfo() as? [String : [String : Any]] ?? [:]
                }.value
                
                var items: [ScannedAppItem] = []
                
                for (bid, info) in loaded {
                    autoreleasepool {
                        let cleanBID = zPatchItem.normalizedBundleID(bid)
                        guard !cleanBID.isEmpty, cleanBID.contains("."), UUID(uuidString: cleanBID) == nil else { return }
                        
                        let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? cleanBID
                        let rawContainer = (info["Container"] as? String) ?? ""
                        let normContainer = rawContainer.isEmpty ? "" : CSStoreEngine.normalizeVarPath((rawContainer.replacingOccurrences(of: "file://", with: "") as NSString).standardizingPath)
                        
                        zPatchStore.shared.registerContainer(bundleID: cleanBID, containerPath: normContainer)
                        zPatchStore.shared.registerAppMeta(bundleID: cleanBID, appName: name, icon: nil)
                        
                        items.append(ScannedAppItem(
                            id: cleanBID.lowercased(),
                            name: name,
                            bundleID: cleanBID,
                            containerPath: normContainer,
                            icon: nil
                        ))
                    }
                }
                
                // Thêm patch cũ nếu có mà JIT không trả về
                for patch in zPatchStore.shared.patches {
                    let cleanBID = zPatchItem.normalizedBundleID(patch.bundleID)
                    if !items.contains(where: { $0.bundleID.lowercased() == cleanBID.lowercased() }) {
                        items.append(ScannedAppItem(
                            id: cleanBID.lowercased(),
                            name: zPatchStore.shared.cachedAppName(for: cleanBID) ?? cleanBID,
                            bundleID: cleanBID,
                            containerPath: patch.cachedDestinationPath ?? "",
                            icon: nil
                        ))
                    }
                }
                
                items.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                
                await MainActor.run {
                    self.apps = items
                    self.isLoading = false
                }
            } catch {
                await MainActor.run {
                    self.isLoading = false
                }
            }
        }
    }
}

// Tái sử dụng đúng logic lấy icon của AppListView để không văng
private struct LazyAppIconView: View {
    let bundleID: String
    @State private var icon: UIImage?
    
    var body: some View {
        Group {
            if let img = icon {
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
            guard icon == nil else { return }
            if let cached = zPatchStore.shared.cachedAppIcon(for: bundleID) {
                self.icon = cached
                return
            }
            Task {
                let loadedIcon = await Task.detached(priority: .background) {
                    try? JITEnableContext.shared.getAppIcon(withBundleId: bundleID)
                }.value
                
                if let loadedIcon = loadedIcon {
                    zPatchStore.shared.registerAppMeta(bundleID: bundleID, appName: nil, icon: loadedIcon)
                    await MainActor.run {
                        self.icon = loadedIcon
                    }
                }
            }
        }
    }
}