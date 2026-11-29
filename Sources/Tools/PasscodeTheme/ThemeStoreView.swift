import SwiftUI

struct ThemeStoreView: View {
    @StateObject private var storeManager = ThemeStoreManager()
    @ObservedObject var themeStore: PasscodeThemeStore
    @State private var showAddSheet = false

    var body: some View {
        Group {
            if let repo = storeManager.selectedRepository {
                ThemesListView(
                    title: repo.name,
                    themeStore: themeStore,
                    storeManager: storeManager,
                    backAction: { storeManager.backToRepositories() }
                )
            } else {
                RepositoriesListView(storeManager: storeManager)
            }
        }
        .navigationTitle(L("theme_store_title"))
        .toolbar {
            if storeManager.selectedRepository == nil {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showAddSheet = true } label: { Image(systemName: "plus") }
                }
            }
        }
        .sheet(isPresented: $showAddSheet) {
            AddRepoSheet(storeManager: storeManager)
        }
    }
}

// MARK: - Repos List

struct RepositoriesListView: View {
    @ObservedObject var storeManager: ThemeStoreManager

    var body: some View {
        Form {
            if storeManager.isLoading && storeManager.repositories.isEmpty {
                Section { HStack { Spacer(); ProgressView(); Spacer() }.padding(.vertical, 20) }
            } else if storeManager.repositories.isEmpty {
                Section {
                    VStack(spacing: 12) {
                        Image(systemName: "folder").font(.system(size: 48)).foregroundStyle(.secondary)
                        Text(L("theme_store_empty")).font(.subheadline).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity).padding(.vertical, 20)
                }
            } else {
                Section(header: Text(L("theme_store_repos"))) {
                    ForEach(storeManager.repositories) { repo in
                        RepoRow(repo: repo, storeManager: storeManager)
                            .contextMenu {
                                Button(role: .destructive) { storeManager.removeRepo(repo) } label: {
                                    Label(repo.parentIndex != nil ? L("theme_store_delete_group") : L("theme_store_delete_repo"), systemImage: "trash")
                                }
                            }
                    }
                }
            }
        }
        .headerProminence(.increased)
    }
}

struct RepoRow: View {
    let repo: ThemeRepository
    @ObservedObject var storeManager: ThemeStoreManager
    @State private var themeCount: Int?

    var body: some View {
        Button {
            Task { await storeManager.fetchThemes(from: repo) }
        } label: {
            HStack(spacing: 12) {
                iconView.frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 4) {
                    Text(repo.name)
                        .foregroundColor(.primary)
                        .font(.body)
                    if let c = themeCount {
                        Text(String(format: L("theme_store_theme_count"), c)).font(.caption).foregroundColor(.secondary)
                    } else {
                        Text(L("theme_store_loading")).font(.caption).foregroundColor(.secondary)
                    }
                }
                Spacer()
            }
        }
        .buttonStyle(PlainButtonStyle())
        .task { await fetchCount() }
    }

    @ViewBuilder private var iconView: some View {
        if let s = repo.iconURL, let url = URL(string: s) {
            AsyncImage(url: url) { phase in
                if case .success(let img) = phase {
                    img.resizable().aspectRatio(contentMode: .fill)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                } else { fallback }
            }
        } else { fallback }
    }

    private var fallback: some View {
        Image(systemName: "folder.fill")
            .font(.system(size: 22))
            .foregroundColor(.secondary)
            .frame(width: 40, height: 40)
    }

    private func fetchCount() async {
        guard let url = repo.jsonURL else { return }
        guard let (data, _) = try? await URLSession.shared.data(from: url) else { return }
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return }
        if let d = json as? [String: Any] {
            themeCount = (d["themes"] as? [[String: Any]] ?? d["packages"] as? [[String: Any]])?.count
        } else if let a = json as? [[String: Any]] {
            themeCount = a.count
        }
    }
}

// MARK: - Themes & Patches Grid (Tự động chia ngăn theo Category)

