import AppKit
import UniformTypeIdentifiers

protocol PlaylistPanelDelegate: AnyObject {
    var nowPlayingTrackID: UUID? { get }
    /// The library playlist the playing track belongs to (nil if nothing, or something loose, is playing).
    var nowPlayingPlaylistID: UUID? { get }
    var isIdle: Bool { get }
    func panelPlay(playlist: UUID, track: UUID)
    func panelToggleLoop(track: UUID)
    func panelPrev()
    func panelPlayPause()
    func panelNext()
    func panelLoopCurrent()
    func panelToggleShuffle()
    /// The track actions shared with the video's right-click menu.
    func trackMenuItems(_ t: Track, playlist: UUID, selection: [Track]) -> [IconMenu.Item]
    func panelOpenFiles()
    /// A short message on the video ("Added 3 items"). Sticky ones stay until replaced.
    func panelNotice(_ text: String, symbol: String, sticky: Bool)
    /// Open the playlist (something was just added, so show where it went).
    func panelWantsToBeSeen()
    /// What's playing when it isn't in any playlist (dropped on the video, opened from Finder): its title and how many loose items.
    var looseInfo: (title: String, count: Int)? { get }
    func panelAddLoose()
    /// Play a playlist opened without saving (it's in the library, marked unsaved) and show it.
    func panelPlayOpened(_ id: UUID)
    /// Play these now, outside any playlist.
    func panelPlayLoose(_ tracks: [Track])
}

let reorderType = NSPasteboard.PasteboardType("app.reel.track-rows")

