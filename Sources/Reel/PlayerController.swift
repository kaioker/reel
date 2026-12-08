import AppKit
import UniformTypeIdentifiers
import AVFoundation

let minPanelW: CGFloat = 220
let maxPanelW: CGFloat = 600
let minHeightWithPanel: CGFloat = 250
let minVideoW: CGFloat = 96
/// Shape used when there's no picture: nothing loaded, or audio only.
let noPictureAspect: CGFloat = 16.0 / 9.0
let debugLog = ProcessInfo.processInfo.environment["REEL_DEBUG"] != nil

final class PlayerController: NSObject, NSWindowDelegate, BackendDelegate, PlaylistPanelDelegate, NSMenuItemValidation {
    let window: NSWindow
    let root = RootView()
    let videoArea = NSView()
    let interaction = InteractionView()
    let overlay = GestureOverlay()
    let waveform = WaveformView()
    let flash = PlayPauseFlash()
    lazy var extras = PlaybackExtras(player: self)
    let playlistDot = PlaylistDot()
    let titleOverlay = TitleOverlay()
    /// Stops the conversion running for what's playing (if any) when something else is played.
    var conversionCancel: CancelToken?
    // (state for the gestures and resizing in PlayerController+Gestures / +Window)
    var scrollTarget: Double?
    var overlayHideWork: DispatchWorkItem?
    var resizeStart: NSRect?
    let dropHighlight = DropHighlight()
    let toast = Toast()
    let message = NSTextField(wrappingLabelWithString: "")
    let emptyHint = NSTextField(labelWithString: "⌘P")
    let panel = PlaylistPanel()

    var panelOpen = false
    /// Playlist width: flexes while you resize with it open, remembered for next time.
    var panelW: CGFloat = {
        let v = UserDefaults.standard.double(forKey: "panelWidth")
        return v > 0 ? max(minPanelW, min(maxPanelW, CGFloat(v))) : 300
    }()
    var fixedVideoW: CGFloat?
    var restoreFrame: NSRect?
    var openedFrame: NSRect?
    var aspect: CGFloat = 16.0 / 9.0
    /// The picture's own shape, black bars and all; `aspect` is the window's, with any bars cut (see Letterbox).
    var sourceAspect: CGFloat = 16.0 / 9.0
    /// The part of the picture that's shown; `Letterbox.whole` when nothing is cut.
    var crop = Letterbox.whole
    var letterbox = LetterboxTracker()
    /// YouTube is drawing its own captions in the picture (they sit low, where bars would be cut).
    var ytCaptionsShown = false

