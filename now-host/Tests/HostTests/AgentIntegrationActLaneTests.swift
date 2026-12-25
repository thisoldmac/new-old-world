import XCTest
@testable import Host
import NOWAgentIntegration

/// **The act lane's own coverage** — what it takes for a click on a rendered
/// scene to reach a Macintosh, and the three things this lane is allowed to
/// claim when it gets there.
///
/// Every assertion here is about what the HOST did with what a fake guest
/// answered. Nothing constructs the reply it then reads, and nothing asserts
/// against a machine: the guest half is served and metal-proven elsewhere,
/// and a host test that asserted about a PowerBook would be asserting about
/// a fixture.
///
/// The four properties, in the order they matter:
///
/// 1. **`dispatched` comes off the machine or the call is refused.** A guest
///    that answers `ok` with no `Dispatch` row has said something this
///    surface has no vocabulary for. The receipt is not filled in from the
///    request — that is the one failure the whole projection seam exists to
///    make visible, and it is the mutation this file is built to catch.
/// 2. **An act does not take the transfer lane.** A scene, a capture and a
///    stream all hold one; an act must reach the wire while one is held, or
///    a click in a live mirror would be refused by the stream that is
///    drawing it.
/// 3. **Identity is the guard.** No spelling of "the frontmost" survives
///    the codec, and a reference that is not one is refused rather than
///    resolved.
/// 4. **A refusal is the guest's own sentence.** `act-not-taken` and
///    `act-timeout` are the machine's words, and reading them to invent a
///    typed code would be this side deciding what happened where it cannot
///    see.
@MainActor
final class AgentIntegrationActLaneTests: XCTestCase {
    private final class Box<Value> {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    private static let session = "5b6d9a44-0000-4000-8000-000000000001"
    private static let window =
        "now-window-11111111-2222-4333-8444-555555555555"
    private static let element =
        "now-element-11111111-2222-4333-8444-555555555555"

    private func adapter(
        _ listener: GuestListener,
        audit: @escaping (HostLog.LogLevel, String) -> Void = { _, _ in },
        timeout: TimeInterval = 5
    ) -> AgentIntegrationActControl {
        AgentIntegrationActControl(
            listener: listener,
            currentSessionID: { UUID(uuidString: Self.session) },
            commandTimeout: timeout,
            clock: { Date(timeIntervalSince1970: 1_800_000_000) },
            audit: audit)
    }

    /// Answers one act verb the way the PowerPC guest answers it, recording
    /// the arguments it was handed. `reply` nil means the guest never
    /// answers, which is the case the timeout exists for.
    private func installResponder(
        on guest: FakeGuest,
        verb: String,
        seen: Box<[String: CommandArg]?> = Box(nil),
        count: Box<Int> = Box(0),
        reply: ((Int) -> CommandResult)?
    ) {
        guest.onMessage = { message in
            switch message {
            case .commandRequest(let request) where request.name == verb:
                count.value += 1
                seen.value = request.args
                guard let reply else { return }
                try? guest.send(.commandResult(reply(request.id)))
            default:
                break
            }
        }
    }

    /// The rows a real `winact` answers with, as `act_cmds.c` writes them.
    private static func winactRows(id: Int) -> CommandResult {
        .init(id: id, ok: true, output: ["winact": [
            ["Window", window],
            ["Action", "move"],
            ["Dispatch", "dispatched"],
            ["Correlation", "A5A50001-00000007"],
            ["Settlement", "dispatched-but-unconfirmed"],
            ["Mechanism",
             "the window manager, in the application's own context"],
            ["Re-read", "40, 60 to 440, 360"],
        ]], error: nil)
    }

