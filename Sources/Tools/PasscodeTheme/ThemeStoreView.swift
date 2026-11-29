import SwiftUI
import UIKit

// MARK: - Màu chủ đạo tuỳ biến

private enum StoreAccent {
    private static let storageKey = "EnsWilde.StoreAccentChoice"

    enum Preset: String, CaseIterable, Identifiable {
        case coral = "coral"
        case amber = "amber"
        case violet = "violet"
        case mint = "mint"
        case rose = "rose"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .coral: return "San hô"
            case .amber: return "Hổ phách"
            case .violet: return "Tím"
            case .mint: return "Ngọc"
            case .rose: return "Hồng"
            }
        }

        var color: Color {
            switch self {
            case .coral: return Color(red: 1.00, green: 0.45, blue: 0.42)
            case .amber: return Color(red: 1.00, green: 0.62, blue: 0.18)
            case .violet: return Color(red: 0.64, green: 0.48, blue: 1.00)
            case .mint: return Color(red: 0.22, green: 0.82, blue: 0.64)
            case .rose: return Color(red: 0.98, green: 0.40, blue: 0.62)
            }
        }
    }

    static func current() -> Preset {
        let raw = UserDefaults.standard.string(forKey: storageKey) ?? Preset.amber.rawValue
        return Preset(rawValue: raw) ?? .amber
    }

    static func save(_ preset: Preset) {
        UserDefaults.standard.set(preset.rawValue, forKey: storageKey)
    }
}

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
    @State private var accent: StoreAccent.Preset = StoreAccent.current()

    var body: some View {
        NavigationStack {
            Group {
                if let repo = storeModel.selectedRepository {
                    RepoTagOverviewView(
                        title: repo.name,
                        repo: repo,
                        accentColor: accent.color,
                        themeStore: themeStore,
                        storeModel: storeModel,
                        backAction: { storeModel.backToRepositories() }
                    )
                } else {
                    RepositoriesListView(
                        storeModel: storeModel,
                        accent: $accent
                    )
                }
            }
            .navigationTitle(L("theme_store_title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if storeModel.selectedRepository == nil {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button { showAddSheet = true } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 13, weight: .semibold))
                                .frame(width: 28, height: 28)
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
        .tint(accent.color)
    }
}

// MARK: - Danh sách Repo

struct RepositoriesListView: View {
    @ObservedObject var storeModel: ThemeStoreModel
    @Binding var accent: StoreAccent.Preset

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
                    .padding(.top, 60)
            } else if uniqueRepositories.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "shippingbox")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text(L("theme_store_empty"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        Text("Màu chủ đạo")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        ForEach(StoreAccent.Preset.allCases) { preset in
                            Button {
                                accent = preset
                                StoreAccent.save(preset)
                            } label: {
                                Circle()
                                    .fill(preset.color)
                                    .frame(width: 18, height: 18)
                                    .overlay(
                                        Circle()
                                            .stroke(Color.primary, lineWidth: accent == preset ? 1.5 : 0)
                                            .padding(-2)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                    Text(L("theme_store_repos"))
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)

                    VStack(spacing: 0) {
                        ForEach(Array(uniqueRepositories.enumerated()), id: \.element.id) { index, repo in
                            RepoRow(repo: repo, storeModel: storeModel, accentColor: accent.color)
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
                                    .opacity(0.28)
                                    .padding(.leading, 56)
                            }
                        }
                    }
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .padding(12)
            }
        }
        .background(Color(.systemGroupedBackground))
    }
}

struct RepoRow: View {
    let repo: ThemeRepository
    @ObservedObject var storeModel: ThemeStoreModel
    let accentColor: Color
    @State private var themeCount: Int?

