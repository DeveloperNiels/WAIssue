import Combine
import SwiftUI
import Network
import WiFiAware
import DeviceDiscoveryUI

// MARK: - Model

@available(iOS 26, *)
@MainActor
final class BrowserModel: ObservableObject {

    // MARK: Log entry

    struct Entry: Identifiable {
        let id   = UUID()
        let ts   : String
        let text : String
    }

    @Published private(set) var entries: [Entry] = []

    // MARK: State

    private var browserTask: Task<Void, Never>?
    private var connectionTasks: [Task<Void, Never>] = []
    private var seenEndpointKeys = Set<String>()
    private var consecutiveFailures = 0

    // MARK: Public API

    func startBrowser() {
        log("═══════ START ═══════")
        consecutiveFailures = 0
        spawn(settle: 0)
    }

    func restartBrowser() {
        log("═══════ RESTART (3 s settle) ═══════")
        consecutiveFailures = 0
        spawn(settle: 3)
    }

    func clear() { entries.removeAll() }

    // MARK: Private — spawning

    private func spawn(settle: Int) {
        connectionTasks.forEach { $0.cancel() }
        connectionTasks.removeAll()
        browserTask?.cancel()
        seenEndpointKeys.removeAll()
        browserTask = Task { await runBrowser(settle: settle) }
    }

    private func restartBrowserForRetry() {
        consecutiveFailures += 1
        let delay = min(consecutiveFailures * 3, 12)
        log("⟳ Retry #\(consecutiveFailures) — restarting browser in \(delay) s")
        connectionTasks.forEach { $0.cancel() }
        connectionTasks.removeAll()
        browserTask?.cancel()
        seenEndpointKeys.removeAll()
        browserTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            await self.runBrowser(settle: 0)
        }
    }

    // MARK: Private — browser loop

    private func runBrowser(settle: Int) async {
        if settle > 0 {
            try? await Task.sleep(for: .seconds(settle))
        }
        log("Scanning for Device A...")

        let idleTimeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, !Task.isCancelled, self.seenEndpointKeys.isEmpty else { return }
            self.log("⏱ Browser idle — no endpoint found in 20 s, restarting")
            self.restartBrowserForRetry()
        }

        do {
            let browser = NetworkBrowser(
                for: .wifiAware(.connecting(to: .allPairedDevices, from: .repro))
            )
            try await browser.run { [weak self] endpoints in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    for endpoint in endpoints {
                        let key = String(describing: endpoint)
                        guard seenEndpointKeys.insert(key).inserted else { continue }
                        idleTimeout.cancel()
                        log("Found endpoint — opening TCP connection")
                        let t0 = Date()
                        let conn = NetworkConnection(
                            to: endpoint,
                            using: .parameters { TCP() }
                                .wifiAware { $0.performanceMode = .realtime }
                                .serviceClass(.responsiveData)
                        )
                        let t = Task { await self.measure(conn, openedAt: t0) }
                        connectionTasks.append(t)
                    }
                }
            }
            idleTimeout.cancel()
            log("Browser exited cleanly")
        } catch is CancellationError {
            idleTimeout.cancel()
            log("Browser cancelled")
        } catch {
            idleTimeout.cancel()
            let posix = (error as? POSIXError)?.code
            if posix == .EINVAL {
                log("Browser session invalidated (POSIX 22) — restarting")
            } else {
                log("Browser error: \(error)")
            }
            if !Task.isCancelled { restartBrowserForRetry() }
        }
    }

    // MARK: Private — measurement

    private func measure(_ conn: NetworkConnection<TCP>, openedAt t0: Date) async {
        log("→ TCP connection opening...")

        let stateTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                log("  state → \(conn.state)  (t+\(elapsed(t0)))")
                try? await Task.sleep(for: .seconds(1))
            }
        }
        defer { stateTask.cancel() }

        let watchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, !Task.isCancelled else { return }
            self.log("  ⏱ No PING in 10 s — connection not progressing, restarting")
            self.restartBrowserForRetry()
        }

        do {
            let message = try await conn.receive(atLeast: 1, atMost: 64)
            watchdog.cancel()
            consecutiveFailures = 0
            log("  state → \(conn.state)  (final, t+\(elapsed(t0)))")
            let text = String(data: message.content, encoding: .utf8) ?? "(binary \(message.content.count) B)"
            log("  ✅ Received '\(text)' — time-to-connect: \(elapsed(t0))")
        } catch is CancellationError {
            watchdog.cancel()
            log("  state → \(conn.state)  (final, t+\(elapsed(t0)))")
            log("  Measurement cancelled")
        } catch {
            watchdog.cancel()
            log("  state → \(conn.state)  (final, t+\(elapsed(t0)))")
            log("  ❌ Receive failed after \(elapsed(t0)): \(error)")
        }
    }

    // MARK: Helpers

    func log(_ text: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        let ts = f.string(from: Date())
        entries.append(Entry(ts: ts, text: text))
        print("[WAIssue][Receive] \(ts) \(text)")
    }

    private func elapsed(_ from: Date) -> String {
        let s = Date().timeIntervalSince(from)
        return s < 1 ? "\(Int(s * 1_000)) ms" : String(format: "%.1f s", s)
    }
}

