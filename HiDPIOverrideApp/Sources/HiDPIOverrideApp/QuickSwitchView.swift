// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 HiDPI Override contributors.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import HiDPICore
import SwiftUI

private struct ModeGroup: Identifiable {
    let id: String
    let resolution: Resolution
    let backing: Resolution
    let isHiDPI: Bool
    let isNative: Bool
    let modes: [DisplayModeInfo]
}

struct QuickSwitchView: View {
    @Bindable var viewModel: AppViewModel
    @State private var hiDPIOnly: Bool = true
    @State private var searchText: String = ""

    private var groupedModes: [ModeGroup] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = viewModel.modes.filter { mode in
            guard mode.isUsableForDesktopGUI else { return false }
            if hiDPIOnly && !mode.isHiDPI { return false }
            if !query.isEmpty && !mode.logicalResolution.formatted.lowercased().contains(query) {
                return false
            }
            return true
        }

        var dict: [String: [DisplayModeInfo]] = [:]
        for mode in filtered {
            let key = "\(mode.width)x\(mode.height)-\(mode.pixelWidth)x\(mode.pixelHeight)-\(mode.isHiDPI ? 1 : 0)"
            dict[key, default: []].append(mode)
        }

        return dict.map { key, list in
            let sorted = DisplayModeInfo.preferredModes(list, current: viewModel.currentMode)
            let sample = sorted[0]
            return ModeGroup(
                id: key,
                resolution: sample.logicalResolution,
                backing: sample.backingResolution,
                isHiDPI: sample.isHiDPI,
                isNative: list.contains(where: \.isNative),
                modes: sorted
            )
        }
        .sorted { lhs, rhs in
            if lhs.resolution.width != rhs.resolution.width {
                return lhs.resolution.width > rhs.resolution.width
            }
            if lhs.resolution.height != rhs.resolution.height {
                return lhs.resolution.height > rhs.resolution.height
            }
            return lhs.isHiDPI && !rhs.isHiDPI
        }
    }

    var body: some View {
        let groups = groupedModes
        VStack(spacing: 10) {
            HStack {
                Picker("필터", selection: $hiDPIOnly) {
                    Text("HiDPI만").tag(true)
                    Text("전체 모드").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 190)

                TextField("해상도 검색 (예: 3008)", text: $searchText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)

                Spacer()

                Text("\(groups.count)종 표시")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            ScrollView {
                LazyVStack(spacing: 6) {
                    if groups.isEmpty {
                        Text("조건에 맞는 GUI 사용 가능 디스플레이 모드가 없습니다.")
                            .foregroundStyle(.secondary)
                            .padding(.top, 40)
                    } else {
                        ForEach(groups) { group in
                            modeRow(group)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
            }
        }
    }

    private func modeRow(_ group: ModeGroup) -> some View {
        let isActiveGroup = group.modes.contains { $0.matches(viewModel.currentMode) }
        return HStack(spacing: 12) {
            Button {
                if let primary = group.modes.first {
                    viewModel.switchToMode(primary)
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: isActiveGroup ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isActiveGroup ? Color.accentColor : Color.secondary.opacity(0.45))

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(group.resolution.formatted)
                                .font(.system(.body, design: .monospaced).weight(isActiveGroup ? .semibold : .regular))

                            if group.isHiDPI {
                                badge("HiDPI", color: .accentColor)
                            } else {
                                badge("1x", color: .secondary)
                            }
                            if group.isNative {
                                badge("Native", color: .green)
                            }
                        }

                        Text("백킹 \(group.backing.formatted) · 클릭 시 \(group.modes.first?.formattedRefresh ?? "") 전환")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isModeSwitchBlocked)

            HStack(spacing: 6) {
                ForEach(group.modes) { mode in
                    let active = mode.matches(viewModel.currentMode)
                    Button(mode.formattedRefresh) {
                        viewModel.switchToMode(mode)
                    }
                    .buttonStyle(.bordered)
                    .tint(active ? .accentColor : .secondary)
                    .controlSize(.small)
                    .disabled(viewModel.isModeSwitchBlocked)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isActiveGroup ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(isActiveGroup ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.15), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(color.opacity(0.16))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }
}
