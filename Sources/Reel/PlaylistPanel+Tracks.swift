import AppKit
import UniformTypeIdentifiers

/// The shown playlist: two-finger swipe between panes, fixing missing files, export, the transport row, the
/// table's data, and following the current track.
extension PlaylistPanel {
    // MARK: Two-finger swipe between the panes


    /// A sideways two-finger swipe anywhere in the playlist: the panes follow your fingers, and let go past
    /// halfway (or with a flick) to switch. Returns true if it took the event (vertical scrolls pass through).
    func trackSwipe(_ e: NSEvent) -> Bool {
        guard e.momentumPhase.isEmpty, !e.phase.isEmpty else { return swipeTracking }   // mouse wheels, momentum: not ours
        let dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
        if swipeTracking { return true }
        guard (e.phase == .began || e.phase == .changed), abs(dx) > abs(dy) * 1.5, abs(dx) > 0.5 else { return false }
        guard NSEvent.isSwipeTrackingFromScrollEventsEnabled else {
            // "Swipe between pages" is off in System Settings: switch once the swipe has gone far enough.
            fallbackSwipeX = e.phase == .began ? dx : fallbackSwipeX + dx
            let natural = e.isDirectionInvertedFromDevice ? 1.0 : -1.0
            if abs(fallbackSwipeX) > 40 {
                let towardLists = fallbackSwipeX * natural > 0
                if towardLists != (mode == .playlists) { toggleMode() }
                fallbackSwipeX = 0
            }
            return true
        }
        swipeTracking = true
        swipeStart = progress
        let atLists = mode == .playlists
        // gestureAmount > 0: fingers moving right, revealing the pane on the left (all playlists)
        e.trackSwipeEvent(options: [.lockDirection, .clampGestureAmount],
                          dampenAmountThresholdMin: atLists ? -1 : 0, max: atLists ? 0 : 1) { [weak self] amount, phase, complete, _ in
            guard let self else { return }
            self.progress = max(0, min(1, self.swipeStart + amount))
            self.applyProgress(interactive: true)
            if complete {
                self.swipeTracking = false
                let target: Mode = self.progress > 0.5 ? .playlists : .tracks
                self.setMode(target, animated: true)
            } else if phase == .cancelled {
                self.swipeTracking = false
            }
        }
        return true
    }

    /// Tests: freeze the slide part-way (as a swipe would), to see the cross-fade.
    func debugSetProgress(_ p: CGFloat) { progress = p; applyProgress(interactive: true) }
    /// Tests: is a pane mid-slide right now (its on-screen position between rest positions)?
    var debugSlideOffset: CGFloat { tracksPane.layer?.presentation()?.affineTransform().tx ?? -1 }

    override func scrollWheel(with event: NSEvent) {
        if trackSwipe(event) { return }
        super.scrollWheel(with: event)
    }

    // MARK: Fix missing files

    @objc func fixClicked(_ sender: NSButton) {
        guard let cell = sender.superview as? TrackCell, let id = cell.trackID else { return }
        fix(trackID: id)
    }

    /// Point a missing track at the right file. Other missing tracks whose files are in that
    /// same folder get relinked too.
    func fix(trackID: UUID) {
        guard let t = tracks.first(where: { $0.id == trackID }), let window else { return }
        let open = NSOpenPanel()
        open.allowedContentTypes = [.audiovisualContent, .playlist]   // .playlist: M3U / PLS lists
        open.message = "Where is “\(t.displayName)”?" + (t.url.map { "  (was \($0.lastPathComponent.removingPercentEncoding ?? $0.lastPathComponent))" } ?? "")
        open.prompt = "Use This File"
        if let old = t.url?.deletingLastPathComponent(), FileManager.default.fileExists(atPath: old.path) { open.directoryURL = old }
        open.beginSheetModal(for: window) { r in
            guard r == .OK, let picked = open.url else { return }
            self.relink(trackID, to: picked)
            if self.delegate?.isIdle ?? false { self.delegate?.panelPlay(playlist: self.shownID, track: trackID) }
        }
    }