    func testElementsNegotiatesCompactRowsAndPreservesAgentObjects() async throws {
        let (listener, guest) = try await connectedListener()
        defer { guest.connection.cancel(); listener.stop() }
        let seen = Box<[String: CommandArg]?>(nil)
        let row = #"["now-element-11111111-2222-4333-8444-555555555555","A\"B",2,true,false,-4,15,89,101,-1,-9,20]"#
        let tree = try JSONDecoder().decode(JSONValue.self, from: Data("""
            {"scope":"front","count":1,"live":2,"truncated":false,"processes":[
              {"name":"Demo","signature":"Demo","serialHi":0,"serialLo":5,
               "front":true,"bind":"ok","stampTicks":99,"windows":[
                {"ref":"\(Self.window)","title":"Demo","occurrence":0,"z":1,
                 "visible":true,"kind":8,"bounds":{"left":-8,"top":10,"right":100,"bottom":120},
                 "controls":[\(row)]}]}]}
            """.utf8))
        installResponder(on: guest, verb: "elements", seen: seen) { id in
            .init(id: id, ok: true, output: nil, outputObjects: ["elements": tree], error: nil)
        }
        let result = await adapter(listener).observeElements(process: nil)
        XCTAssertEqual(seen.value?["controlFormat"], .text("tuple-v1"))
        guard case .completed(let observation) = result else {
            return XCTFail("Compact control was unreadable: \(result)")
        }
        let button = try XCTUnwrap(observation.processes.first?.windows.first?.controls.first)
        XCTAssertEqual(button, .init(ref: Self.element, title: "A\"B", occurrence: 2,
                                     visible: true, enabled: false,
                                     bounds: .init(left: -4, top: 15, right: 89, bottom: 101),
                                     value: -1, min: -9, max: 20))
        let legacy = try JSONEncoder().encode(button)
        XCTAssertTrue(try JSONSerialization.jsonObject(with: legacy) is [String: Any])
        XCTAssertEqual(try JSONDecoder().decode(AgentIntegrationElementTreeControl.self,
                                                from: legacy), button)
        for invalid in [row.dropLast() + ",0]", row.replacingOccurrences(of: ",20]", with: "]"),
                        row.replacingOccurrences(of: "true", with: "1")] {
            XCTAssertThrowsError(try JSONDecoder().decode(
                AgentIntegrationElementTreeControl.self, from: Data(invalid.utf8)))
        }
    }

    // MARK: - 1. Dispatched comes off the machine

    /// A completed window act carries the machine's dispatch and the target
    /// this call named, and **nothing that would read as "it worked"**.
    ///
    /// The last assertion is the load-bearing one and mirrors the reveal
    /// lane's: an edit that appended a rectangle, a `performed`, or a
    /// `moved` to this receipt fails here. Where the window ended up is a
    /// question for an observation; the guest's own `Re-read` row is real
    /// evidence and is deliberately NOT merged into this claim.
    func testACompletedWindowActClaimsOnlyThatTheEventWasDispatched()
        async throws {
        let (listener, guest) = try await connectedListener()
        defer { guest.connection.cancel(); listener.stop() }
        let seen = Box<[String: CommandArg]?>(nil)
        installResponder(on: guest, verb: "winact", seen: seen) {
            Self.winactRows(id: $0)
        }

        let result = await adapter(listener).windowAct(.init(
            window: Self.window, action: .move, left: 40, top: 60))

        guard case .completed(let receipt) = result else {
            return XCTFail("an answered act is a completed act: \(result)")
        }
        XCTAssertEqual(seen.value?["window"], .text(Self.window))
        XCTAssertEqual(seen.value?["action"], .text("move"))
        /* NUMBERS, and this is the assertion that was missing when every
           numeric argument this host sent crossed as a quoted string and
           the guest's strtol read it as zero. `.text("40")` would compile,
           pass a round trip against a fake guest, and move the window to
           the origin on a real one. */
        XCTAssertEqual(seen.value?["left"], .number(40))
        XCTAssertEqual(seen.value?["top"], .number(60))
        XCTAssertNil(seen.value?["width"],
                     "a move carries no extent, and the host must not "
                         + "invent one to fill the argument out")
        XCTAssertEqual(receipt.window, Self.window)
        XCTAssertEqual(receipt.action, .move)
        XCTAssertEqual(receipt.dispatch, .dispatched)
        XCTAssertEqual(receipt.correlation, "A5A50001-00000007")
        XCTAssertEqual(receipt.settlement, "dispatched-but-unconfirmed")

        let text = String(
            decoding: try JSONEncoder().encode(result), as: UTF8.self)
        for claimed in ["performed", "succeeded", "applied", "moved",
                        "changed", "40, 60 to 440, 360"] {
            XCTAssertFalse(
                text.contains(claimed),
                "The receipt claims \"\(claimed)\". The event was handed to "
                    + "the application and nothing on this side saw what it "
                    + "did with it; dispatched is the only honest word, and "
                    + "the guest's re-read is a SEPARATE claim.")
        }
    }

