// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 sangyeon.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import HiDPICore
import SwiftUI

enum MainTab: String, CaseIterable, Identifiable {
    case quickSwitch = "해상도 전환"
    case overrideConfig = "Override 설정"
    case verifyBackups = "검증 · 백업"

    var id: String { rawValue }
}

struct MainWindowView: View {
    @Bindable var viewModel: AppViewModel
    @State private var selectedTab: MainTab = .quickSwitch
    @State private var showLogs: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            displayHeader
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)

            if let d = viewModel.selectedDisplay, d.sharesModelWithSibling {
                multiMonitorNoticeBanner(d)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }

            if viewModel.needsReapplyForConnection {
                reapplyNoticeBanner
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }

            if let pending = viewModel.pendingRevert {
                pendingRevertBanner(pending)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }

            if let err = viewModel.errorBanner, viewModel.pendingRevert?.revertFailed != true {
                bannerView(text: err, tint: .red, icon: "exclamationmark.triangle.fill") {
                    viewModel.errorBanner = nil
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            } else if let status = viewModel.statusMessage, viewModel.pendingRevert?.revertFailed != true {
                bannerView(text: status, tint: .green, icon: "checkmark.circle.fill") {
                    viewModel.statusMessage = nil
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

            Picker("화면", selection: $selectedTab) {
                ForEach(MainTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            .padding(.bottom, 10)

            Divider()

            Group {
                if viewModel.displays.isEmpty && !viewModel.isLoading {
                    emptyStateView
                } else {
                    switch selectedTab {
                    case .quickSwitch:
                        QuickSwitchView(viewModel: viewModel)
                    case .overrideConfig:
                        OverrideConfigView(viewModel: viewModel)
                    case .verifyBackups:
                        VerifyAndBackupsView(viewModel: viewModel)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            logFooter
        }
    }

    private var displayHeader: some View {
        GroupBox {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "display")
                    .font(.system(size: 28, weight: .light))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 40)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        if viewModel.displays.count > 1 {
                            Picker("모니터", selection: Binding(
                                get: { viewModel.selectedDisplay?.id ?? "" },
                                set: { viewModel.selectDisplay(id: $0) }
                            )) {
                                ForEach(viewModel.displays) { d in
                                    Text(d.displayTitle).tag(d.id)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 280)
                        } else {
                            Text(viewModel.selectedDisplay?.displayTitle ?? "외장 디스플레이 검색 중...")
                                .font(.title3.weight(.semibold))
                        }

                        if let cur = viewModel.currentMode {
                            Text(cur.isHiDPI ? "HiDPI 활성" : "1x 일반")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(cur.isHiDPI ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.15))
                                .foregroundStyle(cur.isHiDPI ? Color.accentColor : Color.secondary)
                                .clipShape(Capsule())
                        }
                    }

                    if let d = viewModel.selectedDisplay {
                        HStack(spacing: 12) {
                            Label("VID \(d.vendorHex) / PID \(d.productHex)", systemImage: "cpu")
                            Label("Native \(d.nativeResolution?.formatted ?? "?")", systemImage: "aspectratio")
                            if let cgID = d.cgDisplayID {
                                Label("CG \(cgID)", systemImage: "number")
                            }
                            if let cur = viewModel.currentMode {
                                Label("현재 \(cur.logicalResolution.formatted) @ \(cur.formattedRefresh)", systemImage: "gauge")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Button {
                    Task { await viewModel.refreshAll() }
                } label: {
                    if viewModel.isLoading || viewModel.isRefreshingDetails {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("새로고침", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(viewModel.isLoading)
            }
            .padding(4)
        }
    }

    private func multiMonitorNoticeBanner(_ display: ExternalDisplay) -> some View {
        let base = "동일 모델 모니터(\(display.vendorHex)/\(display.productHex))가 여러 대 감지되었습니다. Display Override 파일은 모델 단위로 공유되므로 동일 모델 전체에 영향을 줍니다."
        let extra = display.isCGMappingAmbiguous
            ? " 시리얼 번호로 물리 화면을 1:1 특정할 수 없어 안전을 위해 실시간 해상도 전환을 잠갔습니다."
            : ""
        return HStack(spacing: 8) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.orange)
            Text(base + extra)
                .font(.caption)
            Spacer()
        }
        .padding(8)
        .background(Color.orange.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var reapplyNoticeBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "cable.connector")
                .foregroundStyle(.orange)
            Text("모니터 연결 방식(HDMI·USB-C 등)이 바뀐 것 같습니다. 저장해 둔 설정이 지금 연결에는 적용되지 않으니 Override 설정에서 다시 적용하세요.")
                .font(.caption)
            Spacer()
            if selectedTab != .overrideConfig {
                Button("Override 설정 열기") { selectedTab = .overrideConfig }
                    .controlSize(.small)
            }
        }
        .padding(8)
        .background(Color.orange.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func pendingRevertBanner(_ pending: PendingModeRevert) -> some View {
        let isFailed = pending.revertFailed
        return HStack(spacing: 12) {
            Image(systemName: isFailed ? "exclamationmark.octagon.fill" : "clock.arrow.circlepath")
                .foregroundStyle(isFailed ? .red : .orange)
            if isFailed {
                Text(pending.failureReason ?? "자동 복원 실패 — 이전 모드(\(pending.previousMode.logicalResolution.formatted) @ \(pending.previousMode.formattedRefresh)) 복구 정보가 유지되었습니다.")
                    .font(.callout.weight(.medium))
                Spacer()
                Button("복원 재시도") { viewModel.revertPendingSwitch() }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                Button("현재 상태 유지(경고 닫기)") { viewModel.acknowledgeAndDismissFailedRevert() }
                    .controlSize(.small)
            } else {
                Text("임시 전환(\(pending.newMode.logicalResolution.formatted) @ \(pending.newMode.formattedRefresh))을 영구 유지할까요? \(pending.remainingSeconds)초 후 \(pending.previousMode.logicalResolution.formatted)(으)로 자동 복원됩니다.")
                    .font(.callout.weight(.medium))
                Spacer()
                Button("유지 (영구 저장)") { viewModel.confirmPendingSwitch() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                Button("되돌리기") { viewModel.revertPendingSwitch() }
                    .controlSize(.small)
            }
        }
        .padding(10)
        .background((isFailed ? Color.red : Color.orange).opacity(0.14))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke((isFailed ? Color.red : Color.orange).opacity(0.45), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func bannerView(text: String, tint: Color, icon: String, onDismiss: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(tint)
            Text(text)
                .font(.callout)
                .textSelection(.enabled)
            Spacer()
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .background(tint.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label("외장 디스플레이 없음", systemImage: "display.trianglebadge.exclamationmark")
        } description: {
            Text("외장 모니터 연결·전원 상태를 확인한 뒤 새로고침하세요.")
        } actions: {
            Button("다시 검색") {
                Task { await viewModel.refreshAll() }
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var logFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button {
                    showLogs.toggle()
                } label: {
                    Label("활동 로그 (\(viewModel.activityLogs.count))", systemImage: showLogs ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.plain)

                if let latest = viewModel.activityLogs.first {
                    Text(latest.message)
                        .font(.caption)
                        .foregroundStyle(latest.isError ? .red : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer()
                Text("v\(HiDPIConstants.toolVersion) · by \(HiDPIConstants.author)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            if showLogs {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(viewModel.activityLogs) { entry in
                            HStack(alignment: .top, spacing: 8) {
                                Text(entry.timestamp, style: .time)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Text(entry.message)
                                    .font(.caption2)
                                    .foregroundStyle(entry.isError ? .red : .primary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 110)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
