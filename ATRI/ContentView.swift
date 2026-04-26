//
//  ContentView.swift
//  ATRI
//
//  Created by MAX TRI on 2026-04-26.
//

import Accelerate
import AppKit
import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers

private enum ATRIPalette {
    static let background = Color(red: 245 / 255, green: 242 / 255, blue: 237 / 255)
    static let surface = Color(red: 239 / 255, green: 236 / 255, blue: 231 / 255)
    static let textPrimary = Color(red: 26 / 255, green: 26 / 255, blue: 24 / 255)
    static let textMuted = Color(red: 138 / 255, green: 136 / 255, blue: 128 / 255)
    static let accent = Color(red: 42 / 255, green: 42 / 255, blue: 42 / 255)
    static let bass = Color(red: 61 / 255, green: 53 / 255, blue: 48 / 255)
    static let mid = Color(red: 212 / 255, green: 196 / 255, blue: 168 / 255)
    static let high = Color(red: 180 / 255, green: 200 / 255, blue: 208 / 255)
}

enum LibrarySection: String, CaseIterable, Identifiable, Codable {
    case library = "Library"
    case favorites = "Favorites"

    var id: String { rawValue }
}

enum SidebarSelection: Hashable {
    case builtIn(LibrarySection)
    case playlist(UUID)
}

enum SortMode: String, CaseIterable, Identifiable, Codable {
    case name = "Name"
    case artist = "Artist"
    case duration = "Duration"
    case folder = "Folder"

    var id: String { rawValue }
}

enum VisualizerStyle: String, CaseIterable, Identifiable, Codable {
    case bars = "Bars"
    case sparse = "Sparse"
    case dense = "Dense"

    var id: String { rawValue }
}

enum RepeatMode: String, CaseIterable, Codable {
    case off = "Off"
    case all = "All"
    case one = "One"

    var label: String {
        switch self {
        case .off: return "repeat off"
        case .all: return "repeat all"
        case .one: return "repeat one"
        }
    }
}

struct FrequencyPreset: Identifiable, Hashable {
    let name: String
    let hz: Int

    var id: Int { hz }

    static let all: [FrequencyPreset] = [
        .init(name: "Sacred / Healing", hz: 432),
        .init(name: "Standard", hz: 440),
        .init(name: "DNA Repair", hz: 528),
        .init(name: "Heart Chakra", hz: 639),
        .init(name: "Awakening", hz: 741),
        .init(name: "Third Eye", hz: 852),
        .init(name: "Spiritual A5", hz: 864)
    ]

    static func preset(for hz: Int) -> FrequencyPreset {
        all.first(where: { $0.hz == hz }) ?? .init(name: "Custom", hz: hz)
    }
}

struct Track: Identifiable, Codable, Hashable {
    let id: String
    let urlPath: String
    let sourceFolderPath: String
    let title: String
    let artist: String
    let duration: TimeInterval

    var url: URL { URL(fileURLWithPath: urlPath) }
    var durationText: String { duration.formattedAsTimestamp }
    var sourceFolderName: String { URL(fileURLWithPath: sourceFolderPath).lastPathComponent }
}

struct Playlist: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var trackIDs: [Track.ID]
}

struct StoredState: Codable {
    var bookmarkData: Data?
    var favoriteTrackIDs: Set<String>
    var playlists: [Playlist]
    var selectedBuiltInSection: LibrarySection
    var selectedPlaylistID: UUID?
    var rememberLastFolder: Bool
    var scanSubfolders: Bool
    var sortMode: SortMode
    var visualizerStyle: VisualizerStyle
    var repeatMode: RepeatMode
    var shuffleEnabled: Bool
    var volume: Double
    var playbackFrequency: Int
}

final class AppModel: ObservableObject {
    @Published var selectedSection: SidebarSelection = .builtIn(.library)
    @Published var sortMode: SortMode = .name
    @Published var showingSettings = false
    @Published var scanSubfolders = true
    @Published var rememberLastFolder = true
    @Published var visualizerStyle: VisualizerStyle = .bars
    @Published var selectedPreset: FrequencyPreset = FrequencyPreset.preset(for: 440)
    @Published var customFrequency = "440"
    @Published var shuffleEnabled = false
    @Published var repeatMode: RepeatMode = .all
    @Published var volume: Double = 0.72
    @Published var selectedTrackID: Track.ID?
    @Published var lastFolderPath = ""
    @Published var isLoadingLibrary = false
    @Published var libraryError: String?
    @Published var playbackProgress: Double = 0
    @Published var currentTimeText = "0:00"
    @Published var durationText = "0:00"
    @Published var isPlaying = false
    @Published var visualizerTextLines: [String] = ["loading…", "loading…", "loading…"]
    @Published var playlists: [Playlist] = []
    @Published var draftPlaylistName = ""
    @Published var activeFolderPath: String?

    private(set) var libraryTracks: [Track] = []
    private(set) var libraryFolderPaths: [String] = []
    @Published private var favoriteTrackIDs: Set<String> = []
    private var bookmarkData: Data?
    private let persistence = PersistenceStore()
    private let scanner = LibraryScanner()
    private let audioPlayer: AudioPlayerController
    private var progressTask: Task<Void, Never>?
    private var isSeeking = false
    private var currentSecurityScopedFolderURL: URL?

    init(preview: Bool = false) {
        self.audioPlayer = AudioPlayerController(previewMode: preview)
        self.audioPlayer.onPlaybackEnded = { [weak self] in
            Task { @MainActor [weak self] in
                self?.advanceAfterPlaybackEnded()
            }
        }
        self.audioPlayer.onVisualizerLevels = { [weak self] levels in
            Task { @MainActor [weak self] in
                self?.visualizerTextLines = ASCIIVisualizerRenderer.render(levels: levels, style: self?.visualizerStyle ?? .bars)
            }
        }

        if preview {
            seedPreviewData()
        } else {
            restoreState()
            startProgressUpdates()
            Task {
                await restoreLastFolderIfNeeded()
            }
        }
    }

    deinit {
        progressTask?.cancel()
        currentSecurityScopedFolderURL?.stopAccessingSecurityScopedResource()
    }

    var displayedTracks: [Track] {
        let source: [Track]
        switch selectedSection {
        case .builtIn(.library):
            source = libraryTracks
        case .builtIn(.favorites):
            source = libraryTracks.filter { favoriteTrackIDs.contains($0.id) }
        case .playlist(let playlistID):
            let playlistTrackIDs = playlists.first(where: { $0.id == playlistID })?.trackIDs ?? []
            let indexedTracks = Dictionary(uniqueKeysWithValues: libraryTracks.map { ($0.id, $0) })
            source = playlistTrackIDs.compactMap { indexedTracks[$0] }
        }

        let filtered = activeFolderPath.map { folderPath in
            source.filter { $0.sourceFolderPath == folderPath }
        } ?? source

        return filtered.sorted(by: sortComparator)
    }

