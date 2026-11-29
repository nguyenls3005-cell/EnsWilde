import SwiftUI
import UIKit

// MARK: - Cache ảnh nhanh

private final class StoreImageCache {
    static let shared = StoreImageCache()
    let memoryCache = NSCache<NSString, UIImage>()

    private init() {
        memoryCache.countLimit = 250
        memoryCache.totalCostLimit = 80 * 1024 * 1024
    }

    func image(for url: URL) -> UIImage? {
        memoryCache.object(forKey: url.absoluteString as NSString)
    }

    func store(_ image: UIImage, for url: URL) {
        let cost = Int(image.size.width * image.size.height * 4)
        memoryCache.setObject(image, forKey: url.absoluteString as NSString, cost: max(cost, 1))
    }
}

private enum StoreRepoURLResolver {
    static func resolve(_ rawString: String?, relativeTo repoURL: URL?) -> URL? {
        guard let raw = rawString?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let direct = URL(string: raw), direct.scheme != nil {
            return direct
        }
        guard let base = repoURL else {
            return URL(string: raw)
        }
        let baseDir = base.deletingLastPathComponent()
        let cleaned = raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
        return baseDir.appendingPathComponent(cleaned)
    }
}

private struct FastCachedAsyncImage<Content: View, Placeholder: View>: View {
    let url: URL?
    let content: (Image) -> Content
    let placeholder: () -> Placeholder

    @State private var uiImage: UIImage?
    @State private var isLoading = false

    init(
        url: URL?,
        @ViewBuilder content: @escaping (Image) -> Content,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.url = url
        self.content = content
        self.placeholder = placeholder
        if let url, let cached = StoreImageCache.shared.image(for: url) {
            _uiImage = State(initialValue: cached)
        }
    }

    var body: some View {
        Group {
            if let uiImage {
                content(Image(uiImage: uiImage))
            } else {
                placeholder()
                    .task(id: url) {
                        await loadImage()
                    }
            }
        }
    }

    private func loadImage() async {
        guard let targetURL = url else { return }
        if let cached = StoreImageCache.shared.image(for: targetURL) {
            uiImage = cached
            return
        }
        if isLoading { return }
        isLoading = true
        defer { isLoading = false }

        var request = URLRequest(url: targetURL)
        request.cachePolicy = .returnCacheDataElseLoad
        request.timeoutInterval = 20

        if let (data, _) = try? await URLSession.shared.data(for: request),
           let decoded = UIImage(data: data) {
            StoreImageCache.shared.store(decoded, for: targetURL)
            if !Task.isCancelled {
                uiImage = decoded
            }
        }
    }
}

// MARK: - Màn hình chính ThemeStore

struct ThemeStoreView: View {
    @StateObject private var storeModel = ThemeStoreModel()
    @ObservedObject var themeStore: PasscodeThemeStore
    @State private var showAddSheet = false

    var body: some View {
        NavigationStack {
            Group {
                if let repo = storeModel.selectedRepository {
                    RepoTagOverviewView(
                        title: repo.name,
                        repo: repo,
                        themeStore: themeStore,
                        storeModel: storeModel,
                        backAction: { storeModel.backToRepositories() }
                    )
                } else {
                    RepositoriesListView(storeModel: storeModel)
                }
            }
            .navigationTitle(L("theme_store_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if storeModel.selectedRepository == nil {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button { showAddSheet = true } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 14, weight: .semibold))
                                .frame(width: 32, height: 32)
                                .background(Color(.secondarySystemGroupedBackground))
                                .clipShape(Circle())
                        }
                    }
                }
            }
            .sheet(isPresented: $showAddSheet) {
                AddRepoSheet(storeModel: storeModel)
            }
        }
    }
}

// MARK: - Danh sách Repo

struct RepositoriesListView: View {
    @ObservedObject var storeModel: ThemeStoreModel

    private var uniqueRepositories: [ThemeRepository] {
        var seen = Set<String>()
        var result: [ThemeRepository] = []
        for repo in storeModel.repositories {
            let key = (repo.jsonURL?.absoluteString.lowercased() ?? "") + "|" + repo.name.lowercased()
            if seen.contains(key) { continue }
            seen.insert(key)
            result.append(repo)
        }
        return result
    }

    var body: some View {
        ScrollView {
            if storeModel.isLoading && storeModel.repositories.isEmpty {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 70)
            } else if uniqueRepositories.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "shippingbox")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text(L("theme_store_empty"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 70)
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text(L("theme_store_repos"))
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)

