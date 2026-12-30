import Foundation

/// Persisted list of recently opened or saved .scad projects, newest first.
final class RecentProjectsStore {
    static let defaultsKey = "aicad.recentProjectPaths"
    static let maximumCount = 12

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var paths: [String] {
        Self.normalized(defaults.stringArray(forKey: Self.defaultsKey) ?? [])
    }

    static func normalize(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    private static func normalized(_ paths: [String]) -> [String] {
        var result: [String] = []
        for path in paths where !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let value = normalize(path)
            if !result.contains(value) { result.append(value) }
            if result.count == maximumCount { break }
        }
        return result
    }

    @discardableResult
    func record(_ url: URL) -> [String] {
        var current = paths
        guard url.pathExtension.lowercased() == "scad" else { return current }
        let path = Self.normalize(url.path)
        current.removeAll { $0 == path }
        current.insert(path, at: 0)
        current = Array(current.prefix(Self.maximumCount))
        defaults.set(current, forKey: Self.defaultsKey)
        return current
    }

    func clear() {
        defaults.removeObject(forKey: Self.defaultsKey)
    }

    /// Menu titles; projects sharing a filename also show their abbreviated parent folder.
    static func menuTitle(for path: String, among paths: [String]) -> String {
        let url = URL(fileURLWithPath: path)
        let file = url.lastPathComponent
        let duplicates = paths.filter {
            URL(fileURLWithPath: $0).lastPathComponent.caseInsensitiveCompare(file) == .orderedSame
        }
        guard duplicates.count > 1 else { return file }
        let parent = url.deletingLastPathComponent()
        let abbreviated = (parent.path as NSString).abbreviatingWithTildeInPath
        let components = parent.pathComponents.filter { $0 != "/" }
        var folder = abbreviated
        if components.count > 2 {
            folder = "…/" + components.suffix(2).joined(separator: "/")
            // If the short suffixes also collide, show the full abbreviated path.
            let collisions = duplicates.filter { other in
                let c = URL(fileURLWithPath: other).deletingLastPathComponent().pathComponents.filter { $0 != "/" }
                return Array(c.suffix(2)) == Array(components.suffix(2))
            }
            if collisions.count > 1 { folder = abbreviated }
        }
        return "\(file) — \(folder)"
    }
}

extension CADStore {
    func recordRecentProject(_ url: URL) {
        recentProjects = recentProjectStore.record(url)
    }

    func useRecentProjectStore(_ store: RecentProjectsStore) {
        recentProjectStore = store
        recentProjects = store.paths
    }

    func clearRecentProjects() {
        recentProjectStore.clear()
        recentProjects = []
    }

    func openRecentProject(_ path: String) {
        openFile(at: URL(fileURLWithPath: path))
    }
}
