//
//  ATRIApp.swift
//  ATRI
//
//  Created by MAX TRI on 2026-04-26.
//

import SwiftUI

@main
struct ATRIApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .frame(minWidth: 720, minHeight: 520)
        }
        .defaultSize(width: 980, height: 640)
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .commands {
            ATRICommands(model: model)
        }
    }
}

private struct ATRICommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Open Folder") {
                model.openFolderPicker()
            }
            .keyboardShortcut("o")
        }

        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                model.openSettings()
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandMenu("Playback") {
            Button(model.isPlaying ? "Pause" : "Play") {
                model.togglePlayback()
            }
            .keyboardShortcut(.space, modifiers: [])

            Button("Next Track") {
                model.playNextTrack()
            }
            .keyboardShortcut("n", modifiers: [])

            Button("Previous Track") {
                model.playPreviousTrack()
            }
            .keyboardShortcut("p", modifiers: [])

            Button("Seek Backward 5 Seconds") {
                model.seekBy(seconds: -5)
            }
            .keyboardShortcut(.leftArrow, modifiers: [])

            Button("Seek Forward 5 Seconds") {
                model.seekBy(seconds: 5)
            }
            .keyboardShortcut(.rightArrow, modifiers: [])

            Button("Volume Up") {
                model.adjustVolume(by: 0.05)
            }
            .keyboardShortcut(.upArrow, modifiers: [])

            Button("Volume Down") {
                model.adjustVolume(by: -0.05)
            }
            .keyboardShortcut(.downArrow, modifiers: [])
        }

        CommandMenu("Library") {
            Button("Toggle Favorite") {
                model.toggleSelectedFavorite()
            }
            .keyboardShortcut("f", modifiers: [])

            Button("Toggle Shuffle") {
                model.toggleShuffle()
            }
            .keyboardShortcut("s", modifiers: [])

            Button("Create Playlist") {
                model.createPlaylist()
            }
            .keyboardShortcut("k")

            Button("Delete Selected Playlist") {
                model.deleteSelectedPlaylist()
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .disabled({
                if case .playlist = model.selectedSection {
                    return false
                }
                return true
            }())

            Button("Remove Track From Playlist") {
                model.removeSelectedTrackFromCurrentPlaylist()
            }
            .keyboardShortcut(.delete, modifiers: [])
            .disabled({
                if case .playlist = model.selectedSection {
                    return model.selectedTrackID == nil
                }
                return true
            }())
        }
    }
}
