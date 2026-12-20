// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 HiDPI Override contributors.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import HiDPICore
import SwiftUI

struct VerifyAndBackupsView: View {
    @Bindable var viewModel: AppViewModel
    @State private var backupToRestore: BackupFileInfo?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let report = viewModel.verifyReport {
                    overrideFileSection(report)
                    coreGraphicsVerifySection(report)
                    systemProfilerSection(report)
                } else {
                    Text("검증 데이터를 불러오는 중입니다...")
                        .foregroundStyle(.secondary)
                }
                backupsSection
            }
            .padding(16)
        }
        .confirmationDialog(
            "백업 파일 복원",
            isPresented: Binding(
                get: { backupToRestore != nil },
                set: { if !$0 { backupToRestore = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("현재 파일 백업 후 복원 (관리자 인증)") {
                if let backup = backupToRestore {
                    Task { await viewModel.restoreBackup(backup) }
                }
                backupToRestore = nil
            }
            Button("취소", role: .cancel) {
                backupToRestore = nil
            }
        } message: {
            Text("\(backupToRestore?.fileName ?? "") 파일의 모델 ID 및 plist 형식을 검증한 뒤 복원합니다. 현재 Override도 먼저 백업됩니다.")
        }
    }

    private func overrideFileSection(_ report: VerifyReport) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("설치된 Override 파일", systemImage: "doc.text")
                        .font(.headline)
                    Spacer()
                    if report.existing.exists {
                        Button("Finder에서 보기") {
                            viewModel.revealOverrideInFinder()
                        }
                        .controlSize(.small)
                    }
                }

                if report.existing.exists {
                    Text(report.existing.path)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)

                    if let errMsg = report.existing.errorMessage {
                        Label("읽기 오류: \(errMsg)", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else {
                        HStack(spacing: 16) {
                            let owner = report.existing.isOurs
                                ? "이 도구(\(report.existing.toolVersion ?? "?"))"
                                : "다른 도구/수동"
                            Text("생성자: \(owner)")
                            Text("엔트리: \(report.existing.entryCount)개 (HiDPI \(report.existing.hiDPILogicals.count)종)")
                            if let size = report.existing.fileSize {
                                Text("크기: \(size) bytes")
                            }
                        }
                        .font(.caption)

                        if !report.existing.hiDPILogicals.isEmpty {
                            let preview = report.existing.hiDPILogicals.prefix(12).map(\.formatted).joined(separator: ", ")
                            let suffix = report.existing.hiDPILogicals.count > 12 ? " ..." : ""
                            Text("설치 파일 내 HiDPI: \(preview)\(suffix)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        if report.installedMatchesSelected {
                            Label("설치된 파일의 HiDPI 목록이 현재 선택된 목표와 일치합니다.", systemImage: "checkmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(.green)
                        } else {
                            Label("설치된 파일의 HiDPI 목록이 현재 선택된 목표와 다릅니다 (아직 적용하지 않은 변경 포함).", systemImage: "info.circle")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let mtime = report.existing.modifiedAt {
                        Text("수정 시각: \(mtime.formatted(date: .numeric, time: .standard))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if report.isStaleSinceBoot {
                        Label("마지막 부팅 이후 수정됨 — 재부팅/재연결 전이면 반영되지 않았을 수 있습니다.", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } else {
                    Text("설치된 Override 없음: \(report.existing.path)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(6)
        }
    }

    private func coreGraphicsVerifySection(_ report: VerifyReport) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("선택한 목표 HiDPI 노출 검증", systemImage: "checkmark.shield")
                        .font(.headline)
                    if !report.targetResults.isEmpty {
                        Text(report.allTargetsExposed ? "선택 목표 모두 노출됨" : "일부 미노출")
                            .font(.caption2.bold())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background((report.allTargetsExposed ? Color.green : Color.orange).opacity(0.16))
                            .foregroundStyle(report.allTargetsExposed ? Color.green : Color.orange)
                            .clipShape(Capsule())
                    }
                    Spacer()
                    Text("전체 \(report.totalModes) · HiDPI \(report.usableHiDPICount)종 · 최대 백킹 폭 \(report.maxObservedBackingWidth)px")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if report.targetResults.isEmpty {
                    Text("현재 선택(활성화)된 목표 해상도가 없습니다. Override 설정 탭에서 목표를 선택하세요.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(report.targetResults) { item in
                        HStack(alignment: .top, spacing: 10) {
                            Text(item.isExposed ? "OK" : "MISS")
                                .font(.caption2.bold())
                                .frame(width: 40)
                                .padding(.vertical, 2)
                                .background((item.isExposed ? Color.green : Color.orange).opacity(0.18))
                                .foregroundStyle(item.isExposed ? Color.green : Color.orange)
                                .clipShape(Capsule())

                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.target.formatted)
                                    .font(.system(.body, design: .monospaced).weight(.medium))
                                if item.isExposed {
                                    let rates = item.refreshRates.map(DisplayModeInfo.formatRefresh).joined(separator: ", ")
                                    let flags = item.ioFlags.map { String(format: "0x%x", $0) } ?? "?"
                                    Text("백킹 \(item.backingResolution?.formatted ?? "?") · \(rates) · flags=\(flags)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    let near = item.nearestHiDPI.isEmpty
                                        ? ""
                                        : " · 근접 HiDPI: \(item.nearestHiDPI.map(\.formatted).joined(separator: ", "))"
                                    Text("\(item.reason)\(near)")
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                            }
                            Spacer()
                        }
                        .padding(.vertical, 2)
                    }
                }

                if !report.disabledTargets.isEmpty {
                    Divider()
                    HStack(spacing: 8) {
                        Text("미선택 후보 (검증 제외):")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(report.disabledTargets.map(\.formatted).joined(separator: ", "))
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }

                if !report.warnings.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(report.warnings.enumerated()), id: \.offset) { _, msg in
                            Label(msg, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption2)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                if let cur = report.currentMode {
                    Divider()
                    Text("현재 활성 모드: \(cur.logicalResolution.formatted) (\(cur.isHiDPI ? "HiDPI" : "1x"), 백킹 \(cur.backingResolution.formatted), \(cur.formattedRefresh))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(6)
        }
    }

    private func systemProfilerSection(_ report: VerifyReport) -> some View {
        GroupBox("system_profiler 교차 확인") {
            HStack(spacing: 16) {
                Text("resolution: \(report.spResolutionText ?? "?")")
                Text("pixels: \(report.spPixels?.formatted ?? "?")")
                Text(report.spLooksHiDPI ? "HiDPI(2x) 동작 추정" : "1x 또는 미확인")
                    .foregroundStyle(report.spLooksHiDPI ? Color.green : Color.secondary)
                Spacer()
            }
            .font(.caption)
            .padding(6)
        }
    }

    private var backupsSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("백업 목록 (\(viewModel.backups.count))", systemImage: "archivebox")
                        .font(.headline)
                    Spacer()
                    Button("Finder에서 폴더 열기") {
                        viewModel.revealBackupsInFinder()
                    }
                    .controlSize(.small)
                }

                if let ex = viewModel.existingOverride, ex.exists, !ex.isOurs, !viewModel.allowForceOverwrite {
                    Text("현재 타 도구 Override가 설치되어 있어 백업 복원 전 'Override 설정' 탭에서 강제 덮어쓰기(--force)를 켜야 합니다.")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }

                if viewModel.backups.isEmpty {
                    Text("저장된 백업 파일이 없습니다. (\(viewModel.backupRoot))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.backups) { backup in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(backup.fileName)
                                    .font(.system(.caption, design: .monospaced))
                                HStack(spacing: 12) {
                                    Text("\(backup.fileSize) bytes")
                                    if let date = backup.modifiedAt {
                                        Text(date.formatted(date: .numeric, time: .standard))
                                    }
                                }
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("복원") {
                                backupToRestore = backup
                            }
                            .controlSize(.small)
                            .disabled(!viewModel.canRestoreBackup)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .padding(6)
        }
    }
}
