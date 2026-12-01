import AppKit
import HookMeUpCore
import Testing

@testable import HookMeUp

@Suite @MainActor struct TerminalActivationTests {
    private let owner = TerminalMapping.Owner(
        bundleID: "test.terminal", appPath: "/test/Terminal.app", pid: 42)

    @Test func missingRunningApplicationStillAttemptsToOpenTheOwner() {
        var opened: [URL] = []
        let io = TerminalActivator.ActivationIO(
            lookup: { requested in
                #expect(requested == owner)
                return nil
            },
            open: { bundleID, url, configuration, _ in
                #expect(bundleID == "test.terminal")
                opened.append(url)
                #expect(configuration.activates)
                #expect(!configuration.addsToRecentItems)
            },
            activate: { _ in
                Issue.record("A missing running app must use open, not activate")
                return false
            },
            reportFrontmost: { _ in Issue.record("No open completion has arrived yet") })

        TerminalActivator.bringForward(owner, using: io)

        #expect(opened == [URL(fileURLWithPath: "/test/Terminal.app")])
    }

    @Test func foundRunningApplicationKeepsTheExistingActivationTarget() {
        let app = NSRunningApplication.current
        var activated: [NSRunningApplication] = []
        var reported: [String] = []
        let io = TerminalActivator.ActivationIO(
            lookup: { requested in
                #expect(requested == owner)
                return app
            },
            open: { _, _, _, _ in Issue.record("A known running app must never be opened") },
            activate: { target in
                activated.append(target)
                return true
            },
            reportFrontmost: { reported.append($0) })

        TerminalActivator.bringForward(owner, using: io)

        #expect(activated.count == 1)
        #expect(activated.first === app)
        #expect(reported == ["test.terminal"])
    }
}
