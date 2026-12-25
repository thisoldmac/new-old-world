import XCTest
@testable import Host
import NOWAgentIntegration

final class ContractMessageTests: XCTestCase {
    func testTypedChatStatusAndDurableQueueFamilyRoundTrip() throws {
        let status = ChatStatus(
            id: 41, text: "Reading prefs.c", call: "call-7",
            phase: .running, verb: "Reading prefs.c", outcome: nil)
        let replace = ChatQueue(
            id: 42, op: .replace, prompt: "Then run the tests", ref: "m3",
            mode: "build", project: "p2",
            skills: ["/classic-mac-carbon-ui"])
        let run = ChatQueue(id: 44, op: .run)
        let listed = ChatQueued(
            id: 43,
            pending: ChatQueuedItem(
                prompt: "Then run the tests", mode: "build",
                model: "Fake Model", project: "Workbench"))

        for message in [ControlMessage.chatStatus(status),
                        .chatQueue(replace), .chatQueue(run),
                        .chatQueued(listed)] {
            XCTAssertEqual(
                try ControlMessageCodec.decode(
                    ControlMessageCodec.encode(message)), message)
        }
    }

    func testLegacyTextOnlyChatStatusStillDecodes() throws {
        let data = Data(
            #"{"type":"chat.status","id":9,"text":"Working"}"#.utf8)
        guard case .chatStatus(let status) =
                try ControlMessageCodec.decode(data) else {
            return XCTFail("not chat.status")
        }
        XCTAssertEqual(status.text, "Working")
        XCTAssertNil(status.call)
        XCTAssertNil(status.phase)
        XCTAssertNil(status.verb)
        XCTAssertNil(status.outcome)
    }

    func testWebRelayFamilyRoundTrips() throws {
        let messages: [ControlMessage] = [
            .webRequest(WebRequest(
                id: 7, method: "GET", target: "https://example.com/")),
            .webResponseBegin(WebResponseBegin(
                id: 7, status: 200, contentType: "text/html", bytes: 3)),
            .webResponseChunk(WebResponseChunk(
                id: 7, seq: 0, data: Data("abc".utf8).base64EncodedString())),
            .webResponseEnd(WebResponseEnd(
                id: 7, ok: true, code: nil, reason: nil)),
            .webCancel(WebCancel(id: 7)),
        ]
        for message in messages {
            XCTAssertEqual(try ControlMessageCodec.decode(
                ControlMessageCodec.encode(message)), message)
        }
    }
    func testMirrorFileRoutingRoundTripsOnlyOnTheExistingFileFamily()
        throws {
        let get = FileGet(
            id: 7, path: "", container: nil,
            mirrorSource: .init(kind: "finder-window", name: "Read Me",
                                path: "Macintosh HD:Work"))
        let getMessage = ControlMessage.fileGet(get)
        XCTAssertEqual(try ControlMessageCodec.decode(
            ControlMessageCodec.encode(getMessage)), getMessage)

        let offer = FileOffer(
            id: 8, name: "Notes", path: "", container: "data", bytes: 12,
            fileType: "TEXT", creator: "ttxt", modified: nil,
            createParents: false, overwrite: false,
            mirrorDrop: .init(kind: "application-process", psn: "0:42",
                              name: "SimpleText"))
        let offerMessage = ControlMessage.fileOffer(offer)
        let encoded = try ControlMessageCodec.encode(offerMessage)
        XCTAssertEqual(try ControlMessageCodec.decode(encoded), offerMessage)
        let text = String(decoding: encoded, as: UTF8.self)
        XCTAssertTrue(text.contains("\"mirrorDrop\""))
        XCTAssertFalse(text.contains("move"),
                       "the first Mirror transfer contract is copy-only")
    }

    func testUpdateFamilyRoundTripsWithoutCallingIntegrityASignature()
        throws {
        let offer = UpdateOffer(
            component: "application", version: "0.1.0",
            build: String(repeating: "b", count: 64), bytes: 42,
            sha256: String(repeating: "a", count: 64),
            channel: "development", signed: false,
            requiresRestart: false)
        XCTAssertEqual(try ControlMessageCodec.decode(
            ControlMessageCodec.encode(.updateOffer(offer))),
            .updateOffer(offer))
        let request = UpdateRequest(
            id: 9, component: "application",
            build: String(repeating: "b", count: 64),
            sha256: String(repeating: "a", count: 64))
        XCTAssertEqual(try ControlMessageCodec.decode(
            ControlMessageCodec.encode(.updateRequest(request))),
            .updateRequest(request))
        let result = UpdateResult(
            id: 9, component: "application", ok: true,
            action: "relaunch", code: nil, reason: nil)
        XCTAssertEqual(try ControlMessageCodec.decode(
            ControlMessageCodec.encode(.updateResult(result))),
            .updateResult(result))
    }

    func testHelloCarriesTheActiveResidentIdentityWhenKnown() throws {
        let hello = Hello(
            contract: Contract.revision, side: "guest", version: "0.2.0",
            build: String(repeating: "a", count: 64),
            extensionVersion: "1.2",
            extensionBuild: String(repeating: "b", count: 40),
            mirrorTransfer: true,
            name: "PowerBook", os: "9.1", chunk: 8192)
        XCTAssertEqual(try ControlMessageCodec.decode(
            ControlMessageCodec.encode(.hello(hello))), .hello(hello))
        XCTAssertTrue(hello.mirrorTransfer == true)
    }

    func testContinuityOwnershipMessagesRoundTrip() throws {
        let arm = ContinuityArm(version: ContinuityContract.version,
                                id: 9, nonceHi: 0x0123_4567,
                                nonceLo: 0x89AB_CDEF, epoch: 4,
                                requestedHz: 30, leaseTicks: 90,
                                settleSyntheticDevice: true,
                                interruptPress: true,
                                settleIdleCursor: true)
        let report = ContinuityReport(
            version: ContinuityContract.version,
            id: 9, epoch: 4, state: "armed", acceptedHz: 30,
            udpPort: 1984, reason: nil, acceptedPackets: 0,
            stalePackets: 0, malformedPackets: 0,
            appliedPositionSequence: 0, appliedButtonGeneration: 0)
        let disarm = ContinuityDisarm(version: ContinuityContract.version,
                                      id: 10, epoch: 4,
                                      reason: "mirror-closed")
        let key = ContinuityKey(
            version: ContinuityContract.version, id: 11, epoch: 4,
            generation: 7, action: .down, code: 12,
            character: 113, modifiers: 0x300)
        let keyReport = ContinuityKeyReport(
            version: ContinuityContract.version, id: 11, epoch: 4,
            generation: 7, state: .queued, reason: nil)

        for message in [ControlMessage.continuityArm(arm),
                        .continuityReport(report),
                        .continuityDisarm(disarm), .continuityKey(key),
                        .continuityKeyReport(keyReport)] {
            XCTAssertEqual(
                try ControlMessageCodec.decode(
                    ControlMessageCodec.encode(message)), message)
        }
    }

    func testRetiredContinuityOptionsHaveNoProductPlumbing() throws {
        let retired = ["pinHeldPoint", "virtualGetMouse",
                       "hideGuestCursorWhileDragging", "virtualADB"]
        let sources = [
            "now-host/Sources/Host/ContractMessages.swift",
            "now-host/Sources/Host/GuestListener.swift",
            "now-host/Sources/Host/MirrorContinuityController.swift",
            "now-host/Sources/Host/MirrorControlView.swift",
        ]
        for path in sources {
            let source = try GateSource.hostSwift(path)
            for option in retired {
                XCTAssertFalse(source.contains(option),
                               "\(path) still carries retired \(option)")
            }
        }
        let wire = try GateSource.guestC("now-guest-ppc/src/core/wire.c")
        for option in retired {
            XCTAssertFalse(wire.contains("\"\(option)\""),
                           "guest wire still parses retired \(option)")
        }
    }
    func testSceneRequestCarriesNamedPlanePolicy() throws {
        let request = SceneRequest(id: 9, chunkKb: 8, paceMs: 0,
                                   staleAfterMs: 500, semantics: false,
                                   interaction: false)
        let data = try ControlMessageCodec.encode(.sceneRequest(request))
        XCTAssertTrue(String(decoding: data, as: UTF8.self)
            .contains("\"semantics\":false"))
        XCTAssertTrue(String(decoding: data, as: UTF8.self)
            .contains("\"interaction\":false"))
        XCTAssertEqual(try ControlMessageCodec.decode(data),
                       .sceneRequest(request))
    }

    func testCommandArgumentsPreserveBooleanSelectors() throws {
        let request = CommandRequest(
            id: 3, name: "transitions",
            args: ["op": .text("start"), "front": .flag(true)])
        let data = try ControlMessageCodec.encode(.commandRequest(request))
        XCTAssertTrue(String(decoding: data, as: UTF8.self)
            .contains("\"front\":true"))
        XCTAssertEqual(try ControlMessageCodec.decode(data),
                       .commandRequest(request))
    }

    func testDevelopmentCountsAndCursorsCrossAsJSONIntegers() throws {
        let finalize = CommandRequest(
            id: 4, name: "development-stage",
            args: DevelopmentWireArguments.finalize(
                candidateID: "candidate-0123456789abcdef",
                digest: String(repeating: "a", count: 64),
                fileCount: 3))
        let finalizeData = try ControlMessageCodec.encode(
            .commandRequest(finalize))
        let finalizeText = String(decoding: finalizeData, as: UTF8.self)
        XCTAssertTrue(finalizeText.contains("\"expectedFiles\":3"))
        XCTAssertFalse(finalizeText.contains("\"expectedFiles\":\"3\""))

        let page = CommandRequest(
            id: 5, name: "development-project",
            args: DevelopmentWireArguments.projectPage(
                projectID: String(repeating: "b", count: 32), cursor: 17))
        let pageData = try ControlMessageCodec.encode(.commandRequest(page))
        let pageText = String(decoding: pageData, as: UTF8.self)
        XCTAssertTrue(pageText.contains("\"cursor\":17"))
        XCTAssertFalse(pageText.contains("\"cursor\":\"17\""))
    }

    func testMirrorInvalidationIsAnAdditiveGenerationHint() throws {
        let hint = MirrorInvalidate(
            session: "boot-42", generation: 7,
            domains: .init(structure: 4, menus: 2),
            quality: .sampled, lost: 0, source: .transitions)
        let data = try ControlMessageCodec.encode(.mirrorInvalidate(hint))
        XCTAssertEqual(try ControlMessageCodec.decode(data),
                       .mirrorInvalidate(hint))
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"type\":\"mirror.invalidate\""))
        XCTAssertFalse(text.contains("scene"),
                       "an invalidation must not become a replacement scene")
    }

    func testHelloRoundTrip() throws {
        let hello = Hello(contract: 2, side: "guest", version: "0.1.0",
                          name: "Power Mac G3", os: "9.1", chunk: 8192)
        let data = try ControlMessageCodec.encode(.hello(hello))
        XCTAssertEqual(try ControlMessageCodec.decode(data), .hello(hello))
    }

    func testDecodesGuestHelloJSONFromContractExample() throws {
        let json = """
        {"type":"hello","contract":2,"side":"guest","version":"0.1.0",\
        "name":"PowerBook 1400","os":"9.1"}
        """
        let message = try ControlMessageCodec.decode(Data(json.utf8))
        guard case .hello(let hello) = message else {
            return XCTFail("expected hello, got \(message)")
        }
        XCTAssertEqual(hello.contract, Contract.revision)
        XCTAssertEqual(hello.side, "guest")
        XCTAssertNil(hello.chunk)
        XCTAssertNil(
            hello.build,
            "A hello without a build must decode with build nil. It is an "
                + "optional field and the 68K guest sends none, so absence "
                + "has to reach the host as absence rather than as a "
                + "decode failure.")
        XCTAssertNil(hello.mirrorTransfer,
                     "an older hello must remain explicitly unsupported")
    }

    /// The whole point of the field: two builds of one version are told
    /// apart, and the version alone cannot do it.
    ///
    /// Written as a decode of the PowerPC guest's own hello shape rather
    /// than a round trip of a struct this file built, so it is the wire
    /// spelling under test.
    func testTwoBuildsOfOneVersionAreDistinguishedByBuild() throws {
        func hello(build: String) throws -> Hello {
            let json = """
            {"type":"hello","contract":2,"side":"guest","version":"0.1.0",\
            "build":"\(build)","name":"PowerBook 1400","os":"9",\
            "chunk":8192}
            """
            guard case .hello(let hello) =
                try ControlMessageCodec.decode(Data(json.utf8)) else {
                throw UnexpectedTestResult(description: "expected hello")
            }
            return hello
        }
        let stale = try hello(build: "Jul 12 2026 22:14:03")
        let current = try hello(build: "Jul 30 2026 01:02:58")

        XCTAssertEqual(stale.version, current.version,
                       "the premise: PRODUCT_VERSION is hand-edited and did "
                           + "not change between these two builds")
        XCTAssertEqual(stale.build, "Jul 12 2026 22:14:03")
        XCTAssertNotEqual(
            stale.build, current.build,
            "Two builds a fortnight apart must not report the same build "
                + "string. This is the misdiagnosis of 2026-07-30: a stale "
                + "guest on the 1400c failing every exec test looked "
                + "identical to a current one.")
    }

    /// Silence is not consent, and it is not refusal either.
    ///
    /// The three-state table only works if all three states survive the
    /// decoder as themselves. A hello with no `agent` must arrive with
    /// nil — not defaulted to a tier, and not conflated with `disabled`,
    /// which is what a machine says when it actually means no.
    func testAHelloWithNoAgentFieldArrivesAsSilenceNotAnAnswer() throws {
        let json = """
        {"type":"hello","contract":2,"side":"guest","version":"0.1.0",\
        "name":"PowerBook 1400","os":"9.1"}
        """
        guard case .hello(let hello) =
            try ControlMessageCodec.decode(Data(json.utf8)) else {
            return XCTFail("expected hello")
        }
        XCTAssertNil(
            hello.agent,
            "A guest older than the field said nothing, and nothing has to "
                + "reach the host as nothing. Anything else here is the "
                + "trap the three-state table exists to avoid.")
        XCTAssertNotEqual(
            hello.agent, .disabled,
            "Silence decoded as a refusal. A machine that refuses says so "
                + "out loud; one that never heard the question did not.")
    }

    /// Each contract token decodes to the answer it names, and a machine
    /// that refuses is told apart from every machine that does not.
    func testEachAgentTokenDecodesToTheAnswerItNames() throws {
        func agent(_ token: String) throws -> AgentIntegrationGuestAccess? {
            let json = """
            {"type":"hello","contract":2,"side":"guest","version":"0.1.0",\
            "agent":"\(token)","name":"PowerBook 1400","os":"9"}
            """
            guard case .hello(let hello) =
                try ControlMessageCodec.decode(Data(json.utf8)) else {
                throw UnexpectedTestResult(description: "expected hello")
            }
            return hello.agent
        }
        XCTAssertEqual(try agent("disabled"), .disabled)
        XCTAssertEqual(try agent("read-only"), .readOnly)
        XCTAssertEqual(try agent("full"), .fullAccess)
        XCTAssertNotEqual(
            try agent("read-only"), try agent("full"),
            "The tiers are ordered, not a boolean; collapsing them is how a "
                + "machine that consented to being read ends up driven.")
    }

    /// A tier this build has never heard of decodes, and stays not-consent.
    ///
    /// Both halves matter and they pull opposite ways. Throwing would take
    /// the connection down over a field a newer machine is entitled to
    /// send; mapping it onto a known tier would let a machine be driven to
    /// a ceiling this build cannot even name.
    func testATierThisBuildDoesNotKnowDecodesAndIsNotConsent() throws {
        let json = """
        {"type":"hello","contract":2,"side":"guest","version":"0.1.0",\
        "agent":"below-the-line","name":"PowerBook 1400","os":"9"}
        """
        guard case .hello(let hello) =
            try ControlMessageCodec.decode(Data(json.utf8)) else {
            return XCTFail("a hello naming an unknown tier must still decode")
        }
        XCTAssertEqual(hello.agent, .unrecognized("below-the-line"),
                       "kept verbatim, so a log can say what was said")
        XCTAssertNotEqual(hello.agent, .fullAccess)
        XCTAssertNotEqual(hello.agent, .readOnly)
    }

    func testCaptureOfferAnswersRoundTrip() throws {
        let offer = CaptureOffer(
            id: 7, width: 800, height: 600, depth: 8, rowBytes: 800,
            bytes: 99000, paletteBytes: 768, encoding: "packbits",
            captureMs: 130, encodeMs: 22)
        XCTAssertEqual(
            try ControlMessageCodec.decode(
                ControlMessageCodec.encode(.captureOffer(offer))),
            .captureOffer(offer))
        XCTAssertEqual(
            try ControlMessageCodec.decode(
                ControlMessageCodec.encode(
                    .captureAccept(CaptureAccept(id: 7)))),
            .captureAccept(CaptureAccept(id: 7)))
        let refuse = CaptureRefuse(id: 7,
                                   reason: "busy: a transfer is in flight")
        XCTAssertEqual(
            try ControlMessageCodec.decode(
                ControlMessageCodec.encode(.captureRefuse(refuse))),
            .captureRefuse(refuse))
    }

    func testDecodesGuestOfferJSONWithoutOptionals() throws {
        // The guest's snprintf always emits every field, but the contract
        // only requires the geometry - hold the decoder to the contract.
        let json = "{\"type\":\"capture.offer\",\"id\":3,"
            + "\"width\":640,\"height\":480,\"depth\":1,"
            + "\"rowBytes\":80,\"bytes\":38400}"
        guard case .captureOffer(let offer) =
            try ControlMessageCodec.decode(Data(json.utf8)) else {
            return XCTFail("expected capture.offer")
        }
        XCTAssertEqual(offer.id, 3)
        XCTAssertNil(offer.encoding)
    }

    func testStreamRequestRoundTrip() throws {
        let request = StreamRequest(depth: 8)
        XCTAssertEqual(
            try ControlMessageCodec.decode(
                ControlMessageCodec.encode(.streamRequest(request))),
            .streamRequest(request))
    }

    func testStreamStartCarriesTheInitiatorsKnobs() throws {
        let start = StreamStart(id: 3, depth: 8, minIntervalMs: nil,
                                chunkKb: 32, paceMs: 0, pack: true,
                                predictive: true, interlace: true)
        XCTAssertEqual(
            try ControlMessageCodec.decode(
                ControlMessageCodec.encode(.streamStart(start))),
            .streamStart(start))
        // A bare start (no tuning) stays legal - the guest falls back to
        // its own panel.
        let json = #"{"type":"stream.start","id":4,"depth":1}"#
        guard case .streamStart(let bare) =
            try ControlMessageCodec.decode(Data(json.utf8)) else {
            return XCTFail("expected stream.start")
        }
        XCTAssertNil(bare.pack)
    }

    func testStreamBracketRoundTrip() throws {
        let start = StreamStart(id: 11, depth: 8, minIntervalMs: 500)
        XCTAssertEqual(
            try ControlMessageCodec.decode(
                ControlMessageCodec.encode(.streamStart(start))),
            .streamStart(start))
        XCTAssertEqual(
            try ControlMessageCodec.decode(
                ControlMessageCodec.encode(.streamStop(StreamStop(id: 11)))),
            .streamStop(StreamStop(id: 11)))
        let stopped = StreamStopped(id: 11, reason: "capture failed")
        XCTAssertEqual(
            try ControlMessageCodec.decode(
                ControlMessageCodec.encode(.streamStopped(stopped))),
            .streamStopped(stopped))
    }

    func testPingPongCarryId() throws {
        let ping = try ControlMessageCodec.encode(.ping(id: 42))
        XCTAssertEqual(try ControlMessageCodec.decode(ping), .ping(id: 42))
        let pong = try ControlMessageCodec.encode(.pong(id: 42))
        XCTAssertEqual(try ControlMessageCodec.decode(pong), .pong(id: 42))
    }

    func testRefuseAndErrorRoundTrip() throws {
        let refuse = Refuse(contract: 2, reason: "contract revision 3 != 2")
        let error = ErrorMessage(id: 3, code: "capture-no-memory",
                                 message: "Not enough memory for 32-bit")
        XCTAssertEqual(
            try ControlMessageCodec.decode(
                ControlMessageCodec.encode(.refuse(refuse))),
            .refuse(refuse))
        XCTAssertEqual(
            try ControlMessageCodec.decode(
                ControlMessageCodec.encode(.error(error))),
            .error(error))
    }

    func testCaptureFlowMessagesRoundTrip() throws {
        let request = CaptureRequest(id: 1, depth: 8)
        let begin = CaptureBegin(id: 1, transfer: 5, width: 640, height: 480,
                                 depth: 8, rowBytes: 640, bytes: 307200)
        let end = CaptureEnd(id: 1, transfer: 5, ok: true)
        for message: ControlMessage in [.captureRequest(request),
                                        .captureBegin(begin),
                                        .captureEnd(end)] {
            XCTAssertEqual(
                try ControlMessageCodec.decode(
                    ControlMessageCodec.encode(message)),
                message)
        }
    }

    func testByeRoundTripAndWireCodes() throws {
        let bye = Bye(code: .shuttingDown, reason: "host quitting")
        let data = try ControlMessageCodec.encode(.bye(bye))
        XCTAssertTrue(String(data: data, encoding: .utf8)!
            .contains("\"shutting-down\""))
        XCTAssertEqual(try ControlMessageCodec.decode(data), .bye(bye))
        let bare = Data("{\"type\":\"bye\",\"code\":\"normal\"}".utf8)
        XCTAssertEqual(try ControlMessageCodec.decode(bare),
                       .bye(Bye(code: .normal, reason: nil)))
    }

    func testProcessFamilyRoundTrip() throws {
        let request = ProcessList(id: 12, cursor: 17)
        let listing = ProcessListing(
            id: 12,
            processes: [
                ProcessEntry(name: "NOW", kind: "application", code: "APPL",
                             creator: "NwWs", sizeKB: 3072, front: true),
                ProcessEntry(name: "Finder", kind: "finder", code: "FNDR",
                             creator: "MACS", sizeKB: 2048, front: false),
            ],
            more: true, cursor: 3)
        for message: ControlMessage in [.processList(request),
                                        .processListing(listing)] {
            XCTAssertEqual(
                try ControlMessageCodec.decode(
                    ControlMessageCodec.encode(message)),
                message)
        }
    }

    func testProcessDriveVerbsRoundTrip() throws {
        let front = ProcessFront(id: 20, psnHigh: 0, psnLow: 16519)
        let quit = ProcessQuit(id: 21, psnHigh: 0, psnLow: 8386)
        let applied = ProcessResult(id: 20, ok: true, reason: nil)
        let refused = ProcessResult(
            id: 21, ok: false, reason: "that process is no longer running")
        let shot = ProcessShot(id: 22, psnHigh: 0, psnLow: 16519, depth: 8)
        for message: ControlMessage in [.processFront(front),
                                        .processQuit(quit),
                                        .processShot(shot),
                                        .processResult(applied),
                                        .processResult(refused)] {
            XCTAssertEqual(
                try ControlMessageCodec.decode(
                    ControlMessageCodec.encode(message)),
                message)
        }
    }

    func testProcessShotWithoutDepthDecodes() throws {
        // Depth is optional; omitted means the guest's own preference.
        let json = #"{"type":"process.shot","id":5,"psnHigh":0,"psnLow":42}"#
        guard case .processShot(let shot) =
            try ControlMessageCodec.decode(Data(json.utf8)) else {
            return XCTFail("expected process.shot")
        }
        XCTAssertNil(shot.depth)
        XCTAssertEqual(shot.psnLow, 42)
    }

    func testProcessListingWithoutPSNStillDecodes() throws {
        // A guest built before the drive verbs sends no PSN; the entry
        // still decodes, and simply is not drivable.
        let json = """
        {"type":"process.listing","id":1,"processes":[\
        {"name":"Finder","kind":"finder"}],"more":false}
        """
        guard case .processListing(let listing) =
            try ControlMessageCodec.decode(Data(json.utf8)) else {
            return XCTFail("expected process.listing")
        }
        XCTAssertFalse(listing.processes[0].isDrivable)
    }

    func testProcessListWithoutCursorDecodes() throws {
        // The first ask carries no cursor; the guest starts at 1.
        let json = #"{"type":"process.list","id":1}"#
        guard case .processList(let request) =
            try ControlMessageCodec.decode(Data(json.utf8)) else {
            return XCTFail("expected process.list")
        }
        XCTAssertNil(request.cursor)
        XCTAssertEqual(request.id, 1)
    }

    func testUnknownTypeThrows() {
        let json = Data("{\"type\":\"teleport\"}".utf8)
        XCTAssertThrowsError(try ControlMessageCodec.decode(json)) { error in
            XCTAssertEqual(error as? ControlMessageError,
                           .unknownType("teleport"))
        }
    }

    func testNonObjectAndMissingTypeThrow() {
        XCTAssertThrowsError(
            try ControlMessageCodec.decode(Data("[1,2]".utf8)))
        XCTAssertThrowsError(
            try ControlMessageCodec.decode(Data("{\"id\":1}".utf8)))
    }

    func testCensusExchangeRoundTrip() throws {
        let request = CensusRequest(id: 3, probe: "gestalt", cursor: 16)
        XCTAssertEqual(
            try ControlMessageCodec.decode(
                ControlMessageCodec.encode(.censusRequest(request))),
            .censusRequest(request))

        let report = CensusReport(
            id: 3, probe: "gestalt", outcome: "partial",
            rows: [["SystemVersion", "$00000921", "version 9.2.1"]],
            more: true, cursor: 16, total: 203, note: "one page of many")
        XCTAssertEqual(
            try ControlMessageCodec.decode(
                ControlMessageCodec.encode(.censusReport(report))),
            .censusReport(report))
    }
}
