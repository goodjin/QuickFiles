import Foundation

public struct NavigationHistory {
    public private(set) var current: URL
    private var back: [URL] = []
    private var forward: [URL] = []

    public init(_ url: URL) { current = url }

    public var canGoBack: Bool { !back.isEmpty }
    public var canGoForward: Bool { !forward.isEmpty }

    public mutating func visit(_ url: URL) {
        guard url.path != current.path else { return }
        back.append(current)
        forward.removeAll()
        current = url
    }

    /// Swaps out a folder that no longer exists, so that going back does not return to it.
    public mutating func replaceCurrent(with url: URL) {
        current = url
        while back.last?.path == url.path { back.removeLast() }
        while forward.last?.path == url.path { forward.removeLast() }
    }

    public mutating func goBack() {
        guard let previous = back.popLast() else { return }
        forward.append(current)
        current = previous
    }

    public mutating func goForward() {
        guard let next = forward.popLast() else { return }
        back.append(current)
        current = next
    }
}

/// Favorites and recent folders, kept in user defaults.
public final class FolderStore {
    public static let didChange = Notification.Name("FolderStoreDidChange")

    private let defaults: UserDefaults
    private let recentLimit = 15

    public init(defaults: UserDefaults = .standard, initialFavorites: [URL] = []) {
        self.defaults = defaults
        if defaults.stringArray(forKey: "favorites") == nil {
            defaults.set(initialFavorites.map(\.path), forKey: "favorites")
        }
    }

    public var favorites: [URL] { urls("favorites") }
    /// Most recent first. Folders that no longer exist are left out.
    public var recents: [URL] { urls("recents").filter(FileSystem.isDirectory) }

    public func isFavorite(_ url: URL) -> Bool { favorites.contains { $0.path == url.path } }

    public func addFavorite(_ url: URL) {
        guard !isFavorite(url) else { return }
        save("favorites", favorites + [url])
    }

    public func removeFavorite(_ url: URL) {
        save("favorites", favorites.filter { $0.path != url.path })
    }

    public func noteVisit(_ url: URL) {
        let others = urls("recents").filter { $0.path != url.path }
        save("recents", Array(([url] + others).prefix(recentLimit)))
    }

    public func clearRecents() { save("recents", []) }

    private func urls(_ key: String) -> [URL] {
        (defaults.stringArray(forKey: key) ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    private func save(_ key: String, _ urls: [URL]) {
        defaults.set(urls.map(\.path), forKey: key)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}