    /// **The mutation gate.** A guest that answers `ok` and no `Dispatch`
    /// row must not produce a receipt.
    ///
    /// This is the test that fails when somebody makes the lane construct
    /// `.dispatched` from the request instead of reading it off the reply —
    /// which is the cheapest possible way to make an act "succeed" without
    /// anything having happened on a Macintosh. It is written against the
    /// row's absence rather than its value because a one-case enum has no
    /// wrong value to send.
    func testAnOkWithNoDispatchRowIsRefusedRatherThanCompleted()
        async throws {
        let (listener, guest) = try await connectedListener()
        defer { guest.connection.cancel(); listener.stop() }
        installResponder(on: guest, verb: "winact") { id in
            .init(id: id, ok: true, output: ["winact": [
                ["Window", Self.window],
                ["Action", "close"],
                /* Everything a real reply carries EXCEPT the one row that
                   is a claim about the event. */
                ["Mechanism", "the application's own FindWindow"],
                ["Re-read", "the window is gone"],
            ]], error: nil)
        }

        let result = await adapter(listener).windowAct(.init(
            window: Self.window, action: .close))

        guard case .refused(let failure) = result else {
            return XCTFail(
                "A guest that never said the event was dispatched has not "
                    + "told this host that anything happened, and a receipt "
                    + "built from the request would be the host answering "
                    + "for the machine: \(result)")
        }
        XCTAssertEqual(failure.code, "now-window-act-outcome-unknown")
    }

    func testControlDispatchRecognizesGuestVerdictsWithoutInventingEffect() async throws {
        let (listener, guest) = try await connectedListener()
        defer { guest.connection.cancel(); listener.stop() }
        let control = adapter(listener)
        for (verdict, settlement) in [
            ("dispatched-but-unconfirmed", "dispatched-but-unconfirmed"),
            ("confirmed - the control moved", "confirmed"),
            ("dispatched", "unknown"),
            ("unexpected", "confirmed")
        ] {
            installResponder(on: guest, verb: "ctlact") { id in
                .init(id: id, ok: true, output: ["ctlact": [
                    ["Dispatch", verdict], ["Settlement", settlement]
                ]], error: nil)
            }
            let result = await control.controlAct(.init(element: Self.element, part: 10))
            if verdict == "unexpected" {
                guard case .refused = result else { return XCTFail("Unknown verdict accepted") }
            } else if case .completed(let receipt) = result {
                XCTAssertEqual(receipt.dispatch, .dispatched)
                XCTAssertEqual(receipt.settlement, settlement)
            } else {
                XCTFail("Rejected guest verdict \(verdict)")
            }
        }
    }

