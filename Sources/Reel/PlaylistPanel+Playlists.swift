import AppKit
import UniformTypeIdentifiers

/// All playlists: the list of them, right-click menus, and playlist actions.
extension PlaylistPanel {
    // MARK: All playlists

    func toggleMode() { setMode(mode == .playlists ? .tracks : .playlists, animated: true) }

    func setMode(_ m: Mode, animated: Bool) {
        if m != mode { lastSwap = Date() }
        mode = m
        progress = m == .playlists ? 1 : 0
        applyProgress(animated: animated && window != nil)
        reloadHeader()
        if m == .playlists, let i = Library.shared.index(of: shownID) {
            playlistTable.selectRowIndexes([i], byExtendingSelection: false)
            playlistTable.scrollRowToVisible(i)
        }
    }

    func open(playlistAt row: Int) {
        guard row >= 0, row < Library.shared.playlists.count else { return }
        show(playlist: Library.shared.playlists[row].id, animated: true)
    }


    func configurePlaylist(_ cell: TrackCell, row: Int) {
        let all = Library.shared.playlists
        guard row < all.count else { return }
        let p = all[row]
        cell.trackID = nil
        cell.playlistID = p.id
        if !cell.title.editingName { cell.title.stringValue = p.name }
        cell.title.alphaValue = 1; cell.detail.alphaValue = 1
        cell.fixBtn.isHidden = true
        cell.detail.stringValue = (p.isUnsaved ? "Not saved · " : "") + Self.summary(p.tracks)
        let playing = delegate?.nowPlayingPlaylistID == p.id
        cell.badge.image = playing ? symbol("speaker.wave.2.fill", 11) : nil
        cell.badge.setAccessibilityLabel(playing ? "Now playing" : nil)
        cell.title.textColor = playing ? .controlAccentColor : .white
        cell.title.toolTip = "Click to open · right-click to rename, export or delete · drag to reorder"
        cell.title.onCommit = { name in
            let n = name.trimmingCharacters(in: .whitespaces)
            if !n.isEmpty { Library.shared.mutate(p.id) { $0.name = n } }
        }
        cell.needsLayout = true
    }


