import AppKit
import UniformTypeIdentifiers

/// Loose items (playing, but not in a playlist), the drop highlight, and drag and drop.
extension PlaylistPanel {
    // MARK: Loose items (playing, but not in a playlist)

    func refreshLoose() {
        let shown = Library.shared.playlist(shownID)
        let unsaved = shown?.isUnsaved == true
        if unsaved != !saveBar.isHidden { saveBar.isHidden = !unsaved; needsLayout = true }
        if unsaved, let shown {
            saveBar.set(title: shown.name, tip: "Keep “\(shown.name)” with your playlists")
        }
        let info = delegate?.looseInfo
        let wasHidden = looseBar.isHidden
        looseBar.isHidden = info == nil
        if let info {
            let name = Library.shared.playlist(shownID)?.name ?? "this playlist"
            looseBar.set(title: info.count > 1 ? "\(info.title) + \(info.count - 1) more" : info.title,
                         tip: "Add \(info.count == 1 ? "it" : "all \(info.count)") to “\(name)” — the one shown here")
        }
        if wasHidden != looseBar.isHidden { needsLayout = true }
    }

    @objc func addLooseClicked() { delegate?.panelAddLoose() }
    @objc func saveClicked() { save(shownID) }

    /// Keeps a playlist opened from a .reel file.
    func save(_ id: UUID) {
        Library.shared.save(id)
        let name = Library.shared.playlist(id)?.name ?? "playlist"
        delegate?.panelNotice("Saved “\(name)” to your playlists", symbol: "checkmark.circle.fill", sticky: false)
        refreshLoose()
    }
    var debugLooseBar: LooseBar { looseBar }
    var debugSaveBarShown: Bool { !saveBar.isHidden }
    var countLabelText: String { countLabel.stringValue }

    /// Selects these tracks and scrolls to them (after they were added).
    func reveal(trackIDs: [UUID]) {
        let rows = IndexSet(tracks.enumerated().filter { trackIDs.contains($0.element.id) }.map(\.offset))
        table.selectRowIndexes(rows, byExtendingSelection: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard let last = rows.last, let first = rows.first else { return }
            self.table.scrollRowToVisible(last)
            self.table.scrollRowToVisible(first)
        }
    }

    /// Where something pasted with the pointer at this spot (window coordinates) would go: before the row
    /// under the pointer (after it, in its lower half), the end of the list below the last row, nil outside the list.
    func insertionRow(atWindowPoint wp: NSPoint) -> Int? {
        guard !isHidden, mode == .tracks, scroll.convert(scroll.bounds, to: self).contains(convert(wp, from: nil)) else { return nil }
        if !filter.isEmpty { return allTracks.count }          // searching: added at the end
        let tp = table.convert(wp, from: nil)
        let r = table.row(at: tp)
        guard r >= 0 else { return tracks.count }
        return tp.y < table.rect(ofRow: r).midY ? r : r + 1      // the table is flipped: smaller y is higher
    }

    // MARK: Drop highlight

    struct DropSummary { var detail: String; var isPlaylist: Bool }

