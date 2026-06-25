import Combine
import SwiftUI
import Network
import WiFiAware
import DeviceDiscoveryUI

// MARK: - Model

@available(iOS 26, *)
@MainActor
final class ListenerModel: ObservableObject {

    // MARK: Log

    struct Entry: Identifiable {
        let id   = UUID()
        let ts   : String
        let text : String
    }

    @Published private(set) var entries: [Entry] = []

    private let tsFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    // MARK: Tasks

    private var listenerTask: Task<Void, Never>?
    private var connectionTasks: [Task<Void, Never>] = []

    // MARK: Public API

    func startListener() {
        log("═══════ START ═══════")
        spawnListener()
    }

    func restartListener() {
        log("═══════ RESTART ═══════")
        spawnListener()
    }

    func clear() {
        entries.removeAll()
    }

    // MARK: Private — spawning

    private func spawnListener() {
        connectionTasks.forEach { $0.cancel() }
        connectionTasks.removeAll()
        listenerTask?.cancel()
        listenerTask = Task { await runListener() }
    }

    private func restartListenerForRetry() {
        log("⟳ Handshake timeout — restarting listener in 3 s")
        connectionTasks.forEach { $0.cancel() }
        connectionTasks.removeAll()
        listenerTask?.cancel()
        listenerTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, !Task.isCancelled else { return }
            await self.runListener()
        }
    }

    // MARK: Private — listener loop

    private func runListener() async {
        do {
            let listener = try NetworkListener<TCP>(
                for: .wifiAware(
                    .connecting(to: .repro, from: .allPairedDevices, datapath: .realtime)
                ),
                using: .parameters { TCP() }
                    .wifiAware { $0.performanceMode = .realtime }
                    .serviceClass(.responsiveData)
            )
            log("Listener ready ✅ — waiting for Device B")
            try await listener.run { [weak self] connection in
                guard let self else { return }
                log("← Inbound TCP connection accepted")
                let t = Task { await self.handleInbound(connection) }
                connectionTasks.append(t)
            }
            log("Listener exited cleanly")
        } catch is CancellationError {
            log("Listener cancelled")
        } catch {
            log("Listener error: \(error)")
            if !Task.isCancelled { restartListenerForRetry() }
        }
    }

    // MARK: Private — inbound connection

    private func handleInbound(_ conn: NetworkConnection<TCP>) async {
        let t0 = Date()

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
            self.log("  ⏱ PING not sent in 10 s — connection not progressing, restarting listener")
            self.restartListenerForRetry()
        }

        log("  Sending PING...")
        do {
            try await conn.send(Data("PING".utf8), endOfStream: false)
            watchdog.cancel()
            log("  state → \(conn.state)  (final, t+\(elapsed(t0)))")
            log("  ↑ PING sent in \(elapsed(t0)) ✅")
        } catch is CancellationError {
            watchdog.cancel()
            log("  state → \(conn.state)  (final, t+\(elapsed(t0)))")
            log("  ↑ Send cancelled after \(elapsed(t0))")
        } catch {
            watchdog.cancel()
            log("  state → \(conn.state)  (final, t+\(elapsed(t0)))")
            log("  ↑ Send failed after \(elapsed(t0)): \(error) ❌")
        }
    }

    // MARK: Helpers

    func log(_ text: String) {
        let ts = tsFormatter.string(from: Date())
        entries.append(Entry(ts: ts, text: text))
        print("[WAIssue][Send] \(ts) \(text)")
    }

    private func elapsed(_ from: Date) -> String {
        let s = Date().timeIntervalSince(from)
        return s < 1 ? "\(Int(s * 1_000)) ms" : String(format: "%.1f s", s)
    }
}

// MARK: - View

@available(iOS 26, *)
struct ListenerView: View {
    @StateObject private var model = ListenerModel()

    var body: some View {
        VStack(spacing: 0) {
            logView
            Divider()
            controlPanel
        }
        .navigationTitle("Send")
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
                Button("START",   action: model.startListener).buttonStyle(.borderedProminent)
                Button("RESTART", action: model.restartListener).buttonStyle(.bordered)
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
        DevicePairingView(
            .wifiAware(.connecting(to: .repro, from: .matching(matchAll))),
            access: .permanent
        ) {
            Label("PAIR WITH DEVICE", systemImage: "wifi")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        } fallback: {
            Label("PAIR WITH DEVICE", systemImage: "wifi")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .simultaneousGesture(TapGesture().onEnded {
            model.log("⚠️  PAIR tapped — DevicePairingView opening")
        })
        .buttonStyle(.bordered)
        .tint(.orange)
    }
}
