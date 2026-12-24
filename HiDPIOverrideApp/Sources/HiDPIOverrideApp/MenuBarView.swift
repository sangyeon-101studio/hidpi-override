// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 sangyeon.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import AppKit
import HiDPICore
import SwiftUI

struct MenuBarView: View {
    @Bindable var viewModel: AppViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerSection

            if let pending = viewModel.pendingRevert {
                pendingRevertStrip(pending)
            }

            if let err = viewModel.errorBanner, viewModel.pendingRevert?.revertFailed != true {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            }

            Divider()

            quickModesSection

            Divider()

            HStack(spacing: 8) {
                Button {
                    AppDelegate.showMainWindow()
                } label: {
                    Label("관리 창 열기", systemImage: "macwindow")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    Task { await viewModel.refreshAll() }
                } label: {
                    Label("새로고침", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .disabled(viewModel.isLoading)

                Spacer()

                Button("종료") {
                    NSApp.terminate(nil)
                }
                .controlSize(.small)
            }

            HStack {
                Text("\(HiDPIConstants.appName) v\(HiDPIConstants.toolVersion)")
                Spacer()
                Text("Created by \(HiDPIConstants.author)")
            }
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(width: 340)
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "display")
                    .foregroundStyle(.secondary)
                Text(viewModel.selectedDisplay?.displayTitle ?? "외장 디스플레이 없음")
                    .font(.headline)
                Spacer()
                if let cur = viewModel.currentMode {
                    Text(cur.isHiDPI ? "HiDPI" : "1x")
                        .font(.caption2.bold())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(cur.isHiDPI ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.15))
                        .foregroundStyle(cur.isHiDPI ? Color.accentColor : Color.secondary)
                        .clipShape(Capsule())
                }
            }

            if let cur = viewModel.currentMode {
                Text("\(cur.logicalResolution.formatted) @ \(cur.formattedRefresh)  ·  백킹 \(cur.backingResolution.formatted)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if viewModel.needsReapplyForConnection {
                Text("연결 방식이 바뀌어 저장한 설정이 빠졌습니다. 관리 창의 Override 설정에서 다시 적용하세요.")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
            if viewModel.selectedDisplay?.isCGMappingAmbiguous == true {
                Text("동일 모델 다중 모니터 식별이 모호하여 실시간 전환이 잠겼습니다.")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
    }

    private func pendingRevertStrip(_ pending: PendingModeRevert) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if pending.revertFailed {
                Text(pending.failureReason ?? "자동 복원 실패 — 복구 대상: \(pending.previousMode.logicalResolution.formatted) @ \(pending.previousMode.formattedRefresh)")
                    .font(.caption.bold())
                    .foregroundStyle(.red)
                HStack {
                    Button("복원 재시도") { viewModel.revertPendingSwitch() }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .controlSize(.mini)
                    Button("현재 상태 유지") { viewModel.acknowledgeAndDismissFailedRevert() }
                        .controlSize(.mini)
                }
            } else {
                Text("\(pending.remainingSeconds)초 후 \(pending.previousMode.logicalResolution.formatted)(으)로 자동 복원됩니다.")
                    .font(.caption.bold())
                HStack {
                    Button("유지") { viewModel.confirmPendingSwitch() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.mini)
                    Button("되돌리기") { viewModel.revertPendingSwitch() }
                        .controlSize(.mini)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background((pending.revertFailed ? Color.red : Color.orange).opacity(0.15))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var quickModesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("빠른 HiDPI 전환")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            let modes = viewModel.quickSwitchHiDPIModes
            if modes.isEmpty {
                Text("노출된 HiDPI 모드가 없습니다.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(modes) { mode in
                            let isCurrent = mode.matches(viewModel.currentMode)
                            Button {
                                viewModel.switchToMode(mode)
                            } label: {
                                HStack {
                                    Image(systemName: isCurrent ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                                    Text(mode.logicalResolution.formatted)
                                        .font(.system(.body, design: .monospaced))
                                    Spacer()
                                    Text(mode.formattedRefresh)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(viewModel.isModeSwitchBlocked)
                            .padding(.vertical, 2)
                        }
                    }
                }
                .frame(maxHeight: 260)
            }
        }
    }
}