    /// What's being dragged, in a few words — or nil if there's nothing Reel can add in it.
    static func dropSummary(_ pb: NSPasteboard) -> DropSummary? {
        if let files = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
            let lists = files.filter { ["reel", "json"].contains($0.pathExtension.lowercased()) }
            if files.count == 1 {
                let f = files[0]
                if !lists.isEmpty { return DropSummary(detail: "“\(f.deletingPathExtension().lastPathComponent)”", isPlaylist: true) }
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: f.path, isDirectory: &isDir), isDir.boolValue {
                    return DropSummary(detail: "Folder “\(f.lastPathComponent)”", isPlaylist: false)
                }
                return DropSummary(detail: "“\(f.deletingPathExtension().lastPathComponent)”", isPlaylist: false)
            }
            return DropSummary(detail: "\(files.count) items", isPlaylist: lists.count == files.count)
        }
        let n = MediaResolver.linkCount(in: pasteboardText(pb))
        return n == 0 ? nil : DropSummary(detail: n == 1 ? "1 link" : "\(n) links", isPlaylist: false)
    }

    /// Shows the outline over the playlist; false if the drag has nothing addable.
    func showDropHighlight(_ pb: NSPasteboard) -> Bool {
        guard let s = Self.dropSummary(pb) else { dropHighlight.hide(); return false }
        let name = Library.shared.playlist(shownID)?.name ?? "playlist"
        dropHighlight.show(title: s.isPlaylist ? "Drop to open playlist" : "Add to “\(name)”", detail: s.detail)
        return true
    }

    func setBusy(_ d: Int) {
        resolving += d
        if resolving > 0 { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    // MARK: Drag & drop

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(row), forType: reorderType)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        if let src = info.draggingSource as? NSTableView, src === table || src === playlistTable {
            guard src === tableView else { return [] }          // reorder within the same list only
            if tableView === table && !filter.isEmpty { return [] }   // not while the list is filtered
            tableView.setDropRow(row, dropOperation: .above); return .move
        }
        if tableView === playlistTable {
            // onto a playlist: add it there
            let all = Library.shared.playlists
            guard !all.isEmpty, let s = Self.dropSummary(info.draggingPasteboard), !s.isPlaylist else { dropHighlight.hide(); return [] }
            let r = max(0, min(row, all.count - 1))
            tableView.setDropRow(r, dropOperation: .on)
            dropHighlight.show(title: "Add to “\(all[r].name)”", detail: s.detail)
            return .copy
        }
        guard showDropHighlight(info.draggingPasteboard) else { return [] }
        tableView.setDropRow(row, dropOperation: .above)
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        dropHighlight.hide()
        let pb = info.draggingPasteboard
        if tableView === playlistTable, info.draggingSource as? NSTableView === playlistTable {
            let rows = (pb.pasteboardItems ?? []).compactMap { $0.string(forType: reorderType).flatMap(Int.init) }
            Library.shared.movePlaylists(rows, to: row)
            return true
        }
        if tableView === playlistTable {
            guard row >= 0, row < Library.shared.playlists.count else { return false }
            show(playlist: Library.shared.playlists[row].id, animated: true)
            return acceptExternal(pb, at: nil)
        }
        if info.draggingSource as? NSTableView === table {
            let rows = (pb.pasteboardItems ?? []).compactMap { $0.string(forType: reorderType).flatMap(Int.init) }.sorted()
            Library.shared.mutate(shownID) { p in
                let moving = rows.filter { $0 < p.tracks.count }.map { p.tracks[$0] }
                let before = rows.filter { $0 < row }.count
                for r in rows.reversed() where r < p.tracks.count { p.tracks.remove(at: r) }
                p.tracks.insert(contentsOf: moving, at: min(row - before, p.tracks.count))
            }
            return true
        }
        return acceptExternal(pb, at: row)
    }

    /// Shared with the video area and ⌘V. Takes files, or every link found in the URLs/text on the pasteboard.
    @discardableResult
    func acceptExternal(_ pb: NSPasteboard, at row: Int?, playFirst: Bool = false) -> Bool {
        if let files = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
            add(files: files, at: row, playFirst: playFirst); return true
        }
        let text = Self.pasteboardText(pb)
        guard !text.isEmpty else { return false }
        add(text: text, at: row, playFirst: playFirst)
        return true
    }

    /// Every URL / line of text on the pasteboard, de-duplicated, one per line.
    static func pasteboardText(_ pb: NSPasteboard) -> String {
        var lines: [String] = []
        for item in pb.pasteboardItems ?? [] {
            if let u = item.string(forType: .URL) { lines.append(u) }
            if let t = item.string(forType: .string) { lines.append(t) }
        }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] { lines += urls.map(\.absoluteString) }
        var seen = Set<String>()
        return lines.flatMap { $0.components(separatedBy: .newlines) }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
            .joined(separator: "\n")
    }

    // Header / transport bar area (the list handles its own drops above).
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { showDropHighlight(sender.draggingPasteboard) ? .copy : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropHighlight.hide() }
    override func draggingEnded(_ sender: NSDraggingInfo) { dropHighlight.hide() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropHighlight.hide()
        return acceptExternal(sender.draggingPasteboard, at: nil)
    }
}