    /// The same gate on the other three dispatching acts, so a fix applied
    /// to one of them cannot leave the others reporting from their own
    /// arguments.
    func testEveryDispatchingActNeedsTheMachinesDispatchRow() async throws {
        let (listener, guest) = try await connectedListener()
        defer { guest.connection.cancel(); listener.stop() }
        let control = adapter(listener)

        installResponder(on: guest, verb: "ctlact") { id in
            .init(id: id, ok: true,
                  output: ["ctlact": [["Element", Self.element],
                                      ["Part", "10"]]], error: nil)
        }
        guard case .refused = await control.controlAct(
            .init(element: Self.element, part: 10)) else {
            return XCTFail("ctlact completed with no dispatch row")
        }

        installResponder(on: guest, verb: "menuact") { id in
            .init(id: id, ok: true,
                  output: ["menuact": [["Menu", "129"], ["Item", "3"]]],
                  error: nil)
        }
        guard case .refused = await control.menuAct(
            .init(menu: 129, item: 3, titleLeft: 44)) else {
            return XCTFail("menuact completed with no dispatch row")
        }

        installResponder(on: guest, verb: "textset") { id in
            .init(id: id, ok: true,
                  output: ["textset": [["Element", Self.element],
                                       ["Text", "hello"],
                                       ["Length", "5"],
                                       ["Returned", "5"],
                                       ["Truncated", "no"]]], error: nil)
        }
        guard case .refused = await control.setElementText(
            element: Self.element, text: "hello") else {
            return XCTFail("textset completed with no dispatch row")
        }
    }

    /// A reply carrying ANOTHER verb's group is not this call's answer.
    ///
    /// The lane reads the rows out of the group named for the verb it sent.
    /// A reader that took "whichever single group came back" would let one
    /// act's receipt be composed out of a different question's answer, which
    /// is the same class of mistake as trusting a stale reference.
    func testRowsUnderAnotherVerbsNameAreNotThisActsAnswer() async throws {
        let (listener, guest) = try await connectedListener()
        defer { guest.connection.cancel(); listener.stop() }
        installResponder(on: guest, verb: "menuact") { id in
            .init(id: id, ok: true,
                  output: ["ctlact": [["Dispatch", "dispatched"]]],
                  error: nil)
        }

        let result = await adapter(listener).menuAct(
            .init(menu: 129, item: 1, titleLeft: 44))

        guard case .refused = result else {
            return XCTFail("a ctlact group is not a menuact's answer: "
                               + "\(result)")
        }
    }

    /// **The guest's Identity row crosses, and its absence stays absent.**
    ///
    /// `menuact`'s safety check is a coordinate, and since 2026-08-07 the
    /// guest says whether it checked that coordinate against the target
    /// application's own menu bar or only trusted it. Those are two
    /// different claims about the same completed act, and a receipt that
    /// flattened them would let a trusted press read as a verified one —
    /// which is the 18/20 hijack presented as a pass.
    ///
    /// The second half is the one with no symptom: a guest too old to
    /// answer the row must come back nil, never "checked". This side
    /// cannot see a menu bar and has nothing to decide it from.
    func testTheMenuActIdentityIsTheGuestsWordAndNotThisSidesGuess()
        async throws {
        let (listener, guest) = try await connectedListener()
        defer { guest.connection.cancel(); listener.stop() }
        installResponder(on: guest, verb: "menuact") { id in
            .init(id: id, ok: true,
                  output: ["menuact": [["Dispatch", "dispatched"],
                                       ["Identity",
                                        "unchecked: this menu bar could "
                                            + "not be read"]]],
                  error: nil)
        }

        let result = await adapter(listener).menuAct(
            .init(menu: 129, item: 1, titleLeft: 44))

        guard case .completed(let receipt) = result else {
            return XCTFail("expected a receipt: \(result)")
        }
        XCTAssertEqual(receipt.identity,
                       "unchecked: this menu bar could not be read")
    }

    func testAGuestThatAnswersNoIdentityRowIsNotReadAsChecked()
        async throws {
        let (listener, guest) = try await connectedListener()
        defer { guest.connection.cancel(); listener.stop() }
        installResponder(on: guest, verb: "menuact") { id in
            .init(id: id, ok: true,
                  output: ["menuact": [["Dispatch", "dispatched"]]],
                  error: nil)
        }

        let result = await adapter(listener).menuAct(
            .init(menu: 129, item: 1, titleLeft: 44))

        guard case .completed(let receipt) = result else {
            return XCTFail("expected a receipt: \(result)")
        }
        XCTAssertNil(receipt.identity,
                     "a guest that said nothing about the check must not "
                         + "read as having made one")
    }

