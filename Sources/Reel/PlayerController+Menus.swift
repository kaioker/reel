import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// Loose items, the menu bar's actions and the right-click menus.
extension PlayerController {
    // MARK: Loose items → a playlist

    var looseInfo: (title: String, count: Int)? {
        guard let c = current, c.playlist == transientID, let t = transient.tracks.first(where: { $0.id == c.track }) else { return nil }
        return (t.displayName, transient.tracks.count)
    }

    /// Adds what's playing loose (and anything queued with it) to the end of the shown playlist. Playback carries on
    /// uninterrupted; from now on it's a normal playlist track. Files already in that playlist aren't added twice.
    func panelAddLoose() {
        guard let c = current, c.playlist == transientID, !transient.tracks.isEmpty else { return }
        let target = panel.shownID
        let existing = Library.shared.playlist(target)?.tracks ?? []
        var nowID = c.track, added: [UUID] = [], revealIDs: [UUID] = []
        var items: [Track] = []
        for var t in transient.tracks {
            if let dup = existing.first(where: { $0.source == t.source && $0.kind == t.kind }) {
                if t.id == c.track { nowID = dup.id }
                revealIDs.append(dup.id); continue
            }
            t.loop = false                     // like anything added to a playlist
            items.append(t); added.append(t.id); revealIDs.append(t.id)
        }
        Library.shared.mutate(target) { $0.tracks.append(contentsOf: items) }
        current = (target, nowID)
        Prefs.lastPlaylist = target.uuidString
        transient = Playlist(id: transientID, name: "Opened files")
        let name = Library.shared.playlist(target)?.name ?? "playlist"
        let what = items.count == 1 ? "“\(items[0].displayName)”" : "\(items.count) items"
        toast.show(items.isEmpty ? "Already in “\(name)”" : "Added \(what) to “\(name)”", symbol: "plus.circle.fill", sticky: false)
        panel.refreshNowPlaying()
        panel.reveal(trackIDs: revealIDs)
        updateHUDState()
    }
    @objc func newPlaylist(_ sender: Any?) {
        if !panelOpen { setPanel(open: true) }
        panel.newPlaylist()
    }
    @objc func menuTogglePlay(_ sender: Any?) { togglePlay() }
    @objc func menuShuffle(_ sender: Any?) { extras.toggleShuffle() }
    @objc func menuFind(_ sender: Any?) {
        panelAutoOpened = false; autoCloseWork?.cancel()
        if !panelOpen { setPanel(open: true) }
        panel.beginSearch()
    }
    @objc func menuStopAfter(_ sender: Any?) { extras.toggleStopAfter() }
    @objc func menuNextFrame(_ sender: Any?) { extras.step(1) }
    @objc func menuPrevFrame(_ sender: Any?) { extras.step(-1) }
    @objc func menuSkipFwd(_ sender: Any?) { skip(10) }
    @objc func menuSkipBack(_ sender: Any?) { skip(-10) }
    @objc func menuNext(_ sender: Any?) { nextTrack() }
    @objc func menuPrev(_ sender: Any?) { prevTrack() }
    @objc func menuLoop(_ sender: Any?) { toggleLoop() }
    @objc func menuPin(_ sender: Any?) { togglePin() }
    @objc func menuPlaylist(_ sender: Any?) { togglePlaylist() }
    @objc func menuMute(_ sender: Any?) { hudToggleMute() }
    /// ⌘0: the video at its native resolution (1 video pixel = 1 screen pixel), or as large as fits on
    /// the screen if that's smaller. Keeps whichever screen edges/corner the window is parked against.
    @objc func menuActualAspect(_ sender: Any?) {
        guard !isFullscreen else { return }
        let scale = window.backingScaleFactor
        // YouTube doesn't report its resolution; assume 1080p. Nothing/audio: a 1280-wide 16:9-ish frame.
        let px = nativeSize.map { CGSize(width: $0.width * crop.width, height: $0.height * crop.height) } ?? (ytBackendActive ? CGSize(width: 1920, height: 1080) : CGSize(width: 1280 * scale, height: 1280 * scale / aspect))
        let pw = panelOpen ? panelW : 0
        let v = clampVideo(px.width / scale, extraW: pw)          // also caps at the screen size
        let target = place(NSSize(width: v.width + pw, height: v.height), from: window.frame)
        if debugLog { print("fit: native \(Int(px.width))x\(Int(px.height))px @\(scale)x -> \(Int(target.width))x\(Int(target.height))"); fflush(stdout) }
        animate(to: target)
    }