    lazy var avBackend: AVBackend = { let b = AVBackend(); b.delegate = self; return b }()
    private lazy var ytBackend: YouTubeBackend = { let b = YouTubeBackend(); b.delegate = self; return b }()
    private lazy var htmlBackend: HTMLVideoBackend = { let b = HTMLVideoBackend(); b.delegate = self; return b }()
    /// In-app FFmpeg decoding: transparent WebM and anything macOS's own player can't decode.
    private lazy var ffBackend: FFBackend = { let b = FFBackend(); b.delegate = self; return b }()
    let videoGlass: NSView = {
        if #available(macOS 26.0, *) {
            let g = NSGlassEffectView(); g.cornerRadius = 0; return g
        }
        let v = NSVisualEffectView(); v.material = .hudWindow; v.blendingMode = .behindWindow; v.state = .active; return v
    }()
    var backend: PlayerBackend?
    var current: (playlist: UUID, track: UUID)?
    var volume: Float = Prefs.volume
    var muted = TestEnv["REEL_MUTE"] != nil
    var volumeAtDragStart: Float = 1
    var lastScrubSeek = Date.distantPast
    var chromeVisible = true
    var hideTimer: Timer?
    private var keyMonitor: Any?
    private var failTimer: DispatchWorkItem?

    var nowPlayingTrackID: UUID? { current?.track }
    var nowPlayingPlaylistID: UUID? { current.flatMap { $0.playlist == transientID ? nil : $0.playlist } }
    var debugCurrentTime: Double { backend?.currentTime ?? -1 }
    var debugIsPlaying: Bool { backend?.isPlaying ?? false }
    func debugHoldFlash() { flash.debugHold() }
    func debugSeek(_ t: Double) { backend?.seek(to: t) }
    var debugInteraction: InteractionView { interaction }
    var debugRoot: RootView { root }
    /// Website demos: size the window to this width (the shape follows the video).
    func debugResize(width: CGFloat) {
        let f = window.frame                     // ask for that width at the current shape (the rule keeps the video's)
        let sz = windowWillResize(window, to: NSSize(width: width, height: width * f.height / max(1, f.width)))
        window.setFrame(NSRect(origin: .zero, size: sz), display: true)
        debugPlaceOnTestScreen()
    }

    /// Tests and demos: REEL_SCREEN="HP" (part of a display's name) centres the window on that display,
    /// so test windows stay off the screens you're working on.
    func debugPlaceOnTestScreen() {
        guard let name = TestEnv["REEL_SCREEN"],
              let s = NSScreen.screens.first(where: { $0.localizedName.localizedCaseInsensitiveContains(name) }) else { window.center(); return }
        let v = s.visibleFrame, f = window.frame
        window.setFrameOrigin(NSPoint(x: v.midX - f.width / 2, y: v.midY - f.height / 2))
    }
    var debugVideoArea: NSView { videoArea }
    var debugTransparent: Bool { videoIsTransparent }
    var debugBackendName: String { backend.map { String(describing: type(of: $0)) } ?? "-" }
    var debugMessage: String { message.stringValue }
    var debugLiveTag: Bool { titleOverlay.live }
    var debugIsLive: Bool { backend?.isLive ?? false }
    var debugVideoSize: CGSize { nativeSize ?? .zero }
    /// Tests: no sound out of either player (volumes and levels still work as usual, just silently).
    func debugMuteOutputs() { avBackend.player.isMuted = true; ffBackend.debugMuteOutput() }
    /// Tests: set Reel's volume (0…1 level) without the overlay.
    func debugSetVolume(_ level: Float) { volume = level; muted = false; applyVolume() }
    var debugFFBackend: FFBackend { ffBackend }
    var debugAudio: String { (backend as? FFBackend)?.debugAudioRendering ?? "-" }
    /// What the audio player is actually set to (AVPlayer gain), for REEL_VOLUME_TEST.
    var debugPlayerGain: Float { (backend as? AVBackend)?.player.volume ?? -1 }
    var debugVolumeLevel: Float { volume }
    func debugScrollVolume(_ notches: Double) { scrollVolume(notches, precise: false) }
    var isIdle: Bool { current == nil }
    var isFullscreen: Bool { window.styleMask.contains(.fullScreen) }

    override init() {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: 720, height: 405)
        let rect = NSRect(x: screen.midX - size.width / 2, y: screen.midY - size.height / 2, width: size.width, height: size.height)
        window = PlayerWindow(contentRect: rect, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = false
        window.isOpaque = true
        window.backgroundColor = .black
        window.minSize = NSSize(width: minVideoW, height: 54)
        window.collectionBehavior = [.fullScreenPrimary, .managed]
        window.acceptsMouseMovedEvents = true
        window.delegate = self
        window.title = "Reel"
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.contentView = root

        root.addSubview(videoArea)
        root.addSubview(panel)
        videoArea.wantsLayer = true
        videoArea.layer?.masksToBounds = true       // the picture is drawn larger than this when bars are cut
        if #available(macOS 14.0, *) { videoArea.clipsToBounds = true }
        videoArea.layer?.backgroundColor = NSColor.black.cgColor
        videoGlass.isHidden = true
        videoArea.addSubview(videoGlass)
        message.alignment = .center
        message.textColor = NSColor.white.withAlphaComponent(0.6)
        message.font = .systemFont(ofSize: 13, weight: .medium)
        emptyHint.alignment = .center
        emptyHint.textColor = NSColor.white.withAlphaComponent(0.28)
        // Labels sit under the interaction layer so they never block clicks, drags or drops.
        [waveform, extras.overlay, message, emptyHint, overlay, flash, interaction, titleOverlay, toast, dropHighlight].forEach(videoArea.addSubview)
        waveform.isHidden = true
        playlistDot.target = self
        playlistDot.action = #selector(togglePlaylist)

        panel.delegate = self
        panel.isHidden = true
        root.layoutHandler = { [weak self] in self?.layoutAll() }
        root.onMouseMoved = { [weak self] in self?.pokeChrome() }
        root.onMouseExited = { [weak self] in self?.scheduleHide(after: 0.4) }

        interaction.onClick = { [weak self] in self?.togglePlay() }
        interaction.onDoubleClick = { [weak self] in self?.window.toggleFullScreen(nil) }
        interaction.onDrop = { [weak self] pb in
            guard let self else { return false }
            // On the video: play it now, without adding it to a playlist (the playlist is where you drop to keep it).
            self.scheduleAutoClose(after: 0.4)
            return self.playLoose(pb)
        }
        interaction.onDragEnter = { [weak self] pb in
            guard let self, let s = PlaylistPanel.dropSummary(pb) else { return false }
            self.dropHighlight.show(title: s.isPlaylist ? "Drop to open playlist" : "Drop to play",
                                    detail: s.isPlaylist ? s.detail : "\(s.detail) · drop on the playlist to add it")
            // Open the playlist so you can carry the drag over and drop it at a particular spot.
            self.openPanelTemporarily()
            return true
        }
        interaction.onDragExit = { [weak self] in
            self?.dropHighlight.hide()
            self?.scheduleAutoClose(after: 1.0)   // carried away without dropping → close again
        }
        interaction.onContextMenu = { [weak self] _ in self?.showContextMenu() }
        interaction.onGestureBegin = { [weak self] g in self?.gestureBegan(g) }
        interaction.onScrub = { [weak self] f, done in self?.scrubTo(fraction: f, finished: done) }
        interaction.onVolume = { [weak self] d, done in self?.volumeDrag(delta: d, finished: done) }
        interaction.onScrollScrub = { [weak self] d in self?.scrollScrub(d) }
        interaction.onScrollVolume = { [weak self] d, precise in self?.scrollVolume(d, precise: precise) }
        interaction.onScrollEnded = { [weak self] in self?.scheduleOverlayHide() }

        setPin(Prefs.alwaysOnTop)
        updateHUDState()

        // Restore the last video-only frame (panel width is never baked in).
        if let saved = UserDefaults.standard.string(forKey: "videoFrame") {
            let r = NSRectFromString(saved)
            if r.width >= minVideoW, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(r) }) {
                aspect = r.width / max(1, r.height)
                window.setFrame(r, display: false)
                window.setFrame(place(r.size, from: r), display: false)
            }
        }
        aspect = noPictureAspect          // nothing loaded yet → 21:9 (same area as last time)
        fitFrameToAspect(animate: false)

        refreshBackdrop()
        scheduleHide(after: 1.5)
        _ = nowPlaying   // register for headset buttons / media keys at launch
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.handleKey(e) ?? e }
        NotificationCenter.default.addObserver(forName: Library.changed, object: nil, queue: .main) { [weak self] _ in
            self?.updateHUDState()
        }
        // Playlist files that couldn't be read at launch: say so once (they're left untouched, never overwritten)
        let unreadable = Library.shared.unreadableFiles
        if !unreadable.isEmpty && !Library.shared.unreadableReported {
            Library.shared.unreadableReported = true
            let list = unreadable.prefix(3).map { "“\($0)”" }.joined(separator: ", ") + (unreadable.count > 3 ? " and \(unreadable.count - 3) more" : "")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                self.toast.show("Couldn't read \(list) — left as \(unreadable.count == 1 ? "it is" : "they are")", symbol: "exclamationmark.triangle.fill", sticky: false)
            }
        }
        // Playlists that couldn't be saved: say so (the files on disk are left as they were)
        NotificationCenter.default.addObserver(forName: Library.saveFailed, object: nil, queue: .main) { [weak self] n in
            let why = n.userInfo?["message"] as? String ?? ""
            self?.toast.show("Couldn't save your playlists — \(why)", symbol: "exclamationmark.triangle.fill", sticky: false)
        }
    }

    /// On launch: start the first item of the playlist you used last (unless something already started).
    // MARK: Resume after an update restart

    var pendingSeek: Double?

    /// Saved right before an update restart: playlist, track, position, playing or not.
    /// Where you are: saved on quit, every few seconds while something's loaded, and before an update restart.
    func saveResumePoint(forUpdate: Bool = false) {
        extras.rememberCurrent()
        guard let c = current, c.playlist != transientID, let b = backend else { return }
        UserDefaults.standard.set([
            "playlist": c.playlist.uuidString, "track": c.track.uuidString,
            "time": b.currentTime, "playing": b.isPlaying, "at": Date().timeIntervalSince1970,
            "update": forUpdate || Updater.isRelaunching,
        ] as [String: Any], forKey: "resumePoint")
    }
    private var lastResumeSave = Date.distantPast

    /// On launch: reopen where you left off. After an update restart it carries on exactly as it was
    /// (playing or not, if the restart was recent); after a normal quit it reopens that track at that spot,
    /// paused. True if it did.
    func resumeIfSaved() -> Bool {
        guard let d = UserDefaults.standard.dictionary(forKey: "resumePoint") else { return false }
        UserDefaults.standard.removeObject(forKey: "resumePoint")
        let afterUpdate = d["update"] as? Bool ?? true
        let at = d["at"] as? Double ?? 0
        if afterUpdate && Date().timeIntervalSince1970 - at > 600 { return false }
        guard let pid = (d["playlist"] as? String).flatMap(UUID.init(uuidString:)),
              let tid = (d["track"] as? String).flatMap(UUID.init(uuidString:)),
              Library.shared.playlist(pid)?.tracks.contains(where: { $0.id == tid }) == true else { return false }
        panel.show(playlist: pid)
        let t = d["time"] as? Double ?? 0
        pendingSeek = t > 1 ? t : nil
        play(playlist: pid, track: tid, startPaused: afterUpdate ? !(d["playing"] as? Bool ?? false) : true)
        return true
    }

    /// On launch: load the first item of the playlist you used last, paused.
    func autoplayLastPlaylist() {
        guard isIdle else { return }
        let id = panel.shownID
        // Loaded and ready, but paused until you press play.
        if let first = Library.shared.playlist(id)?.tracks.first(where: { $0.isPlayableInSequence }) { play(playlist: id, track: first.id, startPaused: true) }
    }

    func showWindow() {
        window.makeKeyAndOrderFront(nil)   // always opens as just the video; ⌘P shows the playlist
    }

    // MARK: Live streams

    /// The LIVE tag, and what the playlist remembers about the track (shown in its row as "● Live").
    private func syncLive() {
        let live = backend?.isLive ?? false
        titleOverlay.live = live
        guard let t = currentTrack, let b = backend else { return }
        if live && !t.isLive {
            mutateCurrentTrack { $0.live = true; $0.duration = nil }
        } else if !live && t.isLive && b.duration > 0 {
            mutateCurrentTrack { $0.live = nil }          // it turned out to have an end after all
        }
    }

    /// Changes what's playing, in its playlist or among the loose items (which aren't in the library).
    func mutateCurrentTrack(_ body: (inout Track) -> Void) {
        guard let c = current else { return }
        if c.playlist == transientID {
            if let i = transient.tracks.firstIndex(where: { $0.id == c.track }) { body(&transient.tracks[i]); panel.refreshNowPlaying() }
        } else {
            Library.shared.mutateTrack(c.track, body)
        }
    }

    /// Seeking a live stream: say so instead.
    func refuseLiveSeek() {
        overlay.axis = .horizontal; overlay.fraction = 1; overlay.text = "Live"
        overlay.show()
        scheduleOverlayHide()
    }

    // MARK: Playback

    // MARK: Headset buttons / media keys / Control Center (Now Playing)

    private lazy var nowPlaying = NowPlaying(.init(
        play: { [weak self] in guard let self else { return }
            if self.current == nil { self.nextTrack() } else if self.backend?.isPlaying != true { self.togglePlay() } },
        pause: { [weak self] in if self?.backend?.isPlaying == true { self?.togglePlay() } },
        toggle: { [weak self] in self?.togglePlay() },
        next: { [weak self] in self?.nextTrack() },
        previous: { [weak self] in self?.prevTrack() },
        skip: { [weak self] s in self?.skip(s) },
        seek: { [weak self] t in self?.backend?.seek(to: t); self?.updateNowPlaying(force: true) }
    ))

    func updateNowPlaying(force: Bool = false) {
        let album = current.flatMap { list($0.playlist)?.name }
        nowPlaying.update(title: currentTrack?.displayName, album: album, duration: backend?.duration ?? 0,
                          elapsed: backend?.currentTime ?? 0, playing: backend?.isPlaying ?? false,
                          live: backend?.isLive ?? false, force: force)
    }
    var debugNowPlaying: NowPlaying { nowPlaying }

    var currentTrack: Track? {
        guard let c = current else { return nil }
        return list(c.playlist)?.tracks.first { $0.id == c.track }
    }

    private var loadToken = 0

    private var nextAutoplay = true

    /// Files opened from Finder / the Dock play from here: not saved, not shown, each plays once.
    let transientID = UUID()
    var transient = Playlist(name: "Opened files")
    func list(_ id: UUID) -> Playlist? { id == transientID ? transient : Library.shared.playlist(id) }

    private func use(_ next: PlayerBackend) {
        next.autoplay = nextAutoplay
        if backend !== next {
            backend?.stop()
            backend?.view.removeFromSuperview()
            backend = next
            videoArea.addSubview(next.view, positioned: .below, relativeTo: waveform)
            root.needsLayout = true
        }
        next.setVolume(outputGain)
        next.rate = extras.speed
        next.watchPicture = Prefs.cropBars
    }

    func play(playlist pid: UUID, track tid: UUID, startPaused: Bool = false) {
        nextAutoplay = !startPaused
        guard let track = list(pid)?.tracks.first(where: { $0.id == tid }) else { return }
        failTimer?.cancel()
        extras.rememberCurrent()                 // the spot in the long video you're leaving
        extras.stopAfterCurrent = false
        current = (pid, tid)
        // a long video you stopped part-way through picks up there
        if pendingSeek == nil, let at = PlaybackExtras.position(for: track) {
            pendingSeek = at
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.toast.show("Resuming at \(formatTime(at))", symbol: "clock.arrow.circlepath", sticky: false) }
        }
        extras.trackChanged(track)
        // remembered for autoplay on next launch (not loose files, or a playlist opened from a file and not saved)
        if pid != transientID, Library.shared.playlist(pid)?.isUnsaved != true { Prefs.lastPlaylist = pid.uuidString }
        emptyHint.isHidden = true
        loadToken += 1
        conversionCancel?.cancel(); conversionCancel = nil      // a conversion for what was playing isn't wanted now
        fallbackStage = 0
        let token = loadToken
        if debugLog { print("PLAY \(track.displayName) [\(track.kind)] loop=\(track.loop)"); fflush(stdout) }
        showMessage("")
        nativeSize = nil
        audioOnly = false
        waveformPending = false
        setTransparent(false)
        startLetterbox(for: track)

        switch track.kind {
        case .youtube:
            use(ytBackend)
            ytBackend.load(track)
            setSourceAspect(16.0 / 9.0)
        case .bilibili:
            use(avBackend)
            avBackend.stop()
            showMessage("Loading…")
            Task { @MainActor in
                let url = await MediaResolver.bilibiliStream(track.source)
                guard token == self.loadToken else { return }
                guard let url else { self.backendFailed("Bilibili didn't return a stream for this video"); return }
                self.showMessage("")
                self.avBackend.loadURL(url, headers: ["User-Agent": MediaResolver.browserUA, "Referer": "https://www.bilibili.com/"])
            }
        case .twitter:
            use(avBackend)
            avBackend.stop()
            showMessage("Loading…")
            Task { @MainActor in
                let url = await MediaResolver.xVideo(track.source)
                guard token == self.loadToken else { return }
                guard let url else { self.backendFailed("X didn't return a video for this post"); return }
                self.showMessage("")
                self.avBackend.loadURL(url)
            }
        case .remote where track.needsInAppDecoder:
            // RTSP, RTMP, UDP, RTP and DASH: macOS's player doesn't speak these, Reel's own decoder does
            guard let url = track.url else { return }
            fallbackStage = 2          // nothing further to fall back to
            use(ffBackend)
            ffBackend.start(url: url)
        case .local where track.isWebM, .remote where track.isWebM:
            guard let url = track.url else { return }
            backend?.stop()
            Task { @MainActor in
                let alpha = await MediaResolver.webmHasAlpha(url)
                guard token == self.loadToken else { return }
                // MKV: Reel's own decoder (WebKit isn't made for Matroska, and can't switch audio tracks).
                // Transparent WebM: WebKit drops the transparency; libvpx keeps it.
                if alpha || url.pathExtension.lowercased() == "mkv" {
                    self.fallbackStage = 1
                    self.use(self.ffBackend)
                    self.ffBackend.start(url: url)
                    return
                }
                if false, alpha, MediaResolver.findFFmpeg() != nil {
                    // (old path: convert once to HEVC-with-alpha — now only reached via the failure chain)
                    self.use(self.avBackend)
                    self.showMessage("Preparing transparent video…")
                    let movie = await MediaResolver.alphaMovie(for: url) { [weak self] f in
                        DispatchQueue.main.async {
                            guard let self, token == self.loadToken else { return }
                            self.showMessage("Preparing transparent video… \(Int(f * 100))%")
                        }
                    }
                    guard token == self.loadToken else { return }
                    self.showMessage("")
                    if let movie { self.avBackend.loadURL(movie); return }
                }
                self.use(self.htmlBackend)
                self.htmlBackend.load(track)
            }
        default:
            use(avBackend)
            avBackend.load(track)
        }
        titleOverlay.label.stringValue = track.displayName
        window.title = track.displayName
        updateHUDState()
        panel.refreshNowPlaying()
        updateNowPlaying(force: true)
        root.needsLayout = true
    }

    /// Transparent video: swap the black backdrop for Liquid Glass.
    var videoIsTransparent = false
    var audioOnly = false
    /// Liquid Glass shows when there's no picture: nothing loaded, audio-only, or a transparent video.
    private var wantsGlass: Bool { current == nil || videoIsTransparent || audioOnly }

    /// The window only goes see-through when glass actually needs the desktop behind it;
    /// otherwise it's opaque black, which resizes cleanly.
    func updateOpacity() {
        let clear = panelOpen || fixedVideoW != nil || wantsGlass
        window.isOpaque = !clear
        window.backgroundColor = clear ? .clear : .black
    }

    func refreshBackdrop() {
        let g = wantsGlass
        // Nothing loaded / audio: always glass. Transparent video: glass only while the playlist or the
        // window buttons are showing — otherwise fully see-through.
        let showGlass = current == nil || audioOnly || (videoIsTransparent && (panelOpen || chromeVisible))
        if debugLog { print("backdrop: glass=\(showGlass) transparentVideo=\(videoIsTransparent) chrome=\(chromeVisible) playlist=\(panelOpen)"); fflush(stdout) }
        videoGlass.isHidden = !g
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.3
            videoGlass.animator().alphaValue = showGlass ? 1 : 0
        }
        videoArea.layer?.backgroundColor = g ? NSColor.clear.cgColor : NSColor.black.cgColor
        avBackend.setTransparent(videoIsTransparent || audioOnly)
        waveform.isHidden = !audioOnly
        updateOpacity()
    }

    private func setTransparent(_ t: Bool) {
        videoIsTransparent = t
        refreshBackdrop()
    }

    /// AVFoundation can't decode this picture (e.g. an unusual codec): play it in WebKit instead.
    /// 0 = native player, 1 = tried WebKit, 2 = tried converting with ffmpeg.
    private var fallbackStage = 0

    /// macOS's player (or WebKit) can't decode this: decode it in-app with FFmpeg instead.
    func backendTracksChanged() {
        // (checks the type: touching `ytBackend` would create a hidden YouTube player)
        if let yt = backend as? YouTubeBackend { extras.youtubeCaptions(yt.captionTracks) }
    }

    func ytCaptions(_ code: String?) {
        (backend as? YouTubeBackend)?.setCaptions(code)
        ytCaptionsShown = code != nil
        if ytCaptionsShown { clearCrop() }
    }

    func backendNeedsWebFallback() {
        guard let t = currentTrack, t.kind == .local || t.kind == .remote, fallbackStage == 0, let url = t.url else { return }
        fallbackStage = 1
        if debugLog { print("in-app decoder for \(t.displayName)"); fflush(stdout) }
        use(ffBackend)
        ffBackend.start(url: url)
    }

    func backendAudioOnly() {
        guard let t = currentTrack else { return }
        audioOnly = true
        clearCrop()
        setSourceAspect(noPictureAspect)
        waveform.title = t.displayName
        waveform.samples = []
        waveform.progress = 0
        refreshBackdrop()
        // drawn once the player knows the length (backendTick): a live stream (internet radio) has none,
        // and reading one a second time would mean a second connection
        waveformPending = !t.isStream
    }

    private var waveformPending = false
    private func loadWaveformIfReady(_ b: PlayerBackend) {
        guard waveformPending, audioOnly else { return }
        if b.isLive { waveformPending = false; return }
        guard b.duration > 0, let url = currentTrack?.url else { return }
        waveformPending = false
        let token = loadToken
        Task { @MainActor in
            let s = await Task.detached(priority: .userInitiated) { await WaveformView.load(url) }.value
            if token == self.loadToken { self.waveform.samples = s }
        }
    }

    func backendTransparent(_ transparent: Bool) {
        if debugLog { print("transparent=\(transparent) backend=\(type(of: backend!))"); fflush(stdout) }
        setTransparent(transparent)
        if transparent { clearCrop() }      // nothing is cut from a see-through video
    }

    private func setAspect(_ a: CGFloat) {
        guard a.isFinite, a > 0.1, a < 10, abs(a - aspect) > 0.005 else { return }
        aspect = a
        fitFrameToAspect()
    }

    /// The picture's shape as the player reports it; the window takes that shape less any bars being cut.
    func setSourceAspect(_ a: CGFloat) {
        guard a.isFinite, a > 0.1, a < 10 else { return }
        sourceAspect = a
        applyCrop()
    }

    /// The crop changed (or the picture it applies to): reshape the window and place the picture again.
    func applyCrop() {
        setAspect(Letterbox.aspect(source: sourceAspect, crop: crop))
        root.needsLayout = true
    }

    func neighbors() -> (list: [Track], index: Int)? {
        if let c = current, let p = list(c.playlist), let i = p.tracks.firstIndex(where: { $0.id == c.track }) {
            return (p.tracks, i)
        }
        return nil
    }

    // Struck-through (skipped) tracks are passed over here; clicking one still plays it.
    func nextTrack(auto: Bool = false) {
        if let c = current, let id = extras.shuffledNext() { play(playlist: c.playlist, track: id); return }
        if let (list, i) = neighbors() {
            if let n = list[(i + 1)...].first(where: { $0.isPlayableInSequence }) { play(playlist: current!.playlist, track: n.id) }
            else if current!.playlist != transientID, let first = list.first(where: { $0.isPlayableInSequence }) {
                play(playlist: current!.playlist, track: first.id)   // end of the playlist → round to the front
            }
            else if auto { backend?.pause(); updateHUDState() }      // opened files play once, then stop
        } else if let first = panel.tracks.first(where: { $0.isPlayableInSequence }) {
            play(playlist: panel.shownID, track: first.id)
        } else if let c = current, let p = list(c.playlist), let first = p.tracks.first(where: { $0.isPlayableInSequence }) {
            play(playlist: c.playlist, track: first.id)   // current track was deleted
        }
    }

    func prevTrack() {
        if let c = current, let id = extras.shuffledPrevious() { play(playlist: c.playlist, track: id); return }
        if let (list, i) = neighbors() {
            if let p = list[..<i].last(where: { $0.isPlayableInSequence }) { play(playlist: current!.playlist, track: p.id) } else { backend?.seek(to: 0) }
        } else if let last = panel.tracks.last(where: { $0.isPlayableInSequence }) {
            play(playlist: panel.shownID, track: last.id)
        }
    }

    var debugToggleCount = 0
    @objc func togglePlay() {
        debugToggleCount += 1
        guard let b = backend, current != nil else { nextTrack(); return }
        let willPlay = !b.isPlaying
        willPlay ? b.play() : b.pause()
        flash.flash(playing: willPlay)
        if willPlay && b.isLive { toast.show("Back to live", symbol: "dot.radiowaves.left.and.right", sticky: false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self.updateHUDState() }
    }

    func skip(_ s: Double) {
        defer { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.updateNowPlaying(force: true) } }
        guard let b = backend else { return }
        if b.isLive { refuseLiveSeek(); return }
        var t = b.currentTime + s
        if b.duration > 0 { t = min(t, max(0, b.duration - 0.25)) }
        b.seek(to: max(0, t))
    }

    @objc func toggleLoop() {
        guard let t = currentTrack else { NSSound.beep(); return }
        panelToggleLoop(track: t.id)
        let on = currentTrack?.loop ?? !t.loop
        toast.show(on ? "Loop on" : "Loop off", symbol: on ? "repeat.1" : "repeat", sticky: false)
    }

    @objc func togglePin() { setPin(!Prefs.alwaysOnTop) }

    private func setPin(_ on: Bool) {
        Prefs.alwaysOnTop = on
        window.level = on ? .floating : .normal
        if on { window.collectionBehavior.insert(.fullScreenAuxiliary) } else { window.collectionBehavior.remove(.fullScreenAuxiliary) }
    }

    @objc func togglePlaylist() {
        panelAutoOpened = false              // you're in charge of it now
        autoCloseWork?.cancel()
        setPanel(open: !panelOpen)
    }

    // MARK: Playlist opened by a drop / paste — shows where things went, then closes again

    var panelAutoOpened = false
    var autoCloseWork: DispatchWorkItem?

    func openPanelTemporarily() {
        guard !panelOpen else { return }      // already open (you opened it): leave it alone
        panelAutoOpened = true
        setPanel(open: true)
    }

    func scheduleAutoClose(after t: TimeInterval) {
        guard panelAutoOpened else { return }
        autoCloseWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.panelAutoOpened, self.panelOpen else { return }
            let mouse = self.root.convert(self.window.mouseLocationOutsideOfEventStream, from: nil)
            let busy = NSEvent.pressedMouseButtons != 0          // still dragging
                || self.panel.frame.contains(mouse)                // you're working in the playlist
                || self.panel.isBusy                               // links still resolving
                || self.window.attachedSheet != nil                // e.g. the YouTube playlist question
            if busy { self.scheduleAutoClose(after: 0.8); return }
            self.panelAutoOpened = false
            self.setPanel(open: false)
        }
        autoCloseWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: w)
    }

    /// ⌘↑ / ⌘↓: the previous / next playlist, starting its first track (paused if you were paused).
    func switchPlaylist(_ delta: Int) {
        let all = Library.shared.playlists
        guard all.count > 1, let i = all.firstIndex(where: { $0.id == panel.shownID }) else { return }
        let p = all[(i + delta + all.count) % all.count]
        panel.show(playlist: p.id)
        toast.show("“\(p.name)”", symbol: "music.note.list", sticky: false)
        let wasPlaying = backend?.isPlaying ?? false
        if let first = p.tracks.first(where: { $0.isPlayableInSequence }) {
            play(playlist: p.id, track: first.id, startPaused: !wasPlaying)
        }
    }

    func updateHUDState() {
        panel.setTransport(playing: backend?.isPlaying ?? false, loop: currentTrack?.loop ?? false, hasTrack: current != nil)
        panel.setShuffle(extras.shuffle)
        if let t = currentTrack {
            titleOverlay.label.stringValue = t.displayName
            window.title = t.displayName
        }
    }

    // MARK: BackendDelegate

    private var lastLog = 0.0
    func backendTick() {
        guard let b = backend else { return }
        if b.isLive != titleOverlay.live { syncLive() }
        loadWaveformIfReady(b)
        updateNowPlaying()
        if Date().timeIntervalSince(lastResumeSave) > 5 { lastResumeSave = Date(); saveResumePoint() }
        if let s = pendingSeek, b.duration > 0 {
            pendingSeek = nil
            b.seek(to: min(s, max(0, b.duration - 0.5)))
        }
        if audioOnly, b.duration > 0 { waveform.progress = b.currentTime / b.duration }
        if debugLog, Date().timeIntervalSince1970 - lastLog > 1.5 {
            lastLog = Date().timeIntervalSince1970
            print("tick t=\(String(format: "%.1f", b.currentTime)) d=\(String(format: "%.1f", b.duration)) playing=\(b.isPlaying) frame=\(window.frame) panel=\(panelOpen)"); fflush(stdout)
        }
        if let t = currentTrack, b.duration > 0, !b.isLive, abs((t.duration ?? 0) - b.duration) > 1.5 {
            let d = b.duration
            mutateCurrentTrack { $0.duration = d }
        }
    }

    func backendStateChanged() {
        syncLive()
        updateNowPlaying(force: true)
        updateHUDState()
    }

    func backendDidEnd() {
        guard let t = currentTrack else { return }
        if debugLog { print("END \(t.displayName) loop=\(t.loop)"); fflush(stdout) }
        extras.forget(t)                         // watched to the end: next time it starts from the top
        if extras.stopAfterCurrent {
            extras.stopAfterCurrent = false
            backend?.pause()
            updateHUDState()
            toast.show("Stopped after “\(t.displayName)”", symbol: "stop.circle", sticky: false)
            return
        }
        if t.loop {
            backend?.seek(to: 0)
            backend?.play()
        } else {
            nextTrack(auto: true)
        }
    }

    func backendFailed(_ msg: String) {
        if debugLog { print("FAILED: \(msg)"); fflush(stdout) }
        guard let c = current else { return }
        // Files and links macOS can't decode: try WebKit, then an ffmpeg conversion, before giving up.
        if let t = currentTrack, t.kind == .local || t.kind == .remote, !t.isWebM || fallbackStage < 2 {
            if fallbackStage == 0 && (backend === avBackend || backend === htmlBackend) {
                backendNeedsWebFallback()
                return
            }
            // (never a stream: converting one would never finish)
            if fallbackStage <= 1, !t.isStream, !(backend?.isLive ?? false), MediaResolver.findFFmpeg() != nil, let url = t.url {
                fallbackStage = 2
                let token = loadToken
                use(avBackend)
                avBackend.stop()
                showMessage("Converting video…")
                let cancel = CancelToken()
                conversionCancel = cancel
                Task { @MainActor in
                    let movie = await MediaResolver.convertedMovie(for: url, keepAlpha: t.isWebM, cancel: cancel) { [weak self] f in
                        DispatchQueue.main.async {
                            guard let self, token == self.loadToken else { return }
                            self.showMessage("Converting video… \(Int(f * 100))%")
                        }
                    }
                    guard token == self.loadToken else { return }
                    if let movie { self.showMessage(""); self.avBackend.loadURL(movie) }
                    else { self.backendFailed("Couldn't convert it either") }
                }
                return
            }
        }
        showMessage((currentTrack?.isStream == true ? "Can't play this stream:\n" : "Can't play this:\n") + msg)
        // Move on after a moment, unless you've already picked something else.
        let w = DispatchWorkItem { [weak self] in
            guard let self, let now = self.current, now.track == c.track else { return }
            if let (list, i) = self.neighbors(), i + 1 < list.count { self.nextTrack(auto: true) }
        }
        failTimer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: w)
    }

    /// The video's own resolution in pixels, when the player reports it (YouTube doesn't).
    var nativeSize: CGSize?

    func backendVideoSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        // A picture after all (an HLS stream lists no tracks until it plays, so it first looked audio-only)
        if audioOnly {
            audioOnly = false
            waveformPending = false
            refreshBackdrop()
        }
        nativeSize = size
        setSourceAspect(size.width / size.height)
    }

}