    var selectedSectionTitle: String {
        switch selectedSection {
        case .builtIn(let section):
            return section.rawValue
        case .playlist(let playlistID):
            return playlists.first(where: { $0.id == playlistID })?.name ?? "Playlist"
        }
    }

    var selectedTrack: Track? {
        displayedTracks.first(where: { $0.id == selectedTrackID }) ??
        libraryTracks.first(where: { $0.id == selectedTrackID })
    }

    var currentFrequency: Int {
        let parsed = Int(customFrequency) ?? selectedPreset.hz
        return min(max(parsed, 100), 1000)
    }

    var currentFolderSummary: String {
        if let activeFolderPath {
            return URL(fileURLWithPath: activeFolderPath).lastPathComponent
        }
        if libraryFolderPaths.isEmpty {
            return "No folder selected"
        }
        if libraryFolderPaths.count == 1 {
            return URL(fileURLWithPath: libraryFolderPaths[0]).lastPathComponent
        }
        return "\(libraryFolderPaths.count) folders loaded"
    }

    func openFolderPicker() {
        presentFolderPicker(replacingLibrary: true)
    }

    func addFolderPicker() {
        presentFolderPicker(replacingLibrary: false)
    }

    private func presentFolderPicker(replacingLibrary: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = replacingLibrary ? "Open Folder" : "Add Folder"
        panel.directoryURL = lastFolderPath.isEmpty ? nil : URL(fileURLWithPath: lastFolderPath)

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        Task {
            await loadLibrary(from: url, replacingLibrary: replacingLibrary, manageSecurityScopedAccess: replacingLibrary)
        }
    }

    func loadLibrary(from folderURL: URL, replacingLibrary: Bool = true, manageSecurityScopedAccess: Bool = false) async {
        isLoadingLibrary = true
        libraryError = nil

        do {
            if manageSecurityScopedAccess {
                replaceSecurityScopedAccess(with: folderURL)
            }
            let tracks = try await scanner.scan(folderURL: folderURL, recursive: scanSubfolders)
            if replacingLibrary {
                libraryTracks = tracks
                libraryFolderPaths = [folderURL.path]
                activeFolderPath = nil
            } else {
                libraryFolderPaths.removeAll { $0 == folderURL.path }
                libraryFolderPaths.append(folderURL.path)
                libraryTracks.removeAll { $0.sourceFolderPath == folderURL.path }
                libraryTracks.append(contentsOf: tracks)
                activeFolderPath = folderURL.path
            }
            lastFolderPath = folderURL.path
            bookmarkData = try? folderURL.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            if selectedTrackID == nil || libraryTracks.contains(where: { $0.id == selectedTrackID }) == false {
                selectedTrackID = displayedTracks.first?.id ?? libraryTracks.first?.id
            }
            applyFrequency()
            persist()
        } catch {
            libraryError = error.localizedDescription
        }

        isLoadingLibrary = false
    }

    func togglePlayback() {
        if isPlaying {
            audioPlayer.pause()
            isPlaying = false
            return
        }

        if audioPlayer.hasLoadedTrack {
            audioPlayer.resume()
            isPlaying = true
            return
        }

        guard let track = selectedTrack ?? displayedTracks.first else {
            return
        }

        Task {
            await play(track: track)
        }
    }

    func playSelectedTrack(_ track: Track) {
        selectedTrackID = track.id
        Task {
            await play(track: track)
        }
    }

    func playNextTrack() {
        guard let nextTrack = adjacentTrack(step: 1) else {
            return
        }
        selectedTrackID = nextTrack.id
        Task {
            await play(track: nextTrack)
        }
    }

    func playPreviousTrack() {
        guard let previousTrack = adjacentTrack(step: -1) else {
            return
        }
        selectedTrackID = previousTrack.id
        Task {
            await play(track: previousTrack)
        }
    }

    func seek(to progress: Double) {
        isSeeking = true
        audioPlayer.seek(toProgress: progress)
        syncPlaybackState()
        isSeeking = false
    }

    func updateVolume(_ value: Double) {
        volume = value
        audioPlayer.setVolume(Float(value))
        persist()
    }

    func adjustVolume(by delta: Double) {
        updateVolume(min(max(volume + delta, 0), 1))
    }

    func toggleFavorite(for track: Track) {
        if favoriteTrackIDs.contains(track.id) {
            favoriteTrackIDs.remove(track.id)
        } else {
            favoriteTrackIDs.insert(track.id)
        }
        persist()
    }

    func createPlaylist() {
        let trimmed = draftPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else {
            return
        }

        let playlist = Playlist(id: UUID(), name: trimmed, trackIDs: [])
        playlists.append(playlist)
        draftPlaylistName = ""
        selectSection(.playlist(playlist.id))
        persist()
    }

    func deleteSelectedPlaylist() {
        guard case .playlist(let playlistID) = selectedSection else {
            return
        }

        playlists.removeAll { $0.id == playlistID }
        selectSection(.builtIn(.library))
        persist()
    }

    func removeSelectedTrackFromCurrentPlaylist() {
        guard case .playlist(let playlistID) = selectedSection,
              let selectedTrackID else {
            return
        }
        removeTrack(withID: selectedTrackID, from: playlistID)
    }

    func addTrack(_ track: Track, to playlistID: UUID) {
        guard let playlistIndex = playlists.firstIndex(where: { $0.id == playlistID }) else {
            return
        }

        if playlists[playlistIndex].trackIDs.contains(track.id) == false {
            playlists[playlistIndex].trackIDs.append(track.id)
            persist()
        }
    }

    func addDraggedTrack(withID trackID: String, to playlistID: UUID) {
        guard let track = libraryTracks.first(where: { $0.id == trackID }) else {
            return
        }
        addTrack(track, to: playlistID)
    }

    func removeTrack(withID trackID: String, from playlistID: UUID) {
        guard let playlistIndex = playlists.firstIndex(where: { $0.id == playlistID }) else {
            return
        }

        playlists[playlistIndex].trackIDs.removeAll { $0 == trackID }
        if displayedTracks.contains(where: { $0.id == selectedTrackID }) == false {
            selectedTrackID = displayedTracks.first?.id ?? libraryTracks.first?.id
        }
        persist()
    }

