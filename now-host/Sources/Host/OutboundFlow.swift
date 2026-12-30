/// Per-file feedback from cumulative file.progress, in monotonic seconds.
/// A local socket accepting bytes is not evidence of delivery.
struct OutboundFlow {
    private var lastReport: Double?
    private var slowReports = 0
    private var drainStarted: Double?
    private var recoveryBytes = 0
    private(set) var recoveries = 0
    private(set) var gapMultiplier = 1.0

    mutating func progress(bytes: Int, now: Double) {
        guard bytes > 0 else { return }
        defer { lastReport = now }
        guard drainStarted == nil, let previous = lastReport else { return }
        // Two successive 8 KiB reports below 24 KiB/s distinguish a
        // sustained collapse from one OS scheduling or disk pause.
        if now - previous > max(0.25, Double(bytes) / 24576) {
            slowReports += 1
            if slowReports >= 2 {
                drainStarted = now
                slowReports = 0
            }
        } else {
            slowReports = 0
            if gapMultiplier > 1 {
                recoveryBytes += bytes
                if recoveryBytes >= 256 * 1024 {
                    gapMultiplier = max(1, gapMultiplier - 0.5)
                    recoveryBytes = 0
                }
            }
        }
    }

    /// Wait at a frame boundary. A guest may omit the last progress
    /// report, so release the extra hold even if the count falls short.
    mutating func pause(now: Double, outstanding: Int) -> Double? {
        guard let start = drainStarted else { return nil }
        if outstanding > 0 && now - start < 7 { return 0.1 }
        if now - (lastReport ?? start) < 0.25 { return 0.1 }
        recoveries += 1
        gapMultiplier = 2
        recoveryBytes = 0
        lastReport = now
        drainStarted = nil
        return nil
    }

    static func rate(received: Int, offset: Int, seconds: Double) -> Int {
        let delivered = max(0, received - max(0, offset))
        return seconds > 0 ? Int(Double(delivered) / seconds) : delivered
    }
}