                    VStack(spacing: 0) {
                        ForEach(Array(uniqueRepositories.enumerated()), id: \.element.id) { index, repo in
                            RepoRow(repo: repo, storeModel: storeModel)
                                .contextMenu {
                                    Button(role: .destructive) { storeModel.removeRepo(repo) } label: {
                                        Label(
                                            repo.parentIndex != nil ? L("theme_store_delete_group") : L("theme_store_delete_repo"),
                                            systemImage: "trash"
                                        )
                                    }
                                }

                            if index < uniqueRepositories.count - 1 {
                                Divider()
                                    .opacity(0.35)
                                    .padding(.leading, 68)
                            }
                        }
                    }
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .padding(14)
            }
        }
        .background(Color(.systemGroupedBackground))
    }
}

struct RepoRow: View {
    let repo: ThemeRepository
    @ObservedObject var storeModel: ThemeStoreModel
    @State private var themeCount: Int?

    var body: some View {
        Button {
            Task { await storeModel.fetchThemes(from: repo) }
        } label: {
            HStack(spacing: 12) {
                iconView
                    .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 2) {
                    Text(repo.name)
                        .foregroundColor(.primary)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    if let c = themeCount {
                        Text("\(c) gói")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text(L("theme_store_loading"))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .task { await fetchCount() }
    }

    @ViewBuilder private var iconView: some View {
        let resolvedURL = StoreRepoURLResolver.resolve(repo.iconURL, relativeTo: repo.jsonURL)
        FastCachedAsyncImage(url: resolvedURL) { img in
            img.resizable()
                .scaledToFill()
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        } placeholder: {
            fallback
        }
    }

    private var fallback: some View {
        Image(systemName: "shippingbox.fill")
            .font(.system(size: 17))
            .foregroundColor(.accentColor)
            .frame(width: 44, height: 44)
            .background(Color(.tertiarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private func fetchCount() async {
        guard let url = repo.jsonURL else { return }
        var req = URLRequest(url: url)
        req.cachePolicy = .returnCacheDataElseLoad
        guard let (data, _) = try? await URLSession.shared.data(for: req) else { return }
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return }
        if let d = json as? [String: Any] {
            themeCount = (d["themes"] as? [[String: Any]] ?? d["packages"] as? [[String: Any]])?.count
        } else if let a = json as? [[String: Any]] {
            themeCount = a.count
        }
    }
}

// MARK: - Trang tổng quan Repo (push sang Tag)

struct RepoTagOverviewView: View {
    let title: String
    let repo: ThemeRepository
    @ObservedObject var themeStore: PasscodeThemeStore
    @ObservedObject var storeModel: ThemeStoreModel
    let backAction: () -> Void

    @State private var activeTagSelection: ActiveTagSelection?

    private struct ActiveTagSelection: Identifiable, Hashable {
        let id: String
        let tagTitle: String
        let items: [RemoteTheme]
    }

    private var headerIconURL: URL? {
        StoreRepoURLResolver.resolve(repo.iconURL, relativeTo: repo.jsonURL) ?? storeModel.repoHeaderIconURL
    }

    var body: some View {
        ScrollView {
            if storeModel.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.top, 70)
            } else if let error = storeModel.errorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 38))
                        .foregroundStyle(.red)
                    Text(error)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Button(L("theme_store_retry")) {
                        Task { await storeModel.fetchThemes(from: repo) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.top, 70)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .center, spacing: 12) {
                        FastCachedAsyncImage(url: headerIconURL) { img in
                            img.resizable()
                                .scaledToFill()
                                .frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        } placeholder: {
                            repoIconFallback
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(title)
                                .font(.headline)
                                .foregroundStyle(.primary)

                            if !storeModel.repoDescription.isEmpty {
                                Text(storeModel.repoDescription)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }

                            Text("\(storeModel.remoteThemes.count) gói")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                    Text("Tag")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)

                    VStack(spacing: 0) {
                        tagRowButton(
                            title: "Tất cả gói",
                            count: storeModel.remoteThemes.count,
                            systemIcon: "square.grid.2x2.fill",
                            showDivider: !storeModel.tagGroups.isEmpty
                        ) {
                            activeTagSelection = ActiveTagSelection(
                                id: "__all__",
                                tagTitle: "Tất cả gói",
                                items: storeModel.remoteThemes
                            )
                        }

                        ForEach(Array(storeModel.tagGroups.enumerated()), id: \.element.id) { index, group in
                            let isEnsGroup = group.title.lowercased().contains("ens") || group.title.lowercased().contains("zpatch")
                            tagRowButton(
                                title: group.title,
                                count: group.items.count,
                                systemIcon: isEnsGroup ? "wrench.and.screwdriver.fill" : "shippingbox.fill",
                                showDivider: index < storeModel.tagGroups.count - 1
                            ) {
                                activeTagSelection = ActiveTagSelection(
                                    id: group.id,
                                    tagTitle: group.title,
                                    items: group.items
                                )
                            }
                        }
                    }
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .padding(14)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button(action: backAction) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text(L("theme_store_title"))
                    }
                    .font(.subheadline)
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await storeModel.fetchThemes(from: repo) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 14, weight: .semibold))
                }
            }
        }
        .navigationDestination(item: $activeTagSelection) { tagSel in
            ThemesListView(
                title: tagSel.tagTitle,
                repoName: title,
                repoBaseURL: repo.jsonURL,
                items: tagSel.items,
                themeStore: themeStore,
                storeModel: storeModel
            )
        }
    }

    private var repoIconFallback: some View {
        Image(systemName: "shippingbox.fill")
            .font(.system(size: 20))
            .foregroundStyle(.tint)
            .frame(width: 56, height: 56)
            .background(Color(.tertiarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private func tagRowButton(title: String, count: Int, systemIcon: String, showDivider: Bool, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 12) {
                    Image(systemName: systemIcon)
                        .font(.system(size: 15))
                        .foregroundStyle(.tint)
                        .frame(width: 36, height: 36)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("\(count) gói")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showDivider {
                Divider()
                    .opacity(0.35)
                    .padding(.leading, 62)
            }
        }
    }
}

// MARK: - Danh sách gói trong Tag (push sang chi tiết gói)

struct ThemesListView: View {
    let title: String
    let repoName: String
    let repoBaseURL: URL?
    let items: [RemoteTheme]
    @ObservedObject var themeStore: PasscodeThemeStore
    @ObservedObject var storeModel: ThemeStoreModel

    @State private var selectedPackage: RemoteTheme?

    var body: some View {
        ScrollView {
            if items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text(L("theme_store_no_themes"))
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .padding(.top, 70)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, theme in
                        ThemeListRow(theme: theme, repoBaseURL: repoBaseURL) {
                            selectedPackage = theme
                        }
                        if index < items.count - 1 {
                            Divider()
                                .opacity(0.35)
                                .padding(.leading, 68)
                        }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(14)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $selectedPackage) { pkg in
            RemotePackageDetailView(
                item: pkg,
                repoName: repoName,
                repoBaseURL: repoBaseURL,
                themeStore: themeStore,
                storeModel: storeModel
            )
        }
    }
}

private struct ThemeListRow: View {
    let theme: RemoteTheme
    let repoBaseURL: URL?
    let onTap: () -> Void

    private var artworkURL: URL? {
        let rawIcon = theme.icon.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPreview = theme.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = rawIcon.isEmpty ? rawPreview : rawIcon
        return StoreRepoURLResolver.resolve(chosen, relativeTo: repoBaseURL)
            ?? theme.iconURL
            ?? theme.previewURL
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                FastCachedAsyncImage(url: artworkURL) { img in
                    img.resizable()
                        .scaledToFill()
                        .frame(width: 44, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                } placeholder: {
                    Image(systemName: theme.isEnsPackage ? "wrench.and.screwdriver.fill" : "photo.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(theme.isEnsPackage ? .tint : .secondary)
                        .frame(width: 44, height: 44)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(theme.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if !theme.subtitle.isEmpty {
                        Text(theme.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Text("\(theme.authors) · v\(theme.displayVersion)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Trang chi tiết gói (hình kích thước bình thường, không khung bọc thừa)

struct RemotePackageDetailView: View {
    let item: RemoteTheme
    let repoName: String
    let repoBaseURL: URL?
    @ObservedObject var themeStore: PasscodeThemeStore
    @ObservedObject var storeModel: ThemeStoreModel
    @ObservedObject private var patchStore = zPatchStore.shared

    @State private var isInstalling = false
    @State private var showAlert = false
    @State private var alertTitle = ""
    @State private var alertMessage = ""

    private var isPackageInstalled: Bool {
        if item.isEnsPackage {
            let cleanBid = zPatchItem.normalizedBundleID(item.bundleID)
            let pkgFileName = URL(string: item.url)?.lastPathComponent.lowercased() ?? ""
            let lowerName = item.name.lowercased()

            return patchStore.patches.contains { p in
                if !cleanBid.isEmpty &&
                    zPatchItem.normalizedBundleID(p.bundleID).caseInsensitiveCompare(cleanBid) == .orderedSame {
                    return true
                }
                let srcName = (p.sourcePath as NSString).lastPathComponent.lowercased()
                if !pkgFileName.isEmpty && srcName.contains(pkgFileName) {
                    return true
                }
                if !lowerName.isEmpty && (srcName.contains(lowerName) || p.bundleID.lowercased().contains(lowerName)) {
                    return true
                }
                return false
            }
        }
        return themeStore.themes.contains { $0.name.caseInsensitiveCompare(item.name) == .orderedSame }
    }

    private var resolvedIconURL: URL? {
        let rawIcon = item.icon.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawPreview = item.preview.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosen = rawIcon.isEmpty ? rawPreview : rawIcon
        return StoreRepoURLResolver.resolve(chosen, relativeTo: repoBaseURL) ?? item.iconURL ?? item.previewURL
    }

    private var previewURLs: [URL] {
        var list: [URL] = []
        if let mainPreview = StoreRepoURLResolver.resolve(item.preview, relativeTo: repoBaseURL) ?? item.previewURL {
            list.append(mainPreview)
        }
        let mirror = Mirror(reflecting: item)
        for child in mirror.children {
            if let label = child.label, (label.contains("preview") || label.contains("screenshot")) {
                if let strings = child.value as? [String] {
                    for s in strings {
                        if let u = StoreRepoURLResolver.resolve(s, relativeTo: repoBaseURL), !list.contains(u) {
                            list.append(u)
                        }
                    }
                } else if let urls = child.value as? [URL] {
                    for u in urls where !list.contains(u) {
                        list.append(u)
                    }
                }
            }
        }
        return Array(list.prefix(4))
    }

    private var descriptionText: String {
        if !item.caption.isEmpty { return item.caption }
        if !item.subtitle.isEmpty { return item.subtitle }
        return ""
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 14) {
                    FastCachedAsyncImage(url: resolvedIconURL) { img in
                        img.resizable()
                            .scaledToFill()
                            .frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    } placeholder: {
                        Image(systemName: item.isEnsPackage ? "wrench.and.screwdriver.fill" : "app.fill")
                            .font(.system(size: 26))
                            .foregroundStyle(item.isEnsPackage ? .tint : .secondary)
                            .frame(width: 72, height: 72)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name)
                            .font(.title3.bold())
                            .foregroundStyle(.primary)

                        if !item.subtitle.isEmpty {
                            Text(item.subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }

                        Text("\(item.authors) · \(repoName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Text("v\(item.displayVersion)")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 3)
                            .background(Color(.tertiarySystemFill))
                            .clipShape(Capsule())
                            .padding(.top, 2)
                    }
                }

                Button {
                    install()
                } label: {
                    HStack(spacing: 6) {
                        if isInstalling {
                            ProgressView().tint(isPackageInstalled ? .secondary : .white)
                        }
                        Text(isInstalling ? L("theme_store_downloading") : (isPackageInstalled ? "Đã cài đặt" : "Cài đặt"))
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(isPackageInstalled ? Color(.tertiarySystemFill) : Color.accentColor)
                    .foregroundStyle(isPackageInstalled ? Color.secondary : Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isInstalling)

                VStack(alignment: .leading, spacing: 12) {
                    Text("Mô tả")
                        .font(.headline)
                        .foregroundStyle(.primary)

                    if !item.detailTitle.isEmpty {
                        Text(item.detailTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }

                    if !descriptionText.isEmpty {
                        Text(descriptionText)
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }

                    if !item.bundleID.isEmpty || !item.targetFile.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            if !item.bundleID.isEmpty {
                                Text("Bundle ID: \(item.bundleID)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            if !item.targetFile.isEmpty {
                                Text("File đích: \(ToolRunner.normalizeRelativePath(item.targetFile))")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if !previewURLs.isEmpty {
                        if previewURLs.count == 1, let singlePreview = previewURLs.first {
                            FastCachedAsyncImage(url: singlePreview) { image in
                                image
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: .infinity)
                                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            } placeholder: {
                                HStack { Spacer(); ProgressView(); Spacer() }.frame(height: 220)
                            }
                        } else {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 12) {
                                    ForEach(Array(previewURLs.enumerated()), id: \.offset) { _, pURL in
                                        FastCachedAsyncImage(url: pURL) { image in
                                            image
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 170, height: 270)
                                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                        } placeholder: {
                                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                                .fill(Color(.tertiarySystemFill))
                                                .frame(width: 170, height: 270)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            patchStore.ensureLoaded()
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
                try await storeModel.downloadAndImportTheme(item, themeStore: themeStore)
                await MainActor.run {
                    patchStore.reloadFromStorage()
                    isInstalling = false
                    alertTitle = "Đã tải gói"
                    alertMessage = item.isEnsPackage
                        ? "Đã thêm \"\(item.name)\" vào danh sách. Hãy mở zPatch để kiểm tra rồi tự bấm Apply."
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

// MARK: - Thêm Repo

struct AddRepoSheet: View {
    @ObservedObject var storeModel: ThemeStoreModel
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
        do { try await storeModel.addRepo(urlString: urlText); dismiss() }
        catch { errorText = error.localizedDescription }
    }
}