    func selectSection(_ selection: SidebarSelection) {
        selectedSection = selection
        if case .playlist = selection {
            activeFolderPath = nil
        }
        if displayedTracks.contains(where: { $0.id == selectedTrackID }) == false {
            selectedTrackID = displayedTracks.first?.id ?? libraryTracks.first?.id
        }
        persist()
    }

    func selectFolderFilter(_ folderPath: String?) {
        activeFolderPath = folderPath
        if displayedTracks.contains(where: { $0.id == selectedTrackID }) == false {
            selectedTrackID = displayedTracks.first?.id ?? libraryTracks.first?.id
        }
    }

    func openSettings() {
        showingSettings = true
    }

    func toggleSelectedFavorite() {
        guard let selectedTrack else {
            return
        }
        toggleFavorite(for: selectedTrack)
    }

    func seekBy(seconds: Double) {
        let duration = audioPlayer.duration
        guard duration > 0 else {
            return
        }
        let targetTime = min(max(audioPlayer.currentTime + seconds, 0), duration)
        seek(to: targetTime / duration)
    }

    func isFavorite(_ track: Track) -> Bool {
        favoriteTrackIDs.contains(track.id)
    }

    func setFrequencyPreset(_ preset: FrequencyPreset) {
        selectedPreset = preset
        customFrequency = String(preset.hz)
        applyFrequency()
    }

    func applyFrequency() {
        let frequency = currentFrequency
        selectedPreset = FrequencyPreset.preset(for: frequency)
        audioPlayer.setPlaybackFrequency(frequency)
        persist()
    }

    func cycleRepeatMode() {
        repeatMode = switch repeatMode {
        case .off: .all
        case .all: .one
        case .one: .off
        }
        persist()
    }

    func toggleShuffle() {
        shuffleEnabled.toggle()
        persist()
    }

    func persistSettingsOnly() {
        persist()
    }

    private func play(track: Track) async {
        do {
            try audioPlayer.load(trackURL: track.url)
            audioPlayer.setVolume(Float(volume))
            audioPlayer.setPlaybackFrequency(currentFrequency)
            audioPlayer.play()
            isPlaying = true
            syncPlaybackState()
        } catch {
            isPlaying = false
            libraryError = "Playback failed for \(track.title): \(error.localizedDescription)"
        }
    }

    private func adjacentTrack(step: Int) -> Track? {
        let list = displayedTracks
        guard list.isEmpty == false else {
            return nil
        }

        if shuffleEnabled {
            return list.filter { $0.id != selectedTrackID }.randomElement() ?? list.first
        }

        guard let selectedTrackID,
              let currentIndex = list.firstIndex(where: { $0.id == selectedTrackID }) else {
            return list.first
        }

        let nextIndex = currentIndex + step
        if list.indices.contains(nextIndex) {
            return list[nextIndex]
        }

        guard repeatMode == .all else {
            return nil
        }

        return step > 0 ? list.first : list.last
    }

    private func advanceAfterPlaybackEnded() {
        if repeatMode == .one, let current = selectedTrack {
            Task {
                await play(track: current)
            }
            return
        }

        guard let nextTrack = adjacentTrack(step: 1) else {
            isPlaying = false
            syncPlaybackState()
            return
        }

        selectedTrackID = nextTrack.id
        Task {
            await play(track: nextTrack)
        }
    }

    private func syncPlaybackState() {
        guard isSeeking == false else {
            return
        }

        let currentTime = audioPlayer.currentTime
        let duration = audioPlayer.duration
        currentTimeText = currentTime.formattedAsTimestamp
        durationText = duration.formattedAsTimestamp
        playbackProgress = duration > 0 ? currentTime / duration : 0
        isPlaying = audioPlayer.isPlaying
    }

    private func startProgressUpdates() {
        progressTask = Task { [weak self] in
            while Task.isCancelled == false {
                try? await Task.sleep(for: .milliseconds(200))
                await MainActor.run {
                    self?.syncPlaybackState()
                }
            }
        }
    }