    func showPlaylistContextMenu(row: Int) {
        let all = Library.shared.playlists
        guard row >= 0, row < all.count else { return }
        playlistTable.selectRowIndexes([row], byExtendingSelection: false)
        let p = all[row]
        var items: [IconMenu.Item] = (p.isUnsaved ? [
            .init(symbol: "square.and.arrow.down", tip: "Save to your playlists") { [weak self] _ in self?.save(p.id) },
        ] : []) + [
            .init(symbol: "list.bullet", tip: "Open") { [weak self] _ in self?.show(playlist: p.id, animated: true) },
            .init(symbol: "pencil", tip: "Rename") { [weak self] _ in
                (self?.playlistTable.view(atColumn: 0, row: row, makeIfNecessary: true) as? TrackCell)?.title.beginRename() },
            .init(symbol: "square.and.arrow.up", tip: "Export…") { [weak self] _ in self?.export(p.id) },
        ]
        if let f = Library.shared.fileURL(for: p.id), FileManager.default.fileExists(atPath: f.path) {
            items.append(.init(symbol: "folder", tip: "Show in Finder") { _ in NSWorkspace.shared.activateFileViewerSelecting([f]) })
        }
        if !p.tracks.isEmpty {
            items.append(.init(symbol: "xmark.circle", tip: "Clear (remove every item)") { _ in Library.shared.mutate(p.id) { $0.tracks.removeAll() } })
        }
        items.append(.init(symbol: "trash", tip: "Delete playlist", destructive: true) { [weak self] _ in self?.deletePlaylist(p.id) })
        IconMenu.shared.show(items, at: NSEvent.mouseLocation)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { tableView === playlistTable ? Library.shared.playlists.count : tracks.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = (tableView.makeView(withIdentifier: .init("cell"), owner: self) as? TrackCell) ?? {
            let c = TrackCell(); c.identifier = .init("cell"); return c
        }()
        if tableView === playlistTable { configurePlaylist(cell, row: row) } else { configure(cell, row: row) }
        return cell
    }

    func configure(_ cell: TrackCell, row: Int) {
        guard row < tracks.count else { return }
        let t = tracks[row]
        cell.trackID = t.id
        cell.playlistID = nil
        if !cell.title.editingName {
            if t.isSkipped {
                cell.title.attributedStringValue = NSAttributedString(string: t.displayName, attributes: [
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    .strikethroughColor: NSColor.white.withAlphaComponent(0.5),
                    .font: cell.title.font ?? NSFont.systemFont(ofSize: 13, weight: .medium),
                    .foregroundColor: delegate?.nowPlayingTrackID == t.id ? NSColor.controlAccentColor : NSColor.white,
                ])
            } else {
                cell.title.stringValue = t.displayName
            }
        }
        let missing = !t.isAvailable
        cell.title.alphaValue = missing ? 0.3 : t.isSkipped ? 0.45 : 1
        cell.detail.alphaValue = missing ? 0.3 : t.isSkipped ? 0.45 : 1
        if missing { cell.detail.stringValue = "Missing · " + (t.url?.lastPathComponent.removingPercentEncoding ?? "file") }
        cell.fixBtn.isHidden = !missing
        cell.fixBtn.target = self
        cell.fixBtn.action = #selector(fixClicked(_:))
        cell.needsLayout = true
        cell.title.toolTip = t.customName != nil ? "\(t.autoTitle)\n\(t.url?.absoluteString ?? "")" : (t.url?.absoluteString ?? "")
        var d = t.subtitle
        if let dur = t.duration, dur > 0 { d += " · " + formatTime(dur) }
        if t.level != 0 { d += " · " + TrackLevel.label(t.level) }
        if t.customName != nil { d += " · " + t.autoTitle }
        cell.detail.stringValue = d
        let playing = delegate?.nowPlayingTrackID == t.id
        cell.badge.image = playing ? symbol("speaker.wave.2.fill", 11) : nil
        cell.badge.setAccessibilityLabel(playing ? "Now playing" : nil)
        cell.title.textColor = playing ? .controlAccentColor : .white
        cell.title.onCommit = { name in
            let n = name.trimmingCharacters(in: .whitespaces)
            Library.shared.mutateTrack(t.id) { $0.customName = n.isEmpty || n == $0.autoTitle ? nil : n }
        }
    }

    @objc private func rowLoop(_ sender: NSButton) {
        guard let cell = sender.superview as? TrackCell, let id = cell.trackID else { return }
        delegate?.panelToggleLoop(track: id)
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { RoundedRowView() }

    func play(row: Int) {
        guard row >= 0, row < tracks.count else { return }
        if !tracks[row].isAvailable { fix(trackID: tracks[row].id); return }
        followsCurrent = true
        delegate?.panelPlay(playlist: shownID, track: tracks[row].id)
    }

    func removeSelected() {
        let ids = Set(table.selectedRowIndexes.compactMap { $0 < tracks.count ? tracks[$0].id : nil })
        guard !ids.isEmpty else { return }
        Library.shared.mutate(shownID) { $0.tracks.removeAll { ids.contains($0.id) } }
    }

    // MARK: Right-click (icon row)

    func showContextMenu(row: Int, event: NSEvent) {
        guard row >= 0, row < tracks.count else { return }
        if !table.selectedRowIndexes.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
        let t = tracks[row], pid = shownID
        let picked = table.selectedRowIndexes.compactMap { $0 < tracks.count ? tracks[$0] : nil }
        let many = picked.count
        // the same track actions as the video's right-click, then the playlist's own
        var items = delegate?.trackMenuItems(t, playlist: pid, selection: picked) ?? []
        items.append(.divider)
        items.append(.init(symbol: "text.line.first.and.arrowtriangle.forward", tip: many > 1 ? "Play these next" : "Play next") { [weak self] _ in
            self?.playNext() })
        if Library.shared.playlists.contains(where: { $0.id != pid }) {
            items.append(.init(symbol: "rectangle.stack.badge.plus", tip: "Copy to another playlist") { [weak self] sender in
                self?.showCopyToMenu(from: sender) })
        }
        if t.customName != nil {
            items.append(.init(symbol: "arrow.uturn.backward", tip: "Reset name to “\(t.autoTitle)”") { _ in
                Library.shared.mutateTrack(t.id) { $0.customName = nil } })
        }
        items.append(.init(symbol: "trash", tip: many > 1 ? "Remove \(many) items" : "Remove", destructive: true) { [weak self] _ in
            self?.removeSelected() })
        IconMenu.shared.show(items, at: NSEvent.mouseLocation)
    }

    /// Moves the selected tracks to right after the one playing (copies them across if it's
    /// in another playlist). With nothing playing, they go to the top.
    func playNext() {
        let picked = table.selectedRowIndexes.compactMap { $0 < tracks.count ? tracks[$0] : nil }
        let currentID = delegate?.nowPlayingTrackID
        let moving = picked.filter { $0.id != currentID }
        guard !moving.isEmpty else { return }
        let ids = Set(moving.map(\.id))
        let target = currentID.flatMap { id in Library.shared.playlists.first { $0.tracks.contains { $0.id == id } }?.id } ?? shownID
        if target == shownID {
            Library.shared.mutate(target) { p in
                p.tracks.removeAll { ids.contains($0.id) }
                let at = currentID.flatMap { id in p.tracks.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
                p.tracks.insert(contentsOf: moving, at: at)
            }
        } else {
            Library.shared.mutate(target) { p in
                let at = currentID.flatMap { id in p.tracks.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
                p.tracks.insert(contentsOf: moving.map { var c = $0; c.id = UUID(); return c }, at: at)
            }
        }
    }

    func beginRename(trackID: UUID) {
        guard let row = tracks.firstIndex(where: { $0.id == trackID }) else { return }
        table.scrollRowToVisible(row)
        (table.view(atColumn: 0, row: row, makeIfNecessary: true) as? TrackCell)?.title.beginRename()
    }

    /// Playlist names have to be words, so this one small choice is a normal menu.
    private func showCopyToMenu(from sender: NSView) {
        let picked = table.selectedRowIndexes.compactMap { $0 < tracks.count ? tracks[$0] : nil }
        let m = NSMenu()
        for p in Library.shared.playlists where p.id != shownID {
            let i = NSMenuItem(title: p.name, action: #selector(copyToPlaylist(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = (p.id, picked)
            m.addItem(i)
        }
        let at = NSEvent.mouseLocation
        DispatchQueue.main.async { m.popUp(positioning: nil, at: at, in: nil) }
    }
    @objc private func copyToPlaylist(_ s: NSMenuItem) {
        guard let (dest, picked) = s.representedObject as? (UUID, [Track]) else { return }
        Library.shared.mutate(dest) { p in p.tracks += picked.map { var t = $0; t.id = UUID(); return t } }
    }

    // MARK: Playlists

    /// A new playlist: shown in the playlists list with its name ready to type.
    @objc func newPlaylist() {
        let p = Library.shared.addPlaylist(named: Library.shared.nextPlaylistName())
        shownID = p.id
        reloadAll()
        setMode(.playlists, animated: true)
        guard let row = Library.shared.index(of: p.id) else { return }
        playlistTable.selectRowIndexes([row], byExtendingSelection: false)
        playlistTable.scrollRowToVisible(row)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            (self.playlistTable.view(atColumn: 0, row: row, makeIfNecessary: true) as? TrackCell)?.title.beginRename()
        }
    }
    func deletePlaylist(_ id: UUID) {
        guard let p = Library.shared.playlist(id) else { return }
        let a = NSAlert()
        a.messageText = "Delete “\(p.name)”?"
        a.informativeText = p.tracks.isEmpty ? "" : "Its \(p.tracks.count) items will be removed. Files on disk are not touched."
        a.addButton(withTitle: "Delete"); a.addButton(withTitle: "Cancel")
        a.buttons[0].hasDestructiveAction = true
        guard let w = window else { return }
        a.beginSheetModal(for: w) { r in
            guard r == .alertFirstButtonReturn else { return }
            Library.shared.removePlaylist(p.id)
            if self.shownID == p.id { self.shownID = Library.shared.playlists[0].id }
        }
    }

}