    private var ytBackendActive: Bool { backend is YouTubeBackend }   // (no `ytBackend` here: that would create one)

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(menuLoop(_:)): item.state = currentTrack?.loop == true ? .on : .off; return current != nil
        case #selector(menuPin(_:)): item.state = Prefs.alwaysOnTop ? .on : .off
        case #selector(menuCropBars(_:)): item.state = Prefs.cropBars ? .on : .off
        case #selector(menuPlaylist(_:)): item.title = panelOpen ? "Hide Playlist" : "Show Playlist"
        case #selector(menuMute(_:)): item.state = muted ? .on : .off
        case #selector(menuShuffle(_:)): item.state = extras.shuffle ? .on : .off
        case #selector(menuStopAfter(_:)): item.state = extras.stopAfterCurrent ? .on : .off; return current != nil
        case #selector(menuNextFrame(_:)), #selector(menuPrevFrame(_:)): return current != nil
        case #selector(menuTrackLouder(_:)): return current != nil && (currentTrack?.level ?? 0) < TrackLevel.range.upperBound
        case #selector(menuTrackQuieter(_:)): return current != nil && (currentTrack?.level ?? 0) > TrackLevel.range.lowerBound
        case #selector(menuTrackLevelReset(_:)):
            let l = currentTrack?.level ?? 0
            item.title = l == 0 ? "Reset Track Volume" : "Reset Track Volume (now \(TrackLevel.label(l)))"
            return l != 0
        case #selector(menuTogglePlay(_:)): item.title = (backend?.isPlaying == true ? "Pause" : "Play") + "    Space"
        default: break
        }
        return true
    }

    /// The track actions both right-click menus share (on the video: what's playing; in the playlist: that
    /// track), in the same order with the same icons. Each menu adds its own after a divider.
    func trackMenuItems(_ t: Track, playlist pid: UUID, selection: [Track]) -> [IconMenu.Item] {
        let isCurrent = current?.track == t.id
        let playing = isCurrent && backend?.isPlaying == true
        let inLibrary = Library.shared.playlist(pid) != nil          // not a loose file
        let picked = selection.isEmpty ? [t] : selection
        var items: [IconMenu.Item] = [
            isCurrent
                ? .init(symbol: playing ? "pause.fill" : "play.fill", tip: playing ? "Pause (Space)" : "Play (Space)") { [weak self] _ in self?.togglePlay() }
                : .init(symbol: "play.fill", tip: "Play") { [weak self] _ in self?.play(playlist: pid, track: t.id) },
            .init(symbol: "repeat.1", tip: t.loop ? "Stop looping this track (L)" : "Loop this track (L)", on: t.loop) { [weak self] _ in
                if isCurrent { self?.toggleLoop() } else { self?.panelToggleLoop(track: t.id) } },
            .init(symbol: "shuffle", tip: extras.shuffle ? "Shuffle is on (S)" : "Shuffle (S)", on: extras.shuffle) { [weak self] _ in self?.extras.toggleShuffle() },
        ]
        if inLibrary {
            let strike = !t.isSkipped
            items.append(.init(symbol: "strikethrough", tip: strike ? "Skip — stays in the playlist, playback passes over it" : "Stop skipping",
                               on: t.isSkipped) { _ in for x in picked { Library.shared.mutateTrack(x.id) { $0.skip = strike ? true : nil } } })
            items.append(.init(symbol: "pencil", tip: "Rename") { [weak self] _ in self?.renameTrack(t.id, in: pid) })
        }
        if t.kind == .local {
            items.append(.init(symbol: "folder", tip: "Show in Finder") { _ in if let u = t.url { NSWorkspace.shared.activateFileViewerSelecting([u]) } })
        } else {
            items.append(.init(symbol: "link", tip: "Copy link") { _ in
                guard let u = t.url else { return }
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString(u.absoluteString, forType: .string) })
        }
        let levelled = picked.contains { $0.level != 0 }
        items.append(.init(symbol: "speaker.wave.2", tip: t.level == 0 ? "Track volume — level this track against the others (⌥⌘↑ / ⌥⌘↓ while it plays)"
                                                                     : "Track volume: \(TrackLevel.label(t.level))", on: levelled) { [weak self] _ in
            self?.showTrackLevelMenu(for: picked, in: pid, at: NSEvent.mouseLocation) })
        if isCurrent {
            items.append(.init(symbol: "captions.bubble", tip: "Speed, audio track, subtitles, stop after this") { [weak self] _ in
                self?.extras.popUpMenu(at: NSEvent.mouseLocation) })
        }
        items.append(.airPlay(avBackend.player))
        return items
    }

    /// Rename from a right-click: shows the track in the playlist and starts editing its name.
    func renameTrack(_ id: UUID, in pid: UUID) {
        panelAutoOpened = false; autoCloseWork?.cancel()
        let wasOpen = panelOpen
        if !panelOpen { setPanel(open: true) }
        if panel.shownID != pid || panel.mode != .tracks { panel.show(playlist: pid, animated: wasOpen) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { self.panel.beginRename(trackID: id) }
    }

    /// Right-click on the video: what's playing (the shared track actions), then the player's own.
    func showContextMenu() {
        var items: [IconMenu.Item] = []
        if let t = currentTrack, let c = current { items = trackMenuItems(t, playlist: c.playlist, selection: [t]) + [.divider] }
        if looseInfo != nil {
            items.append(.init(symbol: "text.badge.plus", tip: "Add this to “\(Library.shared.playlist(panel.shownID)?.name ?? "the playlist")”") { [weak self] _ in
                guard let self else { return }
                self.panelAddLoose()
                self.panelWantsToBeSeen()
            })
        }
        items += [
            .init(symbol: Prefs.alwaysOnTop ? "pin.fill" : "pin", tip: "Always on top", on: Prefs.alwaysOnTop) { [weak self] _ in self?.togglePin() },
            .init(symbol: "sidebar.right", tip: panelOpen ? "Hide playlist" : "Show playlist", on: panelOpen) { [weak self] _ in self?.togglePlaylist() },
            .init(symbol: "plus", tip: "Add files…") { [weak self] _ in self?.openDocument(nil) },
            .init(symbol: "doc.on.clipboard", tip: "Paste links (⌘V)") { [weak self] _ in self?.paste(nil) },
            .init(symbol: isFullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                  tip: isFullscreen ? "Exit full screen" : "Full screen") { [weak self] _ in self?.window.toggleFullScreen(nil) },
        ]
        if current == nil { items.append(.airPlay(avBackend.player)) }
        IconMenu.shared.show(items, at: NSEvent.mouseLocation)
    }
}
