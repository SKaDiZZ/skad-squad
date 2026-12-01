import Foundation
import HookMeUpCore
import HookMeUpIPC
import Testing

@testable import AgentKit

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let acme = ProjectInfo(name: "acme-api", gitRoot: nil, branch: nil, worktree: nil)
private let hint = TerminalHint(ancestorPIDs: [42], tty: "ttys001")

final class FakeConnection: AgentConnection {
    private(set) var sent: [WireMessage] = []
    private(set) var isClosed = false

    func send(_ message: WireMessage) throws {
        sent.append(message)
    }

    func close() {
        isClosed = true
    }
}

@MainActor
final class FakeTerminal: TerminalActivating {
    private(set) var opened: [SessionPlace] = []

    func open(_ place: SessionPlace) {
        opened.append(place)
    }
}

/// Stands in for UNUserNotificationCenter: records posts and removals, and suspends on
/// every authorization check like the real (asynchronous) settings call.
@MainActor
final class FakePresenter: NotificationPresenting {
    var current = NotificationAuthorization(status: .authorized, alertStyle: .alert)
    private(set) var posted: [NotificationSpec] = []
    private(set) var removed: [String] = []
    private(set) var authorizationChecks = 0
    /// What macOS would show now, by identifier.
    private(set) var visible: [String: NotificationSpec] = [:]

    func requestAuthorization() async -> NotificationAuthorization {
        await authorization()
    }

    func authorization() async -> NotificationAuthorization {
        authorizationChecks += 1
        await Task.yield()
        return current
    }

    func post(_ spec: NotificationSpec) {
        posted.append(spec)
        visible[spec.identifier] = spec
    }

    func remove(identifiers: [String]) {
        removed += identifiers
        for identifier in identifiers { visible[identifier] = nil }
    }
}

@MainActor
final class LogRecorder {
    private(set) var lines: [String] = []

    func record(_ line: String) {
        lines.append(line)
    }
}

struct FixedClock: WallClock {
    var now: Date
}

private func request(
    kind: EntryKind = .permission, input: JSONValue = .object(["command": "ls"]),
    session: String = "s1", sessionRule: Bool = false
) -> RequestEnvelope {
    let rules =
        sessionRule
        ? [
            PermissionUpdate(
                type: "addRules", rules: [PermissionRule(toolName: "Bash", ruleContent: "ls")], behavior: "allow",
                destination: "session")
        ] : []
    return RequestEnvelope(
        id: UUID(), sessionID: session, project: acme,
        summary: RequestSummary(
            kind: kind, title: kind == .plan ? "Add a cache" : "Run a command",
            description: "List files", tags: [], origin: nil),
        input: input, terminal: hint, sessionPermissions: rules)
}

private let twoQuestions: JSONValue = .object([
    "questions": .array([
        .object([
            "question": "Which colour?", "multiSelect": .bool(false),
            "options": .array([.object(["label": "Blue"]), .object(["label": "Orange"])]),
        ]),
        .object([
            "question": "Which do you like?", "multiSelect": .bool(true),
            "options": .array([.object(["label": "Blue"]), .object(["label": "Orange"]), .object(["label": "Green"])]),
        ]),
    ])
])

private func decided(_ id: UUID, _ decision: UserDecision) -> WireMessage {
    .response(ResponseEnvelope(id: id, outcome: .decided(decision)))
}

@MainActor
private struct Harness {
    let presenter = FakePresenter()
    let terminal = FakeTerminal()
    let log = LogRecorder()
    let controller: AgentController

    init(version: String = "1.0", build: String = "7") {
        let log = self.log
        controller = AgentController(
            presenter: presenter, terminal: terminal, clock: FixedClock(now: t0), version: version, build: build,
            log: { log.record($0) })
    }

    /// Sends `message` on a new connection and waits until the agent has handled it.
    func send(_ message: WireMessage) async -> (FakeConnection, ConnectionID) {
        let connection = FakeConnection()
        let id = controller.register(connection)
        controller.received(message, from: id)
        await controller.settle()
        return (connection, id)
    }