    private func sortComparator(lhs: Track, rhs: Track) -> Bool {
        switch sortMode {
        case .name:
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        case .artist:
            let result = lhs.artist.localizedCaseInsensitiveCompare(rhs.artist)
            if result == .orderedSame {
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
            return result == .orderedAscending
        case .duration:
            if lhs.duration == rhs.duration {
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
            return lhs.duration < rhs.duration
        case .folder:
            let result = lhs.sourceFolderName.localizedCaseInsensitiveCompare(rhs.sourceFolderName)
            if result == .orderedSame {
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
            return result == .orderedAscending
        }
    }

    private func restoreState() {
        guard let state = persistence.load() else {
            visualizerTextLines = ASCIIVisualizerRenderer.render(levels: Array(repeating: 0.08, count: 18), style: visualizerStyle)
            return
        }

        bookmarkData = state.bookmarkData
        favoriteTrackIDs = state.favoriteTrackIDs
        playlists = state.playlists
        selectedSection = state.selectedPlaylistID.flatMap { playlistID in
            playlists.contains(where: { $0.id == playlistID }) ? .playlist(playlistID) : nil
        } ?? .builtIn(state.selectedBuiltInSection)
        rememberLastFolder = state.rememberLastFolder
        scanSubfolders = state.scanSubfolders
        sortMode = state.sortMode
        visualizerStyle = state.visualizerStyle
        repeatMode = state.repeatMode
        shuffleEnabled = state.shuffleEnabled
        volume = state.volume
        customFrequency = String(state.playbackFrequency)
        selectedPreset = FrequencyPreset.preset(for: state.playbackFrequency)
        audioPlayer.setVolume(Float(volume))
        audioPlayer.setPlaybackFrequency(state.playbackFrequency)
        visualizerTextLines = ASCIIVisualizerRenderer.render(levels: Array(repeating: 0.08, count: 18), style: visualizerStyle)
    }

    private func restoreLastFolderIfNeeded() async {
        guard rememberLastFolder, let bookmarkData else {
            return
        }

        do {
            var stale = false
            let folderURL = try URL(resolvingBookmarkData: bookmarkData, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
            if stale {
                self.bookmarkData = try? folderURL.bookmarkData(options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
            }

            let started = folderURL.startAccessingSecurityScopedResource()
            defer {
                if started {
                    folderURL.stopAccessingSecurityScopedResource()
                }
            }

            currentSecurityScopedFolderURL = folderURL
            libraryFolderPaths = [folderURL.path]
            await loadLibrary(from: folderURL)
        } catch {
            libraryError = "Failed to restore last folder: \(error.localizedDescription)"
        }
    }

    private func persist() {
        let state = StoredState(
            bookmarkData: rememberLastFolder ? bookmarkData : nil,
            favoriteTrackIDs: favoriteTrackIDs,
            playlists: playlists,
            selectedBuiltInSection: selectedBuiltInSection,
            selectedPlaylistID: selectedPlaylistID,
            rememberLastFolder: rememberLastFolder,
            scanSubfolders: scanSubfolders,
            sortMode: sortMode,
            visualizerStyle: visualizerStyle,
            repeatMode: repeatMode,
            shuffleEnabled: shuffleEnabled,
            volume: volume,
            playbackFrequency: currentFrequency
        )
        persistence.save(state)
    }

    private func seedPreviewData() {
        let previewTracks = [
            Track(id: "preview-1", urlPath: "/tmp/Archive/Cloud Archive.m4a", sourceFolderPath: "/tmp/Archive", title: "Cloud Archive", artist: "Nero Fields", duration: 222),
            Track(id: "preview-2", urlPath: "/tmp/Archive/Soft Current.m4a", sourceFolderPath: "/tmp/Archive", title: "Soft Current", artist: "Ava Nox", duration: 251),
            Track(id: "preview-3", urlPath: "/tmp/Night Drive/Paper Moons.m4a", sourceFolderPath: "/tmp/Night Drive", title: "Paper Moons", artist: "Ruin Hotel", duration: 303),
            Track(id: "preview-4", urlPath: "/tmp/Night Drive/Signal Bloom.m4a", sourceFolderPath: "/tmp/Night Drive", title: "Signal Bloom", artist: "Mira Vale", duration: 178)
        ]
        libraryTracks = previewTracks
        libraryFolderPaths = ["/tmp/Archive", "/tmp/Night Drive"]
        favoriteTrackIDs = ["preview-1", "preview-4"]
        playlists = [
            Playlist(id: UUID(), name: "Dawn Tape", trackIDs: ["preview-1", "preview-3"]),
            Playlist(id: UUID(), name: "Focus Loop", trackIDs: ["preview-2", "preview-4"])
        ]
        selectedSection = .playlist(playlists[0].id)
        selectedTrackID = "preview-1"
        lastFolderPath = "/Users/maxtri/Music/Archive"
        currentTimeText = "1:23"
        durationText = "3:42"
        playbackProgress = 0.38
        isPlaying = true
        visualizerTextLines = ASCIIVisualizerRenderer.render(levels: [0.1, 0.12, 0.18, 0.22, 0.35, 0.46, 0.52, 0.74, 0.82, 0.76, 0.58, 0.44, 0.28, 0.18, 0.12, 0.08, 0.06, 0.04], style: .bars)
    }

    private var selectedBuiltInSection: LibrarySection {
        if case .builtIn(let section) = selectedSection {
            return section
        }
        return .library
    }

    private var selectedPlaylistID: UUID? {
        if case .playlist(let playlistID) = selectedSection {
            return playlistID
        }
        return nil
    }

    private func replaceSecurityScopedAccess(with folderURL: URL) {
        if let currentSecurityScopedFolderURL {
            currentSecurityScopedFolderURL.stopAccessingSecurityScopedResource()
            self.currentSecurityScopedFolderURL = nil
        }

        if folderURL.startAccessingSecurityScopedResource() {
            currentSecurityScopedFolderURL = folderURL
        }
    }
}

struct ContentView: View {
    @StateObject private var model: AppModel

    init(model: AppModel = AppModel()) {
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        ZStack {
            ATRIPalette.background.ignoresSafeArea()

            GrainOverlay()
                .allowsHitTesting(false)

            VStack(spacing: 0) {
                topBar
                DividerLine()
                mainPane
                DividerLine()
                playerBar
            }
            .padding(16)
        }
        .sheet(isPresented: $model.showingSettings) {
            SettingsView(model: model)
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Text("ATRI")
                .font(.system(size: 15, weight: .semibold, design: .monospaced))
                .foregroundStyle(ATRIPalette.textPrimary)

            Spacer()

            Text("\(model.currentFrequency) Hz ◆")
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(ATRIPalette.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(ATRIPalette.surface.opacity(0.95))
                )

            Button {
                model.showingSettings = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ATRIPalette.textPrimary)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(ATRIPalette.surface)
                    )
            }
            .buttonStyle(.plain)
        }
        .frame(height: 32)
    }

    private var mainPane: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 182)

            DividerLine(vertical: true)

            VStack(spacing: 0) {
                trackHeader
                DividerLine()
                trackList
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(ATRIPalette.surface.opacity(0.72))
        )
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    model.openFolderPicker()
                } label: {
                    Label(model.isLoadingLibrary ? "Scanning…" : "Open", systemImage: "folder")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(ATRIPalette.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(ATRIPalette.background)
                        )
                }
                .buttonStyle(.plain)
                .keyboardShortcut("o", modifiers: .command)

                Button {
                    model.addFolderPicker()
                } label: {
                    Label("Add", systemImage: "plus")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(ATRIPalette.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(ATRIPalette.background)
                        )
                }
                .buttonStyle(.plain)
            }

            Text("Collections")
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .kerning(1.0)
                .foregroundStyle(ATRIPalette.textMuted)
                .padding(.top, 10)
                .padding(.horizontal, 4)

            ForEach(LibrarySection.allCases) { section in
                Button {
                    model.selectSection(.builtIn(section))
                } label: {
                    HStack {
                        Text(section.rawValue)
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                        Spacer()
                        Text("\(trackCount(for: section))")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                    }
                    .foregroundStyle(model.selectedSection == .builtIn(section) ? ATRIPalette.background : ATRIPalette.textPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(model.selectedSection == .builtIn(section) ? ATRIPalette.accent : Color.clear)
                    )
                }
                .buttonStyle(.plain)
            }

            if model.libraryFolderPaths.isEmpty == false {
                Text("Folders")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .kerning(1.0)
                    .foregroundStyle(ATRIPalette.textMuted)
                    .padding(.top, 10)
                    .padding(.horizontal, 4)

                FolderFilterRow(
                    title: "All Folders",
                    count: model.libraryTracks.count,
                    isSelected: model.activeFolderPath == nil,
                    action: {
                        model.selectFolderFilter(nil)
                    }
                )

                ForEach(model.libraryFolderPaths, id: \.self) { folderPath in
                    FolderFilterRow(
                        title: URL(fileURLWithPath: folderPath).lastPathComponent,
                        count: model.libraryTracks.filter { $0.sourceFolderPath == folderPath }.count,
                        isSelected: model.activeFolderPath == folderPath,
                        action: {
                            model.selectFolderFilter(folderPath)
                        }
                    )
                }
            }