    // MARK: - 2. An act is not on the transfer lane

    /// **An act reaches the wire while the transfer lane is held.**
    ///
    /// The concrete failure this guards: a person watching a live mirror
    /// clicks a button in it. The stream holds the transfer lane for its
    /// whole life, so an act that consulted `transferLaneHolder` would be
    /// refused for exactly as long as the scene it is acting on is being
    /// drawn — the two would deadlock by design.
    ///
    /// A scene request is used to hold the lane because it is the cheapest
    /// holder to arrange, and `requestScene` refusing while it is held is
    /// what proves the lane is genuinely occupied.
    func testAnActIsNotRefusedByTheTransferLane() async throws {
        let (listener, guest) = try await connectedListener()
        defer { guest.connection.cancel(); listener.stop() }
        let seen = Box<[String: CommandArg]?>(nil)
        installResponder(on: guest, verb: "winact", seen: seen) {
            Self.winactRows(id: $0)
        }

        /* Hold the lane: a scene request the fake guest never answers. */
        listener.requestScene { _ in }
        XCTAssertTrue(listener.isScenePending)
        let blocked = Box<Bool>(false)
        listener.requestScene { result in
            if case .failure = result { blocked.value = true }
        }
        XCTAssertTrue(
            blocked.value,
            "the precondition of this test is that the transfer lane IS "
                + "held; if a second scene is not refused, the test below "
                + "proves nothing")

        let result = await adapter(listener).windowAct(.init(
            window: Self.window, action: .move, left: 40, top: 60))

        guard case .completed = result else {
            return XCTFail(
                "An act must reach the wire while a bulk transfer holds the "
                    + "lane. A click in a rendered scene that waited for the "
                    + "stream drawing that scene would never run: \(result)")
        }
        XCTAssertNotNil(seen.value, "the act never reached the guest")
    }

    // MARK: - 3. Identity is the guard

    /// No spelling of a target-free act survives the local codec, and
    /// neither does a reference that is merely a string.
    ///
    /// The list is deliberately long. Upstream measured the alternative at
    /// 18/20 hijacked, so what is being asserted is not "the parser is
    /// strict" but "there is no way to say it at all" — and the way that
    /// property breaks is somebody adding one convenient spelling.
    func testNoSpellingOfAFrontmostTargetReachesTheWire() throws {
        for spelling in ["frontmost", "front", "active", "current", "top",
                         "topmost", "focused", "foreground", "*", "",
                         "any", "0", "now-window-frontmost"] {
            XCTAssertThrowsError(
                try encodeThenDecode(.windowAct(.init(
                    window: spelling, action: .zoom))),
                "\"\(spelling)\" reached the wire as a window target. An "
                    + "act that cannot name what it acts on rides whatever "
                    + "the person at the machine does next.")
            XCTAssertThrowsError(
                try encodeThenDecode(.textGet(element: spelling)),
                "\"\(spelling)\" reached the wire as an element target.")
        }
    }