    func respond(_ response: NotificationResponse, to id: UUID) async {
        let category = presenter.visible[id.uuidString]?.categoryIdentifier ?? ""
        controller.handle(response, identifier: id.uuidString, categoryIdentifier: category)
        await controller.settle()
    }
}

@MainActor
@Suite struct AgentControllerTests {
    @Test func simultaneousPermissionsArePostedInArrivalOrderAsEachIsAnswered() async {
        let h = Harness()
        let requests = [request(), request(), request()]
        let connections = requests.map { _ in FakeConnection() }
        for (request, connection) in zip(requests, connections) {
            let id = h.controller.register(connection)
            h.controller.received(.request(request), from: id)
        }
        await h.controller.settle()
        #expect(h.presenter.posted.map(\.identifier) == [requests[0].id.uuidString])
        #expect(h.controller.store.entries.map(\.id) == requests.map(\.id))
        #expect(connections.allSatisfy { $0.sent.isEmpty && !$0.isClosed })

        await h.respond(.action("approve"), to: requests[0].id)
        #expect(connections[0].sent == [decided(requests[0].id, .approve)])
        #expect(connections[0].isClosed)
        #expect(Set(h.presenter.visible.keys) == [requests[1].id.uuidString])
        #expect(connections[1].sent.isEmpty && !connections[1].isClosed)
        #expect(connections[2].sent.isEmpty && !connections[2].isClosed)

        await h.respond(.action("deny"), to: requests[1].id)
        #expect(connections[1].sent == [decided(requests[1].id, .deny)])
        #expect(connections[1].isClosed)
        #expect(Set(h.presenter.visible.keys) == [requests[2].id.uuidString])
        await h.respond(.action("approve"), to: requests[2].id)
        #expect(connections[2].sent == [decided(requests[2].id, .approve)])
        #expect(connections[2].isClosed)
        #expect(h.presenter.posted.map(\.identifier) == requests.map { $0.id.uuidString })
        #expect(h.presenter.posted.map(\.playsSound) == [true, true, true])
        #expect(h.presenter.visible.isEmpty)
        #expect(h.controller.store.entries.isEmpty)
    }

    @Test(arguments: ["close", "timeout", "open"])
    func endingTheShownRequestPostsTheNextWithSound(ending: String) async {
        let h = Harness()
        let first = request()
        let next = request()
        let (firstConnection, firstID) = await h.send(.request(first))
        let (nextConnection, _) = await h.send(.request(next))
        #expect(h.presenter.posted.map(\.identifier) == [first.id.uuidString])

        switch ending {
        case "close":
            h.controller.closed(firstID)
        case "timeout":
            h.controller.received(.timedOut(id: first.id), from: firstID)
            h.controller.closed(firstID)
        default:
            await h.respond(.defaultClick, to: first.id)
        }
        await h.controller.settle()
        #expect(h.presenter.visible[next.id.uuidString]?.playsSound == true)
        #expect(h.presenter.posted.filter { $0.identifier == next.id.uuidString }.count == 1)
        #expect(nextConnection.sent.isEmpty && !nextConnection.isClosed)
        if ending == "timeout" {
            #expect(h.presenter.visible[first.id.uuidString]?.categoryIdentifier == "timed-out")
            #expect(h.presenter.visible[first.id.uuidString]?.playsSound == false)
            #expect(firstConnection.sent.isEmpty)
        } else {
            #expect(Set(h.presenter.visible.keys) == [next.id.uuidString])
        }
    }

    @Test func sessionsHaveIndependentQueuesEvenInTheSameProject() async {
        let h = Harness()
        let first = request()
        let queued = request()
        let other = request(session: "s2")
        let otherQueued = request(session: "s2")
        _ = await h.send(.request(first))
        _ = await h.send(.request(queued))
        _ = await h.send(.request(other))
        let (otherConnection, _) = await h.send(.request(otherQueued))
        #expect(h.presenter.posted.map(\.identifier) == [first.id.uuidString, other.id.uuidString])
        await h.respond(.action("approve"), to: first.id)
        #expect(Set(h.presenter.visible.keys) == [queued.id.uuidString, other.id.uuidString])
        #expect(h.presenter.posted.map(\.playsSound) == [true, true, true])
        #expect(otherConnection.sent.isEmpty && !otherConnection.isClosed)
    }

