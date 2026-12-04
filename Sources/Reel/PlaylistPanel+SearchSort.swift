import AppKit
import UniformTypeIdentifiers

/// Searching and sorting the shown playlist.
extension PlaylistPanel {
    // MARK: Search

    @objc func searchClicked() { searching ? endSearch() : beginSearch() }
    func debugSearch(_ text: String) { searchField.stringValue = text; controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: searchField)) }
    var debugCount: String { countLabel.stringValue }


    func beginSearch() {
        if mode == .playlists { show(playlist: shownID, animated: true) }
        searching = true
        searchField.isHidden = false
        needsLayout = true
        window?.makeFirstResponder(searchField)
    }

    func endSearch(reload: Bool = true) {
        guard searching || !filter.isEmpty else { return }
        searching = false
        filter = ""
        searchField.stringValue = ""
        searchField.isHidden = true
        needsLayout = true
        if window?.firstResponder === searchField.currentEditor() { window?.makeFirstResponder(table) }
        if reload { reloadAll() }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSSearchField) === searchField else { return }
        filter = searchField.stringValue.trimmingCharacters(in: .whitespaces)
        table.deselectAll(nil)
        reloadAll()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard control === searchField else { return false }
        if sel == #selector(NSResponder.cancelOperation(_:)) { endSearch(); return true }          // Esc
        if sel == #selector(NSResponder.insertNewline(_:)), !tracks.isEmpty { play(row: 0); return true }   // Return plays the first match
        if sel == #selector(NSResponder.moveDown(_:)), !tracks.isEmpty {
            window?.makeFirstResponder(table); table.selectRowIndexes([0], byExtendingSelection: false); return true
        }
        return false
    }

    // MARK: Sort (reorders the playlist; ⌘Z puts it back)

    enum Sort: String, CaseIterable {
        case titleAZ = "Title (A to Z)", titleZA = "Title (Z to A)"
        case shortest = "Length (shortest first)", longest = "Length (longest first)"
        case reverse = "Reverse order"
    }

    @objc func sortClicked() {
        let m = NSMenu()
        for how in Sort.allCases {
            if how == .reverse { m.addItem(.separator()) }
            m.addItem(ClosureMenuItem(title: how.rawValue) { [weak self] in self?.sortShown(how) })
        }
        m.popUp(positioning: nil, at: NSPoint(x: 0, y: sortBtn.bounds.height + 2), in: sortBtn)
    }

    func sortShown(_ how: Sort) {
        let id = shownID
        guard let before = Library.shared.playlist(id)?.tracks.map(\.id), before.count > 1 else { return }
        Library.shared.mutate(id) { p in
            switch how {
            case .titleAZ: p.tracks.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
            case .titleZA: p.tracks.sort { $0.displayName.localizedStandardCompare($1.displayName) == .orderedDescending }
            case .shortest: p.tracks.sort { ($0.duration ?? .infinity) < ($1.duration ?? .infinity) }
            case .longest: p.tracks.sort { ($0.duration ?? -1) > ($1.duration ?? -1) }
            case .reverse: p.tracks.reverse()
            }
        }
        registerUndo(restoring: before, in: id, name: "Sort")
        delegate?.panelNotice("Sorted: \(how.rawValue.lowercased()) · ⌘Z to undo", symbol: "arrow.up.arrow.down", sticky: false)
    }

    /// Puts the playlist back in `order` (tracks added since go at the end), with redo.
    private func registerUndo(restoring order: [UUID], in id: UUID, name: String) {
        guard let um = window?.undoManager else { return }
        um.registerUndo(withTarget: self) { panel in
            guard let now = Library.shared.playlist(id)?.tracks else { return }
            let current = now.map(\.id)
            Library.shared.mutate(id) { p in
                let byID = Dictionary(uniqueKeysWithValues: p.tracks.map { ($0.id, $0) })
                let ordered = order.compactMap { byID[$0] }
                p.tracks = ordered + p.tracks.filter { !order.contains($0.id) }
            }
            panel.registerUndo(restoring: current, in: id, name: name)
        }
        um.setActionName(name)
    }

}
