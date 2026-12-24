// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 sangyeon.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import Foundation
import Observation

public struct PendingModeRevert: Identifiable, Sendable, Equatable {
    public let id: UUID
    public var displayID: UInt32
    public let vendorID: Int?
    public let productID: Int?
    public let serialNumber: UInt32?
    public let previousMode: DisplayModeInfo
    public let newMode: DisplayModeInfo
    public var remainingSeconds: Int
    public var revertFailed: Bool
    public var isDeviceDisconnected: Bool
    public var failureReason: String?

    public init(
        id: UUID = UUID(),
        displayID: UInt32,
        vendorID: Int?,
        productID: Int?,
        serialNumber: UInt32?,
        previousMode: DisplayModeInfo,
        newMode: DisplayModeInfo,
        remainingSeconds: Int,
        revertFailed: Bool = false,
        isDeviceDisconnected: Bool = false,
        failureReason: String? = nil
    ) {
        self.id = id
        self.displayID = displayID
        self.vendorID = vendorID
        self.productID = productID
        self.serialNumber = serialNumber
        self.previousMode = previousMode
        self.newMode = newMode
        self.remainingSeconds = remainingSeconds
        self.revertFailed = revertFailed
        self.isDeviceDisconnected = isDeviceDisconnected
        self.failureReason = failureReason
    }
}

public struct ActivityLogEntry: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public let timestamp: Date
    public let message: String
    public let isError: Bool

    public init(timestamp: Date = Date(), message: String, isError: Bool = false) {
        self.timestamp = timestamp
        self.message = message
        self.isError = isError
    }
}

private final class TaskSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?

    func replace(with newTask: Task<Void, Never>?) {
        lock.lock()
        let old = task
        task = newTask
        lock.unlock()
        old?.cancel()
    }

    func cancel() {
        replace(with: nil)
    }
}

@MainActor
@Observable
public final class AppViewModel {
    private static let targetsDefaultsKey = "hidpi.override.targets.v1"
    private static let includeNativeKey = "hidpi.override.includeNative.v1"
    private static let flag1Key = "hidpi.override.flag1.v1"

    public typealias DetectorClosure = @Sendable (DisplayGraphicsProviding) -> (displays: [ExternalDisplay], warnings: [String])
    public typealias DetailLoadHook = @Sendable (ExternalDisplay) async -> Void

    public var displays: [ExternalDisplay] = []
    public var selectedDisplayID: String?
    public var modes: [DisplayModeInfo] = []
    public var currentMode: DisplayModeInfo?
    public var existingOverride: ExistingOverrideInfo?
    public var conflictReport: ConflictReport?
    public var verifyReport: VerifyReport?
    public var backups: [BackupFileInfo] = []

    public var targets: [TargetResolutionItem] = [] {
        didSet {
            saveSettings()
            if !isLoadingSettings {
                rebuildPreview()
                recomputeVerifyReportFromCurrentState()
            }
        }
    }
    public var includeNative: Bool = true {
        didSet {
            saveSettings()
            rebuildPreview()
        }
    }
    public var flag1: UInt32 = HiDPIConstants.defaultFlag1 {
        didSet {
            saveSettings()
            rebuildPreview()
        }
    }
    public var maxBackingWidth: Int = HiDPIConstants.defaultMaxBackingWidth {
        didSet { rebuildPreview() }
    }
    public var allowForceOverwrite: Bool = false

    public var isLoading: Bool = false
    public var isRefreshingDetails: Bool = false
    public var loadedDetailsDisplayID: String?
    public var isApplying: Bool = false
    public var statusMessage: String?
    public var errorBanner: String?
    public var activityLogs: [ActivityLogEntry] = []
    public var pendingRevert: PendingModeRevert?

    public let overridesRoot: String
    public let systemOverridesRoot: String
    public let backupRoot: String

    private let cgService: DisplayGraphicsProviding
    private let detector: DetectorClosure
    private let privilegedRunner: PrivilegedExecuting
    private let checkKnownTools: Bool
    private let userDefaults: UserDefaults
    private let revertCountdownSeconds: Int
    private let revertTickNanoseconds: UInt64
    private let hotplugDebounceNanoseconds: UInt64
    private let detailLoadHook: DetailLoadHook?

