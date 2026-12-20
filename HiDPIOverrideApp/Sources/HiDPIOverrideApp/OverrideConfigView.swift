// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 HiDPI Override contributors.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import HiDPICore
import SwiftUI

struct OverrideConfigView: View {
    @Bindable var viewModel: AppViewModel
    @State private var customResText: String = ""
    @State private var showPlistPreview: Bool = true
    @State private var showApplyConfirm: Bool = false
    @State private var showRevertConfirm: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                targetListSection
                optionsAndConflictSection
                dryRunPreviewSection
                actionBar
            }
            .padding(16)
        }
        .confirmationDialog(
            "Display Override 적용",
            isPresented: $showApplyConfirm,
            titleVisibility: .visible
        ) {
            Button("백업 후 적용 (관리자 인증)") {
                Task { await viewModel.applyOverride() }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("기존 파일이 있으면 /Library/Displays/HiDPIOverrideBackups/에 먼저 백업한 뒤 새 plist를 설치합니다.")
        }
        .confirmationDialog(
            "Display Override 삭제 (원복)",
            isPresented: $showRevertConfirm,
            titleVisibility: .visible
        ) {
            Button("백업 후 삭제 (관리자 인증)", role: .destructive) {
                Task { await viewModel.revertOverride() }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text("현재 Override 파일을 백업한 뒤 삭제합니다. 재부팅 또는 모니터 재연결 후 반영됩니다.")
        }
    }

    private var targetListSection: some View {
        GroupBox("목표 HiDPI 논리 해상도") {
            VStack(alignment: .leading, spacing: 8) {
                let validations = viewModel.targetValidations
                ForEach($viewModel.targets) { $item in
                    let val = validations[item.resolution]
                    HStack(alignment: .top, spacing: 10) {
                        Toggle(isOn: $item.isEnabled) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 8) {
                                    Text(item.resolution.formatted)
                                        .font(.system(.body, design: .monospaced).weight(.medium))
                                    Text("→ 백킹 \(item.resolution.width * 2)x\(item.resolution.height * 2)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if let val, val.isOK {
                                        Text("OK")
                                            .font(.caption2.bold())
                                            .foregroundStyle(.green)
                                    } else {
                                        Text("주의")
                                            .font(.caption2.bold())
                                            .foregroundStyle(.orange)
                                    }
                                }
                                if let warnings = val?.warnings, !warnings.isEmpty {
                                    Text(warnings.joined(separator: " / "))
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                        }
                        Spacer()
                        Button {
                            viewModel.removeTarget(item)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Divider()

                HStack(spacing: 8) {
                    TextField("커스텀 해상도 (예: 3200x1340)", text: $customResText)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 240)
                        .onSubmit { addCustom() }
                    Button("추가") { addCustom() }
                    Spacer()
                    Button("기본값 복원") {
                        viewModel.resetDefaultTargets()
                    }
                    .controlSize(.small)
                }
            }
            .padding(6)
        }
    }

    private var optionsAndConflictSection: some View {
        GroupBox("옵션 및 충돌 점검") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 20) {
                    Toggle("네이티브 1x 엔트리 포함", isOn: $viewModel.includeNative)
                    Picker("HiDPI flag1", selection: $viewModel.flag1) {
                        Text("0x00000009 (권장: Valid|AlwaysShow)").tag(UInt32(0x00000009))
                        Text("0x00000001 (one-key-hidpi 호환)").tag(UInt32(0x00000001))
                    }
                    .frame(maxWidth: 320)
                }

                if viewModel.isRefreshingDetails {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("선택된 디스플레이의 Override·백업 상태를 확인하는 중입니다(완료 전 쓰기 잠금)...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if let ex = viewModel.existingOverride {
                    if ex.exists {
                        if let errMsg = ex.errorMessage {
                            HStack {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.red)
                                Text("기존 Override 읽기 오류: \(errMsg)")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                        } else {
                            let owner = ex.isOurs
                                ? "이 도구(\(ex.toolVersion ?? "?"))"
                                : "다른 도구/수동 (마커 없음)"
                            HStack {
                                Image(systemName: ex.isOurs ? "info.circle.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(ex.isOurs ? Color.accentColor : Color.orange)
                                Text("기존 Override 감지: \(owner), 엔트리 \(ex.entryCount)개 (HiDPI \(ex.hiDPILogicals.count)개)")
                                    .font(.caption)
                            }
                        }
                    } else {
                        Label("대상 경로에 기존 Override 없음", systemImage: "checkmark.circle")
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }

                if let d = viewModel.selectedDisplay, d.sharesModelWithSibling {
                    Label("동일 모델(\(d.vendorHex)/\(d.productHex)) 다중 모니터 연결됨: Override 적용·원복은 동일 모델 전체에 영향을 줍니다.", systemImage: "display.2")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }

                if let conflict = viewModel.conflictReport {
                    if conflict.hasForeignOverride {
                        Toggle("타 도구 Override 백업 후 강제 덮어쓰기/삭제 허용 (--force)", isOn: $viewModel.allowForceOverwrite)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                    }
                    if let sysPath = conflict.systemOverridePath {
                        Label("Apple 기본 Override 존재(읽기 전용, SSV): \(sysPath)", systemImage: "info.circle")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if !conflict.toolConflicts.isEmpty {
                        let desc = conflict.toolConflicts
                            .map { "\($0.name)(\($0.isRunning ? "실행 중" : "설치됨"))" }
                            .joined(separator: ", ")
                        Label("충돌 가능 도구: \(desc)", systemImage: "exclamationmark.shield")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    if !conflict.siblingFiles.isEmpty {
                        Text("같은 Vendor 폴더 내 다른 모델 파일(변경 안 함): \(conflict.siblingFiles.joined(separator: ", "))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(6)
        }
    }

    private var dryRunPreviewSection: some View {
        GroupBox {
            DisclosureGroup("Dry-Run 미리보기 (scale-resolutions · plist · 명령)", isExpanded: $showPlistPreview) {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("scale-resolutions 디코딩 (\(viewModel.previewDecodedEntries.count)개)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ForEach(viewModel.previewDecodedEntries) { entry in
                            Text(entry.descriptionText)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("실행될 명령")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                viewModel.copyCommandsToClipboard()
                            } label: {
                                Label("명령 복사", systemImage: "doc.on.doc")
                            }
                            .controlSize(.mini)
                        }
                        ForEach(Array(viewModel.previewCommandLines.enumerated()), id: \.offset) { _, line in
                            Text(line)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 4) {
                        Text("생성될 XML plist")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        ScrollView(.horizontal) {
                            Text(viewModel.previewPlistXML)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }
                .padding(.top, 8)
            }
            .padding(4)
        }
    }

    private var actionBar: some View {
        HStack {
            Text("적용/원복 시 macOS 관리자 인증 팝업이 표시되며, SIP 해제는 필요하지 않습니다.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button("원복(백업 후 삭제)", role: .destructive) {
                showRevertConfirm = true
            }
            .disabled(!viewModel.canRevert)

            Button {
                showApplyConfirm = true
            } label: {
                if viewModel.isApplying {
                    ProgressView().controlSize(.small)
                } else {
                    Label("백업 후 적용", systemImage: "square.and.arrow.down.fill")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!viewModel.canApply)
        }
    }

    private func addCustom() {
        if viewModel.addCustomTarget(customResText) {
            customResText = ""
        }
    }
}
