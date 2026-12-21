import Darwin
import Foundation
import Observation
import os

/// Combines the memory sampler, process scanner, and LLM detector into what the UI shows.
@Observable
@MainActor
final class HeadroomModel {
    static let processScanInterval: Duration = .seconds(5)

    let settings: AppSettings

    private(set) var snapshot: MemorySnapshot?
    private(set) var detection: DetectionResult = .empty
    private(set) var swapGrowing = false
    private(set) var hasScanned = false

    @ObservationIgnored private let sampler = MemorySampler()
    @ObservationIgnored private let apiClient = LLMAPIClient()
    #if !RAMRAIDER_APP_STORE
    @ObservationIgnored private let scanner = ProcessScanner()
    #endif
    @ObservationIgnored let alerts = AlertManager()
    @ObservationIgnored private var alertPolicy = AlertPolicy()
    @ObservationIgnored private var swapHistory: [(date: Date, swapUsed: Int)] = []
    @ObservationIgnored private var sampleTask: Task<Void, Never>?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var pressureSource: DispatchSourceMemoryPressure?
    @ObservationIgnored private let log = Logger(subsystem: "app.ramraider.RamRaider", category: "model")

    init(settings: AppSettings) {
        self.settings = settings
    }

    // MARK: - Derived values for the UI

    var breakdown: MemoryBreakdown? {
        snapshot.map {
            HeadroomCalculator.breakdown(
                snapshot: $0,
                llm: detection.llmUsage,
                safetyBuffer: settings.safetyBufferBytes
            )
        }
    }

    var status: HeadroomStatus {
        guard let snapshot, let breakdown else { return .good }
        return HeadroomCalculator.status(
            pressure: snapshot.pressure,
            headroom: breakdown.headroom,
            swapGrowing: swapGrowing
        )
    }

    /// Ranked "What to do" tips for running the local LLM efficiently.
    var advice: [AdviceTip] {
        guard let snapshot, let breakdown, hasScanned else { return [] }
        return LLMAdvisor.advice(for: LLMAdvisor.Input(
            snapshot: snapshot,
            breakdown: breakdown,
            swapGrowing: swapGrowing,
            llms: detection.llmEntries,
            topApps: detection.topApps
        ))
    }

    var menuBarText: String {
        guard let breakdown else { return "–" }
        if settings.showPercent {
            return ByteFormat.percent(breakdown.displayedHeadroom, of: breakdown.total)
        }
        return ByteFormat.gigabytes(breakdown.displayedHeadroom)
    }

    // MARK: - Lifecycle

    func start() {
        guard sampleTask == nil else { return }
        log.info("Starting samplers: \(self.sampler.totalBytes) bytes RAM, page size \(self.sampler.pageSize)")
        sampleNow()
        startSampleLoop()
        scanTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.scanNow()
                try? await Task.sleep(for: Self.processScanInterval)
            }
        }

        // Memory-pressure events trigger an immediate resample so the dot reacts at once.
        let source = DispatchSource.makeMemoryPressureSource(eventMask: .all, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.sampleNow() }
        }
        source.resume()
        pressureSource = source

        if settings.alertsEnabled {
            alerts.requestAuthorizationIfNeeded()
        }
    }

    /// Called when the refresh interval changes in Settings, so the new interval applies at once
    /// instead of after the current (possibly 30 s) sleep finishes.
    func refreshIntervalChanged() {
        guard sampleTask != nil else { return }
        sampleTask?.cancel()
        sampleNow()
        startSampleLoop()
    }

    private func startSampleLoop() {
        sampleTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = self?.settings.clampedRefreshInterval else { return }
                do {
                    try await Task.sleep(for: .seconds(interval))
                } catch {
                    return  // cancelled: a replacement loop (or stop()) has taken over
                }
                self?.sampleNow()
            }
        }
    }

    func stop() {
        sampleTask?.cancel()
        scanTask?.cancel()
        pressureSource?.cancel()
        sampleTask = nil
        scanTask = nil
        pressureSource = nil
    }

    func sampleNow(allowAlert: Bool = true) {
        guard let snapshot = sampler.sample() else {
            log.error("host_statistics64 failed")
            return
        }
        self.snapshot = snapshot

        swapHistory.append((snapshot.timestamp, snapshot.swapUsedBytes))
        swapHistory.removeAll { snapshot.timestamp.timeIntervalSince($0.date) > 60 }
        swapGrowing = HeadroomCalculator.isSwapGrowing(history: swapHistory, now: snapshot.timestamp)

        if allowAlert { evaluateAlerts() }
    }

    func scanNow() async {
        async let ollama = apiClient.fetchOllama()
        async let lmStudio = apiClient.fetchLMStudio()
        #if RAMRAIDER_APP_STORE
        let matcher = LLMNameMatcher(patterns: [])
        let scan = ScanResult(samples: [], unreadableCount: 0)
        #else
        let matcher = LLMNameMatcher(patterns: settings.llmPatterns)
        let ownPID = getpid()
        let scanner = self.scanner
        let scan = await Task.detached(priority: .utility) {
            scanner.scan(excluding: ownPID)
        }.value
        #endif
        let ollamaModels = await ollama
        let lmStudioModels = await lmStudio

        let result = await Task.detached(priority: .utility) {
            LLMDetector.detect(scan: scan, matcher: matcher, ollama: ollamaModels, lmStudio: lmStudioModels)
        }.value

        if result != detection { detection = result }
        hasScanned = true
    }

    private func evaluateAlerts() {
        guard settings.alertsEnabled, let snapshot, let breakdown else { return }
        let reason = alertPolicy.evaluate(
            headroom: breakdown.headroom,
            threshold: settings.alertThresholdBytes,
            pressure: snapshot.pressure,
            now: snapshot.timestamp
        )
        if let reason {
            log.notice("Posting memory alert")
            alerts.post(reason)
        }
    }
}
