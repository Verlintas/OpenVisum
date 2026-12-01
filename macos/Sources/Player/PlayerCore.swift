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
import Foundation
import LibVLC

/// Thin wrapper around a libVLC player instance.
@MainActor
final class PlayerCore: ObservableObject {

    struct Track: Identifiable, Hashable {
        let id: Int32
        let name: String
    }

    struct Chapter: Identifiable, Hashable {
        let id: Int
        let title: String
        let timeMs: Int64
        let durationMs: Int64
    }

    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    @Published private(set) var isEnded = false
    @Published private(set) var timeMs: Int64 = 0
    @Published private(set) var durationMs: Int64 = 0
    @Published private(set) var volume: Int32 = 80
    @Published private(set) var rate: Float = 1
    @Published private(set) var title = ""
    @Published private(set) var audioTracks: [Track] = []
    @Published private(set) var subtitleTracks: [Track] = []
    @Published private(set) var currentAudioTrack: Int32 = -1
    @Published private(set) var currentSubtitleTrack: Int32 = -1
    @Published private(set) var subtitleDelayMs: Int64 = 0
    @Published private(set) var videoSize: CGSize = .zero
    @Published private(set) var equalizerPreset: Int?
    @Published private(set) var chapters: [Chapter] = []
    @Published private(set) var currentChapter: Int = -1
    @Published private(set) var errorMessage: String?

    private var instance: OpaquePointer?
    private var player: OpaquePointer?
    private var currentURL: URL?
    private var timer: Timer?
    private var tickCount = 0
    private var lastAudibleVolume: Int32 = 80
    private var chaptersLoadedForURL: URL?
    private var chapterAttempts = 0
    private weak var videoView: NSView?

    /// Called every few seconds with (url, positionMs, durationMs).
    var onProgress: ((URL, Int64, Int64) -> Void)?

    init() {
        PlayerCore.configurePluginPathIfNeeded()
        ovLog("player: init, creating libVLC")
        instance = libvlc_new(0, nil)
        ovLog("player: libVLC ready (\(instance != nil))")
        if instance == nil {
            errorMessage = "Failed to create the libVLC instance"
        }

        let defaults = UserDefaults.standard
        if defaults.object(forKey: "playerVolume") != nil {
            volume = min(100, max(0, Int32(defaults.integer(forKey: "playerVolume"))))
        }
        if defaults.object(forKey: "playerRate") != nil {
            rate = min(4, max(0.25, Float(defaults.double(forKey: "playerRate"))))
        }
        lastAudibleVolume = volume > 0 ? volume : 80
        startTimer()
    }

    deinit {
        timer?.invalidate()
        if let player {
            libvlc_media_player_release(player)
        }
        if let instance {
            libvlc_release(instance)
        }
    }

    static func configurePluginPathIfNeeded() {
        if let embedded = Bundle.main.resourceURL?.appendingPathComponent("vlc/plugins"),
           FileManager.default.fileExists(atPath: embedded.path) {
            setenv("VLC_PLUGIN_PATH", embedded.path, 1)
            return
        }
        if let plugins = Bundle.main.object(forInfoDictionaryKey: "VLCPluginsPath") as? String,
           FileManager.default.fileExists(atPath: plugins) {
            setenv("VLC_PLUGIN_PATH", plugins, 1)
        }
    }

    // MARK: - Media

    func attachVideoView(_ view: NSView) {
        videoView = view
        if let player {
            libvlc_media_player_set_nsobject(player, Unmanaged.passUnretained(view).toOpaque())
        }
    }

