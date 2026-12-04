import AppKit
import UniformTypeIdentifiers

/// Adding things: files, links and lists, loose items, the drop highlight, and drag and drop.
extension PlaylistPanel {
    // MARK: Adding

    /// Adds resolved items to the shown playlist; autoplays the first one if nothing is playing.
    /// A YouTube *playlist* link first asks what to do with it (see `askAboutPlaylist`).
    func add(text: String, at index: Int?, playFirst: Bool = false) {
        let ytLists = MediaResolver.youtubePlaylistLinks(in: text)
        guard !ytLists.isEmpty else { addResolved(text: text, into: shownID, at: index, playFirst: playFirst); return }
        askAboutPlaylist(.youtube(text: text, links: ytLists), at: index, onVideo: false)
    }

    /// A playlist arriving by drop, paste or + : a .reel file, or a YouTube playlist link.
    enum IncomingPlaylist {
        case files([URL])
        case youtube(text: String, links: [(link: String, video: String?, list: String)])
    }

    /// Asks what to do with a playlist that was dropped / pasted / chosen. `onVideo`: it was dropped on the video
    /// (so whatever you pick also starts playing), rather than on the playlist (where it plays only if nothing is).
    func askAboutPlaylist(_ incoming: IncomingPlaylist, at index: Int?, onVideo: Bool) {
        guard let window else { return }
        let here = Library.shared.playlist(shownID)
        let a = NSAlert()
        var actions: [(String, () -> Void)] = []
        switch incoming {
        case .files(let urls):
            let read = urls.compactMap { u in PlaylistFile.readNamed(u).map { (u, $0.0, $0.1) } }
            guard let first = read.first else { return }
            let count = read.map(\.2.count).reduce(0, +)
            a.messageText = read.count == 1 ? "“\(first.1)” is a Reel playlist" : "These are \(read.count) Reel playlists"
            a.informativeText = "\(count) item\(count == 1 ? "" : "s"). What would you like to do with \(read.count == 1 ? "it" : "them")?"
            actions.append(("Play Without Saving", {
                let opened = read.compactMap { Library.shared.open(file: $0.0) }
                if let p = opened.first { self.delegate?.panelPlayOpened(p.id) }
            }))
            actions.append((read.count == 1 ? "Save as a New Playlist" : "Save as New Playlists", {
                var last: Playlist?
                for r in read { last = Library.shared.importPlaylist(named: r.1, tracks: r.2) }
                guard let p = last else { return }
                self.show(playlist: p.id, animated: true)
                self.delegate?.panelWantsToBeSeen()
                self.delegate?.panelNotice("Saved “\(p.name)” to your playlists", symbol: "square.and.arrow.down.fill", sticky: false)
                if (onVideo || (self.delegate?.isIdle ?? false)), let t = p.tracks.first(where: { $0.isPlayableInSequence }) {
                    self.delegate?.panelPlay(playlist: p.id, track: t.id)
                }
            }))
            if let here {
                actions.append(("Add Its Items to “\(here.name)”", {
                    self.insert(read.flatMap { $0.2.map { var t = $0; t.id = UUID(); return t } }, into: here.id, at: index, playFirst: onVideo)
                }))
            }
        case .youtube(let text, let links):
            let first = links[0]
            a.messageText = "That's a YouTube playlist"
            a.informativeText = "What would you like to do with it?"
            actions.append(("Play Without Saving", {
                self.resolve(text) { items in
                    Task { @MainActor in
                        let title = await MediaResolver.youtubePlaylistTitle(first.list) ?? "YouTube playlist"
                        let p = Library.shared.openUnsaved(named: title, tracks: items)
                        self.delegate?.panelPlayOpened(p.id)
                    }
                }
            }))
            actions.append(("Save as a New Playlist", {
                Task { @MainActor in
                    let title = await MediaResolver.youtubePlaylistTitle(first.list) ?? "YouTube playlist"
                    let p = Library.shared.addPlaylist(named: title)
                    self.show(playlist: p.id, animated: true)
                    self.addResolved(text: text, into: p.id, at: nil, playFirst: onVideo)
                }
            }))
            if let here {
                actions.append(("Add Its Videos to “\(here.name)”", { self.addResolved(text: text, into: here.id, at: index, playFirst: onVideo) }))
            }
            if first.video != nil {
                var single = text
                for l in links { if let v = l.video { single = single.replacingOccurrences(of: l.link, with: "https://youtu.be/\(v)") } }
                actions.append(("Only This Video", {
                    if onVideo { self.resolve(single) { self.delegate?.panelPlayLoose($0) } }
                    else { self.addResolved(text: single, into: self.shownID, at: index, playFirst: false) }
                }))
            }
        }
        for (title, _) in actions { a.addButton(withTitle: title) }
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { r in
            let i = r.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            if i >= 0, i < actions.count { actions[i].1() }
        }
    }

