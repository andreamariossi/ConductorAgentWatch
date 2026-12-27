import XCTest
@testable import ConductorAgentWatch

final class CoreTests: XCTestCase {

    // MARK: - ISO8601 & Formatting

    func testISO8601ParsesMillisecondsAndMicroseconds() {
        XCTAssertNotNil(ISO8601.parse("2026-12-27T10:30:00Z"))
        XCTAssertNotNil(ISO8601.parse("2026-12-27T10:30:00.123Z"))
        XCTAssertNotNil(ISO8601.parse("2026-12-27T10:30:00.123456+00:00"))
        XCTAssertNil(ISO8601.parse("not-a-date"))
    }

    func testFormattingHelpers() {
        XCTAssertEqual(Format.tokens(512), "512")
        XCTAssertEqual(Format.tokens(1_250), "1.25k")
        XCTAssertEqual(Format.tokens(42_500), "42.5k")
        XCTAssertEqual(Format.tokens(2_500_000), "2.50M")

        XCTAssertEqual(Format.cost(0), "$0.00")
        XCTAssertEqual(Format.cost(12.345), "$12.35")
        XCTAssertEqual(Format.cost(125.4), "$125")

        XCTAssertEqual(Format.duration(0), "0m")
        XCTAssertEqual(Format.duration(45 * 60), "45m")
        XCTAssertEqual(Format.duration(134 * 60), "2h 14m")

        XCTAssertEqual(Format.shortModelName("claude-opus-5-20260701"), "opus-5")
        XCTAssertEqual(Format.shortModelName("gemini-3.5-pro"), "gemini-3.5-pro")
    }

    // MARK: - Pricing

    func testPricingCoversCurrentModelsAndStripsPrefixes() {
        let models = [
            "claude-opus-5-6",
            "us.anthropic.claude-sonnet-5-20260701",
            "claude-haiku-5",
            "gpt-5.6",
            "gemini-3.5-pro",
            "gemini-3.5-flash"
        ]
        for model in models {
            let (cost, priced) = PricingTable.cost(model: model, input: 1_000_000, output: 100_000, cacheCreation: 0, cacheRead: 0)
            XCTAssertTrue(priced, "Expected \(model) to be priced")
            XCTAssertGreaterThan(cost, 0, "Expected positive cost for \(model)")
        }

        let (unknownCost, unknownPriced) = PricingTable.cost(model: "mystery-model-99", input: 1000, output: 1000, cacheCreation: 0, cacheRead: 0)
        XCTAssertFalse(unknownPriced)
        XCTAssertEqual(unknownCost, 0)
    }

    // MARK: - Limits Decoding & Expiration

    func testOAuthLimitsDecodeAndNormalization() throws {
        let json = """
        {
          "five_hour": { "utilization": 49, "resets_at": "2026-12-27T16:40:00.123456+00:00" },
          "seven_day": { "utilization": 0.42, "resets_at": "2027-01-01T00:00:00Z" },
          "extra_usage": { "is_enabled": true, "monthly_limit": 100 }
        }
        """
        let snap = try OAuthLimitsProvider.decode(data: Data(json.utf8))
        XCTAssertEqual(snap.windows.count, 2)
        XCTAssertEqual(snap.fiveHour?.utilization ?? -1, 49, accuracy: 0.01)
        XCTAssertEqual(snap.sevenDay?.utilization ?? -1, 42, accuracy: 0.01)
        XCTAssertNotNil(snap.fiveHour?.resetsAt)
    }

    func testExpiredLimitWindowResetsToZero() {
        let now = Date()
        let expired = LimitWindow(key: "five_hour", label: "5h", utilization: 88, resetsAt: now.addingTimeInterval(-60))
        let active = LimitWindow(key: "five_hour", label: "5h", utilization: 88, resetsAt: now.addingTimeInterval(300))

        XCTAssertTrue(expired.isExpired(at: now))
        XCTAssertEqual(expired.effectiveUtilization(at: now), 0)

        XCTAssertFalse(active.isExpired(at: now))
        XCTAssertEqual(active.effectiveUtilization(at: now), 88)
    }

    // MARK: - Aggregator

    func testAggregatorSplitsFiveHourBlocks() {
        let t0 = ISO8601.parse("2026-12-27T10:15:00Z")!
        let t1 = ISO8601.parse("2026-12-27T11:00:00Z")!
        let t2 = ISO8601.parse("2026-12-27T16:30:00Z")! // >5h after floored 10:00Z
        let now = ISO8601.parse("2026-12-27T17:00:00Z")!

        let entries = [
            UsageEntry(timestamp: t0, model: "claude-opus-5", inputTokens: 1000, outputTokens: 200, cacheCreationTokens: 0, cacheReadTokens: 0, costUSD: 0.01, projectName: "App", priced: true),
            UsageEntry(timestamp: t1, model: "claude-opus-5", inputTokens: 2000, outputTokens: 300, cacheCreationTokens: 0, cacheReadTokens: 0, costUSD: 0.02, projectName: "App", priced: true),
            UsageEntry(timestamp: t2, model: "claude-opus-5", inputTokens: 500, outputTokens: 100, cacheCreationTokens: 0, cacheReadTokens: 0, costUSD: 0.005, projectName: "App", priced: true)
        ]

        let snapshot = Aggregator.buildSnapshot(entries: entries, stats: ScanStats(), now: now)
        XCTAssertEqual(snapshot.blocks.count, 2)
        XCTAssertFalse(snapshot.blocks[0].isActive)
        XCTAssertTrue(snapshot.blocks[1].isActive)
        XCTAssertEqual(snapshot.activeBlock?.totalTokens, 600)
        XCTAssertEqual(snapshot.maxBlockTokens, 3500)
    }

    // MARK: - Settings

    func testTokenLimitFallbacks() {
        var settings = AppSettings()
        settings.plan = .auto
        XCTAssertEqual(settings.tokenLimit(for: .antigravity, observedMaxBlockTokens: 200_000), 800_000)
        XCTAssertEqual(settings.tokenLimit(for: .antigravity, observedMaxBlockTokens: 1_200_000), 1_200_000)
        XCTAssertEqual(settings.tokenLimit(for: .codex, observedMaxBlockTokens: 50_000_000), 100_000_000)

        settings.plan = .custom
        settings.customTokenLimit = 500_000
        XCTAssertEqual(settings.tokenLimit(for: .claude, observedMaxBlockTokens: 0), 500_000)
    }
}
