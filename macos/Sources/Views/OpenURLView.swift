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

import SwiftUI

struct OpenURLView: View {
    @Environment(\.dismiss) private var dismiss

    let accent: AccentTheme
    let onOpen: (URL) -> Void

    @State private var address = ""
    @State private var errorMessage: String?
    @State private var history: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("打开网络地址")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                    Text("HTTP / HTTPS / HLS 直链，直接交给 libVLC 播放")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.textSecondary)
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.textSecondary)
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    TextField("https://example.com/video.m3u8", text: $address)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12.5))
                        .onSubmit(open)
                        .onChange(of: address) { _, _ in
                            errorMessage = nil
                        }
                    Button("打开", action: open)
                        .buttonStyle(.borderedProminent)
                        .tint(accent.color)
                        .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 11))
                        .foregroundStyle(Color(red: 0.98, green: 0.45, blue: 0.45))
                }
            }

            if history.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "network")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(Palette.textTertiary)
                    Text("最近打开的网络地址会显示在这里")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.textTertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text("最近打开")
                        .font(.system(size: 10.5, weight: .semibold))
                        .textCase(.uppercase)
                        .tracking(1.0)
                        .foregroundStyle(Palette.textTertiary)
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(history, id: \.self) { value in
                                Button {
                                    address = value
                                    open()
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "link")
                                            .font(.system(size: 10))
                                            .foregroundStyle(accent.color)
                                        Text(value)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(Palette.textSecondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 7)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 120)
                }
            }
        }
        .padding(24)
        .frame(width: 560, height: 330)
        .background(Palette.background)
        .onAppear {
            history = UserDefaults.standard.stringArray(forKey: "networkHistory") ?? []
        }
    }

    private func open() {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            errorMessage = "请输入有效的 HTTP / HTTPS 地址"
            return
        }
        var list = history.filter { $0 != value }
        list.insert(value, at: 0)
        list = Array(list.prefix(8))
        UserDefaults.standard.set(list, forKey: "networkHistory")
        history = list
        onOpen(url)
        dismiss()
    }
}
