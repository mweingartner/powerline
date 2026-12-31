import Foundation
import Testing
@testable import Powerline

struct RunnerTrafficTests {
    private let time = Date(timeIntervalSince1970: 1_800_000_000)
    private let a = LoadedModel(id: .init(server: .ollama, key: "a", instance: "a:latest"), name: "a:latest")
    private let b = LoadedModel(id: .init(server: .ollama, key: "b", instance: "b"), name: "b")
    private let lm = LoadedModel(id: .init(server: .studio, key: "llama", instance: "first"), name: "llama", engine: "llama.cpp")
    private let mlx = LoadedModel(id: .init(server: .studio, key: "mlx", instance: "second"), name: "mlx", engine: "mlx-llm")

    private func poll(_ n: Int, requests: Int = 1, includeWorker: Bool = true) -> RunnerTraffic {
        let rows = """
        ,packets_in,bytes_in,packets_out,bytes_out,
        ollama.12,0,0,0,0,
        tcp4 127.0.0.1:11434<->*:*,,,,,
        tcp4 127.0.0.1:11434<->127.0.0.1:60001,1,\(requests),\(n),\(n * 95),
        tcp4 127.0.0.1:52110<->127.0.0.1:50001,1,1000,1,100,
        ollama.13,0,0,0,0,
        tcp4 127.0.0.1:50001<->127.0.0.1:52110,1,\(requests),\(n * 2),\(n * 370),
        tcp4 127.0.0.1:55555<->127.0.0.1:52110,1,200,50,1000,
        tcp4 127.0.0.1:50001<->10.0.0.1:52110,1,200,50,1000,
        tcp4 127.0.0.1:50001<->127.0.0.1:52110,1,200,???,1000,
        llmster.14,0,0,0,0,
        tcp4 127.0.0.1:1234<->*:*,,,,,
        tcp4 127.0.0.1:1234<->127.0.0.1:63636,1,\(requests),\(n),\(n * 120),
        tcp4 127.0.0.1:52111<->127.0.0.1:65432,1,1000,1,100,
        llama-server.15,0,0,0,0,
        tcp4 127.0.0.1:65432<->127.0.0.1:52111,1,\(requests),\(n * 3),\(n * 900),
        llama-server.23,0,0,0,0,
        tcp4 127.0.0.1:59876<->127.0.0.1:61111,1,\(requests),\(n),\(n * 80),
        """
        let input = includeWorker ? rows : rows.replacingOccurrences(of: "llama-server.15", with: "other.15")
        return RunnerTraffic.parse(Data(input.utf8), ports: [.ollama: 11434, .studio: 1234])
    }

    @Test func onlyConfiguredLocalLinksAndKnownColumns() {
        #expect(poll(17).rows.count == 4)
        #expect(poll(17).rows.filter { $0.key.path == .runner }.count == 2)
        let other = Data(",bytes_out,\nollama.12,12,\ntcp4 127.0.0.1:11434<->127.0.0.1:9999,12,".utf8)
        #expect(RunnerTraffic.parse(other, ports: [.ollama:11434]).rows.isEmpty)
        #expect(RunnerTraffic.parse(Data(), ports: [:]).rows.isEmpty)
    }

