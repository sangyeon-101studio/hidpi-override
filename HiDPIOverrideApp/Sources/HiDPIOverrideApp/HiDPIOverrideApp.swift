// HiDPI Override — Native Apple Silicon External Display HiDPI Utility
// Copyright © 2026 HiDPI Override contributors.
// Licensed under the Apache License, Version 2.0 (see LICENSE and NOTICE).

import AppKit
import HiDPICore
import SwiftUI

@MainActor
private enum SharedAppSession {
    static let viewModel = AppViewModel(
        screenChangeNotificationName: NSApplication.didChangeScreenParametersNotification
    )
    static var reopenMainWindow: (@MainActor () -> Void)?
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static var managementWindow: NSWindow? {
        NSApp.windows.first { !($0 is NSPanel) && $0.title == "HiDPI Override" }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // LSUIElement also prevents a Dock icon from flashing before launch completes.
        if NSApp.activationPolicy() != .accessory { NSApp.setActivationPolicy(.accessory) }
        Self.managementWindow?.orderOut(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        Self.showMainWindow()
        return false
    }

    static func showMainWindow() {
        if let window = managementWindow, window.isVisible || window.isMiniaturized {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else {
            SharedAppSession.reopenMainWindow?()
        }
        NSApp.activate()
    }

    func applicationWillTerminate(_ notification: Notification) {
        SharedAppSession.viewModel.prepareForTermination()
    }
}

private struct WindowOpenerBinder: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                SharedAppSession.reopenMainWindow = {
                    openWindow(id: "main")
                }
            }
    }
}

struct HiDPIOverrideAppMain: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var viewModel = SharedAppSession.viewModel

    var body: some Scene {
        Window("HiDPI Override", id: "main") {
            MainWindowView(viewModel: viewModel)
                .background(WindowOpenerBinder())
                .frame(minWidth: 820, minHeight: 580)
        }
        .defaultSize(width: 900, height: 660)

        MenuBarExtra("HiDPI Override", systemImage: "display.2") {
            MenuBarView(viewModel: viewModel)
                .background(WindowOpenerBinder())
        }
        .menuBarExtraStyle(.window)
    }
}