            HStack {
                Text("Playlists")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .kerning(1.0)
                    .foregroundStyle(ATRIPalette.textMuted)
                Spacer()
                Button {
                    model.createPlaylist()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(ATRIPalette.textMuted)
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 10)
            .padding(.horizontal, 4)

            HStack(spacing: 6) {
                TextField("New playlist", text: $model.draftPlaylistName)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
                    .onSubmit {
                        model.createPlaylist()
                    }

                if case .playlist = model.selectedSection {
                    Button(role: .destructive) {
                        model.deleteSelectedPlaylist()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ATRIPalette.textMuted)
                }
            }

            ForEach(model.playlists) { playlist in
                PlaylistRow(
                    playlist: playlist,
                    isSelected: model.selectedSection == .playlist(playlist.id),
                    onSelect: {
                        model.selectSection(.playlist(playlist.id))
                    },
                    onDropTrack: { trackID in
                        model.addDraggedTrack(withID: trackID, to: playlist.id)
                    }
                )
            }

            Spacer()

            VStack(alignment: .leading, spacing: 6) {
                Text("Last folder")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ATRIPalette.textMuted)
                Text(model.currentFolderSummary)
                    .font(.system(size: 11, weight: .regular, design: .monospaced))
                    .foregroundStyle(ATRIPalette.textPrimary)
                    .lineLimit(3)
                if let libraryError = model.libraryError {
                    Text(libraryError)
                        .font(.system(size: 10))
                        .foregroundStyle(.red.opacity(0.8))
                        .lineLimit(3)
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(ATRIPalette.background.opacity(0.9))
            )
        }
        .padding(14)
    }

    private var trackHeader: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.selectedSectionTitle)
                    .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ATRIPalette.textPrimary)
                Text("\(model.displayedTracks.count) local tracks")
                    .font(.system(size: 11))
                    .foregroundStyle(ATRIPalette.textMuted)
            }

            Spacer()

            SortModeControl(selection: $model.sortMode)
                .frame(width: 290)
                .onChange(of: model.sortMode) {
                    model.persistSettingsOnly()
                }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var trackList: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                if model.displayedTracks.isEmpty {
                    EmptyLibraryView()
                        .padding(.top, 42)
                } else {
                    ForEach(Array(model.displayedTracks.enumerated()), id: \.element.id) { index, track in
                        TrackRow(
                            index: index + 1,
                            track: track,
                            isSelected: model.selectedTrackID == track.id,
                            isPlaying: model.isPlaying && model.selectedTrackID == track.id,
                            isFavorite: model.isFavorite(track),
                            showsPlaylistRemove: isShowingPlaylistSection,
                            onFavoriteToggle: {
                                model.toggleFavorite(for: track)
                            },
                            onRemoveFromPlaylist: {
                                if case .playlist(let playlistID) = model.selectedSection {
                                    model.removeTrack(withID: track.id, from: playlistID)
                                }
                            }
                        )
                        .onTapGesture {
                            model.selectedTrackID = track.id
                        }
                        .onTapGesture(count: 2) {
                            model.playSelectedTrack(track)
                        }
                        .onDrag {
                            NSItemProvider(object: track.id as NSString)
                        }
                    }
                }
            }
            .padding(14)
        }
    }

    private var playerBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 14) {
                PlayerIconButton(systemName: "backward.end.fill") {
                    model.playPreviousTrack()
                }
                PlayerIconButton(systemName: model.isPlaying ? "pause.fill" : "play.fill") {
                    model.togglePlayback()
                }
                PlayerIconButton(systemName: "forward.end.fill") {
                    model.playNextTrack()
                }

                HStack(spacing: 10) {
                    Text(model.currentTimeText)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(ATRIPalette.textMuted)

                    Slider(
                        value: Binding(
                            get: { model.playbackProgress },
                            set: { model.playbackProgress = $0 }
                        ),
                        in: 0...1,
                        onEditingChanged: { isEditing in
                            if isEditing == false {
                                model.seek(to: model.playbackProgress)
                            }
                        }
                    )
                    .tint(ATRIPalette.accent)

                    Text(model.durationText)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(ATRIPalette.textMuted)
                }

                Spacer()
            }

            HStack(spacing: 12) {
                Button {
                    if let selectedTrack = model.selectedTrack {
                        model.toggleFavorite(for: selectedTrack)
                    }
                } label: {
                    Image(systemName: model.selectedTrack.map(model.isFavorite) == true ? "heart.fill" : "heart")
                }
                .buttonStyle(PlayerTextButtonStyle(isActive: model.selectedTrack.map(model.isFavorite) == true))

                Button {
                    model.toggleShuffle()
                } label: {
                    Image(systemName: model.shuffleEnabled ? "shuffle.circle.fill" : "shuffle")
                }
                .buttonStyle(PlayerTextButtonStyle(isActive: model.shuffleEnabled))

                Button {
                    model.cycleRepeatMode()
                } label: {
                    Image(systemName: repeatIconName)
                }
                .buttonStyle(PlayerTextButtonStyle(isActive: model.repeatMode != .off))

                Spacer()

                if let selectedTrack = model.selectedTrack {
                    HStack(spacing: 10) {
                        MiniVisualizer(lines: model.visualizerTextLines)
                        Text("\(selectedTrack.title) / \(selectedTrack.artist)")
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(ATRIPalette.textMuted)
                            .lineLimit(1)
                    }
                }

                Spacer()

                HStack(spacing: 10) {
                    Image(systemName: "speaker.wave.2.fill")
                        .foregroundStyle(ATRIPalette.textMuted)
                    Slider(
                        value: Binding(
                            get: { model.volume },
                            set: { model.updateVolume($0) }
                        ),
                        in: 0...1
                    )
                    .frame(width: 140)
                    .tint(ATRIPalette.accent)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 14)
    }

    private func trackCount(for section: LibrarySection) -> Int {
        switch section {
        case .library:
            return model.libraryTracks.count
        case .favorites:
            return model.libraryTracks.filter { model.isFavorite($0) }.count
        }
    }

    private var isShowingPlaylistSection: Bool {
        if case .playlist = model.selectedSection {
            return true
        }
        return false
    }

    private var repeatIconName: String {
        switch model.repeatMode {
        case .off:
            return "repeat"
        case .all:
            return "repeat"
        case .one:
            return "repeat.1"
        }
    }

    private func colorForLine(_ index: Int) -> Color {
        switch index {
        case 0: return ATRIPalette.bass
        case 1: return ATRIPalette.mid
        default: return ATRIPalette.high
        }
    }
}

private struct SortModeControl: View {
    @Binding var selection: SortMode