    @Test func automaticRatesPreferWorkersAndExplicitCountersWin() {
        var rates = TrafficRates()
        let models = [a,b,lm,mlx]
        for i in 0...2 {
            rates.sample(poll(20 * i), models: models, ports: [50001:"a"], studio: ["first"], at: time + Double(i) * 0.5)
            if i == 1 { #expect(rates.estimates.isEmpty) }
        }
        #expect(rates.estimates[a.id]?.rate == 80)
        #expect(rates.estimates[lm.id]?.rate == 120)
        #expect(rates.estimates[b.id] == nil && rates.estimates[mlx.id] == nil)
        var results = [a.id: LiveReading(phase: .generating, rate: 83)]
        rates.apply(to: &results, models: models)
        #expect(results[a.id]?.rate == 83 && results[a.id]?.approximate == false)
        #expect(results[lm.id]?.automatic == .runner && results[lm.id]?.approximate == true)
        rates.finish(lm.id)
        #expect(rates.estimates[lm.id] == nil)
        rates.sample(poll(40), models: models, ports: [50001:"a"], studio: [], at: time + 1.5)
        #expect(rates.estimates.isEmpty)
    }

    @Test func noInventedRateAfterPollingOrPausing() {
        var rates = TrafficRates()
        for i in 0...3 {
            rates.sample(poll(10*i, requests: i), models: [a,lm], ports: [:], studio: [], at: time + Double(i) * 0.5)
        }
        #expect(rates.estimates.isEmpty)
        rates.sample(poll(40), models: [a,lm], ports: [:], studio: [], at: time + 20)
        #expect(rates.estimates.isEmpty)
    }

    @Test func streamingFallbackNeedsUniqueInstance() {
        var rates = TrafficRates()
        for i in 0...2 {
            rates.sample(poll(20*i, includeWorker: false), models: [a,b,lm,mlx],
                         ports: [:], studio: ["second"], at: time + Double(i) * 0.5)
        }
        #expect(rates.estimates.count == 1)
        #expect(rates.estimates[mlx.id]?.path == .client && rates.estimates[mlx.id]?.rate == 40)
        rates.sample(poll(60, includeWorker: false), models: [a,b,lm,mlx], ports: [:],
                     studio: ["first","second"], at: time + 1.5)
        #expect(rates.estimates.isEmpty)
    }

    @Test func operationalHintsExcludeJSONAndExpire() {
        var hints = RunnerHints()
        hints.observe(#"time=2026-12-30T12:00:00.001-08:00 level=INFO source=client.go:586 msg="starting mlx runner subprocess" model=qwen4:35b port=50001"#, server: .ollama, at: time)
        #expect(hints.ports == [50001: "qwen4:35b"])
        hints.observe("[2026-12-30 12:00:00][INFO][a] Running chat completion on conversation with 1 messages.", server: .studio, at: time)
        hints.observe(#"{"content":"[2026-12-30 12:00:00][INFO][b] Streaming response..."}"#, server: .studio, at: time)
        #expect(hints.active(at: time + 1) == ["a"])
        #expect(hints.active(at: time + 121).isEmpty)
        hints.observe("[2026-12-30 12:00:02][INFO][a] Finished streaming response", server: .studio, at: time + 2)
        #expect(hints.active(at: time + 2).isEmpty)
    }
}

extension RunnerTrafficTests {
    @Test func correctCoalescingOnlyWithKnownStudioEnvelope() {
        var rates = TrafficRates()
        for i in 0...2 {
            rates.sample(poll(19*i, includeWorker: false), models: [mlx], ports: [:], studio: ["second"],
                         formats: ["second": .native], at: time + Double(i) * 0.5)
        }
        #expect(rates.estimates[mlx.id]?.rate == 60)
        // An unfamiliar or very large SSE envelope cannot justify a huge multiplier.
        var other = TrafficRates()
        for i in 0...2 {
            var traffic = RunnerTraffic()
            let key = RunnerTraffic.Key(server: .studio, pid: 14, local: 1234, peer: 55678, path: .client)
            traffic.rows[key] = .init(input: 100, packets: UInt64(i * 10), bytes: UInt64(i * 40960))
            other.sample(traffic, models: [mlx], ports: [:], studio: ["second"],
                         formats: ["second": .native], at: time + Double(i) * 0.5)
        }
        #expect(other.estimates[mlx.id]?.rate == 20)
    }

    @Test func recentStudioIdentityAndLogRecovery() {
        var hints = RunnerHints()
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let stamp = formatter.string(from: time)
        let line = "[\(stamp)][INFO][second] Running api/v1/chat on history with 3 messages."
        hints.observe(line, server: .studio, at: time + 70, recovering: true)
        #expect(hints.active(at: time + 70).isEmpty)
        hints.observe(line, server: .studio, at: time + 9, recovering: true)
        #expect(hints.active(at: time + 9) == ["second"])
        #expect(hints.formats["second"] == .native)
        hints.observe("[\(stamp)][INFO][second] Finished streaming response", server: .studio, at: time + 12)
        #expect(hints.formats.isEmpty)
    }
}