struct ThemesListView: View {
    let title: String
    @ObservedObject var themeStore: PasscodeThemeStore
    @ObservedObject var storeManager: ThemeStoreManager
    let backAction: () -> Void

    @State private var selectedCategoryFilter: String = "all"
    @State private var selectedPackage: RemoteTheme?

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    private var sections: [RemoteCategorySection] {
        let all = storeManager.categorizedSections
        if selectedCategoryFilter == "all" {
            return all
        }
        return all.filter { $0.id == selectedCategoryFilter }
    }

    var body: some View {
        ScrollView {
            if storeManager.isLoading {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
            } else if let error = storeManager.errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 48)).foregroundStyle(.red)
                    Text(error).foregroundColor(.secondary).multilineTextAlignment(.center)
                    Button(L("theme_store_retry")) {
                        if let r = storeManager.selectedRepository {
                            Task { await storeManager.fetchThemes(from: r) }
                        }
                    }
                }.padding(.top, 60)
            } else if storeManager.remoteThemes.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "photo.on.rectangle.angled").font(.system(size: 48)).foregroundStyle(.secondary)
                    Text(L("theme_store_no_themes")).foregroundColor(.secondary)
                }.padding(.top, 60)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    // Thanh chọn nhanh ngăn chia (All + từng category tự phát hiện từ JSON)
                    if storeManager.categorizedSections.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                categoryFilterChip(id: "all", title: "Tất cả (\(storeManager.remoteThemes.count))")
                                ForEach(storeManager.categorizedSections) { sec in
                                    categoryFilterChip(id: sec.id, title: "\(sec.title) (\(sec.items.count))")
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                        .padding(.top, 12)
                    }

                    // Hiển thị từng ngăn theo đúng category
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(section.title)
                                    .font(.title3.bold())
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text("\(section.items.count)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(Color(.secondarySystemFill))
                                    .clipShape(Capsule())
                            }
                            .padding(.horizontal, 16)

                            LazyVGrid(columns: columns, spacing: 14) {
                                ForEach(section.items) { theme in
                                    ThemeCard(
                                        theme: theme,
                                        themeStore: themeStore,
                                        storeManager: storeManager,
                                        onOpenDetail: { selectedPackage = theme }
                                    )
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                }
                .padding(.bottom, 20)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button(action: backAction) {
                    HStack(spacing: 4) { Image(systemName: "chevron.left"); Text(L("theme_store_title")) }
                }
            }
        }
        .sheet(item: $selectedPackage) { item in
            NavigationStack {
                RemotePackageDetailView(
                    item: item,
                    themeStore: themeStore,
                    storeManager: storeManager
                )
            }
        }
    }

    @ViewBuilder
    private func categoryFilterChip(id: String, title: String) -> some View {
        let isSelected = selectedCategoryFilter == id
        Button {
            selectedCategoryFilter = id
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isSelected ? AppTheme.accent : Color(.secondarySystemGroupedBackground))
                .foregroundColor(isSelected ? .white : .primary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct ThemeCard: View {
    let theme: RemoteTheme
    @ObservedObject var themeStore: PasscodeThemeStore
    @ObservedObject var storeManager: ThemeStoreManager
    let onOpenDetail: () -> Void

    @State private var previewImage: UIImage?
    @State private var isDownloading = false
    @State private var showError = false
    @State private var errorMsg = ""
    @State private var ensInstalledSuccess = false

    private var isDownloaded: Bool {
        if theme.isEnsPackage {
            return ensInstalledSuccess || zPatchStore.shared.patches.contains {
                $0.bundleID.caseInsensitiveCompare(theme.bundleID) == .orderedSame && !theme.bundleID.isEmpty
            }
        }
        return themeStore.themes.contains { $0.name == theme.name }
    }

    var body: some View {
        VStack(spacing: 8) {
            // Bấm vào ảnh hoặc thông tin gói để mở trang chi tiết (icon, preview, bundleID, file đích, caption, tác giả, nút cài đặt)
            Button {
                onOpenDetail()
            } label: {
                VStack(spacing: 8) {
                    ZStack(alignment: .bottomLeading) {
                        if let img = previewImage {
                            Image(uiImage: img)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(height: 120)
                                .clipped()
                                .cornerRadius(10)
                        } else {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color.secondary.opacity(0.15))
                                .frame(height: 120)
                                .overlay(
                                    Image(systemName: theme.isEnsPackage ? "wrench.and.screwdriver.fill" : "photo")
                                        .font(.title2)
                                        .foregroundStyle(.secondary)
                                )
                        }

                        if !theme.icon.isEmpty, let iconURL = theme.iconURL {
                            AsyncImage(url: iconURL) { phase in
                                if case .success(let img) = phase {
                                    img.resizable()
                                        .scaledToFill()
                                        .frame(width: 30, height: 30)
                                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .stroke(Color.white.opacity(0.8), lineWidth: 1)
                                        )
                                        .padding(6)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(theme.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)

                        if !theme.bundleID.isEmpty {
                            Text(theme.bundleID)
                                .font(.caption2.monospaced())
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        } else {
                            Text(String(format: L("theme_store_by_author"), theme.authors))
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)

            if isDownloaded {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill").font(.caption2)
                    Text(L("theme_store_downloaded")).font(.caption2.weight(.semibold))
                }.foregroundColor(.green).frame(maxWidth: .infinity).frame(height: 32)
            } else {
                Button { download() } label: {
                    HStack(spacing: 4) {
                        if isDownloading { ProgressView().controlSize(.mini) }
                        else { Image(systemName: "arrow.down.circle.fill").font(.caption2) }
                        Text(isDownloading ? L("theme_store_downloading") : L("theme_store_download_btn")).font(.caption2.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity).frame(height: 32)
                    .background(AppTheme.accent).foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain).disabled(isDownloading)
            }
        }
        .padding(10).background(Color(.secondarySystemGroupedBackground)).cornerRadius(14)
        .task { await loadPreview() }
        .alert(L("alert_error"), isPresented: $showError) { Button(L("alert_ok")) {} } message: { Text(errorMsg) }
    }

    private func loadPreview() async {
        guard let url = theme.previewURL ?? theme.iconURL else { return }
        if let (data, _) = try? await URLSession.shared.data(from: url), let img = UIImage(data: data) {
            await MainActor.run { previewImage = img }
        }
    }

    private func download() {
        isDownloading = true
        Task {
            do {
                try await storeManager.downloadAndImportTheme(theme, themeStore: themeStore)
                await MainActor.run {
                    isDownloading = false
                    if theme.isEnsPackage { ensInstalledSuccess = true }
                }
            } catch {
                await MainActor.run { isDownloading = false; errorMsg = error.localizedDescription; showError = true }
            }
        }
    }
}

// MARK: - Trang chi tiết gói Patch / Theme khi bấm vào

struct RemotePackageDetailView: View {
    let item: RemoteTheme
    @ObservedObject var themeStore: PasscodeThemeStore
    @ObservedObject var storeManager: ThemeStoreManager

    @Environment(\.dismiss) private var dismiss
    @State private var isInstalling = false
    @State private var showAlert = false
    @State private var alertTitle = ""
    @State private var alertMessage = ""

    var body: some View {
        Form {
            // 1. Icon + Tên gói + Người đăng + Nút Cài đặt
            Section {
                HStack(spacing: 14) {
                    AsyncImage(url: item.iconURL) { phase in
                        switch phase {
                        case .success(let img):
                            img.resizable().scaledToFill()
                        default:
                            Image(systemName: item.isEnsPackage ? "wrench.and.screwdriver.fill" : "lock.rectangle.fill")
                                .resizable()
                                .scaledToFit()
                                .padding(12)
                                .foregroundStyle(.tint)
                        }
                    }
                    .frame(width: 60, height: 60)
                    .background(Color(.tertiarySystemFill))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name)
                            .font(.headline)

                        Text("Người đăng: \(item.authors)")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Text("Mục: \(item.displayCategory)")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(Color(.secondarySystemFill))
                            .clipShape(Capsule())
                    }
                }
                .padding(.vertical, 4)

                Button {
                    install()
                } label: {
                    HStack {
                        Spacer()
                        if isInstalling {
                            ProgressView().tint(.white)
                            Text(L("theme_store_downloading")).font(.headline)
                        } else {
                            Image(systemName: "arrow.down.circle.fill")
                            Text("Cài đặt").font(.headline)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 10)
                    .background(AppTheme.accent)
                    .foregroundColor(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isInstalling)
            }

            // 2. Bundle ID & File đích (nếu có khai báo trong JSON)
            if !item.bundleID.isEmpty || !item.targetFile.isEmpty {
                Section(header: Text("Thông tin đích")) {
                    if !item.bundleID.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Bundle ID")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(item.bundleID)
                                .font(.subheadline.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                    if !item.targetFile.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("File đích")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(ToolRunner.normalizeRelativePath(item.targetFile))
                                .font(.subheadline.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                }
            }

            // 3. Caption / Mô tả gói
            if !item.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Section(header: Text("Mô tả")) {
                    Text(item.caption)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                }
            }

            // 4. Hình Preview
            if let previewURL = item.previewURL {
                Section(header: Text("Xem trước (Preview)")) {
                    AsyncImage(url: previewURL) { phase in
                        switch phase {
                        case .empty:
                            HStack { Spacer(); ProgressView(); Spacer() }.frame(height: 180)
                        case .success(let image):
                            image
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        case .failure:
                            Text("Không tải được ảnh xem trước")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        @unknown default:
                            EmptyView()
                        }
                    }
                }
            }
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Đóng") { dismiss() }
            }
        }
        .alert(alertTitle, isPresented: $showAlert) {
            Button(L("alert_ok"), role: .cancel) {}
        } message: {
            Text(alertMessage)
        }
    }

    private func install() {
        isInstalling = true
        Task {
            do {
                try await storeManager.downloadAndImportTheme(item, themeStore: themeStore)
                await MainActor.run {
                    isInstalling = false
                    alertTitle = "Cài đặt thành công"
                    alertMessage = item.isEnsPackage
                        ? "Đã cài đặt gói \"\(item.name)\". Hãy qua tab Apply để áp dụng."
                        : "Đã tải theme \"\(item.name)\" vào kho Passcode Theme."
                    showAlert = true
                }
            } catch {
                await MainActor.run {
                    isInstalling = false
                    alertTitle = "Chạy không thành công"
                    alertMessage = error.localizedDescription
                    showAlert = true
                }
            }
        }
    }
}

// MARK: - Add Repo Sheet

struct AddRepoSheet: View {
    @ObservedObject var storeManager: ThemeStoreManager
    @Environment(\.dismiss) var dismiss
    @State private var urlText = ""
    @State private var isAdding = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://...", text: $urlText)
                        .autocorrectionDisabled().textInputAutocapitalization(.never).keyboardType(.URL)
                        .font(.system(.body, design: .monospaced))
                } header: { Text(L("theme_store_json_url")) } footer: {
                    Text(L("theme_store_json_desc"))
                }
                if let err = errorText {
                    Section { Text(err).foregroundColor(.red).font(.footnote) }
                }
            }
            .navigationTitle(L("add_repo")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("alert_cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if isAdding { ProgressView() }
                    else {
                        Button(L("button_add")) { Task { await add() } }
                            .bold().disabled(urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    private func add() async {
        isAdding = true; errorText = nil; defer { isAdding = false }
        do { try await storeManager.addRepo(urlString: urlText); dismiss() }
        catch { errorText = error.localizedDescription }
    }
}