    var body: some View {
        HStack(spacing: 6) {
            ForEach(SortMode.allCases) { mode in
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        selection = mode
                    }
                } label: {
                    Text(mode.rawValue)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(selection == mode ? ATRIPalette.background : ATRIPalette.textPrimary)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selection == mode ? ATRIPalette.accent : ATRIPalette.background.opacity(0.7))
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(ATRIPalette.surface)
        )
    }
}

private struct FolderFilterRow: View {
    let title: String
    let count: Int
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                Spacer()
                Text("\(count)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
            }
            .foregroundStyle(isSelected ? ATRIPalette.background : ATRIPalette.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? ATRIPalette.accent : Color.clear)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct PlaylistRow: View {
    let playlist: Playlist
    let isSelected: Bool
    let onSelect: () -> Void
    let onDropTrack: (String) -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack {
                Text(playlist.name)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                Spacer()
                Text("\(playlist.trackIDs.count)")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
            }
            .foregroundStyle(isSelected ? ATRIPalette.background : ATRIPalette.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? ATRIPalette.accent : ATRIPalette.background.opacity(0.45))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(ATRIPalette.accent.opacity(isSelected ? 0.2 : 0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .onDrop(of: [UTType.text.identifier], isTargeted: nil) { providers in
            guard let provider = providers.first else {
                return false
            }

            provider.loadItem(forTypeIdentifier: UTType.text.identifier, options: nil) { item, _ in
                if let data = item as? Data,
                   let trackID = String(data: data, encoding: .utf8) {
                    DispatchQueue.main.async {
                        onDropTrack(trackID)
                    }
                } else if let trackID = item as? String {
                    DispatchQueue.main.async {
                        onDropTrack(trackID)
                    }
                }
            }
            return true
        }
    }
}

private struct EmptyLibraryView: View {
    var body: some View {
        VStack(spacing: 10) {
            Text("Open a local folder to build your library.")
                .font(.system(size: 14, weight: .medium, design: .monospaced))
                .foregroundStyle(ATRIPalette.textPrimary)
            Text("Supports mp3, flac, aac, wav, m4a, ogg")
                .font(.system(size: 11))
                .foregroundStyle(ATRIPalette.textMuted)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct TrackRow: View {
    let index: Int
    let track: Track
    let isSelected: Bool
    let isPlaying: Bool
    let isFavorite: Bool
    let showsPlaylistRemove: Bool
    let onFavoriteToggle: () -> Void
    let onRemoveFromPlaylist: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(String(format: "%02d", index))
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(ATRIPalette.textMuted)
                .frame(width: 24, alignment: .leading)

            PlayingIndicator(isAnimating: isPlaying)

            VStack(alignment: .leading, spacing: 1) {
                Text(track.title)
                    .font(.system(size: 12, weight: isPlaying ? .semibold : .medium))
                    .foregroundStyle(ATRIPalette.textPrimary)
                    .lineLimit(1)
                Text(track.artist)
                    .font(.system(size: 10))
                    .foregroundStyle(ATRIPalette.textMuted)
                    .lineLimit(1)
            }

            Spacer()

            Text(track.sourceFolderName)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(ATRIPalette.textMuted.opacity(0.85))
                .lineLimit(1)

            Button(action: onFavoriteToggle) {
                Image(systemName: isFavorite ? "heart.fill" : "heart")
                    .font(.system(size: 10))
                    .foregroundStyle(isFavorite ? ATRIPalette.bass : ATRIPalette.textMuted)
            }
            .buttonStyle(.plain)

            if showsPlaylistRemove {
                Button(action: onRemoveFromPlaylist) {
                    Image(systemName: "minus.circle")
                        .font(.system(size: 10))
                        .foregroundStyle(ATRIPalette.textMuted)
                }
                .buttonStyle(.plain)
            }

            Text(track.durationText)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(ATRIPalette.textMuted)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? ATRIPalette.background : ATRIPalette.background.opacity(0.38))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isPlaying ? ATRIPalette.accent.opacity(0.28) : isSelected ? ATRIPalette.accent.opacity(0.14) : Color.clear, lineWidth: 1)
        )
        .animation(.easeInOut(duration: 0.18), value: isPlaying)
        .animation(.easeInOut(duration: 0.18), value: isSelected)
    }
}

private struct PlayingIndicator: View {
    let isAnimating: Bool
    @State private var phase = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<3, id: \.self) { index in
                Capsule()
                    .fill(isAnimating ? ATRIPalette.accent : ATRIPalette.textMuted.opacity(0.35))
                    .frame(width: 2.5, height: isAnimating ? (phase ? [7, 11, 8][index] : [11, 7, 10][index]) : 6)
            }
        }
        .frame(width: 14, height: 12, alignment: .bottom)
        .onAppear {
            guard isAnimating else { return }
            withAnimation(.easeInOut(duration: 0.5).repeatForever(autoreverses: true)) {
                phase = true
            }
        }
        .onChange(of: isAnimating) {
            if isAnimating {
                withAnimation(.easeInOut(duration: 0.5).repeatForever(autoreverses: true)) {
                    phase = true
                }
            } else {
                phase = false
            }
        }
    }
}

private struct MiniVisualizer: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(lines.prefix(2), id: \.self) { line in
                Text(line)
                    .font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundStyle(ATRIPalette.textMuted)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(ATRIPalette.surface.opacity(0.9))
        )
    }
}

private struct SettingsView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            ATRIPalette.background.ignoresSafeArea()

            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Settings")
                        .font(.system(size: 18, weight: .semibold, design: .monospaced))
                        .foregroundStyle(ATRIPalette.textPrimary)
                    Spacer()
                    Button("Close") {
                        model.applyFrequency()
                        dismiss()
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ATRIPalette.textMuted)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Playback Frequency")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(ATRIPalette.textMuted)

                    Picker("Playback Frequency", selection: Binding(
                        get: { model.selectedPreset },
                        set: { model.setFrequencyPreset($0) }
                    )) {
                        ForEach(FrequencyPreset.all, id: \.self) { preset in
                            Text("\(preset.hz) Hz - \(preset.name)").tag(preset)
                        }
                    }

                    HStack {
                        Text("Custom")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(ATRIPalette.textPrimary)
                        TextField("100-1000", text: $model.customFrequency)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 120)
                            .onChange(of: model.customFrequency) {
                                model.applyFrequency()
                            }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Visualizer Style")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(ATRIPalette.textMuted)

                    Picker("Visualizer Style", selection: $model.visualizerStyle) {
                        ForEach(VisualizerStyle.allCases) { style in
                            Text(style.rawValue).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: model.visualizerStyle) {
                        model.visualizerTextLines = ASCIIVisualizerRenderer.render(
                            levels: AudioPlayerController.lastKnownLevels,
                            style: model.visualizerStyle
                        )
                        model.persistSettingsOnly()
                    }
                }

                Toggle("Scan subfolders", isOn: $model.scanSubfolders)
                    .onChange(of: model.scanSubfolders) {
                        model.persistSettingsOnly()
                    }

                Toggle("Remember last folder", isOn: $model.rememberLastFolder)
                    .onChange(of: model.rememberLastFolder) {
                        model.persistSettingsOnly()
                    }

                Spacer()
            }
            .padding(24)
            .frame(width: 460, height: 320)
        }
    }
}

