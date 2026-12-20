import SwiftUI
import UIKit

enum CardStatus {
    case pending
    case running
    case pass
    case fail

    var label: String {
        switch self {
        case .pending: return "READY"
        case .running: return "RUNNING"
        case .pass: return "PASS"
        case .fail: return "FAIL"
        }
    }

    var color: Color {
        switch self {
        case .pending: return .secondary
        case .running: return .cyan
        case .pass: return .green
        case .fail: return .red
        }
    }
}

final class TestRunner: ObservableObject {
    @Published var isRunning = false
    @Published var directUploadEnabled = true
    @Published var autoFsiEnabled = true

    @Published var memStatus: CardStatus = .pending
    @Published var memDetail = "Tap Run to check RAM & 4.5 GiB base"

    @Published var optAStatus: CardStatus = .pending
    @Published var optADetail = "ReXGlue v0.11.0 + patches 0001–0039 + MoltenVK"

    @Published var optBStatus: CardStatus = .pending
    @Published var optBDetail = "Native Metal Stage 1+2 (6,500 draws + ROG eDRAM)"

    @Published var seqStatus: CardStatus = .pending
    @Published var seqDetail = "4-thread lock-free PPC reservation stress test"

    @Published var logLines: [String] = []
    @Published var statusBanner = "Ready to test Option A + Option B on this device."
    @Published var copiedToast = false

    private static var activeInstance: TestRunner?
    private let logQueue = DispatchQueue(label: "dev.rexglueios.log")
    private var fileBuffer: [String] = []

    var fullReportText: String {
        logLines.joined(separator: "\n")
    }

    func appendLog(_ line: String) {
        logQueue.sync {
            fileBuffer.append(line)
        }
        DispatchQueue.main.async {
            self.logLines.append(line)
            if self.logLines.count > 1200 {
                self.logLines.removeFirst(self.logLines.count - 1200)
            }
            if line.hasPrefix("RESULT|") {
                let parts = line.split(separator: "|", maxSplits: 3, omittingEmptySubsequences: false)
                if parts.count >= 4 {
                    let ok = parts[1] == "PASS"
                    let name = String(parts[2])
                    let detail = String(parts[3])
                    if name.contains("Device RAM") {
                        self.memStatus = ok ? .pass : .fail
                        self.memDetail = detail
                    } else if name.contains("Option A MoltenVK") {
                        self.optAStatus = ok ? .pass : .fail
                        self.optADetail = detail
                    } else if name.contains("Option B Native Metal") {
                        self.optBStatus = ok ? .pass : .fail
                        self.optBDetail = detail
                    } else if name.contains("Patch 0039") {
                        self.seqStatus = ok ? .pass : .fail
                        self.seqDetail = detail
                    }
                }
            }
        }
    }

    private func saveReportToDocuments() {
        let text = logQueue.sync { fileBuffer.joined(separator: "\n") }
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return
        }
        let url = docs.appendingPathComponent("rexglue-ios-report.txt")
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }

    private static let cCallback: selftest_log_fn = { cstr in
        guard let cstr = cstr else { return }
        let line = String(cString: cstr)
        TestRunner.activeInstance?.appendLog(line)
    }

    func runEverything() {
        guard !isRunning else { return }
        isRunning = true
        copiedToast = false
        logLines.removeAll()
        logQueue.sync { fileBuffer.removeAll() }

        memStatus = .running
        optAStatus = .running
        optBStatus = .running
        seqStatus = .running
        statusBanner = "Running all tests (keep screen on)..."

        let direct = directUploadEnabled ? Int32(1) : Int32(0)
        let fsi = autoFsiEnabled ? Int32(1) : Int32(0)
        selftest_set_option_a_flags(direct, fsi)

        TestRunner.activeInstance = self

        let osVer = ProcessInfo.processInfo.operatingSystemVersionString
        let model = UIDevice.current.model
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"

        appendLog("ReXGlue-IOS \(ver) (\(build)) — \(model) — iOS \(osVer)")
        appendLog("Option A flags: REX_IOS_DIRECT_UPLOAD=\(direct) REX_IOS_AUTO_FSI=\(fsi)")
        appendLog("========================================================")

        let cb = TestRunner.cCallback

        // Step 1-3: RAM/4.5 GiB, runtime libs, MoltenVK Option A probe, Patch 0039, Native Metal Option B
        DispatchQueue.global(qos: .userInitiated).async {
            self.appendLog("--- [1/6] Device RAM & 4.5 GiB Reservation ---")
            _ = selftest_device_ram_info(cb)

            self.appendLog("--- [2/6] Low-level Memory, Fault & ARM64 Fibers ---")
            let backOk = selftest_backing_mach_entry(cb)
            let faultOk = selftest_fault_handling(cb)
            let fibOk = selftest_fibers_arm64(cb)
            self.appendLog("  Summary: mach_entry=\(backOk) fault=\(faultOk) fibers_arm64=\(fibOk)")

            self.appendLog("--- [3/6] Patch 0039 Lock-Free PPC Reservations ---")
            _ = selftest_ppc_seqlock_bench(cb)

            self.appendLog("--- [4/6] Option A: ReXGlue Libraries & MoltenVK Probe ---")
            let libsOk = selftest_runtime_libraries(cb)
            let vkOk = selftest_moltenvk(cb)
            self.appendLog("  Summary: libs=\(libsOk) moltenvk=\(vkOk)")

            self.appendLog("--- [5/6] Option B: Native Metal Stage 1+2 Benchmark ---")
            _ = rexmetal_run_benchmark(cb, 6500, 30)

            self.appendLog("--- [6/6] Option A: Full ReXGlue Runtime + TestGame (main thread) ---")
            DispatchQueue.main.async {
                self.statusBanner = "Running ReXGlue + SDL3 + Vulkan window test..."
                let rexOk = selftest_rexglue_all(cb, 4) != 0
                if !rexOk && self.optAStatus == .pass {
                    self.optAStatus = .fail
                    self.optADetail += " (runtime window FAILED)"
                }
                self.appendLog("========================================================")
                self.appendLog("ALL DONE — ReXGlue runtime test: \(rexOk ? "PASS" : "FAIL")")
                self.saveReportToDocuments()
                self.statusBanner = "Finished! Tap Copy Full Report to share results."
                self.isRunning = false
            }
        }
    }

    func copyReport() {
        UIPasteboard.general.string = fullReportText
        copiedToast = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            self.copiedToast = false
        }
    }
}

