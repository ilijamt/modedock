import Testing

@testable import ModeDockCore

struct AppQuitterTests {
    private let apps = [
        AppQuitter.App(pid: 1, bundleID: "com.apple.finder", isRegular: true),
        AppQuitter.App(pid: 2, bundleID: "com.apple.Safari", isRegular: true),
        AppQuitter.App(pid: 3, bundleID: "com.apple.dt.Xcode", isRegular: true),
        AppQuitter.App(pid: 4, bundleID: "com.example.agent", isRegular: false),
        AppQuitter.App(pid: 5, bundleID: "com.matoski.modedock", isRegular: true),
    ]

    @Test func quitsRegularAppsButNotFinderOrItself() {
        #expect(AppQuitter.targets(apps, ownPID: 5, keepingFront: nil).map(\.pid) == [2, 3])
    }

    @Test func keepsTheFrontApp() {
        #expect(AppQuitter.targets(apps, ownPID: 5, keepingFront: 3).map(\.pid) == [2])
    }
}
