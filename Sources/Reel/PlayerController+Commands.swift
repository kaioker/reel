import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// Keyboard shortcuts, opening files and links, paste.
extension PlayerController {
    // MARK: Keyboard

    func handleKey(_ e: NSEvent) -> NSEvent? {
        // REEL_DEBUG only: Reel's hotkeys, never what's typed into its text fields.
        if debugLog, HoverHotkeys.hotkeyCodes.contains(e.keyCode), !((window.firstResponder as? NSTextView)?.isEditable ?? false) { print("focused key \(e.keyCode): inPlayer=\(e.window === window) responder=\(String(describing: window.firstResponder.map { type(of: $0) }))"); fflush(stdout) }
        guard e.window === window else { return e }
        // Typing in the URL box or renaming something: let the text field have the keys.
        if let tv = window.firstResponder as? NSTextView, tv.isEditable { return e }
        let mods = e.modifierFlags.intersection([.command, .control, .option])
        let command = mods == .command && (123...126).contains(e.keyCode)   // ⌘-arrows are Reel's too
        if !mods.isEmpty && !command { return e }
        return performHotkey(keyCode: e.keyCode, command: command, shift: e.modifierFlags.contains(.shift),
                             chars: e.charactersIgnoringModifiers) ? nil : e
    }

    /// Reel's hotkeys. Used when Reel is focused, and by HoverHotkeys when the mouse is over it.
    /// Returns false if the key isn't one of Reel's (so it goes on to wherever it was headed).
    @discardableResult
    func performHotkey(keyCode: UInt16, command: Bool, shift: Bool, chars: String?) -> Bool {
        let arrow = (123...126).contains(keyCode)
        if command {
            switch keyCode {
            case 123: prevTrack()                       // ⌘←
            case 124: nextTrack()                       // ⌘→
            case 126: switchPlaylist(-1)                // ⌘↑
            case 125: switchPlaylist(1)                 // ⌘↓
            default: return false
            }
            return true
        }
        if shift && arrow { return false }              // ⇧-arrows aren't Reel's (they select text elsewhere)
        switch keyCode {
        case 123: skip(-10)                // ←
        case 124: skip(10)                 // →
        case 126: prevTrack()              // ↑
        case 125: nextTrack()              // ↓
        case 49: togglePlay()              // space
        case 53:                           // esc
            if isFullscreen { window.toggleFullScreen(nil) } else { return false }
        default:
            switch chars?.lowercased() {
            case "f": window.toggleFullScreen(nil)
            case "l": toggleLoop()
            case "m": hudToggleMute()
            case "s": extras.toggleShuffle()
            case "[": extras.slower()
            case "]": extras.faster()
            case "=": extras.setSpeed(1)
            case ",": extras.step(-1)
            case ".": extras.step(1)
            case "v": extras.toggleSubtitles()
            default: return false
            }
        }
        return true
    }