struct StatusCardView: View {
    let title: String
    let detail: String
    let status: CardStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white)
                Spacer()
                Text(status.label)
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(status.color.opacity(0.2))
                    .foregroundColor(status.color)
                    .cornerRadius(6)
            }
            Text(detail)
                .font(.caption)
                .foregroundColor(.white.opacity(0.72))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(Color(white: 0.12))
        .cornerRadius(12)
    }
}

struct ContentView: View {
    @StateObject private var runner = TestRunner()

    private var totalRamMB: UInt64 {
        ProcessInfo.processInfo.physicalMemory / (1024 * 1024)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Header Card
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("ReXGlue-IOS")
                                .font(.title2.weight(.bold))
                                .foregroundColor(.white)
                            Spacer()
                            Text("v0.1.0")
                                .font(.caption.monospaced())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.cyan.opacity(0.2))
                                .foregroundColor(.cyan)
                                .cornerRadius(6)
                        }
                        Text("\(UIDevice.current.model) • iOS \(UIDevice.current.systemVersion) • \(totalRamMB) MiB RAM")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.7))
                        Text(runner.statusBanner)
                            .font(.caption)
                            .foregroundColor(.cyan)
                            .padding(.top, 2)
                    }
                    .padding(14)
                    .background(Color(white: 0.11))
                    .cornerRadius(14)

                    // Option A toggles
                    VStack(spacing: 8) {
                        Toggle(isOn: $runner.directUploadEnabled) {
                            VStack(alignment: .leading) {
                                Text("Direct Unified Uploads (Patch 0037)")
                                    .font(.subheadline)
                                Text("Skip GPU blit breaks on Apple Silicon")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .disabled(runner.isRunning)

                        Divider()

                        Toggle(isOn: $runner.autoFsiEnabled) {
                            VStack(alignment: .leading) {
                                Text("Auto-FSI Raster Order Groups (Patch 0038)")
                                    .font(.subheadline)
                                Text("Use fragment shader interlock if MoltenVK supports it")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .disabled(runner.isRunning)
                    }
                    .padding(12)
                    .background(Color(white: 0.12))
                    .cornerRadius(12)

                    // Action Buttons
                    Button {
                        runner.runEverything()
                    } label: {
                        HStack {
                            if runner.isRunning {
                                ProgressView()
                                    .tint(.black)
                                    .padding(.trailing, 4)
                            } else {
                                Image(systemName: "play.fill")
                            }
                            Text(runner.isRunning ? "Running Tests..." : "Run Everything (Option A + Option B)")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(runner.isRunning ? Color.cyan.opacity(0.6) : Color.cyan)
                        .foregroundColor(.black)
                        .cornerRadius(12)
                    }
                    .disabled(runner.isRunning)

                    // Summary Cards
                    StatusCardView(
                        title: "Device & 4.5 GiB Memory",
                        detail: runner.memDetail,
                        status: runner.memStatus
                    )
                    StatusCardView(
                        title: "Option A — ReXGlue + MoltenVK (0001–0039)",
                        detail: runner.optADetail,
                        status: runner.optAStatus
                    )
                    StatusCardView(
                        title: "Option B — Native Metal Stage 1+2",
                        detail: runner.optBDetail,
                        status: runner.optBStatus
                    )
                    StatusCardView(
                        title: "Patch 0039 — Lock-Free PPC Reservations",
                        detail: runner.seqDetail,
                        status: runner.seqStatus
                    )

                    // Log Section
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Full Report Log")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Button {
                                runner.copyReport()
                            } label: {
                                Label(
                                    runner.copiedToast ? "Copied!" : "Copy Full Report",
                                    systemImage: runner.copiedToast ? "checkmark" : "doc.on.doc"
                                )
                                .font(.caption.weight(.semibold))
                            }
                            .disabled(runner.logLines.isEmpty)
                        }

                        ScrollView([.vertical, .horizontal]) {
                            Text(runner.logLines.isEmpty ? "No logs yet. Tap Run Everything above." : runner.fullReportText)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundColor(.green.opacity(0.92))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                        }
                        .frame(minHeight: 180, maxHeight: 340)
                        .background(Color.black)
                        .cornerRadius(10)
                    }
                    .padding(12)
                    .background(Color(white: 0.11))
                    .cornerRadius(12)
                }
                .padding()
            }
            .navigationBarHidden(true)
            .background(Color(white: 0.05).ignoresSafeArea())
        }
    }
}
