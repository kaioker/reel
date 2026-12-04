import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// A track's own volume, on top of Reel's (see TrackLevel.swift for the audio side).
extension PlayerController {
    // MARK: Track level (a track's own volume, on top of Reel's)

    /// What the player is given: Reel's volume, times the playing track's own level (may be above 1).
    var outputGain: Float {
        muted ? 0 : Loudness.gain(volume) * TrackLevel.factor(currentTrack?.level ?? 0)
    }
    func applyVolume() { backend?.setVolume(outputGain) }

    /// Sets the level of these tracks (in a playlist, or the loose ones). The playing one changes straight away.
    func setTrackLevel(_ db: Double, tracks ids: [UUID], in pid: UUID) {
        let level = TrackLevel.clamp(db)
        for id in ids {
            if pid == transientID {
                if let i = transient.tracks.firstIndex(where: { $0.id == id }) { transient.tracks[i].levelDB = level == 0 ? nil : level }
            } else {
                Library.shared.mutateTrack(id) { $0.levelDB = level == 0 ? nil : level }
            }
        }
        if pid == transientID { panel.refreshNowPlaying() }
        if let c = current, c.playlist == pid, ids.contains(c.track) { applyVolume() }
        var note = ids.count == 1 ? "Track volume \(TrackLevel.label(level))" : "\(ids.count) tracks: \(TrackLevel.label(level))"
        if level == 0 { note = ids.count == 1 ? "Track volume as recorded" : "\(ids.count) tracks as recorded" }
        // YouTube's player stops at 100 %: a boost only shows while Reel's volume has room
        if level > 0, let t = currentTrack, ids.contains(t.id), t.kind == .youtube, Loudness.gain(volume) * TrackLevel.factor(level) > 1 {
            note += " · YouTube can't go above full volume"
        }
        toast.show(note, symbol: level > 0 ? "speaker.plus.fill" : level < 0 ? "speaker.minus.fill" : "speaker.wave.2.fill", sticky: false)
    }

    /// ⌥⌘↑ / ⌥⌘↓: the playing track a decibel louder or quieter.
    func nudgeTrackLevel(_ delta: Double) {
        guard let c = current, let t = currentTrack else { NSSound.beep(); return }
        setTrackLevel(t.level + delta, tracks: [c.track], in: c.playlist)
    }
    @objc func menuTrackLouder(_ sender: Any?) { nudgeTrackLevel(1) }
    @objc func menuTrackQuieter(_ sender: Any?) { nudgeTrackLevel(-1) }
    @objc func menuTrackLevelReset(_ sender: Any?) {
        guard let c = current else { return }
        setTrackLevel(0, tracks: [c.track], in: c.playlist)
    }

    /// The track volume list (from a track's right-click icons): the presets, with the current level ticked.
    func showTrackLevelMenu(for tracks: [Track], in pid: UUID, at screenPoint: NSPoint) {
        let m = NSMenu()
        let levels = Set(tracks.map(\.level))
        let header = tracks.count == 1 ? "Track volume" : "Volume of \(tracks.count) tracks"
        if #available(macOS 14.0, *) { m.addItem(.sectionHeader(title: header)) }
        else { let h = NSMenuItem(title: header, action: nil, keyEquivalent: ""); h.isEnabled = false; m.addItem(h) }
        var presets = TrackLevel.presets
        if levels.count == 1, let l = levels.first, !presets.contains(l) { presets.append(l); presets.sort(by: >) }   // e.g. +5 from ⌥⌘↑
        for db in presets {
            let i = ClosureMenuItem(title: db == 0 ? "0 dB (as recorded)" : TrackLevel.label(db)) { [weak self] in
                self?.setTrackLevel(db, tracks: tracks.map(\.id), in: pid)
            }
            i.state = levels == [db] ? .on : .off
            m.addItem(i)
        }
        DispatchQueue.main.async { m.popUp(positioning: nil, at: screenPoint, in: nil) }
    }
    func panelPrev() { prevTrack() }
    func panelPlayPause() { togglePlay() }
    func panelNext() { nextTrack() }
    func panelLoopCurrent() { toggleLoop() }
    func panelOpenFiles() { openDocument(nil) }
    func panelNotice(_ text: String, symbol: String, sticky: Bool) { toast.show(text, symbol: symbol, sticky: sticky) }
    func panelWantsToBeSeen() {
        openPanelTemporarily()
        scheduleAutoClose(after: 2.5)
    }

    func panelToggleShuffle() { extras.toggleShuffle() }

    func panelToggleLoop(track: UUID) {
        if let i = transient.tracks.firstIndex(where: { $0.id == track }) { transient.tracks[i].loop.toggle() }
        Library.shared.mutateTrack(track) { $0.loop.toggle() }
        updateHUDState()
    }

}