private struct DividerLine: View {
    var vertical = false

    var body: some View {
        Rectangle()
            .fill(ATRIPalette.accent.opacity(0.08))
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

private struct PlayerIconButton: View {
    let systemName: String
    var action: () -> Void = {}

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ATRIPalette.textPrimary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(ATRIPalette.surface)
                )
        }
        .buttonStyle(.plain)
    }
}

private struct PlayerTextButtonStyle: ButtonStyle {
    var isActive = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(isActive ? ATRIPalette.background : ATRIPalette.textPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isActive ? ATRIPalette.accent : ATRIPalette.surface.opacity(configuration.isPressed ? 0.7 : 1))
            )
    }
}

private struct GrainOverlay: View {
    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 14
            for x in stride(from: 0, to: size.width, by: step) {
                for y in stride(from: 0, to: size.height, by: step) {
                    let seed = sin(x * 12.9898 + y * 78.233) * 43758.5453
                    let opacity = abs(seed.truncatingRemainder(dividingBy: 1)) * 0.07
                    context.fill(
                        Path(CGRect(x: x, y: y, width: 0.8, height: 0.8)),
                        with: .color(.black.opacity(opacity))
                    )
                }
            }
        }
        .opacity(0.08)
    }
}

private actor LibraryScanner {
    private let supportedExtensions = Set(["mp3", "flac", "aac", "wav", "m4a", "ogg"])

    func scan(folderURL: URL, recursive: Bool) async throws -> [Track] {
        let fileManager = FileManager.default
        let urls: [URL]

        if recursive {
            let enumerator = fileManager.enumerator(
                at: folderURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
            urls = (enumerator?.allObjects as? [URL]) ?? []
        } else {
            urls = try fileManager.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
        }

        var tracks: [Track] = []
        for url in urls where supportedExtensions.contains(url.pathExtension.lowercased()) {
            if let track = await makeTrack(from: url, sourceFolderURL: folderURL) {
                tracks.append(track)
            }
        }

        return tracks
    }

    private func makeTrack(from url: URL, sourceFolderURL: URL) async -> Track? {
        let asset = AVURLAsset(url: url)
        let metadata = (try? await asset.load(.commonMetadata)) ?? []
        let title = await metadataValue(from: metadata, identifier: .commonIdentifierTitle) ?? url.deletingPathExtension().lastPathComponent
        let artist = await metadataValue(from: metadata, identifier: .commonIdentifierArtist) ?? "Unknown Artist"
        let loadedDuration = try? await asset.load(.duration)
        let duration = max(loadedDuration?.seconds.isFinite == true ? loadedDuration?.seconds ?? 0 : 0, 0)
        return Track(
            id: url.path,
            urlPath: url.path,
            sourceFolderPath: sourceFolderURL.path,
            title: title,
            artist: artist,
            duration: duration
        )
    }

    private func metadataValue(from metadata: [AVMetadataItem], identifier: AVMetadataIdentifier) async -> String? {
        guard let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier).first,
              let value = try? await item.load(.stringValue) else {
            return nil
        }
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
private final class PersistenceStore {
    private let key = "ATRI.StoredState"

    func load() -> StoredState? {
        guard let data = UserDefaults.standard.data(forKey: key) else {
            return nil
        }
        return try? JSONDecoder().decode(StoredState.self, from: data)
    }

    func save(_ state: StoredState) {
        guard let data = try? JSONEncoder().encode(state) else {
            return
        }
        UserDefaults.standard.set(data, forKey: key)
    }
}

private final class AudioPlayerController {
    static var lastKnownLevels = Array(repeating: 0.08, count: 18)

    var onPlaybackEnded: (() -> Void)?
    var onVisualizerLevels: (([Double]) -> Void)?

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let timePitchNode = AVAudioUnitTimePitch()
    private let previewMode: Bool
    private var currentFile: AVAudioFile?
    private var currentPCMBuffer: AVAudioPCMBuffer?
    private var sampleRate: Double = 44_100
    private var currentFramePosition: AVAudioFramePosition = 0
    private var renderFormat: AVAudioFormat?
    private var endObserver: NSObjectProtocol?

    init(previewMode: Bool) {
        self.previewMode = previewMode
        guard previewMode == false else {
            return
        }

        engine.attach(playerNode)
        engine.attach(timePitchNode)
        engine.connect(playerNode, to: timePitchNode, format: nil)
        engine.connect(timePitchNode, to: engine.mainMixerNode, format: nil)
        installVisualizerTap()
        try? engine.start()
    }

    deinit {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
        engine.mainMixerNode.removeTap(onBus: 0)
        playerNode.stop()
        engine.stop()
    }

    var hasLoadedTrack: Bool {
        currentPCMBuffer != nil
    }

    var isPlaying: Bool {
        playerNode.isPlaying
    }

    var duration: TimeInterval {
        guard let file = currentFile else {
            return 0
        }
        return Double(file.length) / sampleRate
    }

    var currentTime: TimeInterval {
        guard let nodeTime = playerNode.lastRenderTime,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime) else {
            return 0
        }
        return Double(currentFramePosition + AVAudioFramePosition(playerTime.sampleTime)) / sampleRate
    }

    func load(trackURL: URL) throws {
        guard previewMode == false else {
            return
        }

        let file = try AVAudioFile(forReading: trackURL)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw NSError(domain: "ATRI.Audio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate audio buffer"])
        }

        try file.read(into: buffer)
        currentFile = file
        currentPCMBuffer = buffer
        sampleRate = file.processingFormat.sampleRate
        currentFramePosition = 0
        renderFormat = file.processingFormat
        scheduleCurrentBuffer(from: 0)
    }

    func play() {
        guard previewMode == false else {
            return
        }

        if engine.isRunning == false {
            try? engine.start()
        }
        if playerNode.isPlaying == false {
            playerNode.play()
        }
    }

    func resume() {
        play()
    }

    func pause() {
        guard previewMode == false else {
            return
        }

        if playerNode.isPlaying {
            let currentFrame = currentSampleFrame()
            playerNode.pause()
            currentFramePosition = currentFrame
        }
    }

    func seek(toProgress progress: Double) {
        guard previewMode == false else {
            return
        }

        let targetFrame = AVAudioFramePosition(Double(currentFile?.length ?? 0) * min(max(progress, 0), 1))
        currentFramePosition = targetFrame
        scheduleCurrentBuffer(from: targetFrame)
        playerNode.play()
    }

    func setVolume(_ volume: Float) {
        playerNode.volume = volume
    }

    func setPlaybackFrequency(_ hz: Int) {
        let ratio = Double(hz) / 440.0
        let semitones = 12.0 * log2(ratio)
        timePitchNode.pitch = Float(semitones * 100.0)
        timePitchNode.rate = 1.0
    }

    private func scheduleCurrentBuffer(from startFrame: AVAudioFramePosition) {
        guard let sourceBuffer = currentPCMBuffer,
              let format = renderFormat else {
            return
        }

        playerNode.stop()
        let remainingFrames = sourceBuffer.frameLength - AVAudioFrameCount(startFrame)
        guard remainingFrames > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: remainingFrames) else {
            return
        }

        buffer.frameLength = remainingFrames
        copyAudio(from: sourceBuffer, to: buffer, startFrame: startFrame)

        playerNode.scheduleBuffer(buffer, at: nil, options: []) { [weak self] in
            self?.onPlaybackEnded?()
        }
        currentFramePosition = startFrame
    }

    private func currentSampleFrame() -> AVAudioFramePosition {
        guard let nodeTime = playerNode.lastRenderTime,
              let playerTime = playerNode.playerTime(forNodeTime: nodeTime) else {
            return currentFramePosition
        }
        return currentFramePosition + AVAudioFramePosition(playerTime.sampleTime)
    }

    private func copyAudio(from source: AVAudioPCMBuffer, to destination: AVAudioPCMBuffer, startFrame: AVAudioFramePosition) {
        let start = Int(startFrame)
        let frameCount = Int(destination.frameLength)

        if let sourceData = source.floatChannelData,
           let destinationData = destination.floatChannelData {
            for channel in 0..<Int(source.format.channelCount) {
                destinationData[channel].update(from: sourceData[channel].advanced(by: start), count: frameCount)
            }
            return
        }

        if let sourceData = source.int16ChannelData,
           let destinationData = destination.int16ChannelData {
            for channel in 0..<Int(source.format.channelCount) {
                destinationData[channel].update(from: sourceData[channel].advanced(by: start), count: frameCount)
            }
        }
    }

    private func installVisualizerTap() {
        let bus: AVAudioNodeBus = 0
        let format = engine.mainMixerNode.outputFormat(forBus: bus)
        engine.mainMixerNode.installTap(onBus: bus, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            let levels = Self.extractLevels(from: buffer)
            Self.lastKnownLevels = levels
            self?.onVisualizerLevels?(levels)
        }
    }

    private static func extractLevels(from buffer: AVAudioPCMBuffer) -> [Double] {
        guard let channelData = buffer.floatChannelData?.pointee else {
            return lastKnownLevels
        }

        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else {
            return lastKnownLevels
        }

        let fftSize = 512
        let log2Size = vDSP_Length(log2(Float(fftSize)))
        let setup = vDSP_create_fftsetup(log2Size, FFTRadix(kFFTRadix2))
        defer {
            if let setup {
                vDSP_destroy_fftsetup(setup)
            }
        }

        guard let setup else {
            return lastKnownLevels
        }

        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))

        var samples = [Float](repeating: 0, count: fftSize)
        let copyCount = min(frameCount, fftSize)
        samples.replaceSubrange(0..<copyCount, with: UnsafeBufferPointer(start: channelData, count: copyCount))
        vDSP_vmul(samples, 1, window, 1, &samples, 1, vDSP_Length(fftSize))

        var real = [Float](repeating: 0, count: fftSize / 2)
        var imaginary = [Float](repeating: 0, count: fftSize / 2)
        real.withUnsafeMutableBufferPointer { realPointer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                var splitComplex = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                samples.withUnsafeBufferPointer { samplePointer in
                    samplePointer.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: fftSize / 2) { complexPointer in
                        vDSP_ctoz(complexPointer, 2, &splitComplex, 1, vDSP_Length(fftSize / 2))
                    }
                }
                vDSP_fft_zrip(setup, &splitComplex, 1, log2Size, FFTDirection(FFT_FORWARD))
            }
        }

        var magnitudes = [Float](repeating: 0, count: fftSize / 2)
        real.withUnsafeMutableBufferPointer { realPointer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                var splitComplex = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                vDSP_zvmags(&splitComplex, 1, &magnitudes, 1, vDSP_Length(fftSize / 2))
            }
        }

        let bucketCount = 18
        let stride = max(magnitudes.count / bucketCount, 1)
        let levels: [Double] = (0..<bucketCount).map { bucket in
            let start = bucket * stride
            let end = min(start + stride, magnitudes.count)
            guard start < end else {
                return 0
            }
            let slice = magnitudes[start..<end]
            let average = slice.reduce(0, +) / Float(slice.count)
            return min(max(Double(sqrt(average)) * 3.6, 0.02), 1.0)
        }

        return levels
    }
}

