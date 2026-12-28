// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Solomon <serubin@serubin.net>

import SwiftUI

/// Everything that is not a wallpaper choice: the folder, login, updates, the command line
/// tool, displays and About. It renders `SettingsModel` and holds no state of its own.
struct SettingsView: View {
    @ObservedObject var settings: SettingsModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Settings").font(.headline).accessibilityAddTraits(.isHeader)
                card {
                    row {
                        Text(settings.folderLine).lineLimit(1).truncationMode(.middle)
                            .help(settings.folderPath ?? "")
                        Spacer()
                        Button(settings.folderPath == nil ? "Choose Folder…" : "Change Folder…") {
                            settings.chooseFolder()
                        }
                        .disabled(!settings.hasCLI)
                    }
                    loginRow
                    toggleRow("Check for updates automatically", isOn: Binding(
                        get: { settings.automaticUpdates },
                        set: { _ in settings.toggleAutomaticUpdates() }),
                        help: SettingsModel.automaticUpdatesHelp)
                    toggleRow("Send a daily usage ping", isOn: Binding(
                        get: { settings.usagePing }, set: { _ in settings.toggleUsagePing() }),
                        help: SettingsModel.usagePingHelp)
                    if let commandLine = settings.commandLine { commandLineRow(commandLine) }
                    displaysRows
                    if let tooltip = settings.switchCopyTooltip {
                        row {
                            Text("Background Wallspan runs another copy of wallspan.")
                            Spacer()
                            Button("Switch Wallspan to This Copy") { settings.switchAgentBinary() }
                                .help(tooltip)
                        }
                    }
                    footer
                }
                storageCard
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { settings.onAppear?() }
    }

    // MARK: - rows

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.25)))
    }

    private func row<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) { content() }
                .padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
        }
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>, help: String) -> some View {
        row {
            Text(title)
            Spacer()
            Toggle(title, isOn: isOn).labelsHidden().toggleStyle(.switch)
        }
        .help(help)
    }

    @ViewBuilder private var loginRow: some View {
        switch settings.login {
        case .on, .off:
            toggleRow("Open Wallspan at login", isOn: Binding(
                get: { if case .on = settings.login { return true } else { return false } },
                set: { _ in settings.toggleLoginItem() }),
                help: "Brings the menu bar item back after a restart. Keeping the wallpaper "
                    + "up does not need it.")
        case .needsApproval:
            row {
                Text("Open Wallspan at login")
                Spacer()
                Button("Approve in System Settings…") { settings.toggleLoginItem() }
            }
        case .unavailable(let why):
            row {
                Text("Open Wallspan at login")
                Spacer()
                Toggle("Open Wallspan at login", isOn: .constant(false))
                    .labelsHidden().toggleStyle(.switch).disabled(true)
            }
            .help(why)
        }
    }

    private func commandLineRow(_ commandLine: SettingsModel.CommandLine) -> some View {
        row {
            Text("Command line tool")
            Spacer()
            Text(commandLine.row.title).foregroundStyle(.secondary)
                .help(commandLine.row.detail.joined(separator: "\n"))
            if commandLine.canInstall {
                Button("Install CLI…") { settings.installCommandLineTool() }
            }
            if commandLine.canLookAgain {
                Button("Look Again") { settings.lookAgain() }
                    .help("Choose again which wallspan this app runs.")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(commandLine.row.detail.joined(separator: ". "))
    }

    @ViewBuilder private var displaysRows: some View {
        if !settings.displays.isEmpty {
            row {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Displays")
                    ForEach(Array(settings.displays.enumerated()), id: \.offset) { _, display in
                        Text(display.warning == nil ? display.line : "\(display.line)  ⚠︎")
                            .foregroundStyle(.secondary)
                            .help(display.warning ?? "")
                    }
                    if settings.bezelsNotCalibrated {
                        Text("Bezels not calibrated").foregroundStyle(.secondary)
                            .help(SettingsModel.bezelHelp)
                    }
                }
                Spacer()
                Button("Calibrate…") { settings.showCalibration() }
                    .help(SettingsModel.calibrateHelp(singleDisplay: settings.singleDisplay))
            }
        }
    }

    /// The cache and the downloads as two lines, with the one button that only touches the cache.
    @ViewBuilder private var storageCard: some View {
        if let storage = settings.storage {
            card {
                VStack(spacing: 0) {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(SettingsModel.storageLines(storage).enumerated()), id: \.offset) {
                                _, line in Text(line)
                            }
                            if case .loaded = storage {
                                Text("Clear Cache leaves your downloads alone.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            storageNote
                        }
                        Spacer()
                        Button(settings.clearingCache ? "Clearing…" : "Clear Cache") {
                            settings.clearCache()
                        }
                        .disabled(!settings.canClearCache)
                        .help(SettingsModel.storageHelp)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Storage")
        }
    }

    @ViewBuilder private var storageNote: some View {
        switch settings.storageNote {
        case .info(let text): Text(text).font(.caption).foregroundStyle(.secondary)
        case .failure(let text): Text(text).font(.caption).foregroundStyle(.red)
        case .needsRestart:
            HStack(spacing: 8) {
                Text(SettingsModel.restartToClear).font(.caption).foregroundStyle(.red)
                Button("Restart Wallspan") { settings.restartWallspan() }
                    .controlSize(.small)
            }
        case nil: EmptyView()
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let offer = settings.offer {
                Button("Update Available — \(offer.latest)") { settings.openUpdate() }
                    .help(offer.tooltip)
            }
            Button(settings.checkingForUpdates ? "Checking for Updates…" : "Check for Updates…") {
                settings.checkForUpdatesNow()
            }
            .disabled(settings.checkingForUpdates)
            Button("About Wallspan") { settings.showAbout() }
            Spacer()
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}