    /// Looks up the links in `text` (with the busy spinner and messages), then hands over what it found.
    private func resolve(_ text: String, then: @escaping ([Track]) -> Void) {
        let n = MediaResolver.linkCount(in: text)
        setBusy(+1)
        delegate?.panelNotice("Opening…", symbol: "link", sticky: true)
        Task { @MainActor in
            let items = await MediaResolver.tracks(forText: text)
            self.setBusy(-1)
            guard !items.isEmpty else {
                self.delegate?.panelNotice(n == 1 ? "Couldn't find anything to play at that link" : "Couldn't find anything to play at those links",
                                           symbol: "exclamationmark.triangle.fill", sticky: false)
                return
            }
            then(items)
        }
    }

    private func addResolved(text: String, into target: UUID, at index: Int?, playFirst: Bool) {
        let n = MediaResolver.linkCount(in: text)
        guard n > 0 else { delegate?.panelNotice("No links or files in that", symbol: "exclamationmark.triangle.fill", sticky: false); return }
        setBusy(+1)
        delegate?.panelNotice(n == 1 ? "Adding link…" : "Adding \(n) links…", symbol: "link", sticky: true)
        Task { @MainActor in
            let items = await MediaResolver.tracks(forText: text)
            self.setBusy(-1)
            if items.isEmpty {
                self.delegate?.panelNotice(n == 1 ? "Couldn't find anything to play at that link" : "Couldn't find anything to play at those links",
                                           symbol: "exclamationmark.triangle.fill", sticky: false)
                return
            }
            self.insert(items, into: target, at: index, playFirst: playFirst)
        }
    }

    func add(files: [URL], at index: Int?, playFirst: Bool = false) {
        // Playlist files (.reel, older .json) ask what to do; everything else is media.
        let lists = files.filter { PlaylistFile.readNamed($0) != nil }
        let media = files.filter { !lists.contains($0) }
        if !lists.isEmpty {
            askAboutPlaylist(.files(lists), at: index, onVideo: false)
            if media.isEmpty { return }
        }
        let items = MediaResolver.tracks(forFiles: media)
        if items.isEmpty {
            delegate?.panelNotice(media.count == 1 ? "That isn't a video or audio file" : "No video or audio files in there",
                                  symbol: "exclamationmark.triangle.fill", sticky: false)
            return
        }
        insert(items, into: shownID, at: index, playFirst: playFirst)
    }

    private func insert(_ items: [Track], into id: UUID, at index: Int?, playFirst: Bool) {
        var at = 0
        Library.shared.mutate(id) { p in
            at = min(index ?? p.tracks.count, p.tracks.count)
            p.tracks.insert(contentsOf: items, at: at)
        }
        let name = Library.shared.playlist(id)?.name ?? "playlist"
        let willPlay = playFirst || (delegate?.isIdle ?? false)
        let what = items.count == 1 ? "“\(items[0].displayName)”" : "\(items.count) items"
        delegate?.panelNotice(willPlay && items.count == 1 ? "Playing \(what)" : "Added \(what) to “\(name)”",
                              symbol: willPlay ? "play.circle.fill" : "plus.circle.fill", sticky: false)
        // Open the playlist and select the new rows so you can see where they went.
        endSearch(reload: false)
        if id != shownID || mode == .playlists { show(playlist: id, animated: true) }
        delegate?.panelWantsToBeSeen()
        let rows = IndexSet(at..<min(at + items.count, table.numberOfRows))
        table.selectRowIndexes(rows, byExtendingSelection: false)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {   // after the playlist has opened
            guard let last = rows.last, let firstRow = rows.first else { return }
            self.table.scrollRowToVisible(last)
            self.table.scrollRowToVisible(firstRow)
        }
        if willPlay, let first = items.first {
            delegate?.panelPlay(playlist: id, track: first.id)
        }
    }

}