    private let hotplugTask = TaskSlot()
    private let revertTask = TaskSlot()
    private let detailTask = TaskSlot()

    private let debounceTask = TaskSlot()
    @ObservationIgnored private var refreshGeneration: UInt64 = 0
    @ObservationIgnored private var detailLoadGeneration: UInt64 = 0
    @ObservationIgnored private var isBootstrapped = false
    @ObservationIgnored private var isLoadingSettings = false
    @ObservationIgnored private var lastBootTime: Date?
    @ObservationIgnored private var previewTimestamp = Date()
    @ObservationIgnored private var previewPlistData: Data?
    public private(set) var previewDecodedEntries: [DecodedScaleEntry] = []
    public private(set) var targetValidations: [Resolution: TargetValidationResult] = [:]
    public private(set) var previewPlistXML = ""
    public private(set) var previewCommandLines: [String] = []

    public init(
        cgService: DisplayGraphicsProviding = CoreGraphicsService(),
        detector: @escaping DetectorClosure = { DisplayDetector.detectExternalDisplays(cgService: $0) },
        privilegedRunner: PrivilegedExecuting? = nil,
        overridesRoot: String = HiDPIConstants.overridesRoot,
        systemOverridesRoot: String = HiDPIConstants.systemOverridesRoot,
        backupRoot: String = HiDPIConstants.backupRoot,
        checkKnownTools: Bool = true,
        userDefaults: UserDefaults = .standard,
        notificationCenter: NotificationCenter = .default,
        screenChangeNotificationName: Notification.Name? = nil,
        autoRefreshOnInit: Bool = true,
        revertCountdownSeconds: Int = 15,
        revertTickNanoseconds: UInt64 = 1_000_000_000,
        hotplugDebounceNanoseconds: UInt64 = 350_000_000,
        detailLoadHook: DetailLoadHook? = nil
    ) {
        self.cgService = cgService
        self.detector = detector
        self.overridesRoot = overridesRoot
        self.systemOverridesRoot = systemOverridesRoot
        self.backupRoot = backupRoot
        self.privilegedRunner = privilegedRunner ?? LivePrivilegedExecutor(overridesRoot: overridesRoot, backupRoot: backupRoot)
        self.checkKnownTools = checkKnownTools
        self.userDefaults = userDefaults
        self.revertCountdownSeconds = max(1, revertCountdownSeconds)
        self.revertTickNanoseconds = revertTickNanoseconds
        self.hotplugDebounceNanoseconds = hotplugDebounceNanoseconds
        self.detailLoadHook = detailLoadHook

        loadSettings()
        rebuildPreview()
        if let screenChangeNotificationName {
            startHotplugObserver(center: notificationCenter, name: screenChangeNotificationName)
        }
        if autoRefreshOnInit {
            Task { await refreshAll() }
        }
    }

    deinit {
        hotplugTask.cancel()
        debounceTask.cancel()
        revertTask.cancel()
        detailTask.cancel()
    }

    public var selectedDisplay: ExternalDisplay? {
        if let selectedDisplayID, let found = displays.first(where: { $0.id == selectedDisplayID }) {
            return found
        }
        return displays.first
    }

    public var enabledTargetResolutions: [Resolution] {
        targets.filter(\.isEnabled).map(\.resolution)
    }

    public var disabledTargetResolutions: [Resolution] {
        targets.filter { !$0.isEnabled }.map(\.resolution)
    }

