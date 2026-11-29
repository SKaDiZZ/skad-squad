import AppKit
import HookMeUpCore
import Testing

@testable import HookMeUp

@Suite @MainActor struct TerminalActivationTests {
    private let owner = TerminalMapping.Owner(
        bundleID: "test.terminal", appPath: "/test/Terminal.app", pid: 42)

    @Test func missingRunningApplicationStillAttemptsToOpenTheOwner() {
        switch TerminalActivator.forwardTarget(owner, running: nil) {
        case .application(let url, let configuration):
            #expect(url == URL(fileURLWithPath: "/test/Terminal.app"))
            #expect(configuration.activates)
            #expect(!configuration.addsToRecentItems)
        default:
            Issue.record("A failed running-app lookup must open the owner app instead of doing nothing")
        }
    }

    @Test func foundRunningApplicationKeepsTheExistingActivationTarget() {
        let app = NSRunningApplication.current
        switch TerminalActivator.forwardTarget(owner, running: app) {
        case .running(let target):
            #expect(target === app)
        default:
            Issue.record("A known running app must use the existing activation flow")
        }
    }
}
