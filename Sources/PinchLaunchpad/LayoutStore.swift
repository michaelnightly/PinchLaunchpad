import Foundation

struct FolderData: Codable, Equatable {
    var name: String
    var apps: [String]
}

private struct LayoutFile: Codable {
    var version: Int
    var pages: [[String]]
    var folders: [String: FolderData]
    var bundleIDs: [String: String]
    var importedLegacy: Bool
}

/// 启动台布局：每页一组条目，条目是应用路径或文件夹键（folder:UUID）。
final class LayoutStore {
    static let shared = LayoutStore()

    var pages: [[String]] = [[]]
    var folders: [String: FolderData] = [:]
    private(set) var importedLegacy = false
    private(set) var importSummary: String?
    private var bundleIDs: [String: String] = [:]
    private var saveScheduled = false

    private let fileURL: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = support.appendingPathComponent("PinchLaunchpad", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("layout.json")
        // 应用改名前的布局存在旧目录里：第一次运行时拷过来，旧文件留着不动。
        let old = support.appendingPathComponent("Launchpad/layout.json")
        if !FileManager.default.fileExists(atPath: file.path), FileManager.default.fileExists(atPath: old.path) {
            try? FileManager.default.copyItem(at: old, to: file)
        }
        return file
    }()

    static func newFolderKey() -> String { "folder:" + UUID().uuidString }

    // MARK: 载入

    func load(catalog: AppCatalog) {
        if let data = try? Data(contentsOf: fileURL),
           let file = try? JSONDecoder().decode(LayoutFile.self, from: data) {
            pages = file.pages
            folders = file.folders
            bundleIDs = file.bundleIDs
            importedLegacy = file.importedLegacy
        } else if let legacy = LegacyImporter.read() {
            apply(legacy: legacy, catalog: catalog)
            importedLegacy = true
        } else {
            buildDefault(catalog: catalog)
        }
        reconcile(catalog: catalog)
        save()
    }

    private func apply(legacy: [[LegacyItem]], catalog: AppCatalog) {
        var byID: [String: [AppInfo]] = [:]
        for app in catalog.apps.values {
            if let id = app.bundleID { byID[id, default: []].append(app) }
        }
        for id in byID.keys { byID[id]?.sort { $0.path < $1.path } }
        var used = Set<String>()
        var matched = 0
        var missing = 0

        func resolve(_ ref: LegacyApp) -> String? {
            let candidates = (byID[ref.bundleID] ?? []).filter { !used.contains($0.path) }
            let pick = candidates.first { $0.name == ref.title } ?? candidates.first
            guard let pick else {
                missing += 1
                return nil
            }
            used.insert(pick.path)
            matched += 1
            return pick.path
        }

        pages = []
        folders = [:]
        for legacyPage in legacy {
            var page: [String] = []
            for item in legacyPage {
                switch item {
                case .app(let ref):
                    if let path = resolve(ref) { page.append(path) }
                case .folder(let name, let refs):
                    let apps = refs.compactMap(resolve)
                    guard !apps.isEmpty else { continue }
                    let key = LayoutStore.newFolderKey()
                    folders[key] = FolderData(name: name.isEmpty ? L.untitledFolder : name, apps: apps)
                    page.append(key)
                }
            }
            pages.append(page)
        }
        importSummary = "legacy import: pages=\(pages.count) folders=\(folders.count) matched=\(matched) missing=\(missing)"
    }

    private func buildDefault(catalog: AppCatalog) {
        let all = catalog.apps.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var top: [String] = []
        var utilities: [String] = []
        for app in all {
            if app.path.contains("/Utilities/") { utilities.append(app.path) } else { top.append(app.path) }
        }
        folders = [:]
        if !utilities.isEmpty {
            let key = LayoutStore.newFolderKey()
            folders[key] = FolderData(name: L.other, apps: utilities)
            top.insert(key, at: min(top.count, 6))
        }
        pages = top.chunked(Metrics.perPage)
        if pages.isEmpty { pages = [[]] }
    }

    // MARK: 与已安装应用对账

    /// 去掉已卸载的应用，把新装的应用排到最后。返回布局是否有变化。
    @discardableResult
    func reconcile(catalog: AppCatalog) -> Bool {
        let before = (pages, folders)
        let installed = catalog.apps

        // 应用换了位置（如更新后路径变化）时，按 bundle ID 找回原来的位置。
        var placed = Set<String>()
        for page in pages { for key in page where !isFolderKey(key) { placed.insert(key) } }
        for folder in folders.values { placed.formUnion(folder.apps) }
        var relocation: [String: String] = [:]
        let unplaced = installed.values.filter { !placed.contains($0.path) }
        for path in placed where installed[path] == nil {
            guard let id = bundleIDs[path] else { continue }
            if let moved = unplaced.first(where: { $0.bundleID == id && !relocation.values.contains($0.path) }) {
                relocation[path] = moved.path
            }
        }

        var seen = Set<String>()
        func keep(_ path: String) -> String? {
            let actual = relocation[path] ?? path
            guard installed[actual] != nil, !seen.contains(actual) else { return nil }
            seen.insert(actual)
            return actual
        }

        var newFolders: [String: FolderData] = [:]
        var newPages: [[String]] = []
        for page in pages {
            var out: [String] = []
            for key in page {
                if isFolderKey(key) {
                    guard var folder = folders[key], newFolders[key] == nil else { continue }
                    folder.apps = folder.apps.compactMap(keep)
                    if folder.apps.isEmpty { continue }
                    newFolders[key] = folder
                    out.append(key)
                } else if let path = keep(key) {
                    out.append(path)
                }
            }
            newPages.append(out)
        }

        let fresh = installed.values.filter { !seen.contains($0.path) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        for app in fresh {
            if newPages.isEmpty || newPages[newPages.count - 1].count >= Metrics.perPage { newPages.append([]) }
            newPages[newPages.count - 1].append(app.path)
        }

        pages = LayoutStore.normalized(newPages)
        folders = newFolders
        bundleIDs = [:]
        for app in installed.values { if let id = app.bundleID { bundleIDs[app.path] = id } }
        return before.0 != pages || before.1 != folders
    }

    /// 超出一页容量的条目顺延到下一页，并去掉空页。
    static func normalized(_ input: [[String]], keepEmpty: Bool = false) -> [[String]] {
        var pages = input
        var i = 0
        while i < pages.count {
            if pages[i].count > Metrics.perPage {
                let overflow = Array(pages[i][Metrics.perPage...])
                pages[i] = Array(pages[i][..<Metrics.perPage])
                if i + 1 < pages.count {
                    pages[i + 1].insert(contentsOf: overflow, at: 0)
                } else {
                    pages.append(overflow)
                }
            }
            i += 1
        }
        if !keepEmpty { pages.removeAll { $0.isEmpty } }
        if pages.isEmpty { pages = [[]] }
        return pages
    }

    // MARK: 保存

    func save() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.saveScheduled = false
            let file = LayoutFile(version: 1, pages: self.pages, folders: self.folders,
                                  bundleIDs: self.bundleIDs, importedLegacy: self.importedLegacy)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(file) {
                try? data.write(to: self.fileURL, options: .atomic)
            }
        }
    }

    // MARK: 查询

    /// 应用所在的文件夹键；不在文件夹里返回 nil。
    func folderContaining(_ path: String) -> String? {
        folders.first { $0.value.apps.contains(path) }?.key
    }

    func pageIndex(ofTopLevel key: String) -> Int? {
        pages.firstIndex { $0.contains(key) }
    }
}