    /// The per-action geometry rule survives the socket. A `Codable` decode
    /// is happy to produce a close carrying a width; the codec is not, and
    /// the socket is the trust boundary — any process of this uid can write
    /// it without going near a projection row.
    func testTheCodecRefusesGeometryTheActionDoesNotTake() throws {
        XCTAssertThrowsError(try encodeThenDecode(.windowAct(.init(
            window: Self.window, action: .close, width: 400))))
        XCTAssertThrowsError(try encodeThenDecode(.windowAct(.init(
            window: Self.window, action: .zoom, left: 10, top: 10))))
        XCTAssertThrowsError(try encodeThenDecode(.windowAct(.init(
            window: Self.window, action: .move, left: 10))),
            "half a move names half a destination")
        XCTAssertThrowsError(try encodeThenDecode(.windowAct(.init(
            window: Self.window, action: .resize, width: 0, height: 10))),
            "a zero edge is not a window any machine could draw")
        XCTAssertThrowsError(try encodeThenDecode(.controlAct(
            .init(element: Self.element, part: 0))),
            "0 is not a ControlPartCode")
        XCTAssertThrowsError(try encodeThenDecode(.menuAct(
            .init(menu: 129, item: 0, titleLeft: 44))),
            "menu items are counted from 1, so 0 names nothing")
        XCTAssertThrowsError(try encodeThenDecode(.textSet(
            element: Self.element,
            text: String(repeating: "x",
                         count: AgentIntegrationActPolicy
                             .maximumTextScalars + 1))),
            "a text over the cap is refused, never truncated into a silent "
                + "half-write")
    }

    /// The five legal shapes cross the socket unchanged — including an
    /// EMPTY replacement, which is a real act: emptying a field is
    /// something a person does, and an absent text is not the same request.
    func testTheFiveLegalShapesSurviveTheSocket() throws {
        let window = try encodeThenDecode(.windowAct(.init(
            window: Self.window, action: .resize, width: 400, height: 300)))
        XCTAssertEqual(window.operation, .windowAct)
        XCTAssertEqual(window.windowActRequest?.width, 400)

        let control = try encodeThenDecode(.controlAct(
            .init(element: Self.element, part: 129)))
        XCTAssertEqual(control.controlActRequest?.part, 129)

        let menu = try encodeThenDecode(.menuAct(
            .init(menu: 129, item: 4, titleLeft: 44,
                  process: .init(high: 0, low: 8_421_376))))
        XCTAssertEqual(menu.menuActRequest?.titleLeft, 44)
        XCTAssertEqual(menu.menuActRequest?.process?.low, 8_421_376)

        XCTAssertEqual(
            try encodeThenDecode(.textGet(element: Self.element))
                .actElement, Self.element)
        XCTAssertEqual(
            try encodeThenDecode(.textSet(element: Self.element, text: ""))
                .actText, "",
            "an empty replacement is a legal act — emptying a field is "
                + "something a person does — and must not be read as an "
                + "absent one")
    }

    // MARK: - 4. A refusal is the guest's own sentence

    /// `act-not-taken` is what a guest says when it armed and the
    /// application never called the trap it was waiting on. The words cross;
    /// nothing here reads them to invent a typed code, because this side
    /// cannot see what happened.
    func testAGuestRefusalCrossesInTheGuestsOwnWords() async throws {
        let (listener, guest) = try await connectedListener()
        defer { guest.connection.cancel(); listener.stop() }
        installResponder(on: guest, verb: "ctlact") { id in
            .init(id: id, ok: false, output: nil,
                  error: .init(
                    code: "act-not-taken",
                    message: "armed, and the application never called "
                        + "TrackControl",
                    correlation: "A5A50001-00000008",
                    settlement: "timed-out"))
        }

        let result = await adapter(listener).controlAct(
            .init(element: Self.element, part: 10))

        guard case .refused(let failure) = result else {
            return XCTFail("a guest that said no is a refusal: \(result)")
        }
        XCTAssertEqual(failure.code, "now-control-act-refused")
        XCTAssertEqual(failure.correlation, "A5A50001-00000008")
        XCTAssertEqual(failure.settlement, "timed-out")
        XCTAssertTrue(failure.message.contains("never called TrackControl"),
                      "the guest's own sentence is the distinction; a host "
                          + "that replaced it would delete the answer")
        XCTAssertEqual(
            failure.reach, .unknown,
            "this refusal came from AFTER the act plane registered a "
                + "correlation: it armed and was not taken, and whether "
                + "anything landed is not something this side can say")
    }