    /// Is the pointer over the player window (video or playlist) right now?
    func isPointerOverPlayer(_ screenPoint: NSPoint = NSEvent.mouseLocation) -> Bool {
        window.isVisible && !window.isMiniaturized && window.frame.contains(screenPoint)
            && NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0) == window.windowNumber
    }

    // MARK: Menu actions (also reached via the responder chain)

    @objc func openDocument(_ sender: Any?) {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.allowedContentTypes = [.audiovisualContent, .folder, .reelPlaylist, .json, .playlist]   // .playlist: M3U / PLS
        p.beginSheetModal(for: window) { r in
            if r == .OK { self.panel.add(files: p.urls, at: nil, playFirst: true) }
        }
    }

    /// File ▸ Open Location…: type or paste a link (a video, a stream such as rtsp:// or an .m3u8, or a list
    /// of them) and it plays now, like dropping it on the video. Starts with the clipboard's link, if it has one.
    @objc func openLocation(_ sender: Any?) {
        let a = NSAlert()
        a.messageText = "Open Location"
        a.informativeText = "A link to a video or a stream: HLS (.m3u8), DASH (.mpd), RTSP, RTMP, UDP or RTP — or a channel list (.m3u)."
        a.addButton(withTitle: "Play")
        a.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
        field.placeholderString = "rtsp://camera.local/stream"
        let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !clip.contains("\n"), MediaResolver.linkCount(in: clip) == 1 { field.stringValue = clip }
        a.accessoryView = field
        a.window.initialFirstResponder = field
        a.beginSheetModal(for: window) { r in
            guard r == .alertFirstButtonReturn else { return }
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !self.playLoose(text: text) {
                self.toast.show("That isn't a link Reel can open", symbol: "exclamationmark.triangle.fill", sticky: false)
            }
        }
    }

    /// Opened from Finder / the Dock / "Open With": play straight through once, outside any playlist.
    /// (Exported playlists still import as playlists.)
    func open(files: [URL]) {
        let subs = files.filter { SubtitleReader.fileExtensions.contains($0.pathExtension.lowercased()) }
        if !subs.isEmpty && subs.count == files.count { subs.forEach(extras.addSubtitleFile); return }
        let lists = files.filter { PlaylistFile.readNamed($0) != nil }
        if !lists.isEmpty {
            // .reel files play right away as they are; they only join your playlists if you save them
            let opened = lists.compactMap { Library.shared.open(file: $0) }
            if let p = opened.first { play(openedPlaylist: p) }
            return
        }
        let media = files.filter { !lists.contains($0) }
        let tracks = MediaResolver.tracks(forFiles: media)
        if tracks.isEmpty {
            if lists.isEmpty { toast.show(media.count == 1 ? "That isn't a video or audio file" : "No video or audio files in there",
                                          symbol: "exclamationmark.triangle.fill", sticky: false) }
            return
        }
        playLoose(tracks)
    }

    func panelPlayOpened(_ id: UUID) { if let p = Library.shared.playlist(id) { play(openedPlaylist: p) } }
    func panelPlayLoose(_ tracks: [Track]) { playLoose(tracks) }

    /// A playlist opened from a .reel file: plays its first track and shows it (with Save, if it isn't one of yours).
    private func play(openedPlaylist p: Playlist) {
        if let first = p.tracks.first(where: { $0.isPlayableInSequence }) {
            play(playlist: p.id, track: first.id)
            toast.show(p.isUnsaved ? "Playing “\(p.name)” · not saved to your playlists" : "Playing “\(p.name)”", symbol: "play.circle.fill", sticky: false)
        } else {
            toast.show("Nothing playable in “\(p.name)”", symbol: "exclamationmark.triangle.fill", sticky: false)
        }
        if panelOpen { panel.show(playlist: p.id) } else { panelAutoOpened = false; setPanel(open: true); panel.show(playlist: p.id) }
    }

    /// Plays these straight through once, outside any playlist ("loose"). The playlist shows an Add button for them.
    private func playLoose(_ tracks: [Track]) {
        let tracks = tracks.map { t -> Track in var t = t; t.loop = false; return t }
        guard let first = tracks.first else { return }
        transient = Playlist(id: transientID, name: "Opened files", tracks: tracks)
        play(playlist: transientID, track: first.id)
    }

    /// Dropped (or pasted) on the video: files and links play now, without being added to a playlist.
    /// .reel playlist files still import as playlists. A YouTube link to a video in a playlist plays just that video.
    @discardableResult
    func playLoose(_ pb: NSPasteboard) -> Bool {
        if let files = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
            let lists = files.filter { PlaylistFile.readNamed($0) != nil }
            if !lists.isEmpty { panel.askAboutPlaylist(.files(lists), at: nil, onVideo: true); return true }   // play / save / add?
            open(files: files); return true
        }
        return playLoose(text: PlaylistPanel.pasteboardText(pb))
    }

    /// Links (videos, streams, lists of them) play now, without being added to a playlist.
    @discardableResult
    func playLoose(text: String) -> Bool {
        let n = MediaResolver.linkCount(in: text)
        guard n > 0 else { return false }
        let ytLists = MediaResolver.youtubePlaylistLinks(in: text)
        if !ytLists.isEmpty { panel.askAboutPlaylist(.youtube(text: text, links: ytLists), at: nil, onVideo: true); return true }
        toast.show(n == 1 ? "Opening link…" : "Opening \(n) links…", symbol: "link", sticky: true)
        Task { @MainActor in
            let items = await MediaResolver.tracks(forText: text)
            guard !items.isEmpty else {
                self.toast.show(n == 1 ? "Couldn't find anything to play at that link" : "Couldn't find anything to play at those links",
                                symbol: "exclamationmark.triangle.fill", sticky: false)
                return
            }
            self.toast.show(items.count == 1 ? "Playing “\(items[0].displayName)”" : "Playing \(items.count) items", symbol: "play.circle.fill", sticky: false)
            self.playLoose(items)
        }
        return true
    }

    /// ⌘V goes where the pointer is, like a drop: over a spot in the playlist it's added right there; over the
    /// video it plays now without being added; anywhere else it's added to the end of the shown playlist.
    @objc func paste(_ sender: Any?) {
        let wp = window.mouseLocationOutsideOfEventStream
        let overWindow = window.frame.contains(NSEvent.mouseLocation) && root.bounds.contains(root.convert(wp, from: nil))
        paste(NSPasteboard.general, pointer: overWindow ? wp : nil)
    }

    /// `pointer`: where the mouse is, in window coordinates (nil when it isn't over Reel).
    func paste(_ pb: NSPasteboard, pointer wp: NSPoint?) {
        let ok: Bool
        if let wp, panelOpen, let row = panel.insertionRow(atWindowPoint: wp) {
            ok = panel.acceptExternal(pb, at: row, playFirst: isIdle)
        } else if let wp, videoArea.frame.contains(root.convert(wp, from: nil)) {
            ok = playLoose(pb)
        } else {
            ok = panel.acceptExternal(pb, at: nil, playFirst: isIdle)
        }
        if !ok { toast.show("Nothing to paste — copy a link or a file first", symbol: "doc.on.clipboard", sticky: false) }
    }

}