    func open(url: URL, title explicitTitle: String? = nil, autoplay: Bool = true) {
        guard let instance else { return }
        stopPlayback()
        errorMessage = nil
        isEnded = false
        timeMs = 0
        durationMs = 0
        videoSize = .zero
        subtitleDelayMs = 0
        chapters = []
        currentChapter = -1
        chaptersLoadedForURL = nil
        chapterAttempts = 0

        let media: OpaquePointer?
        if url.isFileURL {
            media = url.path.withCString { libvlc_media_new_path(instance, $0) }
        } else {
            media = url.absoluteString.withCString { libvlc_media_new_location(instance, $0) }
        }
        guard let media else {
            errorMessage = "Cannot open \(url.lastPathComponent)"
            return
        }

        guard let newPlayer = libvlc_media_player_new_from_media(media) else {
            libvlc_media_release(media)
            errorMessage = "Cannot create a media player"
            ovLog("player: cannot create media player for \(url.lastPathComponent)")
            return
        }
        ovLog("player: opened \(url.lastPathComponent)")
        libvlc_media_release(media)

        player = newPlayer
        currentURL = url
        title = explicitTitle ?? Self.displayTitle(for: url)
        libvlc_audio_set_volume(newPlayer, volume)
        if rate != 1 {
            libvlc_media_player_set_rate(newPlayer, rate)
        }
        if let videoView {
            libvlc_media_player_set_nsobject(newPlayer, Unmanaged.passUnretained(videoView).toOpaque())
        }
        addSiblingSubtitles(for: url, to: newPlayer)
        if autoplay {
            play()
        }
        if let preset = equalizerPreset {
            setEqualizerPreset(preset)
        }
        refreshTracks()
    }

    nonisolated static func displayTitle(for url: URL) -> String {
        if url.isFileURL {
            return url.deletingPathExtension().lastPathComponent
        }
        let name = url.deletingPathExtension().lastPathComponent
        if !name.isEmpty, name != "/" {
            return name
        }
        return url.host ?? url.absoluteString
    }

    var currentMediaURL: URL? { currentURL }

    func close() {
        stopPlayback()
        currentURL = nil
        title = ""
        audioTracks = []
        subtitleTracks = []
        chapters = []
        currentChapter = -1
        isEnded = false
        timeMs = 0
        durationMs = 0
    }

    private func stopPlayback() {
        guard let player else { return }
        libvlc_media_player_stop(player)
        libvlc_media_player_release(player)
        self.player = nil
        isPlaying = false
        isBuffering = false
    }

    // MARK: - Sibling subtitles

    private static let subtitleExtensions: Set<String> = ["srt", "ass", "ssa", "vtt", "sub"]

    private func addSiblingSubtitles(for url: URL, to player: OpaquePointer) {
        guard url.isFileURL else { return }
        let directory = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent.lowercased()
        guard !base.isEmpty,
              let entries = try? FileManager.default.contentsOfDirectory(
                  at: directory,
                  includingPropertiesForKeys: nil,
                  options: [.skipsHiddenFiles]
              ) else { return }

        let matches = entries
            .filter { file in
                guard Self.subtitleExtensions.contains(file.pathExtension.lowercased()) else {
                    return false
                }
                let stem = file.deletingPathExtension().lastPathComponent.lowercased()
                return stem == base
                    || stem.hasPrefix(base + ".")
                    || stem.hasPrefix(base + " ")
                    || stem.hasPrefix(base + "_")
                    || stem.hasPrefix(base + "-")
            }
            .sorted { lhs, rhs in
                let left = Self.subtitlePriority(lhs, base: base)
                let right = Self.subtitlePriority(rhs, base: base)
                if left != right { return left < right }
                return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent)
                    == .orderedAscending
            }

