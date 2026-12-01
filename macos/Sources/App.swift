/*
 * Copyright (C) 2026 Verlintas
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * This file is part of OpenVisum.
 *
 * OpenVisum is free software: you can redistribute it and/or modify it under
 * the terms of the GNU General Public License as published by the Free Software
 * Foundation, either version 3 of the License, or (at your option) any later
 * version.
 *
 * OpenVisum is distributed in the hope that it will be useful, but WITHOUT ANY
 * WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
 * A PARTICULAR PURPOSE. See the GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License along with
 * OpenVisum. If not, see <https://www.gnu.org/licenses/>.
 */

import AppKit
import SwiftUI

@main
struct OpenVisumApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var player = PlayerCore()
    @StateObject private var library = LibraryStore()

    init() {
        setbuf(stdout, nil)
        setbuf(stderr, nil)
        ovLog("app: init")
    }

    var body: some Scene {
        Window("OpenVisum", id: "main") {
            RootView(player: player)
                .environmentObject(player)
                .environmentObject(library)
                .frame(minWidth: 980, minHeight: 640)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开文件…") {
                    AppState.shared.requestOpenFile()
                }
                .keyboardShortcut("o")

                Button("打开网络地址…") {
                    AppState.shared.requestOpenURL()
                }
                .keyboardShortcut("l")
            }

            CommandMenu("播放") {
                Button("播放 / 暂停") {
                    player.togglePlayPause()
                }
                Divider()
                Button("后退 10 秒") {
                    player.seekBy(-10_000)
                }
                .keyboardShortcut(.leftArrow, modifiers: [.command])
                Button("前进 10 秒") {
                    player.seekBy(10_000)
                }
                .keyboardShortcut(.rightArrow, modifiers: [.command])
                Divider()
                Button("进入全屏") {
                    AppState.shared.toggleFullScreen()
                }
                .keyboardShortcut("f", modifiers: [.command, .control])
            }

            CommandGroup(replacing: .help) {
                Button("OpenVisum 官网") {
                    NSWorkspace.shared.open(URL(string: "https://verlintas.dev/OpenVisum/")!)
                }
                Button("GitHub 仓库") {
                    NSWorkspace.shared.open(URL(string: "https://github.com/Verlintas/OpenVisum")!)
                }
            }

            WindowCommands()
        }
    }
}

struct WindowCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .windowList) {
            Button("显示主窗口") {
                openWindow(id: "main")
            }
            .keyboardShortcut("0", modifiers: [.command])
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        open(url)
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        if !flag {
            AppState.shared.showMainWindow()
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        true
    }

    private func open(_ url: URL) {
        ovLog("app: open \(url.lastPathComponent)")
        AppState.shared.pendingURL = url
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            AppState.shared.showMainWindow()
        }
    }
}

final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var pendingURL: URL?
    @Published var isPickerPresented = false
    @Published var isOpenURLPresented = false

    func requestOpenFile() {
        isPickerPresented = true
    }

    func requestOpenURL() {
        isOpenURLPresented = true
    }

    func toggleFullScreen() {
        NSApp.keyWindow?.toggleFullScreen(nil)
    }

    func showMainWindow() {
        if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
            return
        }
        NSApp.sendAction(#selector(NSResponder.newWindowForTab(_:)), to: nil, from: nil)
    }
}
