import Foundation

/// The tabs and panes of a window, remembered between launches.
public struct Session: Codable, Equatable {
    public struct Pane: Codable, Equatable {
        public var tabs: [String]
        public var activeTab: Int
        public var sort: SortOrder?

        public init(tabs: [String], activeTab: Int, sort: SortOrder? = nil) {
            self.tabs = tabs
            self.activeTab = activeTab
            self.sort = sort
        }
    }

    public var panes: [Pane]
    public var activePane: Int
    /// The left pane's share of the width when there are two.
    public var split: Double?

    public init(panes: [Pane], activePane: Int, split: Double? = nil) {
        self.panes = panes
        self.activePane = activePane
        self.split = split
    }

    public init(folder: URL) {
        self.init(panes: [Pane(tabs: [folder.path], activeTab: 0)], activePane: 0)
    }

    public static func load(from defaults: UserDefaults = .standard) -> Session {
        if let data = defaults.data(forKey: "session"),
           let session = try? JSONDecoder().decode(Session.self, from: data),
           !session.panes.isEmpty, session.panes.allSatisfy({ !$0.tabs.isEmpty }) {
            return session
        }
        return Session(folder: FileManager.default.homeDirectoryForCurrentUser)
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: "session")
    }
}