        for (index, subtitle) in matches.prefix(4).enumerated() {
            subtitle.path.withCString { path in
                _ = libvlc_media_player_add_slave(
                    player,
                    libvlc_media_slave_type_subtitle,
                    path,
                    index == 0
                )
            }
        }
        if !matches.isEmpty {
            ovLog("player: matched \(min(matches.count, 4)) sibling subtitle file(s)")
        }
    }

    nonisolated private static func subtitlePriority(_ file: URL, base: String) -> Int {
        let stem = file.deletingPathExtension().lastPathComponent.lowercased()
        if stem == base { return 0 }
        let languageMarkers = [".zh", ".chs", ".cht", ".chi", ".cn", ".sc", ".tc", ".en", ".eng"]
        if languageMarkers.contains(where: { stem.hasSuffix($0) || stem.contains($0 + ".") }) {
            return 1
        }
        return 2
    }

    // MARK: - Transport

    func play() {
        guard let player else { return }
        errorMessage = nil
        libvlc_media_player_play(player)
    }

    func pause() {
        guard let player else { return }
        libvlc_media_player_pause(player)
    }

    func togglePlayPause() {
        guard let player else { return }
        if libvlc_media_player_is_playing(player) == 1 {
            libvlc_media_player_pause(player)
        } else {
            libvlc_media_player_play(player)
        }
    }

    func seek(toMs position: Int64) {
        guard let player else { return }
        let clamped = max(0, min(position, durationMs > 0 ? durationMs : position))
        libvlc_media_player_set_time(player, clamped)
        timeMs = clamped
    }

    func seekBy(_ deltaMs: Int64) {
        seek(toMs: timeMs + deltaMs)
    }

    func setVolume(_ value: Int32) {
        volume = max(0, min(100, value))
        if volume > 0 {
            lastAudibleVolume = volume
        }
        if let player {
            libvlc_audio_set_volume(player, volume)
        }
        UserDefaults.standard.set(Int(volume), forKey: "playerVolume")
    }

    func toggleMute() {
        if volume > 0 {
            lastAudibleVolume = volume
            setVolume(0)
        } else {
            setVolume(lastAudibleVolume > 0 ? lastAudibleVolume : 80)
        }
    }

    func setRate(_ value: Float) {
        rate = max(0.25, min(4, value))
        if let player {
            libvlc_media_player_set_rate(player, rate)
        }
        UserDefaults.standard.set(Double(rate), forKey: "playerRate")
    }

    // MARK: - Equalizer

    nonisolated static func equalizerPresetNames() -> [String] {
        let count = Int(libvlc_audio_equalizer_get_preset_count())
        return (0..<count).compactMap { index in
            libvlc_audio_equalizer_get_preset_name(UInt32(index)).map { String(cString: $0) }
        }
    }

    func setEqualizerPreset(_ index: Int?) {
        guard let player else { return }
        guard let index else {
            libvlc_media_player_set_equalizer(player, nil)
            equalizerPreset = nil
            return
        }
        guard let equalizer = libvlc_audio_equalizer_new_from_preset(UInt32(index)) else { return }
        libvlc_media_player_set_equalizer(player, equalizer)
        libvlc_audio_equalizer_release(equalizer)
        equalizerPreset = index
    }

    // MARK: - Tracks

    func refreshTracks() {
        guard let player else { return }
        audioTracks = readTracks(libvlc_audio_get_track_description(player))
        subtitleTracks = readTracks(libvlc_video_get_spu_description(player))
        currentAudioTrack = libvlc_audio_get_track(player)
        currentSubtitleTrack = libvlc_video_get_spu(player)
    }

    func selectAudioTrack(_ id: Int32) {
        guard let player else { return }
        libvlc_audio_set_track(player, id)
        currentAudioTrack = id
    }

    func selectSubtitleTrack(_ id: Int32) {
        guard let player else { return }
        libvlc_video_set_spu(player, id)
        currentSubtitleTrack = id
    }

    func addSubtitleFile(_ url: URL) {
        guard let player else { return }
        _ = url.path.withCString { path in
            libvlc_media_player_add_slave(
                player,
                libvlc_media_slave_type_subtitle,
                path,
                true
            )
        }
        refreshTracks()
    }

    // MARK: - Subtitle timing

    func setSubtitleDelay(_ milliseconds: Int64) {
        guard let player else { return }
        let clamped = max(-10_000, min(10_000, milliseconds))
        libvlc_video_set_spu_delay(player, clamped * 1_000)
        subtitleDelayMs = clamped
    }

    func adjustSubtitleDelay(by delta: Int64) {
        setSubtitleDelay(subtitleDelayMs + delta)
    }

    func resetSubtitleDelay() {
        setSubtitleDelay(0)
    }

    // MARK: - Chapters

    nonisolated static func chapterTitle(_ rawName: String?, index: Int) -> String {
        guard let rawName, !rawName.isEmpty else { return "章节 \(index + 1)" }
        return rawName
    }

    func playChapter(_ index: Int) {
        guard let player, chapters.indices.contains(index) else { return }
        libvlc_media_player_set_chapter(player, Int32(index))
        currentChapter = index
    }

    func refreshChapters() {
        guard let url = currentURL, chaptersLoadedForURL != url else { return }
        chapterAttempts = 0
        loadChaptersIfNeeded()
    }

    private func loadChaptersIfNeeded() {
        guard let player,
              let url = currentURL,
              chaptersLoadedForURL != url,
              chapterAttempts < 3 else { return }
        chapterAttempts += 1

        let count = libvlc_media_player_get_chapter_count(player)
        guard count > 0 else {
            if chapterAttempts >= 3 {
                chaptersLoadedForURL = url
            }
            return
        }

        var descriptions: UnsafeMutablePointer<UnsafeMutablePointer<libvlc_chapter_description_t>?>?
        let result = libvlc_media_player_get_full_chapter_descriptions(player, -1, &descriptions)
        guard result > 0, let descriptions else { return }

        var loaded: [Chapter] = []
        for index in 0..<Int(result) {
            guard let pointer = descriptions[index] else { continue }
            let description = pointer.pointee
            let rawName = description.psz_name.map { String(cString: $0) }
            loaded.append(
                Chapter(
                    id: index,
                    title: Self.chapterTitle(rawName, index: index),
                    timeMs: description.i_time_offset,
                    durationMs: description.i_duration
                )
            )
        }
        libvlc_chapter_descriptions_release(descriptions, UInt32(result))
        chapters = loaded
        chaptersLoadedForURL = url
    }

    private func readTracks(
        _ head: UnsafeMutablePointer<libvlc_track_description_t>?
    ) -> [Track] {
        guard var node = head else { return [] }
        var tracks: [Track] = []
        defer { libvlc_track_description_list_release(head) }
        while true {
            let value = node.pointee
            let name = value.psz_name.map { String(cString: $0) } ?? "Track \(value.i_id)"
            tracks.append(Track(id: value.i_id, name: name))
            guard let next = value.p_next else { break }
            node = next
        }
        return tracks
    }

    // MARK: - Polling

    private func startTimer() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        tickCount += 1
        guard let player else {
            isPlaying = false
            isBuffering = false
            return
        }
        let state = libvlc_media_player_get_state(player)
        let rawState = Int(state.rawValue)
        isPlaying = libvlc_media_player_is_playing(player) == 1
        isBuffering = rawState == 2 || rawState == 1
        isEnded = rawState == 6
        if rawState == 7 {
            errorMessage = "Playback failed"
        } else if rawState == 3 || rawState == 4 {
            errorMessage = nil
        }
        let length = libvlc_media_player_get_length(player)
        if length > 0 {
            durationMs = Int64(length)
        }
        let current = libvlc_media_player_get_time(player)
        if current >= 0 {
            timeMs = Int64(current)
        }
        if tickCount % 5 == 0 {
            refreshTracks()
            let delay = libvlc_video_get_spu_delay(player)
            if delay >= 0 {
                subtitleDelayMs = delay / 1_000
            }
            if durationMs > 0 {
                loadChaptersIfNeeded()
            }
            let chapter = libvlc_media_player_get_chapter(player)
            if chapter >= 0 {
                currentChapter = Int(chapter)
            }
            var width: UInt32 = 0
            var height: UInt32 = 0
            if libvlc_video_get_size(player, 0, &width, &height) == 0,
               width > 0, height > 0 {
                let size = CGSize(width: Int(width), height: Int(height))
                if size != videoSize {
                    videoSize = size
                }
            }
        }
        if tickCount % 25 == 0, isPlaying, durationMs > 0, let url = currentURL {
            onProgress?(url, timeMs, durationMs)
        }
    }
}