// MARK: - View

@available(iOS 26, *)
struct BrowserView: View {
    @StateObject private var model = BrowserModel()

    var body: some View {
        VStack(spacing: 0) {
            logView
            Divider()
            controlPanel
        }
        .navigationTitle("Receive")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: Log

    private var logView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 3) {
                    ForEach(model.entries) { entry in
                        HStack(alignment: .top, spacing: 6) {
                            Text(entry.ts)
                                .foregroundStyle(.secondary)
                            Text(entry.text)
                        }
                        .font(.system(.caption2, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id(entry.id)
                    }
                }
                .padding(10)
            }
            .onChange(of: model.entries.count) {
                guard let last = model.entries.last else { return }
                withAnimation(.linear(duration: 0.1)) {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }

    // MARK: Controls

    private var controlPanel: some View {
        VStack(spacing: 10) {
            stepsView
            HStack(spacing: 10) {
                Button("START",   action: model.startBrowser).buttonStyle(.borderedProminent)
                Button("RESTART", action: model.restartBrowser).buttonStyle(.bordered)
                Button("CLEAR",   action: model.clear).buttonStyle(.bordered).tint(.gray)
            }
            pairButton
        }
        .padding()
    }

    // MARK: Steps

    private var stepsView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Reproduction steps:")
                .font(.caption2)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
            step("1", "First run only — Send device: tap PAIR WITH DEVICE and confirm on the Receive device.")
            step("2", "Send device: tap START.")
            step("3", "Receive device: tap START — Send device: almost immediately tap PAIR WITH DEVICE, leave the sheet open for a few seconds, then dismiss it.")
            step("4", "Observe: connection stays in .preparing on both devices instead of connecting in <1 s.")
            step("5", "Both devices: tap RESTART — observe retries continue for ~2 minutes before the connection recovers.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }

    private func step(_ number: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text("\(number).")
                .font(.caption2)
                .fontWeight(.medium)
                .foregroundStyle(.secondary)
                .frame(width: 16, alignment: .trailing)
            Text(text)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Pair button

    @ViewBuilder
    private var pairButton: some View {
        let matchAll = #Predicate<WAPairedDevice> { _ in true }
        DevicePicker(
            .wifiAware(.connecting(to: .matching(matchAll), from: .repro))
        ) { _ in
        } label: {
            Label("PAIR WITH SENDER", systemImage: "wifi")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        } fallback: {
            Label("PAIR WITH SENDER", systemImage: "wifi")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .simultaneousGesture(TapGesture().onEnded {
            model.log("⚠️  PAIR WITH SENDER tapped — DevicePicker opening")
        })
        .buttonStyle(.bordered)
        .tint(.orange)
    }
}