    /// Returns how many *other* missing tracks were found in the same folder and relinked.
    @discardableResult
    func relink(_ trackID: UUID, to picked: URL) -> Int {
        Library.shared.mutateTrack(trackID) { $0.source = picked.absoluteString }
        let dir = picked.deletingLastPathComponent()
        var relinked = 0
        for other in Library.shared.playlists.flatMap(\.tracks) where !other.isAvailable {
            guard let name = other.url?.lastPathComponent.removingPercentEncoding else { continue }
            let candidate = dir.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: candidate.path) {
                Library.shared.mutateTrack(other.id) { $0.source = candidate.absoluteString }
                relinked += 1
            }
        }
        return relinked
    }

    // MARK: Export

    @objc func exportPlaylist() { export(shownID) }

    func export(_ id: UUID) {
        guard let p = Library.shared.playlist(id), let window else { return }
        // Passwords in links (a camera's address, a TV service's link): ask before they go into a file to share.
        let withSecrets = p.tracks.filter(PlaylistFile.hasSecrets).count
        guard withSecrets > 0 else { save(p, withoutSecrets: false, in: window); return }
        let a = NSAlert()
        a.messageText = withSecrets == 1 ? "“\(p.name)” has a password in one of its links"
                                         : "“\(p.name)” has passwords in \(withSecrets) of its links"
        a.informativeText = "For example a camera's address or a TV service's link. Anyone you give the exported file to could use them."
        a.addButton(withTitle: "Leave Them Out")
        a.addButton(withTitle: "Include Them")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { r in
            guard r != .alertThirdButtonReturn else { return }
            DispatchQueue.main.async { self.save(p, withoutSecrets: r == .alertFirstButtonReturn, in: window) }
        }
    }

    private func save(_ p: Playlist, withoutSecrets: Bool, in window: NSWindow) {
        let save = NSSavePanel()
        save.nameFieldStringValue = p.name.replacingOccurrences(of: "/", with: "-") + ".reel"
        save.allowedContentTypes = [.reelPlaylist]
        save.message = "Drop the exported file on Reel to import it."
        save.beginSheetModal(for: window) { r in
            guard r == .OK, let url = save.url else { return }
            do { try self.exportData(p, withoutSecrets: withoutSecrets).write(to: url, options: .atomic) }
            catch {
                let a = NSAlert(error: error)
                a.messageText = "Couldn't export “\(p.name)”"
                a.informativeText = error.localizedDescription
                a.beginSheetModal(for: window)
            }
        }
    }

    func exportData(_ p: Playlist, withoutSecrets: Bool = false) throws -> Data { try PlaylistFile(p, withoutSecrets: withoutSecrets).encoded() }

    // MARK: Transport row

    @objc func tPrev() { delegate?.panelPrev() }
    @objc func tPlay() { delegate?.panelPlayPause() }
    @objc func tNext() { delegate?.panelNext() }
    @objc func tLoop() { delegate?.panelLoopCurrent() }
    @objc func tShuffle() { delegate?.panelToggleShuffle() }

    func setShuffle(_ on: Bool) {
        shuffleBtn.on = on
        shuffleBtn.wantsLayer = true
        shuffleBtn.layer?.cornerRadius = 7
        shuffleBtn.layer?.backgroundColor = on ? NSColor.controlAccentColor.withAlphaComponent(0.28).cgColor : nil
        shuffleBtn.alphaValue = on ? 1 : 0.6
        shuffleBtn.toolTip = on ? "Shuffle is on — click to play in order (S)" : "Shuffle (S)"
    }
    @objc func tAdd() { if mode == .playlists { newPlaylist() } else { delegate?.panelOpenFiles() } }

    func setTransport(playing: Bool, loop: Bool, hasTrack: Bool) {
        playBtn.setSymbol(playing ? "pause.fill" : "play.fill", size: 15)
        loopBtn.on = loop
        loopBtn.wantsLayer = true
        loopBtn.layer?.cornerRadius = 7
        loopBtn.layer?.backgroundColor = (loop && hasTrack) ? NSColor.controlAccentColor.withAlphaComponent(0.28).cgColor : nil
        loopBtn.toolTip = loop ? "Looping this track — click to stop (L)" : "Loop this track (L)"
        loopBtn.alphaValue = hasTrack ? (loop ? 1 : 0.6) : 0.3
        loopBtn.isEnabled = hasTrack
    }

    // MARK: Data

    @objc func libraryChanged() {
        if Library.shared.playlist(shownID) == nil { shownID = Library.shared.playlists[0].id }
        if isEditingSomething { pendingReload = true; return }
        reloadAll()
    }

    private var isEditingSomething: Bool {
        if nameField.editingName { return true }
        for t in [table, playlistTable] {
            for r in 0..<t.numberOfRows {
                if let c = t.view(atColumn: 0, row: r, makeIfNecessary: false) as? TrackCell, c.title.editingName { return true }
            }
        }
        return false
    }

    func reloadAll() {
        // what VoiceOver calls the two lists
        table.setAccessibilityLabel("Tracks in “\(Library.shared.playlist(shownID)?.name ?? "playlist")”")
        playlistTable.setAccessibilityLabel("Your playlists")
        func keep(_ t: NSTableView, _ ids: () -> [UUID], _ reload: () -> Void) {
            let before = ids()
            let sel = Set(t.selectedRowIndexes.compactMap { $0 < before.count ? before[$0] : nil })
            reload()
            t.selectRowIndexes(IndexSet(ids().enumerated().filter { sel.contains($0.element) }.map(\.offset)), byExtendingSelection: false)
        }
        reloadHeader()
        keep(table, { tracks.map(\.id) }) { table.reloadData() }
        keep(playlistTable, { Library.shared.playlists.map(\.id) }) { playlistTable.reloadData() }
        emptyHint.isHidden = !tracks.isEmpty || bounds.height < 160
    }

    func reloadHeader() {
        needsLayout = true
        let n = Library.shared.playlists.count
        listsCount.stringValue = "\(n) playlist\(n == 1 ? "" : "s")"
        let p = Library.shared.playlist(shownID)
        nameField.stringValue = p?.name ?? ""
        nameField.toolTip = "Show all playlists (or swipe right with two fingers)"
        listsTitle.toolTip = "Back to “\(p?.name ?? "the playlist")” (or swipe left with two fingers)"
        addBtn.toolTip = mode == .playlists ? "New playlist" : "Add files… (paste links with ⌘V)"
        countLabel.stringValue = (p?.isUnsaved == true ? "Not saved · " : "")
            + (filter.isEmpty ? Self.summary(p?.tracks ?? []) : "\(tracks.count) of \(p?.tracks.count ?? 0) match")
        refreshLoose()
    }

    static func summary(_ ts: [Track]) -> String {
        let total = ts.compactMap(\.duration).reduce(0, +)
        var s = "\(ts.count) item\(ts.count == 1 ? "" : "s")"
        if total > 0 { s += " · " + formatTime(total) }
        return s
    }

    // MARK: Follow the current track

    /// On until you scroll the current track out of view; back on once you scroll it into view
    /// again or pick a track.

    private var currentRow: Int? {
        guard let id = delegate?.nowPlayingTrackID else { return nil }
        return tracks.firstIndex { $0.id == id }
    }

    private func isRowVisible(_ row: Int) -> Bool {
        let r = table.rect(ofRow: row), vis = scroll.contentView.documentVisibleRect
        return r.intersection(vis).height >= r.height * 0.5
    }

    @objc func userScrolled() {
        if let row = currentRow { followsCurrent = isRowVisible(row) }
    }

    func revealCurrent(animated: Bool = true) {
        guard followsCurrent, let row = currentRow, !isRowVisible(row) else { return }
        let r = table.rect(ofRow: row)
        let clip = scroll.contentView
        let maxY = max(0, table.bounds.height - clip.bounds.height)
        let y = min(maxY, max(0, r.midY - clip.bounds.height / 2))   // center it
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.25
                clip.animator().setBoundsOrigin(NSPoint(x: 0, y: y))
            }
        } else {
            clip.setBoundsOrigin(NSPoint(x: 0, y: y))
        }
        scroll.reflectScrolledClipView(clip)
    }

    func refreshNowPlaying() {
        refreshLoose()
        if let row = currentRow, isRowVisible(row) { followsCurrent = true }
        DispatchQueue.main.async { self.revealCurrent() }
        for r in 0..<table.numberOfRows {
            if let c = table.view(atColumn: 0, row: r, makeIfNecessary: false) as? TrackCell { configure(c, row: r) }
        }
        for r in 0..<playlistTable.numberOfRows {
            if let c = playlistTable.view(atColumn: 0, row: r, makeIfNecessary: false) as? TrackCell { configurePlaylist(c, row: r) }
        }
    }

    /// Shows a playlist's tracks. Doesn't play anything (pick a track for that), and isn't remembered:
    /// reopening the playlist pane shows what's playing.
    func show(playlist id: UUID, animated: Bool = false) {
        if shownID != id { table.deselectAll(nil); endSearch(reload: false) }    // a selection or search doesn't carry across playlists
        shownID = id
        reloadAll()
        followsCurrent = true
        setMode(.tracks, animated: animated)
        DispatchQueue.main.async { self.revealCurrent(animated: false) }
    }

    /// The playlist pane was (re)opened: show the playlist that's playing, at the playing track.
    func showPlaying() {
        show(playlist: delegate?.nowPlayingPlaylistID ?? shownID)
    }

}