    /// **A refusal raised before the guest registered an act cannot have
    /// done anything, and says so in a field rather than in prose.**
    ///
    /// The guest draws the line structurally: `reply_error` answers a
    /// malformed request or a reference that would not resolve and carries
    /// no correlation, while `reply_registered_error` answers everything
    /// after `now_act_submit` and carries the one submit registered. So an
    /// error with no correlation is the machine saying nothing was armed.
    ///
    /// It matters because the caller on the other side of this is the
    /// Mirror's mutation FIFO, which keeps the lane open waiting for
    /// evidence of an effect that a `notSent` refusal can never produce —
    /// measured at fifteen seconds of hold and eight seconds of queue wait
    /// behind it on 2026-08-05.
    func testARefusalBeforeTheActPlaneSaysNothingWasSent() async throws {
        let (listener, guest) = try await connectedListener()
        defer { guest.connection.cancel(); listener.stop() }
        installResponder(on: guest, verb: "winact") { id in
            .init(id: id, ok: false, output: nil,
                  error: .init(
                    code: "element-not-found",
                    message: "nothing in this process answers to that name "
                        + "any more",
                    correlation: nil, settlement: nil))
        }

        let result = await adapter(listener).windowAct(
            .init(window: Self.window, action: .close))

        guard case .refused(let failure) = result else {
            return XCTFail("a guest that said no is a refusal: \(result)")
        }
        XCTAssertEqual(failure.reach, .notSent)
        XCTAssertNil(failure.correlation,
                     "the absence of a correlation IS the evidence; a test "
                         + "that let one through would be asserting about "
                         + "the wrong reply")
    }

    /// The classification is the guest's structure, not a list of codes
    /// this side maintains — a code added to the guest tomorrow lands on
    /// the right side of it without anyone remembering this file.
    func testReachIsReadFromTheCorrelationRatherThanTheCode() {
        XCTAssertEqual(
            AgentIntegrationActControl.reach(ofGuestRefusal: .init(
                code: "a-code-this-host-has-never-heard-of",
                message: "", correlation: nil, settlement: nil)),
            .notSent)
        XCTAssertEqual(
            AgentIntegrationActControl.reach(ofGuestRefusal: .init(
                code: "a-code-this-host-has-never-heard-of",
                message: "", correlation: "A5A50001-00000008",
                settlement: "refused")),
            .unknown)
    }

    /// **"Nobody to ask" is two different facts, and only one of them
    /// leaves a caller waiting.**
    ///
    /// No guest at all means the act never left this host. A guest that
    /// went away DURING the act means it did leave and this side can no
    /// longer see what became of it. Both arrive as `unavailable`, and
    /// before they carried a reach the second one's honesty made the first
    /// one hold the Mirror's lane for a machine that was never asked.
    func testNoGuestAtAllAndAGuestThatLeftMidActAreDifferentReaches()
        async throws {
        let (listener, guest) = try await connectedListener()
        defer { guest.connection.cancel(); listener.stop() }

        let never = AgentIntegrationActControl(
            listener: listener, currentSessionID: { nil })
        guard case .unavailable(let nobody) = await never.windowAct(
            .init(window: Self.window, action: .close)) else {
            return XCTFail("no session is unavailable, not a refusal")
        }
        XCTAssertEqual(nobody.reach, .notSent)

        /* The session changes between the request and the reply, which is
           what a guest disconnecting mid-act looks like from here. */
        installResponder(on: guest, verb: "winact") { id in
            .init(id: id, ok: true,
                  output: ["winact": [["Dispatch", "dispatched"]]],
                  error: nil)
        }
        var reads = 0
        let changing = AgentIntegrationActControl(
            listener: listener,
            currentSessionID: {
                reads += 1
                return UUID(uuidString: reads == 1
                    ? Self.session
                    : "5b6d9a44-0000-4000-8000-000000000002")
            })
        guard case .unavailable(let vanished) = await changing.windowAct(
            .init(window: Self.window, action: .close)) else {
            return XCTFail("a guest that changed mid-act is unavailable")
        }
        XCTAssertEqual(vanished.reach, .unknown,
                       "this act reached a Macintosh; writing it off as "
                           + "never-sent would lose a real effect")
    }

