import Foundation

/// Fetches exact server-truth 5-hour and weekly quota windows for Google Antigravity
/// using the official documented CLI command:
///   `agy -p "/usage" --output-format json`
/// (zero tokens consumed, instant backend quota query).
final class AntigravityLimitsProvider: LimitsProvider {
    private static let commandTimeout: TimeInterval = 15

    func fetch() async throws -> LimitsSnapshot {
        guard let agyPath = Self.findAgyBinary() else {
            throw LimitsError.badResponse("agy CLI not found in ~/.local/bin or PATH")
        }

        let data: Data = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let output = try Self.runAgyUsage(binaryPath: agyPath)
                    continuation.resume(returning: output)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }

        return try Self.decode(data: data)
    }

    static func findAgyBinary() -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var candidates = [
            "\(home)/.local/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            "/usr/bin/agy"
        ]
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                candidates.append("\(dir)/agy")
            }
        }
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    private static func runAgyUsage(binaryPath: String) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binaryPath)
        process.arguments = ["-p", "/usage", "--output-format", "json"]

        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        var collected = Data()
        let readDone = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            collected = stdout.fileHandleForReading.readDataToEndOfFile()
            readDone.signal()
        }

        do {
            try process.run()
        } catch {
            throw LimitsError.network("failed to launch agy: \(error.localizedDescription)")
        }

        if exited.wait(timeout: .now() + commandTimeout) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
            }
            throw LimitsError.network("agy /usage timed out")
        }

        guard readDone.wait(timeout: .now() + 2) == .success,
              process.terminationStatus == 0
        else {
            throw LimitsError.badResponse("agy /usage exited with status \(process.terminationStatus)")
        }
        return collected
    }

    // MARK: - JSON Decoding

    private struct AgyUsageEnvelope: Decodable {
        let status: String?
        let command: CommandPayload?

        struct CommandPayload: Decodable {
            let name: String?
            let data: UsageData?
        }

        struct UsageData: Decodable {
            let groups: [Group]?
        }

        struct Group: Decodable {
            let name: String?
            let buckets: [Bucket]?
        }

        struct Bucket: Decodable {
            let id: String?
            let name: String?
            let window: String?
            let remaining_fraction: Double?
            let reset_time: String?
        }
    }

    static func decode(data: Data) throws -> LimitsSnapshot {
        // agy may emit non-JSON prefix lines if any warning occurs; locate the JSON object.
        let jsonData: Data
        if let start = data.firstIndex(of: UInt8(ascii: "{")) {
            jsonData = data[start...]
        } else {
            jsonData = data
        }

        let envelope: AgyUsageEnvelope
        do {
            envelope = try JSONDecoder().decode(AgyUsageEnvelope.self, from: jsonData)
        } catch {
            throw LimitsError.badResponse("could not decode agy /usage JSON: \(error.localizedDescription)")
        }

        guard let groups = envelope.command?.data?.groups, !groups.isEmpty else {
            throw LimitsError.badResponse("no quota groups in agy /usage response")
        }

        // Prefer the Gemini Models group for primary 5h and 7d windows, and surface
        // 3P (Claude/GPT) weekly usage as a model-specific window if consumed.
        let geminiGroup = groups.first { ($0.name ?? "").localizedCaseInsensitiveContains("gemini") } ?? groups[0]
        var windows: [LimitWindow] = []

        for bucket in geminiGroup.buckets ?? [] {
            guard let remaining = bucket.remaining_fraction else { continue }
            let usedPercent = min(100, max(0, (1.0 - remaining) * 100.0))
            let resetsAt: Date? = bucket.reset_time
                .flatMap(ISO8601.parse)
                .flatMap { $0.timeIntervalSince1970 > 1 ? $0 : nil }

            let win = (bucket.window ?? "").lowercased()
            if win == "5h" || (bucket.id ?? "").contains("5h") {
                windows.append(LimitWindow(
                    key: "five_hour",
                    label: "5-hour session",
                    utilization: usedPercent,
                    resetsAt: resetsAt
                ))
            } else if win == "weekly" || (bucket.id ?? "").contains("weekly") {
                windows.append(LimitWindow(
                    key: "seven_day",
                    label: "Weekly (Gemini)",
                    utilization: usedPercent,
                    resetsAt: resetsAt
                ))
            }
        }

        // Always include the 3rd-party pool (Claude & GPT in Antigravity) when present
        // so users can see both Gemini and Claude/GPT headroom side by side.
        if let thirdParty = groups.first(where: { $0.name != geminiGroup.name }) {
            if let weekly3p = (thirdParty.buckets ?? []).first(where: { ($0.window ?? "").lowercased() == "weekly" }),
               let remaining = weekly3p.remaining_fraction {
                let usedPercent = min(100, max(0, (1.0 - remaining) * 100.0))
                let resetsAt: Date? = weekly3p.reset_time
                    .flatMap(ISO8601.parse)
                    .flatMap { $0.timeIntervalSince1970 > 1 ? $0 : nil }
                windows.append(LimitWindow(
                    key: "seven_day_opus",
                    label: "Claude/GPT",
                    utilization: usedPercent,
                    resetsAt: resetsAt
                ))
            }
        }

        guard !windows.isEmpty else {
            throw LimitsError.badResponse("no quota buckets found in agy /usage")
        }

        let order = ["five_hour": 0, "seven_day": 1, "seven_day_opus": 2]
        windows.sort { (order[$0.key] ?? 99) < (order[$1.key] ?? 99) }

        return LimitsSnapshot(windows: windows, fetchedAt: Date())
    }
}