    var body: some View {
        Button {
            Task { await storeModel.fetchThemes(from: repo) }
        } label: {
            HStack(spacing: 10) {
                iconView
                    .frame(width: 34, height: 34)

                VStack(alignment: .leading, spacing: 1) {
                    Text(repo.name)
                        .foregroundColor(.primary)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)

                    if let c = themeCount {
                        Text("\(c) gói")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    } else {
                        Text(L("theme_store_loading"))
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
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
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        } placeholder: {
            fallback
        }
    }

    private var fallback: some View {
        Image(systemName: "shippingbox.fill")
            .font(.system(size: 14))
            .foregroundColor(accentColor)
            .frame(width: 34, height: 34)
            .background(Color(.tertiarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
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
    let accentColor: Color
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
                    .padding(.top, 60)
            } else if let error = storeModel.errorMessage {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 32))
                        .foregroundStyle(.red)
                    Text(error)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Button(L("theme_store_retry")) {
                        Task { await storeModel.fetchThemes(from: repo) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.top, 60)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 11) {
                        FastCachedAsyncImage(url: headerIconURL) { img in
                            img.resizable()
                                .scaledToFill()
                                .frame(width: 44, height: 44)
                                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                        } placeholder: {
                            repoIconFallback
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(title)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.primary)

                            if !storeModel.repoDescription.isEmpty {
                                Text(storeModel.repoDescription)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }

                            Text("\(storeModel.remoteThemes.count) gói")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(11)
                    .background(Color(.secondarySystemGroupedBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                    Text("Tag")
                        .font(.caption2.weight(.semibold))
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
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                .padding(12)
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button(action: backAction) {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                        Text(L("theme_store_title"))
                    }
                    .font(.footnote)
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    Task { await storeModel.fetchThemes(from: repo) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13, weight: .semibold))
                }
            }
        }
        .navigationDestination(item: $activeTagSelection) { tagSel in
            ThemesListView(
                title: tagSel.tagTitle,
                repoName: title,
                repoBaseURL: repo.jsonURL,
                accentColor: accentColor,
                items: tagSel.items,
                themeStore: themeStore,
                storeModel: storeModel
            )
        }
    }

    private var repoIconFallback: some View {
        Image(systemName: "shippingbox.fill")
            .font(.system(size: 16))
            .foregroundStyle(accentColor)
            .frame(width: 44, height: 44)
            .background(Color(.tertiarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    @ViewBuilder
    private func tagRowButton(title: String, count: Int, systemIcon: String, showDivider: Bool, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 10) {
                    Image(systemName: systemIcon)
                        .font(.system(size: 13))
                        .foregroundStyle(accentColor)
                        .frame(width: 30, height: 30)
                        .background(Color(.tertiarySystemFill))
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.primary)
                        Text("\(count) gói")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showDivider {
                Divider()
                    .opacity(0.28)
                    .padding(.leading, 52)
            }
        }
    }
}

// MARK: - Danh sách gói trong Tag (push sang chi tiết gói)

struct ThemesListView: View {
    let title: String
    let repoName: String
    let repoBaseURL: URL?
    let accentColor: Color
    let items: [RemoteTheme]
    @ObservedObject var themeStore: PasscodeThemeStore
    @ObservedObject var storeModel: ThemeStoreModel

    @State private var selectedPackage: RemoteTheme?

    var body: some View {
        ScrollView {
            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text(L("theme_store_no_themes"))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.top, 60)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, theme in
                        ThemeListRow(theme: theme, repoBaseURL: repoBaseURL, accentColor: accentColor) {
                            selectedPackage = theme
                        }
                        if index < items.count - 1 {
                            Divider()
                                .opacity(0.28)
                                .padding(.leading, 56)
                        }
                    }
                }
                .background(Color(.secondarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .padding(12)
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
                accentColor: accentColor,
                themeStore: themeStore,
                storeModel: storeModel
            )
        }
    }
}

private struct ThemeListRow: View {
    let theme: RemoteTheme
    let repoBaseURL: URL?
    let accentColor: Color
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
            HStack(spacing: 10) {
                FastCachedAsyncImage(url: artworkURL) { img in
                    img.resizable()
                        .scaledToFill()
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                } placeholder: {
                    Image(systemName: theme.isEnsPackage ? "wrench.and.screwdriver.fill" : "photo.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(theme.isEnsPackage ? accentColor : .secondary)
                        .frame(width: 34, height: 34)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(theme.name)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if !theme.subtitle.isEmpty {
                        Text(theme.subtitle)
                            .font(.caption2)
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
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Trang chi tiết gói (nhỏ gọn, không cục bọc thừa, 1 ảnh nhỏ bên trái / 3-4 ảnh nhỏ)

struct RemotePackageDetailView: View {
    let item: RemoteTheme
    let repoName: String
    let repoBaseURL: URL?
    let accentColor: Color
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
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 11) {
                    FastCachedAsyncImage(url: resolvedIconURL) { img in
                        img.resizable()
                            .scaledToFill()
                            .frame(width: 50, height: 50)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } placeholder: {
                        Image(systemName: item.isEnsPackage ? "wrench.and.screwdriver.fill" : "app.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(item.isEnsPackage ? accentColor : .secondary)
                            .frame(width: 50, height: 50)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)

                        if !item.subtitle.isEmpty {
                            Text(item.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }

                        Text("\(item.authors) · \(repoName)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Text("v\(item.displayVersion)")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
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
                            ProgressView().tint(isPackageInstalled ? .secondary : .black)
                        }
                        Text(isInstalling ? L("theme_store_downloading") : (isPackageInstalled ? "Đã cài đặt" : "Cài đặt"))
                            .font(.footnote.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 36)
                    .background(isPackageInstalled ? Color(.tertiarySystemFill) : accentColor)
                    .foregroundStyle(isPackageInstalled ? Color.secondary : Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isInstalling)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Mô tả")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)

                    if previewURLs.count <= 1 {
                        HStack(alignment: .top, spacing: 10) {
                            if let singlePreview = previewURLs.first {
                                FastCachedAsyncImage(url: singlePreview) { image in
                                    image
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: 68, height: 108)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                } placeholder: {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color(.tertiarySystemFill))
                                        .frame(width: 68, height: 108)
                                        .overlay(ProgressView().scaleEffect(0.7))
                                }
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                if !item.detailTitle.isEmpty {
                                    Text(item.detailTitle)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                }
                                if !descriptionText.isEmpty {
                                    Text(descriptionText)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if !item.bundleID.isEmpty || !item.targetFile.isEmpty {
                                    if !item.bundleID.isEmpty {
                                        Text("Bundle ID: \(item.bundleID)")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    if !item.targetFile.isEmpty {
                                        Text("File đích: \(ToolRunner.normalizeRelativePath(item.targetFile))")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            if !item.detailTitle.isEmpty {
                                Text(item.detailTitle)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                            }
                            if !descriptionText.isEmpty {
                                Text(descriptionText)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(Array(previewURLs.enumerated()), id: \.offset) { _, pURL in
                                        FastCachedAsyncImage(url: pURL) { image in
                                            image
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 68, height: 108)
                                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        } placeholder: {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(Color(.tertiarySystemFill))
                                                .frame(width: 68, height: 108)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(12)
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
