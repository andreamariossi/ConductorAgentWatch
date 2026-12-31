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

    func testConcurrentISO8601AndTimeFormattingStress() async {
        await withTaskGroup(of: Bool.self) { group in
            for i in 0..<100 {
                group.addTask {
                    let s = String(format: "2026-12-27T10:%02d:%02d.123456+00:00", i % 60, (i * 7) % 60)
                    guard let d = ISO8601.parse(s) else { return false }
                    let roundTrip = ISO8601.string(from: d)
                    let hhmm = Format.time(d)
                    return !roundTrip.isEmpty && hhmm.count == 5
                }
            }
            for await ok in group {
                XCTAssertTrue(ok)
            }
        }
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
        XCTAssertEqual(Format.duration((3 * 24 + 15) * 3600), "3d 15h")

        XCTAssertEqual(Format.shortModelName("claude-opus-5-20260701"), "opus-5")
        XCTAssertEqual(Format.shortModelName("gemini-4-neon-medium"), "gemini-4-neon-medium")
    }

    // MARK: - Pricing Across All 3 Agents

    func testPricingCoversAllRealModelsAcrossClaudeCodexAntigravity() {
        let models = [
            "claude-opus-5-5",
            "claude-opus-5-6",
            "claude-opus-5-5-high",
            "us.anthropic.claude-sonnet-5-20260701",
            "claude-haiku-5",
            "gpt-5.6-luna",
            "gpt-5.6-sol",
            "gpt-5.6-terra",
            "gpt-4o",
            "gemini-4-neon-medium",
            "gemini-4-carbon-medium",
            "gemini-4-hydrogen-tiered-high",
            "gemini-3.8-flash-high",
            "gemini-3.8-flash-medium",
            "gemini-3.5-pro",
            "gemini-3.5-flash"
        ]
        for model in models {
            let (cost, priced) = PricingTable.cost(
                model: model, input: 1_000_000, output: 100_000,
                cacheCreation: 0, cacheRead: 1_000_000
            )
            XCTAssertTrue(priced, "Expected \(model) to be priced")
            XCTAssertGreaterThan(cost, 0, "Expected positive cost for \(model)")
        }

        let (unknownCost, unknownPriced) = PricingTable.cost(
            model: "mystery-model-99", input: 1000, output: 1000, cacheCreation: 0, cacheRead: 0
        )
        XCTAssertFalse(unknownPriced)
        XCTAssertEqual(unknownCost, 0)
    }

    // MARK: - Claude JSONL Parser Stress Tests

    func testClaudeParserHandlesValidCorruptSyntheticAndPartialLines() {
        let lines = [
            "{\"type\":\"assistant\",\"timestamp\":\"2026-12-27T10:00:00.000Z\",\"requestId\":\"req1\",\"cwd\":\"/tmp/MyApp\",\"message\":{\"id\":\"m1\",\"model\":\"claude-opus-5-6\",\"usage\":{\"input_tokens\":1000,\"output_tokens\":200,\"cache_read_input_tokens\":5000}}}",
            "{\"type\":\"assistant\",\"timestamp\":\"2026-12-27T10:00:01.000Z\",\"isApiErrorMessage\":true,\"message\":{\"id\":\"m2\",\"model\":\"claude-opus-5-6\",\"usage\":{\"input_tokens\":999}}}",
            "{\"type\":\"assistant\",\"timestamp\":\"2026-12-27T10:00:02.000Z\",\"message\":{\"id\":\"m3\",\"model\":\"<synthetic>\",\"usage\":{\"input_tokens\":999}}}",
            "{corrupt json line with \"type\":\"assistant\"",
            "{\"type\":\"user\",\"timestamp\":\"2026-12-27T10:00:03.000Z\"}",
            ""
        ].joined(separator: "\n") + "{\"type\":\"assistant\",\"partial_trailing_without_newline"

        let data = Data(lines.utf8)
        let (parsed, consumed) = UsageDataSource.parseEntries(in: data, from: 0)
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].dedupKey, "m1:req1")
        XCTAssertEqual(parsed[0].entry.projectName, "MyApp")
        XCTAssertEqual(parsed[0].entry.totalTokens, 6200)
        XCTAssertTrue(parsed[0].entry.priced)
        XCTAssertLessThan(consumed, data.count, "Partial trailing line must not be consumed")
    }

    // MARK: - Codex (ChatGPT) Parser Stress Tests

    func testCodexParserSplitsCachedInputAndHandlesRateLimitsAndCounterResets() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("codex-test-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let content = [
            "{\"type\":\"turn_context\",\"timestamp\":\"2026-12-27T10:00:00Z\",\"payload\":{\"model\":\"gpt-5.6-luna\",\"cwd\":\"/tmp/CodexProj\"}}",
            // Within first 5s (baseline replay ignored for token delta)
            "{\"type\":\"event_msg\",\"timestamp\":\"2026-12-27T10:00:02Z\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":10000,\"cached_input_tokens\":8000,\"output_tokens\":500}}}}",
            // Normal incremental turn (+5000 input of which +4000 cached, +300 output)
            "{\"type\":\"event_msg\",\"timestamp\":\"2026-12-27T10:01:00Z\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":15000,\"cached_input_tokens\":12000,\"output_tokens\":800}},\"rate_limits\":{\"primary\":{\"used_percent\":42.0,\"window_minutes\":300,\"resets_at\":1893456000},\"secondary\":{\"used_percent\":15.0,\"window_minutes\":10080,\"resets_at\":1894060800}}}}",
            // Counter reset edge case (output drops, input rises -> must not produce negative output!)
            "{\"type\":\"event_msg\",\"timestamp\":\"2026-12-27T10:02:00Z\",\"payload\":{\"type\":\"token_count\",\"info\":{\"total_token_usage\":{\"input_tokens\":16000,\"cached_input_tokens\":12000,\"output_tokens\":100}}}}"
        ].joined(separator: "\n") // intentionally no trailing newline to test EOF handling
        try content.write(to: tmp, atomically: true, encoding: .utf8)

        let scanner = CodexScanner()
        let (entries, limits, _) = await scanner.parseCodexFile(url: tmp)

        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].inputTokens, 1000)      // 5000 - 4000 uncached
        XCTAssertEqual(entries[0].cacheReadTokens, 4000)  // cached subset
        XCTAssertEqual(entries[0].outputTokens, 300)
        XCTAssertEqual(entries[0].totalTokens, 5300)
        XCTAssertTrue(entries[0].priced)
        XCTAssertEqual(entries[0].projectName, "CodexProj")

        // Second entry: output clamped to 0, never negative
        XCTAssertEqual(entries[1].outputTokens, 0)
        XCTAssertEqual(entries[1].inputTokens, 1000)

        XCTAssertEqual(limits?.fiveHour?.utilization ?? -1, 42.0, accuracy: 0.01)
        XCTAssertEqual(limits?.sevenDay?.utilization ?? -1, 15.0, accuracy: 0.01)
    }

    // MARK: - Antigravity (Gemini) Parser Stress Tests

    func testAntigravityParserUsesRealTokensAndLegacyFallback() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ag-test-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let content = [
            // Modern PLANNER_RESPONSE with exact tokens + model
            "{\"type\":\"PLANNER_RESPONSE\",\"created_at\":\"2026-12-27T10:05:00Z\",\"model\":\"gemini-4-neon-medium\",\"input_tokens\":2500,\"output_tokens\":300,\"cache_read_tokens\":85000,\"content\":\"ok\"}",
            // Legacy PLANNER_RESPONSE without token fields -> falls back to estimate
            "{\"type\":\"USER_INPUT\",\"created_at\":\"2026-12-27T10:06:00Z\",\"content\":\"hello world\"}",
            "{\"type\":\"PLANNER_RESPONSE\",\"created_at\":\"2026-12-27T10:06:05Z\",\"content\":\"reply text\"}"
        ].joined(separator: "\n")
        try content.write(to: tmp, atomically: true, encoding: .utf8)

        let scanner = AntigravityScanner()
        let (entries, _) = await scanner.parseAntigravityFile(url: tmp, convID: "ef67ddfc-1234-5678")

        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].model, "gemini-4-neon-medium")
        XCTAssertEqual(entries[0].inputTokens, 2500)
        XCTAssertEqual(entries[0].outputTokens, 300)
        XCTAssertEqual(entries[0].cacheReadTokens, 85000)
        XCTAssertEqual(entries[0].totalTokens, 87800)
        XCTAssertTrue(entries[0].priced)
        XCTAssertGreaterThan(entries[0].costUSD, 0)
        XCTAssertEqual(entries[0].projectName, "ef67ddfc")

        // Legacy fallback entry still produces valid non-zero estimate
        XCTAssertGreaterThanOrEqual(entries[1].inputTokens, 500)
        XCTAssertGreaterThanOrEqual(entries[1].outputTokens, 150)
    }

    // MARK: - Limits Decoding & Expiration

    func testAntigravityLiveLimitsDecode() throws {
        let json = """
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "buckets": [
                    { "id": "gemini-weekly", "window": "weekly", "remaining_fraction": 0.228, "reset_time": "2026-12-27T15:41:01Z" },
                    { "id": "gemini-5h", "window": "5h", "remaining_fraction": 0.508, "reset_time": "2026-12-27T14:31:20Z" }
                  ]
                },
                {
                  "name": "Claude and GPT models",
                  "buckets": [
                    { "id": "3p-weekly", "window": "weekly", "remaining_fraction": 1.0, "reset_time": "1970-01-01T00:00:00Z" }
                  ]
                }
              ]
            }
          }
        }
        """
        let snap = try AntigravityLimitsProvider.decode(data: Data(json.utf8))
        XCTAssertEqual(snap.windows.count, 3)
        XCTAssertEqual(snap.fiveHour?.utilization ?? -1, 49.2, accuracy: 0.1)
        XCTAssertEqual(snap.sevenDay?.utilization ?? -1, 77.2, accuracy: 0.1)
        XCTAssertEqual(snap.modelSpecificWeekly?.label, "Claude/GPT")
        XCTAssertEqual(snap.modelSpecificWeekly?.utilization ?? -1, 0.0, accuracy: 0.1)
        XCTAssertNotNil(snap.fiveHour?.resetsAt)
        XCTAssertNotNil(snap.sevenDay?.resetsAt)
    }

    func testMenuBarUrgencyThresholds() {
        XCTAssertEqual(UsageStatus(percentage: 0).label, "safe")
        XCTAssertEqual(UsageStatus(percentage: 69.9).label, "safe")
        XCTAssertEqual(UsageStatus(percentage: 70.0).label, "warning")
        XCTAssertEqual(UsageStatus(percentage: 89.9).label, "warning")
        XCTAssertEqual(UsageStatus(percentage: 90.0).label, "critical")
        XCTAssertEqual(UsageStatus(percentage: 100.0).label, "critical")
    }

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

    func testLimitsSnapshotCodableRoundTrip() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let original = LimitsSnapshot(
            windows: [
                LimitWindow(key: "five_hour", label: "5-hour session", utilization: 42.5, resetsAt: now.addingTimeInterval(3600)),
                LimitWindow(key: "seven_day", label: "Weekly", utilization: 19.0, resetsAt: now.addingTimeInterval(86400))
            ],
            fetchedAt: now
        )
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(LimitsSnapshot.self, from: encoded)
        XCTAssertEqual(decoded, original)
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
        XCTAssertEqual(settings.tokenLimit(for: .antigravity, observedMaxBlockTokens: 200_000), 78_000_000)
        XCTAssertEqual(settings.tokenLimit(for: .antigravity, observedMaxBlockTokens: 120_000_000), 78_000_000)
        XCTAssertEqual(settings.tokenLimit(for: .codex, observedMaxBlockTokens: 50_000_000), 100_000_000)

        settings.plan = .custom
        settings.customTokenLimit = 500_000
        XCTAssertEqual(settings.tokenLimit(for: .claude, observedMaxBlockTokens: 0), 500_000)
    }
}