    // Rebuild only on input changes. SwiftUI redraws never touch disk or serialize a plist.
    private func rebuildPreview() {
        guard !isLoadingSettings else { return }
        let display = selectedDisplay
        let validations = OverrideStore.validateTargets(
            targets.map(\.resolution), native: display?.nativeResolution, maxBackingWidth: maxBackingWidth,
            exposed: Set(modes.filter { $0.isHiDPI && $0.isUsableForDesktopGUI }.map(\.logicalResolution))
        )
        targetValidations = Dictionary(validations.map { ($0.target, $0) }, uniquingKeysWith: { first, _ in first })
        let enabled = enabledTargetResolutions
        guard let display, display.vendorID != nil, display.productID != nil, !enabled.isEmpty else {
            previewDecodedEntries = []
            previewPlistData = nil
            previewPlistXML = "(대상 디스플레이 ID 확인 및 최소 1개 이상의 해상도 선택 필요)"
            return
        }
        let entries = ScaleResolutionCodec.buildEntries(
            targets: enabled, native: display.nativeResolution, flag1: flag1, includeNative: includeNative
        )
        previewDecodedEntries = entries.map(ScaleResolutionCodec.decodeEntry)
        let dict = ScaleResolutionCodec.buildPlistDictionary(
            display: display, entries: entries, targets: enabled, flag1: flag1, generatedAt: previewTimestamp
        )
        previewPlistData = try? ScaleResolutionCodec.serializeXMLPlist(dict)
        previewPlistXML = previewPlistData.map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    private func buildCommandPreview() -> [String] {
        guard let display = selectedDisplay, let vid = display.vendorID, let pid = display.productID,
              hasVerifiedDetailSnapshot, let existing = existingOverride else { return [] }
        let paths = OverrideStore.overridePaths(vendorID: vid, productID: pid, root: overridesRoot)
        guard let plan = try? PrivilegedExecutor.buildApplyPlan(
            tempPlistPath: "<생성된 임시 plist>",
            vendorDir: paths.vendorDir,
            overridePath: paths.filePath,
            existing: existing,
            overridesRoot: overridesRoot,
            backupRoot: backupRoot,
            date: previewTimestamp
        ) else {
            return []
        }
        return plan.formattedSudoLines
    }

    private var hasVerifiedDetailSnapshot: Bool {
        guard let display = selectedDisplay else { return false }
        return !isRefreshingDetails
            && loadedDetailsDisplayID == display.id
            && existingOverride != nil
    }

    private var canModifyOverride: Bool {
        guard !isApplying, !isLoading, pendingRevert == nil, hasVerifiedDetailSnapshot,
              let existingOverride else { return false }
        return allowForceOverwrite || !(existingOverride.requiresForce || conflictReport?.hasForeignOverride == true)
    }

    public var canApply: Bool { canModifyOverride && previewPlistData != nil }
    public var canRevert: Bool { canModifyOverride && existingOverride?.exists == true }
    public var canRestoreBackup: Bool { canModifyOverride }

    /// The saved Override belongs to another connection of this monitor, so macOS is not using it now.
    public var needsReapplyForConnection: Bool {
        hasVerifiedDetailSnapshot
            && existingOverride?.exists == false
            && conflictReport?.otherConnectionFile != nil
    }

    public var isModeSwitchBlocked: Bool {
        isApplying || pendingRevert?.revertFailed == true || selectedDisplay?.isCGMappingAmbiguous == true
    }

    public var quickSwitchHiDPIModes: [DisplayModeInfo] {
        let usable = modes.filter { $0.isHiDPI && $0.isUsableForDesktopGUI }
        return Dictionary(grouping: usable, by: \.logicalResolution).values.compactMap {
            DisplayModeInfo.preferredModes($0, current: currentMode).first
        }.sorted { $0.logicalResolution > $1.logicalResolution }
    }

    // MARK: - Refresh & Selection

    public func refreshAll(preserveErrorBanner: Bool = false) async {
        refreshGeneration &+= 1
        let myRefreshGen = refreshGeneration
        isLoading = true
        if !preserveErrorBanner && pendingRevert?.revertFailed != true {
            errorBanner = nil
        }

        let cg = cgService
        let detectFn = detector

        let detected = await Task.detached(priority: .userInitiated) {
            detectFn(cg)
        }.value

        guard myRefreshGen == refreshGeneration else { return }

        displays = detected.displays
        for w in detected.warnings {
            appendLog(w, isError: true)
        }

        if !displays.contains(where: { $0.id == selectedDisplayID }) {
            allowForceOverwrite = false
            selectedDisplayID = displays.first?.id
        }

        reconcilePendingRevertWithDetectedDisplays(detected.displays)
        await refreshSelectedDisplayDetails()

        if myRefreshGen == refreshGeneration {
            isLoading = false
            if !isBootstrapped {
                isBootstrapped = true
                appendLog("초기 스캔 완료: 외장 디스플레이 \(displays.count)대")
            }
        }
    }

    public func selectDisplay(id: String) {
        guard !isApplying, id != selectedDisplayID, displays.contains(where: { $0.id == id }) else { return }
        if let pending = pendingRevert, !pending.revertFailed {
            revertPendingSwitch()
            if pendingRevert?.revertFailed == true {
                // Keep focus on the display whose revert failed so user sees recovery controls
                return
            }
        }

        // Invalidate prior in-flight detail loads and block writes until the new display finishes loading
        detailLoadGeneration &+= 1
        detailTask.cancel()
        selectedDisplayID = id
        allowForceOverwrite = false
        isRefreshingDetails = true
        clearDetails()

        let task = Task<Void, Never> { @MainActor [weak self] in
            guard let self else { return }
            await self.refreshSelectedDisplayDetails()
        }
        detailTask.replace(with: task)
    }

    private func clearDetails() {
        loadedDetailsDisplayID = nil
        modes = []
        currentMode = nil
        existingOverride = nil
        conflictReport = nil
        verifyReport = nil
        backups = []
        previewCommandLines = []
        rebuildPreview()
    }

    public func refreshSelectedDisplayDetails() async {
        previewCommandLines = []
        detailLoadGeneration &+= 1
        let myGen = detailLoadGeneration

        guard let display = selectedDisplay else {
            isRefreshingDetails = false
            clearDetails()
            return
        }

        isRefreshingDetails = true
        if let loadedDetailsDisplayID, loadedDetailsDisplayID != display.id { clearDetails() }

        let cg = cgService
        let ovRoot = overridesRoot
        let sysOvRoot = systemOverridesRoot
        let bkRoot = backupRoot
        let checkTools = checkKnownTools
        let hook = detailLoadHook

        let details = await Task.detached(priority: .userInitiated) { () -> (
            modes: [DisplayModeInfo],
            current: DisplayModeInfo?,
            existing: ExistingOverrideInfo?,
            conflict: ConflictReport?,
            backups: [BackupFileInfo],
            bootTime: Date?
        ) in
            if let hook {
                await hook(display)
            }
            let modes = display.cgDisplayID.map { cg.modes(for: $0) } ?? []
            let current = display.cgDisplayID.flatMap { cg.currentMode(for: $0) }
            let boot = VerifyEngine.systemBootTime()
            let existing: ExistingOverrideInfo?
            let conflict: ConflictReport?
            let backups: [BackupFileInfo]
            if let vid = display.vendorID, let pid = display.productID {
                let path = OverrideStore.overridePaths(vendorID: vid, productID: pid, root: ovRoot).filePath
                let ex = OverrideStore.loadExisting(at: path)
                existing = ex
                conflict = OverrideStore.detectConflicts(
                    display: display,
                    existing: ex,
                    overridesRoot: ovRoot,
                    systemOverridesRoot: sysOvRoot,
                    checkTools: checkTools
                )
                backups = OverrideStore.listBackups(vendorID: vid, productID: pid, backupRoot: bkRoot)
            } else {
                existing = nil
                conflict = nil
                backups = []
            }
            return (modes, current, existing, conflict, backups, boot)
        }.value

        // Discard stale out-of-order response if selection or generation moved on
        guard myGen == detailLoadGeneration, selectedDisplay?.id == display.id else {
            return
        }

        lastBootTime = details.bootTime
        modes = details.modes
        currentMode = details.current
        existingOverride = details.existing
        conflictReport = details.conflict
        backups = details.backups
        loadedDetailsDisplayID = display.id
        isRefreshingDetails = false
        previewTimestamp = Date()
        rebuildPreview()
        previewCommandLines = buildCommandPreview()
        recomputeVerifyReportFromCurrentState()
    }

    private func recomputeVerifyReportFromCurrentState() {
        guard let display = selectedDisplay, loadedDetailsDisplayID == display.id else { return }
        verifyReport = VerifyEngine.report(
            display: display, targets: enabledTargetResolutions, disabledTargets: disabledTargetResolutions,
            modes: modes, currentMode: currentMode, existing: existingOverride, bootTime: lastBootTime, spHit: display
        )
    }

    // MARK: - Target Resolution Editing

    @discardableResult
    public func addCustomTarget(_ text: String) -> Bool {
        guard let parsed = Resolution.parse(text) else {
            errorBanner = "해상도 형식이 올바르지 않습니다. (예: 3200x1340)"
            return false
        }
        if let idx = targets.firstIndex(where: { $0.resolution == parsed }) {
            targets[idx].isEnabled = true
            statusMessage = "\(parsed.formatted) 항목이 이미 있어 활성화했습니다."
            return true
        }
        targets = (targets + [TargetResolutionItem(resolution: parsed)]).sorted { $0.resolution < $1.resolution }
        appendLog("사용자 해상도 추가: \(parsed.formatted)")
        if pendingRevert?.revertFailed != true {
            errorBanner = nil
        }
        return true
    }

    public func removeTarget(_ item: TargetResolutionItem) {
        targets.removeAll { $0.id == item.id }
    }

    public func resetDefaultTargets() {
        targets = HiDPIConstants.defaultTargets.map { TargetResolutionItem(resolution: $0, isEnabled: true) }
        includeNative = true
        flag1 = HiDPIConstants.defaultFlag1
        appendLog("목표 해상도를 기본값(4종)으로 초기화했습니다.")
    }

    // MARK: - Live Mode Switching (.forAppOnly Trial -> .permanently on Confirm)

    public func switchToMode(_ mode: DisplayModeInfo) {
        guard var display = selectedDisplay else {
            errorBanner = "선택된 외장 디스플레이가 없습니다."
            return
        }
        guard !display.isCGMappingAmbiguous else {
            errorBanner = "동일 모델 모니터 여러 대의 화면 식별이 모호하여 실시간 전환을 차단했습니다."
            appendLog("모호한 다중 동일 모델 매핑으로 모드 전환 차단", isError: true)
            return
        }
        guard !isModeSwitchBlocked else { return }
        guard let did = display.cgDisplayID else {
            errorBanner = "활성 CoreGraphics 디스플레이 ID가 없습니다."
            return
        }

        let live = cgService.onlineExternalDisplayInfos()
        guard let device = Self.identify(vendor: display.vendorID, product: display.productID,
                                         serial: display.serialNumber, in: live), device.id == did else {
            errorBanner = "화면 연결 정보를 확인할 수 없어 전환을 중단했습니다. 새로고침 후 다시 시도하세요."
            return
        }
        if device.serialNumber > 0 { display.serialNumber = device.serialNumber }
        if let pending = pendingRevert {
            guard pending.displayID == did, matchReconnectedCGDisplay(for: pending, in: live)?.id == did,
                  !pending.previousMode.matches(mode) else {
                revertPendingSwitch()
                return
            }
        }
        let liveCurrent = cgService.currentMode(for: did)
        if mode.matches(liveCurrent) { return }
        let safePrevious = pendingRevert?.previousMode ?? liveCurrent
        guard let safePrevious else {
            errorBanner = "현재 활성 디스플레이 모드를 확인할 수 없어 안전을 위해 전환을 중단했습니다."
            appendLog("직전 모드 미확보로 전환 중단", isError: true)
            return
        }

        do {
            // Trial phase uses .forAppOnly so app exit / crash drops temporary config automatically
            try cgService.switchMode(displayID: did, to: mode, persistence: .forAppOnly)
            guard let verified = cgService.currentMode(for: did), verified.matches(mode) else {
                // Replace any older trial before rollback. A failed rollback is recovery-only.
                revertTask.cancel()
                pendingRevert = PendingModeRevert(
                    displayID: did, vendorID: display.vendorID, productID: display.productID,
                    serialNumber: display.serialNumber, previousMode: safePrevious, newMode: mode, remainingSeconds: 0
                )
                revertPendingSwitch()
                if pendingRevert == nil {
                    errorBanner = "요청한 모드(\(mode.logicalResolution.formatted))를 확인할 수 없어 이전 해상도로 복원했습니다."
                    appendLog("전환 후 적용 모드 불일치로 롤백", isError: true)
                }
                return
            }

            currentMode = verified
            errorBanner = nil
            statusMessage = nil
            let kind = verified.isHiDPI ? "HiDPI" : "1x"
            appendLog("임시 모드 전환(.forAppOnly): \(verified.logicalResolution.formatted) (\(kind), \(verified.formattedRefresh))")
            recomputeVerifyReportFromCurrentState()
            if !safePrevious.matches(verified) {
                startRevertCountdown(display: display, displayID: did, previous: safePrevious, newMode: verified)
            }
        } catch {
            errorBanner = error.localizedDescription
            appendLog("모드 전환 실패: \(error.localizedDescription)", isError: true)
        }
    }

    public func confirmPendingSwitch() {
        guard let pending = pendingRevert else { return }
        guard !isApplying, !pending.isDeviceDisconnected, !pending.revertFailed else { return }
        guard matchReconnectedCGDisplay(for: pending, in: cgService.onlineExternalDisplayInfos())?.id == pending.displayID else {
            markDisconnected(pending)
            return
        }
        guard pending.newMode.matches(cgService.currentMode(for: pending.displayID)) else {
            errorBanner = "현재 화면이 시험 모드와 달라 영구 저장하지 않았습니다."
            return
        }

        do {
            try cgService.switchMode(displayID: pending.displayID, to: pending.newMode, persistence: .permanently)
            guard let verified = cgService.currentMode(for: pending.displayID),
                  verified.matches(pending.newMode)
            else {
                errorBanner = "영구 적용 후 모드 재확인에 실패했습니다. 다시 시도하거나 되돌리기를 누르세요."
                appendLog("영구 적용 재확인 실패", isError: true)
                return
            }
            revertTask.cancel()
            pendingRevert = nil
            currentMode = verified
            errorBanner = nil
            statusMessage = "\(verified.logicalResolution.formatted) @ \(verified.formattedRefresh) 유지(영구 저장) 완료"
            appendLog("새 해상도 영구 저장(.permanently): \(verified.logicalResolution.formatted)")
            recomputeVerifyReportFromCurrentState()
            scheduleRefresh()
        } catch {
            errorBanner = "영구 저장 실패: \(error.localizedDescription)"
            appendLog("영구 저장 실패: \(error.localizedDescription)", isError: true)
        }
    }

    public func revertPendingSwitch() {
        guard var pending = pendingRevert else { return }
        revertTask.cancel()

        guard let matched = matchReconnectedCGDisplay(for: pending, in: cgService.onlineExternalDisplayInfos()) else {
            markDisconnected(pending)
            scheduleRefresh()
            return
        }
        pending.displayID = matched.id
        pending.isDeviceDisconnected = false

        do {
            try cgService.switchMode(displayID: pending.displayID, to: pending.previousMode, persistence: .forAppOnly)
            guard let verified = cgService.currentMode(for: pending.displayID),
                  verified.matches(pending.previousMode)
            else {
                throw DisplaySwitchError.modeNotFound(
                    "복원 요청 후 현재 모드가 \(pending.previousMode.logicalResolution.formatted)와 일치하지 않습니다."
                )
            }

            pendingRevert = nil
            if selectedDisplay?.cgDisplayID == pending.displayID { currentMode = verified }
            errorBanner = nil
            statusMessage = "이전 해상도(\(verified.logicalResolution.formatted) @ \(verified.formattedRefresh))로 복원했습니다."
            appendLog("해상도 복원 완료: \(verified.logicalResolution.formatted)")
            recomputeVerifyReportFromCurrentState()
            scheduleRefresh()
        } catch {
            pending.remainingSeconds = 0
            pending.revertFailed = true
            let msg = "자동 복원 실패(\(error.localizedDescription)) — 복구 정보(\(pending.previousMode.logicalResolution.formatted) @ \(pending.previousMode.formattedRefresh))를 유지합니다. '복원 재시도'를 누르세요."
            pending.failureReason = msg
            pendingRevert = pending
            errorBanner = msg
            statusMessage = nil
            appendLog("해상도 복원 실패: \(error.localizedDescription)", isError: true)
            scheduleRefresh()
        }
    }

    public func acknowledgeAndDismissFailedRevert() {
        guard pendingRevert?.revertFailed == true else { return }
        revertTask.cancel()
        pendingRevert = nil
        errorBanner = nil
        statusMessage = "복원 실패 경고를 닫았습니다."
        appendLog("사용자가 복원 실패 경고를 확인 후 닫음")
    }

    /// Synchronously reverts any unconfirmed trial mode before the app terminates.
    public func prepareForTermination() {
        guard let pending = pendingRevert else { return }
        revertTask.cancel()
        if let matched = matchReconnectedCGDisplay(for: pending, in: cgService.onlineExternalDisplayInfos()) {
            try? cgService.switchMode(displayID: matched.id, to: pending.previousMode, persistence: .forAppOnly)
        }
        pendingRevert = nil
    }

    private func startRevertCountdown(
        display: ExternalDisplay,
        displayID: UInt32,
        previous: DisplayModeInfo,
        newMode: DisplayModeInfo
    ) {
        let totalSeconds = revertCountdownSeconds
        let tickNs = revertTickNanoseconds
        let pending = PendingModeRevert(
            displayID: displayID,
            vendorID: display.vendorID,
            productID: display.productID,
            serialNumber: display.serialNumber,
            previousMode: previous,
            newMode: newMode,
            remainingSeconds: totalSeconds
        )
        let revertID = pending.id
        pendingRevert = pending

        let countdown = Task { @MainActor [weak self] in
            for remaining in stride(from: totalSeconds - 1, through: 0, by: -1) {
                try? await Task.sleep(nanoseconds: tickNs)
                if Task.isCancelled { return }
                guard let self,
                      let active = self.pendingRevert,
                      active.id == revertID,
                      !active.revertFailed
                else {
                    return
                }
                if remaining == 0 {
                    self.revertPendingSwitch()
                    return
                }
                self.pendingRevert?.remainingSeconds = remaining
            }
        }
        revertTask.replace(with: countdown)
    }

    // A CG ID can be reused. A known serial must never match an unknown one.
    private static func identify(
        vendor: Int?, product: Int?, serial: UInt32?, in devices: [CGExternalDisplayInfo]
    ) -> CGExternalDisplayInfo? {
        guard let vendor, let product, vendor > 0, product > 0 else { return nil }
        let matches = devices.filter {
            $0.vendor == vendor && $0.model == product &&
                (serial == nil || (serial == $0.serialNumber && $0.serialNumber > 0))
        }
        return matches.count == 1 ? matches[0] : nil
    }

    private func matchReconnectedCGDisplay(
        for pending: PendingModeRevert, in externals: [CGExternalDisplayInfo]
    ) -> CGExternalDisplayInfo? {
        Self.identify(vendor: pending.vendorID, product: pending.productID, serial: pending.serialNumber, in: externals)
    }

    private func markDisconnected(_ trial: PendingModeRevert) {
        revertTask.cancel()
        var pending = trial
        pending.remainingSeconds = 0
        pending.isDeviceDisconnected = true
        pending.revertFailed = true
        let msg = "복원 대상 모니터를 식별할 수 없습니다. 연결 확인 후 ‘복원 재시도’를 누르세요."
        pending.failureReason = msg
        pendingRevert = pending
        errorBanner = msg
        statusMessage = nil
        if !trial.isDeviceDisconnected { appendLog(msg, isError: true) }
    }

    private func reconcilePendingRevertWithDetectedDisplays(_ detected: [ExternalDisplay]) {
        guard var pending = pendingRevert else { return }
        let candidates = detected.compactMap { display -> CGExternalDisplayInfo? in
            guard let id = display.cgDisplayID, let vendor = display.vendorID, let model = display.productID,
                  !display.isCGMappingAmbiguous else { return nil }
            return .init(id: id, vendor: vendor, model: model, serialNumber: display.serialNumber ?? 0)
        }
        guard let match = matchReconnectedCGDisplay(for: pending, in: candidates) else {
            markDisconnected(pending)
            return
        }
        guard pending.isDeviceDisconnected || pending.displayID != match.id else { return }
        pending.displayID = match.id
        pending.isDeviceDisconnected = false
        if pending.revertFailed {
            let msg = "모니터가 다시 연결되었습니다. ‘복원 재시도’를 눌러 이전 해상도로 되돌리세요."
            pending.failureReason = msg
            errorBanner = msg
        }
        pendingRevert = pending
        appendLog("복원 대상 모니터 재연결 확인 (ID \(match.id))")
    }

    // MARK: - Privileged Override Actions

    public func applyOverride() async {
        guard canApply else { return }
        previewTimestamp = Date()
        rebuildPreview()
        guard let data = previewPlistData else { return }
        await performOverrideAction("Override 적용 시작") { runner, display, existing, force in
            runner.applyOverride(plistData: data, display: display, expectedExisting: existing, allowForce: force)
        }
    }

    public func revertOverride() async {
        guard canRevert else { return }
        await performOverrideAction("Override 백업 후 삭제 시작") { runner, display, existing, force in
            runner.revertOverride(display: display, expectedExisting: existing, allowForce: force)
        }
    }

    public func restoreBackup(_ backup: BackupFileInfo) async {
        guard canRestoreBackup else { return }
        await performOverrideAction("백업 복원 시작: \(backup.fileName)") { runner, display, existing, force in
            runner.restoreBackup(backupFilePath: backup.path, display: display, expectedExisting: existing, allowForce: force)
        }
    }

    private func performOverrideAction(
        _ title: String,
        run: @escaping @Sendable (PrivilegedExecuting, ExternalDisplay, ExistingOverrideInfo, Bool) -> PrivilegedResult
    ) async {
        guard let display = selectedDisplay, let existing = existingOverride, canModifyOverride else { return }
        let force = allowForceOverwrite
        let runner = privilegedRunner
        isApplying = true
        defer { isApplying = false }
        errorBanner = nil
        statusMessage = "관리자 인증 대기 중..."
        appendLog(title)
        let result = await Task.detached(priority: .userInitiated) {
            run(runner, display, existing, force)
        }.value
        handlePrivilegedResult(result)
        await refreshSelectedDisplayDetails()
    }

    private func handlePrivilegedResult(_ result: PrivilegedResult) {
        if result.succeeded {
            statusMessage = result.message
            if pendingRevert?.revertFailed != true {
                errorBanner = nil
            }
            allowForceOverwrite = false
            appendLog(result.message)
        } else if result.cancelled {
            statusMessage = result.message
            appendLog(result.message)
        } else {
            errorBanner = result.message
            statusMessage = nil
            appendLog(result.message, isError: true)
        }
    }

    // MARK: - Persistence & Hotplug

    private func loadSettings() {
        isLoadingSettings = true
        defer { isLoadingSettings = false }
        let decoded = userDefaults.data(forKey: Self.targetsDefaultsKey).flatMap {
            try? JSONDecoder().decode([TargetResolutionItem].self, from: $0)
        } ?? []
        var seen = Set<Resolution>()
        let cleaned = decoded.compactMap { item -> TargetResolutionItem? in
            guard item.resolution.isValidTarget, seen.insert(item.resolution).inserted else { return nil }
            return TargetResolutionItem(resolution: item.resolution, isEnabled: item.isEnabled)
        }
        targets = cleaned.isEmpty ? HiDPIConstants.defaultTargets.map { TargetResolutionItem(resolution: $0) } : cleaned
        if userDefaults.object(forKey: Self.includeNativeKey) != nil {
            includeNative = userDefaults.bool(forKey: Self.includeNativeKey)
        }
        if let stored = nonBoolInt(userDefaults.object(forKey: Self.flag1Key)),
           let flag = UInt32(exactly: stored), flag == 1 || flag == HiDPIConstants.defaultFlag1 {
            flag1 = flag
        }
    }

    private func saveSettings() {
        guard !isLoadingSettings else { return }
        if let encoded = try? JSONEncoder().encode(targets) {
            userDefaults.set(encoded, forKey: Self.targetsDefaultsKey)
        }
        userDefaults.set(includeNative, forKey: Self.includeNativeKey)
        userDefaults.set(Int(flag1), forKey: Self.flag1Key)
    }

    private func startHotplugObserver(center: NotificationCenter, name: Notification.Name) {
        let stream = center.notifications(named: name)
        let observer = Task { @MainActor [weak self] in
            for await _ in stream {
                guard let self, !Task.isCancelled else { return }
                self.scheduleRefresh()
            }
        }
        hotplugTask.replace(with: observer)
    }

    private func scheduleRefresh() {
        let delay = hotplugDebounceNanoseconds
        debounceTask.replace(with: Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            guard !Task.isCancelled else { return }
            await self?.refreshAll(preserveErrorBanner: true)
        })
    }

    public func appendLog(_ message: String, isError: Bool = false) {
        activityLogs.insert(ActivityLogEntry(timestamp: Date(), message: message, isError: isError), at: 0)
        if activityLogs.count > 100 {
            activityLogs.removeLast(activityLogs.count - 100)
        }
    }
}
