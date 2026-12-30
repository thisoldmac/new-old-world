import XCTest
@testable import Host

final class OutboundFlowTests: XCTestCase {
    func testResumeCountsOnlyNewBytes() {
        XCTAssertEqual(OutboundFlow.rate(received: 4194304, offset: 2170880, seconds: 9.093), 222525)
        XCTAssertEqual(OutboundFlow.rate(received: 100, offset: 0, seconds: 2), 50)
        XCTAssertEqual(OutboundFlow.rate(received: 100, offset: 100, seconds: 2), 0)
        XCTAssertEqual(OutboundFlow.rate(received: 100, offset: 20, seconds: 0), 80)
    }

    func testSteadyOrIsolatedSlowReportDoesNotThrottle() {
        var flow = OutboundFlow()
        for (i, time) in [0.0, 0.04, 1.4, 1.44, 1.49].enumerated() {
            flow.progress(bytes: 8192, now: time)
            XCTAssertNil(flow.pause(now: time, outstanding: 16384), "report \(i)")
        }
    }

    func testCollapseDrainsBeforeConservativeRestart() {
        var flow = OutboundFlow()
        for t in [0.0, 2.1, 4.2] { flow.progress(bytes: 8192, now: t) }
        XCTAssertNotNil(flow.pause(now: 4.2, outstanding: 16384))
        flow.progress(bytes: 8192, now: 6.3)
        XCTAssertNotNil(flow.pause(now: 6.3, outstanding: 8192))
        flow.progress(bytes: 8192, now: 8.4)
        XCTAssertNotNil(flow.pause(now: 8.4, outstanding: 0))
        XCTAssertNil(flow.pause(now: 8.8, outstanding: 0))
        XCTAssertGreaterThan(flow.gapMultiplier, 1)
        for i in 1...64 { flow.progress(bytes: 8192, now: 8.8 + 0.08 * Double(i)) }
        XCTAssertEqual(flow.gapMultiplier, 1)
    }

    func testMissingLastProgressCannotParkForever() {
        var flow = OutboundFlow()
        for t in [0.0, 1.1, 2.2] { flow.progress(bytes: 8192, now: t) }
        XCTAssertNotNil(flow.pause(now: 2.2, outstanding: 8192))
        XCTAssertNil(flow.pause(now: 10.5, outstanding: 8192))
        XCTAssertEqual(flow.recoveries, 1)
    }
}