    /// An act this side refused for its shape never reached a socket, so
    /// the caller may stop waiting immediately.
    func testAnActRefusedForItsShapeWasNotSent() async throws {
        let (listener, guest) = try await connectedListener()
        defer { guest.connection.cancel(); listener.stop() }

        let result = await adapter(listener).windowAct(
            .init(window: "the frontmost", action: .close))

        guard case .refused(let failure) = result else {
            return XCTFail("a malformed act is refused: \(result)")
        }
        XCTAssertEqual(failure.reach, .notSent)
    }

    /// Silence is bounded, and the bound is this side's. The guest's own act
    /// deadline is ~5 s and a submit can spend it twice, so a machine that
    /// is working normally can be quiet for ten seconds — and one that has
    /// gone must not hold a caller forever.
    func testSilenceBecomesABoundedRefusalRatherThanAHang() async throws {
        let (listener, guest) = try await connectedListener()
        defer { guest.connection.cancel(); listener.stop() }
        installResponder(on: guest, verb: "textget", reply: nil)

        let result = await adapter(listener, timeout: 0.2)
            .getElementText(element: Self.element)

        guard case .refused(let failure) = result else {
            return XCTFail("silence is a bounded refusal: \(result)")
        }
        XCTAssertEqual(failure.code, "now-text-get-outcome-unknown")
        XCTAssertEqual(
            failure.reach, .unknown,
            "a guest that never answered may still have acted; only a "
                + "refusal this side can attribute is `notSent`")
    }

    // MARK: - The reading

    /// `textget` is the one act that changes nothing, so it has no
    /// `Dispatch` row to find and must not be made to want one. What it
    /// carries is a READING, and `truncated` is a fact about that reading.
    func testATextReadingCarriesTheGuestsTruncationFlag() async throws {
        let (listener, guest) = try await connectedListener()
        defer { guest.connection.cancel(); listener.stop() }
        installResponder(on: guest, verb: "textget") { id in
            .init(id: id, ok: true, output: ["textget": [
                ["Element", Self.element],
                ["Text", "Untitled"],
                ["Length", "4096"],
                ["Returned", "8"],
                ["Truncated", "yes"],
            ]], error: nil)
        }

        let result = await adapter(listener)
            .getElementText(element: Self.element)

        guard case .completed(let reading) = result else {
            return XCTFail("an answered read is a completed read: \(result)")
        }
        XCTAssertEqual(reading.text, "Untitled")
        XCTAssertTrue(
            reading.truncated,
            "a caller that cannot tell a short field from a clipped one has "
                + "been told nothing useful")
    }

    /// An act that reached a machine leaves a line the person at that
    /// machine can read, and the line says DISPATCHED rather than done.
    func testADispatchedActIsAudited() async throws {
        let (listener, guest) = try await connectedListener()
        defer { guest.connection.cancel(); listener.stop() }
        installResponder(on: guest, verb: "winact") { Self.winactRows(id: $0) }
        let lines = Box<[String]>([])

        _ = await adapter(listener, audit: { _, line in
            lines.value.append(line)
        }).windowAct(.init(window: Self.window, action: .move,
                           left: 40, top: 60))

        let line = try XCTUnwrap(lines.value.first)
        XCTAssertTrue(line.contains("winact move"))
        XCTAssertTrue(line.contains("dispatched"))
        for claimed in ["moved", "succeeded", "done"] {
            XCTAssertFalse(line.contains(claimed),
                           "the log line claims \"\(claimed)\"")
        }
    }

    // MARK: -

    private func encodeThenDecode(_ request: AgentIntegrationLocalRequest)
        throws -> AgentIntegrationLocalRequest {
        try AgentIntegrationLocalCodec.decodeRequest(
            AgentIntegrationLocalCodec.encode(request))
    }
}