private enum ASCIIVisualizerRenderer {
    static func render(levels: [Double], style: VisualizerStyle) -> [String] {
        let chunked = stride(from: 0, to: levels.count, by: 6).map { start in
            Array(levels[start..<min(start + 6, levels.count)])
        }

        return chunked.map { chunk in
            chunk.map { glyph(for: $0, style: style) }.joined(separator: style == .dense ? "" : " ")
        }
    }

    private static func glyph(for level: Double, style: VisualizerStyle) -> String {
        switch style {
        case .bars:
            let symbols = ["▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"]
            return symbols[index(for: level, count: symbols.count)]
        case .sparse:
            let symbols = ["·", ":", "|", "I", "I"]
            return symbols[index(for: level, count: symbols.count)]
        case .dense:
            let symbols = ["░", "▒", "▓", "█"]
            return String(repeating: symbols[index(for: level, count: symbols.count)], count: 2)
        }
    }

    private static func index(for level: Double, count: Int) -> Int {
        min(max(Int(level * Double(count)), 0), count - 1)
    }
}

private extension TimeInterval {
    var formattedAsTimestamp: String {
        guard isFinite, isNaN == false else {
            return "0:00"
        }

        let totalSeconds = max(Int(self.rounded()), 0)
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return "\(minutes):" + String(format: "%02d", seconds)
    }
}

#Preview("ATRI") {
    ContentView(model: AppModel(preview: true))
        .frame(width: 960, height: 640)
}