    @Test func questionsAndPlansShareTheQueueUntilTheWholeRequestIsAnswered() async {
        let h = Harness()
        let first = request()
        let question = request(kind: .question, input: twoQuestions)
        let plan = request(kind: .plan, input: .object(["plan": "# Add a cache"]))
        _ = await h.send(.request(first))
        let (questionConnection, _) = await h.send(.request(question))
        let (planConnection, _) = await h.send(.request(plan))
        #expect(h.presenter.posted.map(\.identifier) == [first.id.uuidString])

        await h.respond(.action("approve"), to: first.id)
        #expect(Set(h.presenter.visible.keys) == [question.id.uuidString])
        #expect(h.presenter.visible[question.id.uuidString]?.playsSound == true)
        await h.respond(.action("option-0"), to: question.id)
        #expect(Set(h.presenter.visible.keys) == [question.id.uuidString])
        #expect(h.presenter.visible[question.id.uuidString]?.playsSound == false)
        #expect(questionConnection.sent.isEmpty)
        #expect(planConnection.sent.isEmpty && !planConnection.isClosed)

        await h.respond(.text(action: "reply", text: "2"), to: question.id)
        #expect(
            questionConnection.sent == [
                decided(
                    question.id,
                    .answer([
                        "Which colour?": "Blue", "Which do you like?": "Orange",
                    ]))
            ])
        #expect(Set(h.presenter.visible.keys) == [plan.id.uuidString])
        #expect(h.presenter.visible[plan.id.uuidString]?.playsSound == true)
        await h.respond(.action("approve-plan"), to: plan.id)
        #expect(planConnection.sent == [decided(plan.id, .approvePlan)])
        #expect(h.presenter.visible.isEmpty)
    }

    @Test(arguments: [EntryKind.finished, .waiting])
    func headsUpsDoNotWaitBehindBlockingRequests(kind: EntryKind) async {
        let h = Harness()
        let first = request()
        let queued = request()
        let (firstConnection, _) = await h.send(.request(first))
        let (queuedConnection, _) = await h.send(.request(queued))
        _ = await h.send(
            .notify(
                NotifyEnvelope(
                    sessionID: "s1", project: acme, kind: kind, message: "Update", terminal: hint)))
        #expect(h.presenter.visible.values.contains { $0.body == "Update" })
        if kind == .finished {
            #expect(firstConnection.sent == [.response(ResponseEnvelope(id: first.id, outcome: .paused))])
            #expect(queuedConnection.sent == [.response(ResponseEnvelope(id: queued.id, outcome: .paused))])
            #expect(firstConnection.isClosed && queuedConnection.isClosed)
            #expect(h.controller.store.entries.map(\.kind) == [.finished])
            #expect(!h.presenter.posted.contains { $0.identifier == queued.id.uuidString })
        } else {
            #expect(firstConnection.sent.isEmpty && queuedConnection.sent.isEmpty)
            #expect(h.presenter.posted.map(\.identifier).first == first.id.uuidString)
            #expect(!h.presenter.posted.contains { $0.identifier == queued.id.uuidString })
        }
    }

    @Test func clearReleasesTheWholeQueueWithoutPostingItsPendingNotifications() async {
        let h = Harness()
        let first = request()
        let queued = request()
        let (firstConnection, _) = await h.send(.request(first))
        let (queuedConnection, _) = await h.send(.request(queued))
        _ = await h.send(.clear(sessionID: "s1"))
        #expect(firstConnection.sent == [.response(ResponseEnvelope(id: first.id, outcome: .paused))])
        #expect(queuedConnection.sent == [.response(ResponseEnvelope(id: queued.id, outcome: .paused))])
        #expect(firstConnection.isClosed && queuedConnection.isClosed)
        #expect(h.presenter.posted.map(\.identifier) == [first.id.uuidString])
        #expect(h.presenter.visible.isEmpty)
        #expect(h.controller.store.entries.isEmpty)
    }

    @Test func aRequestIsPostedWithSoundAndApprovingItAnswersTheHookOnceAndRemovesIt() async {
        let h = Harness()
        let r = request()
        let (connection, _) = await h.send(.request(r))
        #expect(h.presenter.posted.map(\.title) == ["acme-api · Needs permission"])
        #expect(h.presenter.posted.first?.playsSound == true)
        #expect(h.presenter.posted.first?.threadIdentifier == "acme-api")  // no folder in this fixture

        await h.respond(.action("approve"), to: r.id)
        h.controller.handle(.action("deny"), identifier: r.id.uuidString, categoryIdentifier: "permission")
        await h.controller.settle()
        #expect(connection.sent == [decided(r.id, .approve)])
        #expect(connection.isClosed)
        #expect(h.presenter.visible.isEmpty)
        #expect(h.controller.store.entries.isEmpty)
    }

    @Test func denyAndApproveForSessionReachTheHook() async {
        let h = Harness()
        for (action, decision) in [("deny", UserDecision.deny), ("approve-session", .approveForSession)] {
            let r = request(sessionRule: true)
            let (connection, _) = await h.send(.request(r))
            await h.respond(.action(action), to: r.id)  // under the category the notification was posted with
            #expect(connection.sent == [decided(r.id, decision)])
        }
    }

    @Test func approveForSessionUnderAnotherCategoryIsIgnored() async {
        let h = Harness()
        let r = request(sessionRule: true)
        let (connection, _) = await h.send(.request(r))
        h.controller.handle(.action("approve-session"), identifier: r.id.uuidString, categoryIdentifier: "permission")
        await h.controller.settle()
        #expect(connection.sent.isEmpty)
        #expect(h.presenter.visible[r.id.uuidString] != nil)  // still answerable
    }

    @Test func withoutNotificationPermissionRequestsGoToTheTerminalAndTheHowToIsLoggedOnce() async {
        let h = Harness()
        h.presenter.current = NotificationAuthorization(status: .denied, alertStyle: .none)
        let first = request()
        let second = request()
        let (connection1, _) = await h.send(.request(first))
        let (connection2, _) = await h.send(.request(second))
        #expect(connection1.sent == [.response(ResponseEnvelope(id: first.id, outcome: .paused))])
        #expect(connection2.sent == [.response(ResponseEnvelope(id: second.id, outcome: .paused))])
        #expect(connection1.isClosed && connection2.isClosed)
        _ = await h.send(
            .notify(
                NotifyEnvelope(
                    sessionID: "s1", project: acme, kind: .finished, message: "Done.",
                    terminal: hint)))
        #expect(h.presenter.posted.isEmpty)
        #expect(h.controller.store.entries.isEmpty)
        #expect(h.log.lines.filter { $0.contains("System Settings") }.count == 1)

        // Turned on in System Settings: checked again on the next request.
        h.presenter.current = NotificationAuthorization(status: .authorized, alertStyle: .alert)
        let third = request()
        let (connection3, _) = await h.send(.request(third))
        #expect(connection3.sent.isEmpty)
        #expect(h.presenter.visible[third.id.uuidString] != nil)
        #expect(h.presenter.authorizationChecks == 4)
    }

    @Test func turningNotificationsOffReleasesWaitingRequests() async {
        let h = Harness()
        let waiting = request()
        let (connection, _) = await h.send(.request(waiting))
        _ = await h.send(
            .notify(NotifyEnvelope(sessionID: "s2", project: acme, kind: .finished, message: "Done.", terminal: hint)))
        #expect(h.presenter.visible[waiting.id.uuidString] != nil)

        h.presenter.current = NotificationAuthorization(status: .denied, alertStyle: .none)
        let next = request()
        let (nextConnection, _) = await h.send(.request(next))  // the check that notices
        #expect(connection.sent == [.response(ResponseEnvelope(id: waiting.id, outcome: .paused))])
        #expect(connection.isClosed)
        #expect(nextConnection.sent == [.response(ResponseEnvelope(id: next.id, outcome: .paused))])
        #expect(h.presenter.visible.isEmpty)
        #expect(h.presenter.removed.contains(waiting.id.uuidString))
        #expect(h.controller.store.entries.isEmpty)
        // Only hooks that were answered count (the Finished heads-up had none).
        #expect(h.log.lines.contains { $0.hasSuffix("released 1 waiting request to the terminal") })
    }

    /// The app also re-checks every minute, so a waiting request is released even when
    /// no new request arrives.
    @Test func aPeriodicCheckReleasesRequestsWhenNotificationsWereTurnedOff() async {
        let h = Harness()
        let waiting = request()
        let (connection, _) = await h.send(.request(waiting))
        h.presenter.current = NotificationAuthorization(status: .denied, alertStyle: .none)
        h.controller.recheckAuthorization()
        await h.controller.settle()
        #expect(connection.sent == [.response(ResponseEnvelope(id: waiting.id, outcome: .paused))])
        #expect(h.presenter.visible.isEmpty)
    }

    @Test func thePeriodicCheckAsksNothingWhileNothingWaits() async {
        let h = Harness()
        h.controller.recheckAuthorization()
        await h.controller.settle()
        #expect(h.presenter.authorizationChecks == 0)
    }

    @Test func aTerminalAnswerQueuedBehindTheAuthorizationCheckStillRemovesTheRequest() async {
        let h = Harness()
        let r = request()
        let connection = FakeConnection()
        let id = h.controller.register(connection)
        h.controller.received(.request(r), from: id)
        h.controller.closed(id)  // arrives while the authorization check is suspended
        await h.controller.settle()
        #expect(h.controller.store.entries.isEmpty)
        #expect(h.presenter.visible.isEmpty)
        #expect(connection.sent.isEmpty)
    }

    @Test func questionsAreAskedOneAtATimeAndTheHookIsAnsweredOnceAfterTheLast() async {
        let h = Harness()
        let r = request(kind: .question, input: twoQuestions)
        let (connection, _) = await h.send(.request(r))
        #expect(h.presenter.visible[r.id.uuidString]?.title == "acme-api · Question 1 of 2")

        await h.respond(.action("option-1"), to: r.id)  // Orange
        let second = h.presenter.visible[r.id.uuidString]
        #expect(second?.title == "acme-api · Question 2 of 2")
        #expect(second?.playsSound == false)  // a follow-up, not a new request
        #expect(connection.sent.isEmpty)

        await h.respond(.text(action: "reply", text: "1, 9"), to: r.id)
        #expect(h.presenter.visible[r.id.uuidString]?.body.hasPrefix("⚠︎ Reply with option numbers, e.g. 1, 3") == true)
        #expect(connection.sent.isEmpty)

        await h.respond(.text(action: "reply", text: "1, 3"), to: r.id)
        #expect(
            connection.sent == [
                decided(r.id, .answer(["Which colour?": "Orange", "Which do you like?": "Blue, Green"]))
            ])
        #expect(h.presenter.visible.isEmpty)
    }

    @Test func requestChangesNeedsFeedback() async {
        let h = Harness()
        let r = request(kind: .plan, input: .object(["plan": "# Add a cache\n1. Measure\n2. Cache"]))
        let (connection, _) = await h.send(.request(r))
        #expect(h.presenter.visible[r.id.uuidString]?.title == "acme-api · Plan to approve")

        let postsBefore = h.presenter.posted.count
        await h.respond(.text(action: "request-changes", text: "   "), to: r.id)
        #expect(connection.sent.isEmpty)
        #expect(h.presenter.posted.count == postsBefore + 1)  // shown again, still answerable

        await h.respond(.text(action: "request-changes", text: "Add tests first"), to: r.id)
        #expect(connection.sent == [decided(r.id, .requestChanges("Add tests first"))])
    }

    @Test func clickingANotificationOpensTheSession() async {
        let h = Harness()
        let r = request()
        let (connection, _) = await h.send(.request(r))
        await h.respond(.defaultClick, to: r.id)
        #expect(connection.sent == [decided(r.id, .openInTerminal)])
        #expect(h.terminal.opened == [SessionPlace(terminal: hint, folder: nil)])
        #expect(h.presenter.visible.isEmpty)
    }

    @Test func finishedIsPostedAndGoesAwayWhenTheSessionMovesOn() async {
        let h = Harness()
        _ = await h.send(
            .notify(
                NotifyEnvelope(
                    sessionID: "s1", project: acme, kind: .finished,
                    message: "All tests pass.", terminal: hint)))
        let finished = h.presenter.posted.first
        #expect(finished?.title == "acme-api · Finished")
        #expect(finished?.body == "All tests pass.")
        #expect(finished?.actions.isEmpty == true)
        _ = await h.send(.clear(sessionID: "s1"))
        #expect(h.presenter.visible.isEmpty)
    }

    /// Claude Code does not stop the hook when the request is answered in the terminal
    /// dialog; the session's Stop hook (Finished) releases it instead of a "Timed out"
    /// heads-up minutes later.
    @Test func aRequestAnsweredInTheTerminalGoesAwayWhenTheSessionFinishes() async {
        let h = Harness()
        let r = request()
        let (connection, id) = await h.send(.request(r))
        #expect(h.presenter.visible[r.id.uuidString] != nil)

        let (_, finishedID) = await h.send(
            .notify(NotifyEnvelope(sessionID: "s1", project: acme, kind: .finished, message: "Done.", terminal: hint)))
        #expect(connection.sent == [.response(ResponseEnvelope(id: r.id, outcome: .paused))])
        #expect(connection.isClosed)
        #expect(h.presenter.removed.contains(r.id.uuidString))
        #expect(h.presenter.visible[r.id.uuidString] == nil)
        #expect(h.presenter.visible.values.map(\.title) == ["acme-api · Finished"])
        #expect(
            h.log.lines.contains(
                "connection \(finishedID): notify kind=finished; released 1 waiting request -> 1 entries (0 timed out)")
        )

        // The hook's own give-up and its close, should they still arrive, change nothing.
        h.controller.received(.timedOut(id: r.id), from: id)
        h.controller.closed(id)
        await h.controller.settle()
        #expect(connection.sent.count == 1)
        #expect(!h.presenter.posted.contains { $0.title.hasSuffix("Timed out") })
        #expect(h.controller.store.entries.map(\.kind) == [.finished])
    }

    /// The next prompt (or the session's end) releases it the same way.
    @Test func aRequestAnsweredInTheTerminalGoesAwayWithTheNextPrompt() async {
        let h = Harness()
        let r = request(kind: .plan, input: .object(["plan": "# Add a cache"]))
        let (connection, _) = await h.send(.request(r))
        let (_, clearID) = await h.send(.clear(sessionID: "s1"))
        #expect(connection.sent == [.response(ResponseEnvelope(id: r.id, outcome: .paused))])
        #expect(connection.isClosed)
        #expect(h.presenter.removed.contains(r.id.uuidString))
        #expect(h.presenter.visible.isEmpty)
        #expect(h.controller.store.entries.isEmpty)
        #expect(
            h.log.lines.last == "connection \(clearID): clear; released 1 waiting request -> 0 entries (0 timed out)")
    }

    @Test func aTimedOutRequestStaysAsASilentHeadsUp() async {
        let h = Harness()
        let r = request()
        let connection = FakeConnection()
        let id = h.controller.register(connection)
        h.controller.received(.request(r), from: id)
        h.controller.received(.timedOut(id: r.id), from: id)
        h.controller.closed(id)
        await h.controller.settle()
        let shown = h.presenter.visible[r.id.uuidString]
        #expect(shown?.title == "acme-api · Timed out")
        #expect(shown?.playsSound == false)
        await h.respond(.action("approve"), to: r.id)
        #expect(connection.sent.isEmpty)  // no decision after the hook gave up
    }

    @Test func responsesToUnknownOrDismissedNotificationsChangeNothing() async {
        let h = Harness()
        let r = request()
        let (connection, _) = await h.send(.request(r))
        let postsBefore = h.presenter.posted.count
        h.controller.handle(.action("approve"), identifier: UUID().uuidString, categoryIdentifier: "permission")
        await h.respond(.dismissed, to: r.id)
        #expect(connection.sent.isEmpty)
        #expect(h.presenter.posted.count == postsBefore)
    }

    @Test func whilePausedRequestsGoToTheTerminal() async {
        let h = Harness()
        h.controller.pause(minutes: 30)
        #expect(h.controller.isPaused)
        let r = request()
        let (connection, _) = await h.send(.request(r))
        #expect(connection.sent == [.response(ResponseEnvelope(id: r.id, outcome: .paused))])
        #expect(h.presenter.posted.isEmpty)
        h.controller.resume()
        #expect(!h.controller.isPaused)
    }

    @Test func stoppingRemovesEveryNotificationAndClosesTheHooks() async {
        let h = Harness()
        let r = request()
        let (connection, _) = await h.send(.request(r))
        h.controller.stop()
        #expect(connection.isClosed)  // the hook sees EOF: terminal dialog
        #expect(h.presenter.visible.isEmpty)
    }

    @Test func theAuthorizationIsLoggedAtLaunch() async {
        let h = Harness()
        await h.controller.prepareNotifications()
        #expect(h.log.lines.contains("notifications: authorized, style alert"))
    }

    // MARK: Status queries (hook-me-up-setup doctor and notifications)

    @Test func aStatusQueryGetsOneStatusAndTheConnectionCloses() async {
        let h = Harness(version: "0.2.0", build: "0.2.0")
        let r = request()
        _ = await h.send(.request(r))
        h.presenter.current = NotificationAuthorization(status: .authorized, alertStyle: .banner)
        let entries = h.controller.store.entries
        let posted = h.presenter.posted
        let checks = h.presenter.authorizationChecks

        let (connection, id) = await h.send(.statusQuery)
        let expected = AgentStatus(
            version: "0.2.0", build: "0.2.0",
            notifications: NotificationAuthorization(status: .authorized, alertStyle: .banner), paused: false,
            pendingCount: 1)
        #expect(connection.sent == [.status(expected)])
        #expect(connection.isClosed)
        #expect(h.presenter.authorizationChecks == checks + 1)
        // Read only: the entries and the notifications stay as they were.
        #expect(h.controller.store.entries == entries)
        #expect(h.presenter.posted == posted)
        #expect(h.presenter.removed.isEmpty)
        #expect(h.log.lines.last == "connection \(id): status query")
    }

    @Test func aStatusQueryReportsAPauseAndNotificationsOffWithoutReleasingAnything() async {
        let h = Harness()
        let r = request()
        let (hook, _) = await h.send(.request(r))
        h.presenter.current = NotificationAuthorization(status: .denied, alertStyle: .none)
        h.controller.pause(minutes: 30)
        let (connection, _) = await h.send(.statusQuery)
        guard case .status(let status)? = connection.sent.first else {
            Issue.record("no status: \(connection.sent)")
            return
        }
        #expect(status.paused)
        #expect(status.notifications.status == .denied)
        #expect(status.pendingCount == 1)
        #expect(hook.sent.isEmpty && !hook.isClosed)  // the waiting request is not touched
        #expect(h.controller.store.entries.map(\.id) == [r.id])
    }

    @Test func aStatusQueryOnARequestConnectionEndsThatRequest() async {
        // A confused peer: a request, then a status query on the same connection. Closing
        // the connection ends the request, as when the hook goes away.
        let h = Harness()
        let r = request()
        let (connection, id) = await h.send(.request(r))
        h.controller.received(.statusQuery, from: id)
        await h.controller.settle()
        #expect(connection.isClosed)
        #expect(h.controller.store.entries.isEmpty)
        #expect(h.presenter.visible.isEmpty)
    }

    // MARK: Test notification (hook-me-up-setup notifications --test)

    @Test func aTestNotificationIsPostedOutsideTheEntriesAndTheConnectionCloses() async {
        let h = Harness()
        h.presenter.current = NotificationAuthorization(status: .authorized, alertStyle: .banner)
        let (connection, id) = await h.send(.testNotification)
        #expect(connection.sent.isEmpty)
        #expect(connection.isClosed)
        #expect(h.presenter.posted == [NativeNotification.testSpec(alertStyle: .banner)])
        #expect(h.presenter.posted.first?.identifier == "hook-me-up-test")
        #expect(h.controller.store.entries.isEmpty)
        #expect(h.log.lines.last == "connection \(id): test notification posted")

        // The ledger doesn't know it: requests coming and going never remove it.
        let r = request()
        _ = await h.send(.request(r))
        await h.respond(.action("approve"), to: r.id)
        #expect(!h.presenter.removed.contains("hook-me-up-test"))
        #expect(h.presenter.visible["hook-me-up-test"] != nil)

        // Clicking it answers nothing and changes nothing.
        let before = h.presenter.posted.count
        h.controller.handle(.defaultClick, identifier: "hook-me-up-test", categoryIdentifier: "")
        await h.controller.settle()
        #expect(h.terminal.opened.isEmpty)
        #expect(h.presenter.posted.count == before)
    }

    @Test func noTestNotificationWithoutPermission() async {
        let h = Harness()
        h.presenter.current = NotificationAuthorization(status: .denied, alertStyle: .none)
        let (connection, id) = await h.send(.testNotification)
        #expect(connection.isClosed)
        #expect(h.presenter.posted.isEmpty)
        #expect(h.log.lines.last == "connection \(id): test notification skipped (notifications are off)")
        h.presenter.current = NotificationAuthorization(status: .notDetermined, alertStyle: .none)
        _ = await h.send(.testNotification)
        #expect(h.presenter.posted.isEmpty)
    }

    // MARK: The socket

    @Test func socketChecksAreLoggedAndAYieldEndsTheAgent() throws {
        let h = Harness()
        var yields = 0
        h.controller.socketChecked(.intact)
        h.controller.socketChecked(.stopped)
        #expect(h.log.lines.isEmpty)
        h.controller.socketChecked(.rebound)
        h.controller.socketChecked(.failed(.notASocket("/x/agent.sock")))
        #expect(
            h.log.lines == [
                "socket was removed or replaced; listening again",
                "could not listen again: /x/agent.sock is not a socket",
            ])
        h.controller.socketChecked(.yielded)  // before start: no handler yet
        #expect(h.log.lines.last == "another agent is listening on the socket now; quitting")
        let folder = ShortFolder()
        try h.controller.start(socketPath: folder.socket, checkInterval: 3600) { yields += 1 }
        defer { h.controller.stop() }
        h.controller.socketChecked(.yielded)
        #expect(yields == 1)
    }

    /// The socket is removed while the agent runs: it listens again and says so.
    @Test func aRemovedSocketIsServedAgain() async throws {
        let folder = ShortFolder()
        let h = Harness()
        var yields = 0
        try h.controller.start(socketPath: folder.socket, checkInterval: 0.05) { yields += 1 }
        defer { h.controller.stop() }
        try FileManager.default.removeItem(atPath: folder.path)
        #expect(await eventually { h.log.lines.contains("socket was removed or replaced; listening again") })
        let client = try SocketClient.connect(path: folder.socket, timeout: 0.3)
        client.close()
        #expect(yields == 0)
    }

    /// Another agent's socket replaces this one's: it stops listening and the app is told to quit.
    @Test func anotherAgentAtTheSocketMakesThisOneQuit() async throws {
        let folder = ShortFolder()
        let h = Harness()
        var yields = 0
        try h.controller.start(socketPath: folder.socket, checkInterval: 0.05) { yields += 1 }
        let other = SocketServer(path: URL(fileURLWithPath: folder.path + "/other.sock"))
        try other.start { _ in }
        defer { other.stop() }
        #expect(rename(folder.path + "/other.sock", folder.socket.path) == 0)  // in one step
        #expect(await eventually { yields == 1 })
        #expect(h.log.lines.last == "another agent is listening on the socket now; quitting")
        h.controller.stop()
        let client = try SocketClient.connect(path: folder.socket, timeout: 0.3)  // the other agent's
        client.close()
    }
}

/// A short folder under /tmp for a socket (its path must fit in 104 bytes), removed at the end.
private final class ShortFolder {
    let path = "/tmp/hmu-agent-" + UUID().uuidString.prefix(8).lowercased()
    var socket: URL { URL(fileURLWithPath: path + "/agent.sock") }

    deinit { try? FileManager.default.removeItem(atPath: path) }
}

/// Waits (on the main actor, letting the main queue run) until `condition` holds.
@MainActor
private func eventually(timeout: TimeInterval = 2, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return condition()
}
