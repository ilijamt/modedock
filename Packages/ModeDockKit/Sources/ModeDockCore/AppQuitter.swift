/// Which apps Quit All Apps quits.
public enum AppQuitter {
    public struct App: Equatable, Sendable {
        public var pid: Int32
        public var bundleID: String?
        /// Has a Dock icon; background agents and menu bar apps are left alone.
        public var isRegular: Bool

        public init(pid: Int32, bundleID: String?, isRegular: Bool) {
            self.pid = pid
            self.bundleID = bundleID
            self.isRegular = isRegular
        }
    }

    /// Finder can't really quit: macOS opens it again straight away.
    public static let alwaysKept: Set<String> = ["com.apple.finder"]

    public static func targets(_ apps: [App], ownPID: Int32, keepingFront front: Int32?) -> [App] {
        apps.filter { app in
            app.isRegular && app.pid != ownPID && app.pid != front
                && !(app.bundleID.map(alwaysKept.contains) ?? false)
        }
    }
}