/// Label you can triple-click to rename.
final class PlaylistPanel: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    // (state for the swipe, the playlists list and following the current track — used in the extensions)
    var lastSwap = Date.distantPast
    var swipeTracking = false
    var fallbackSwipeX: CGFloat = 0
    var followsCurrent = true
    var swipeStart: CGFloat = 0
    weak var delegate: PlaylistPanelDelegate?
    var shownID: UUID

    /// Title row: the shown playlist's name and count, cross-faded with "Playlists" and how many.
    let nameField = TripleClickField()
    let countLabel = NSTextField(labelWithString: "")
    let listsTitle = TripleClickField()
    let listsCount = NSTextField(labelWithString: "")
    /// The line under the title row.
    private let headerLine = NSView()
    /// Two panes side by side — all playlists on the left, the shown playlist's tracks on the right — that slide
    /// (click the title, or swipe sideways with two fingers). Both keep the full frame (so their lists always have
    /// rows ready) and slide by layer translation; `listHost` clips them.
    private let listHost = NSView()
    private let playlistsPane = NSView()
    let tracksPane = NSView()
    let scroll = PaneScrollView()
    let table = TrackTable()
    let listsScroll = PaneScrollView()
    let playlistTable = TrackTable()
    /// Which pane is showing (click the title or swipe to switch).
    enum Mode { case tracks, playlists }
    var mode: Mode = .tracks
    /// 0 = the tracks pane, 1 = all playlists; in between while sliding.
    var progress: CGFloat = 0
    private let background: NSView = {
        if #available(macOS 26.0, *) {
            let g = NSGlassEffectView(); g.cornerRadius = 0; return g
        }
        let v = NSVisualEffectView(); v.material = .sidebar; v.blendingMode = .behindWindow; v.state = .active; return v
    }()
    // Transport row for whatever is playing, with "add media" at the end
    private lazy var prevBtn = IconButton("backward.end.fill", size: 12, tip: "Previous track (↑)", target: self, action: #selector(tPrev))
    lazy var playBtn = IconButton("play.fill", size: 15, tip: "Play / Pause (Space)", target: self, action: #selector(tPlay))
    private lazy var nextBtn = IconButton("forward.end.fill", size: 12, tip: "Next track (↓)", target: self, action: #selector(tNext))
    lazy var loopBtn = IconButton("repeat.1", size: 13, tip: "Loop this track (L)", target: self, action: #selector(tLoop))
    lazy var shuffleBtn = IconButton("shuffle", size: 13, tip: "Shuffle (S)", target: self, action: #selector(tShuffle))

    lazy var addBtn = IconButton("plus", size: 15, tip: "Add files… (paste links with ⌘V)", target: self, action: #selector(tAdd))
    private let transportBar = NSView()
    let spinner = NSProgressIndicator()
    let emptyHint = NSTextField(wrappingLabelWithString: "Drop files, folders or links here,\npress ⌘V to paste links,\nor click + to choose files.\n\nClick a track to play it.\nDouble-click a title to rename it.")
    private let divider = NSBox()     // the vertical edge against the video
    let dropHighlight: DropHighlight = { let d = DropHighlight(); d.dims = false; return d }()
    /// Shown above the list while something that isn't in a playlist is playing, with an Add button.
    let looseBar = LooseBar()
    /// Shown above the list for a playlist opened from a .reel file that isn't saved yet.
    let saveBar = LooseBar(caption: "Opened from a file · not saved", buttonTitle: "Save")
    var pendingReload = false
    var resolving = 0
    var isBusy: Bool { resolving > 0 }

    /// Every track in the shown playlist.
    var allTracks: [Track] { Library.shared.playlist(shownID)?.tracks ?? [] }
    /// What the list shows: every track, or the ones matching the search. Worked out once and kept until a playlist,
    /// the shown playlist or the search changes — the table asks for it for every row it draws, and filtering
    /// 10,000 tracks for each of them made scrolling a search take many seconds.
    var tracks: [Track] {
        let key = TracksKey(revision: Library.shared.revision, shown: shownID, filter: filter)
        if let c = tracksCache, c.key == key { return c.tracks }
        let all = allTracks
        let shown = filter.isEmpty ? all : all.filter { t in
            [t.displayName, t.autoTitle, t.url?.lastPathComponent.removingPercentEncoding ?? ""].contains { $0.localizedCaseInsensitiveContains(filter) }
        }
        tracksCache = (key, shown)
        return shown
    }
    private struct TracksKey: Equatable { var revision: Int; var shown: UUID; var filter: String }
    private var tracksCache: (key: TracksKey, tracks: [Track])?
    /// Search (⌘F, or the magnifier beside the count): filters the list as you type; Esc closes it.
    let searchField = NSSearchField()
    var searching = false
    var filter = ""
    private lazy var searchBtn = IconButton("magnifyingglass", size: 11, tip: "Search this playlist (⌘F)", target: self, action: #selector(searchClicked))
    lazy var sortBtn = IconButton("arrow.up.arrow.down", size: 11, tip: "Sort this playlist", target: self, action: #selector(sortClicked))
    /// Distance from the top of the window to the traffic lights' center (set by the controller).
    var titleRowCenterFromTop: CGFloat = 16 { didSet { needsLayout = true } }
    /// Space kept free at the right of the title row for the playlist circle.
    var titleRowRightInset: CGFloat = 30 { didSet { needsLayout = true } }

    init() {
        let lib = Library.shared
        if let s = Prefs.lastPlaylist, let id = UUID(uuidString: s), lib.playlist(id) != nil { shownID = id }
        else { shownID = lib.playlists[0].id }
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        addSubview(background)

        for (f, c) in [(nameField, countLabel), (listsTitle, listsCount)] {
            f.configureAsLabel(size: 13, weight: .semibold)
            f.textColor = .white
            f.handlesRenameClick = false
            f.onClick = { [weak self] in self?.toggleMode() }
            c.font = .systemFont(ofSize: 11)
            c.textColor = NSColor.white.withAlphaComponent(0.5)
        }
        listsTitle.stringValue = "Playlists"
        headerLine.wantsLayer = true
        headerLine.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor

        for (t, sc) in [(table, scroll), (playlistTable, listsScroll)] {
            t.addTableColumn(NSTableColumn(identifier: .init("t")))
            t.headerView = nil
            t.rowHeight = 42
            t.intercellSpacing = NSSize(width: 0, height: 2)
            t.backgroundColor = .clear
            t.style = .plain
            t.selectionHighlightStyle = .regular
            t.dataSource = self
            t.delegate = self
            t.focusRingType = .none
            t.registerForDraggedTypes([reorderType, .fileURL, .URL, .string])
            t.setDraggingSourceOperationMask(.move, forLocal: true)
            t.onDragExit = { [weak self] in self?.dropHighlight.hide() }
            sc.documentView = t
            sc.drawsBackground = false
            sc.hasVerticalScroller = true
            sc.autohidesScrollers = true
            sc.scrollerStyle = .overlay
            sc.verticalScroller = TracklessScroller()
            sc.verticalScroller?.knobStyle = .light
            sc.onSwipe = { [weak self] e in self?.trackSwipe(e) ?? false }
        }
        table.allowsMultipleSelection = true
        table.onPlay = { [weak self] row in self?.play(row: row) }
        table.onRename = { [weak self] row, pt in
            // not the second click of a double-click that just opened a playlist
            guard let self, Date().timeIntervalSince(self.lastSwap) > 0.6, let cell = self.table.view(atColumn: 0, row: row, makeIfNecessary: false) as? TrackCell else { return }
            if cell.titleHit(pt) { cell.title.beginRename() }
        }
        table.onDelete = { [weak self] in self?.removeSelected() }
        table.onRightClick = { [weak self] row, e in self?.showContextMenu(row: row, event: e) }
        playlistTable.allowsMultipleSelection = false
        playlistTable.onPlay = { [weak self] row in self?.open(playlistAt: row) }
        playlistTable.onDelete = { [weak self] in
            guard let self, let r = self.playlistTable.selectedRowIndexes.first, r < Library.shared.playlists.count else { return }
            self.deletePlaylist(Library.shared.playlists[r].id)
        }
        playlistTable.onRightClick = { [weak self] row, _ in self?.showPlaylistContextMenu(row: row) }

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        emptyHint.alignment = .center
        emptyHint.font = .systemFont(ofSize: 12)
        emptyHint.textColor = NSColor.white.withAlphaComponent(0.45)

        divider.boxType = .separator

        transportBar.wantsLayer = true
        transportBar.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.18).cgColor
        [prevBtn, playBtn, nextBtn, loopBtn, shuffleBtn, spinner, addBtn].forEach(transportBar.addSubview)
        setTransport(playing: false, loop: false, hasTrack: false)
        looseBar.isHidden = true
        looseBar.button.target = self; looseBar.button.action = #selector(addLooseClicked)
        saveBar.isHidden = true
        saveBar.button.target = self; saveBar.button.action = #selector(saveClicked)
        listHost.wantsLayer = true
        listHost.layer?.masksToBounds = true
        playlistsPane.addSubview(listsScroll)
        searchField.placeholderString = "Search this playlist"
        searchField.delegate = self
        searchField.controlSize = .small
        searchField.sendsSearchStringImmediately = true
        searchField.isHidden = true
        [searchField, saveBar, looseBar, scroll, emptyHint].forEach(tracksPane.addSubview)
        for pane in [playlistsPane, tracksPane] { pane.wantsLayer = true; listHost.addSubview(pane) }
        [divider, nameField, countLabel, listsTitle, listsCount, searchBtn, sortBtn, headerLine, listHost, transportBar, dropHighlight].forEach(addSubview)
        registerForDraggedTypes([.fileURL, .URL, .string])

        NotificationCenter.default.addObserver(self, selector: #selector(libraryChanged), name: Library.changed, object: nil)
        // Only *your* scrolling sends live-scroll notifications; programmatic scrolls don't.
        NotificationCenter.default.addObserver(self, selector: #selector(userScrolled), name: NSScrollView.didEndLiveScrollNotification, object: scroll)
        reloadAll()
    }
    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        let W = bounds.width, H = bounds.height
        background.frame = bounds
        // Short windows (the panel matches the video height) drop the extras progressively.
        let showHeader = H >= 60, showCount = H >= 170, showBar = H >= 90
        divider.frame = NSRect(x: 0, y: 0, width: 1, height: H)
        // Playlist name sits on the same line as the window buttons.
        let cy = H - titleRowCenterFromTop
        let maxNameW = W - 14 - titleRowRightInset - 4
        for (f, c) in [(nameField, countLabel), (listsTitle, listsCount)] {
            let textW = f.editingName ? maxNameW : min(maxNameW, ceil(f.attributedStringValue.size().width) + 6)
            f.frame = NSRect(x: 14, y: cy - 9, width: textW, height: 18)
            c.frame = NSRect(x: 15, y: cy - 28, width: W - 30, height: 15)
        }
        sortBtn.frame = NSRect(x: W - 30, y: cy - 31, width: 20, height: 20)
        searchBtn.frame = NSRect(x: W - 52, y: cy - 31, width: 20, height: 20)
        let lineY = showCount ? cy - 36 : cy - 16
        headerLine.frame = NSRect(x: 0, y: lineY, width: W, height: 1)
        headerLine.isHidden = !showHeader
        let top = lineY - 1

        let barH: CGFloat = showBar ? 34 : 0
        transportBar.frame = NSRect(x: 0, y: 0, width: W, height: barH)
        let by: CGFloat = 5, bh: CGFloat = 24
        prevBtn.frame = NSRect(x: 10, y: by, width: 26, height: bh)
        playBtn.frame = NSRect(x: 38, y: by, width: 28, height: bh)
        nextBtn.frame = NSRect(x: 68, y: by, width: 26, height: bh)
        loopBtn.frame = NSRect(x: 102, y: by, width: 26, height: bh)
        shuffleBtn.frame = NSRect(x: 130, y: by, width: 26, height: bh)
        addBtn.frame = NSRect(x: W - 36, y: by, width: 26, height: bh)
        spinner.frame = NSRect(x: W - 62, y: by + 4, width: 16, height: 16)

        listHost.frame = NSRect(x: 0, y: barH, width: W, height: max(0, top - barH))
        let pw = listHost.bounds.width, ph = listHost.bounds.height
        playlistsPane.frame = listHost.bounds
        tracksPane.frame = listHost.bounds
        applyProgress()
        listsScroll.frame = NSRect(x: 4, y: 0, width: pw - 8, height: ph)
        // the tracks pane: Save / Add strips on top, then the list
        var paneTop = ph - 6
        if searching {
            searchField.frame = NSRect(x: 8, y: paneTop - 24, width: pw - 16, height: 22)
            paneTop -= 30
        }
        for bar in [saveBar, looseBar] {
            if !bar.isHidden && H >= 170 {
                bar.frame = NSRect(x: 8, y: paneTop - 42, width: pw - 16, height: 42)
                paneTop -= 48
            } else {
                bar.frame = .zero
            }
        }
        scroll.frame = NSRect(x: 4, y: 0, width: pw - 8, height: max(0, paneTop + 4))
        table.tableColumns.first?.width = scroll.contentSize.width
        playlistTable.tableColumns.first?.width = listsScroll.contentSize.width
        emptyHint.frame = NSRect(x: 16, y: scroll.frame.midY - 45, width: pw - 32, height: 90)
        emptyHint.isHidden = searching || !tracks.isEmpty || H < 170
        dropHighlight.frame = bounds
        dropHighlight.labelBottomInset = barH
    }

    /// A click-started slide is running (layout passes must leave it alone).
    private var sliding = false

    /// Slides the panes and cross-fades the title row to `progress`.
    /// `animated`: slide there (title click). `interactive`: follow a swipe exactly (cancels a running slide).
    /// Neither (an ordinary layout pass): keep the panes where they belong without disturbing a running slide.
    func applyProgress(animated: Bool = false, interactive: Bool = false) {
        let p = max(0, min(1, progress))
        let pw = listHost.bounds.width
        let showHeader = bounds.height >= 60, showCount = bounds.height >= 170
        listsTitle.isHidden = !showHeader; nameField.isHidden = !showHeader
        listsCount.isHidden = !showCount; countLabel.isHidden = !showCount
        searchBtn.isHidden = !showCount || p >= 0.5; sortBtn.isHidden = !showCount || p >= 0.5
        // the faded-out title stays put but can't be clicked
        nameField.onClick = p < 0.5 ? { [weak self] in self?.toggleMode() } : nil
        listsTitle.onClick = p >= 0.5 ? { [weak self] in self?.toggleMode() } : nil
        // while it moves both panes show; at rest only the one in view does (so clicks reach the right list)
        if interactive && sliding { sliding = false }
        let moving = animated || sliding || (p > 0 && p < 1)
        playlistsPane.isHidden = !moving && p == 0
        tracksPane.isHidden = !moving && p == 1
        let duration = 0.32
        let timing = CAMediaTimingFunction(controlPoints: 0.25, 0.9, 0.3, 1)   // quick start, soft landing
        for (pane, tx) in [(playlistsPane, -(1 - p) * pw), (tracksPane, p * pw)] {
            guard let layer = pane.layer else { continue }
            let from = layer.presentation()?.affineTransform().tx ?? layer.affineTransform().tx
            CATransaction.begin(); CATransaction.setDisableActions(true)
            layer.setAffineTransform(CGAffineTransform(translationX: tx, y: 0))
            CATransaction.commit()
            if animated {
                let a = CABasicAnimation(keyPath: "transform.translation.x")
                a.fromValue = from; a.toValue = tx; a.duration = duration; a.timingFunction = timing
                layer.add(a, forKey: "slide")
            } else if interactive {
                layer.removeAnimation(forKey: "slide")
            }
        }
        if animated {
            sliding = true
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = duration
                ctx.timingFunction = timing
                [nameField, countLabel, searchBtn, sortBtn].forEach { $0.animator().alphaValue = 1 - p }
                [listsTitle, listsCount].forEach { $0.animator().alphaValue = p }
            }, completionHandler: { [weak self] in
                guard let self, self.progress == p, self.sliding else { return }   // a newer move took over
                self.sliding = false
                self.playlistsPane.isHidden = p == 0
                self.tracksPane.isHidden = p == 1
            })
        } else if !sliding {
            [nameField, countLabel, searchBtn, sortBtn].forEach { $0.alphaValue = 1 - p }
            [listsTitle, listsCount].forEach { $0.alphaValue = p }
        }
    }

}
