import AppKit
import AVFoundation
import CFFmpeg
import MediaPlayer
import VideoToolbox

/// Reel's built-in tests: each REEL_…_TEST environment variable drives the real app through one scenario and
/// prints what happened (scripts/test.sh runs the important ones and checks the output). Kept out of the launch
/// code; called once, at the end of applicationDidFinishLaunching.
#if REEL_TESTING
extension AppDelegate {
    @MainActor func runTestHooks() {
        if let dir = ProcessInfo.processInfo.environment["REEL_DOT_TEST"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                // Native inactive button's own pixels (with alpha), to match its translucency.
                if let close = self.player.window.standardWindowButton(.closeButton) { let w = self.player.window
                    let rep = close.bitmapImageRepForCachingDisplay(in: close.bounds)!
                    close.cacheDisplay(in: close.bounds, to: rep)
                    for (x, y) in [(rep.pixelsWide / 2, rep.pixelsHigh / 2), (rep.pixelsWide / 2 + rep.pixelsWide / 4, rep.pixelsHigh / 2)] {
                        let c = rep.colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                        print(String(format: "native inactive px(%d,%d) rgba %.3f %.3f %.3f a=%.3f  key=%d", x, y, c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent, w.isKeyWindow ? 1 : 0))
                    }
                    fflush(stdout)
                }
                // Render the real title bar: native buttons on the left, our dot on the right, in 3 states.
                let w = self.player.window
                guard let bar = w.standardWindowButton(.closeButton)?.superview,
                      let dot = bar.subviews.first(where: { $0 is PlaylistDot }) as? PlaylistDot else { NSApp.terminate(nil); return }
                bar.alphaValue = 1
                var strips: [NSBitmapImageRep] = []
                for (act, hov) in [(true, false), (true, true), (false, false)] {
                    dot.active = act; dot.hovering = hov
                    let rep = bar.bitmapImageRepForCachingDisplay(in: bar.bounds)!
                    bar.cacheDisplay(in: bar.bounds, to: rep)
                    strips.append(rep)
                }
                // compose: left 80pt + right 30pt of each state, stacked, at 4x
                let H = bar.bounds.height, W = bar.bounds.width
                let out = NSImage(size: NSSize(width: 110 * 4, height: H * 3 * 4))
                out.lockFocus()
                NSGraphicsContext.current?.imageInterpolation = .none
                NSColor(white: 0.08, alpha: 1).setFill(); NSRect(origin: .zero, size: out.size).fill()
                for (i, rep) in strips.enumerated() {
                    let y = CGFloat(2 - i) * H * 4
                    rep.draw(in: NSRect(x: 0, y: y, width: 80 * 4, height: H * 4), from: NSRect(x: 0, y: 0, width: 80, height: H), operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                    rep.draw(in: NSRect(x: 80 * 4, y: y, width: 30 * 4, height: H * 4), from: NSRect(x: W - 30, y: 0, width: 30, height: H), operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
                }
                out.unlockFocus()
                try? NSBitmapImageRep(data: out.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir + "/dots.png"))
                NSApp.terminate(nil)
            }
        }
        if ProcessInfo.processInfo.environment["REEL_CLICK_TEST"] != nil {
            let pl = self.player!
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { pl.setPanel(open: true) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                let w = pl.window, panel = pl.panel, table = panel.table
                func click(_ pWin: NSPoint, count: Int) {
                    for n in 1...count {
                        let down = NSEvent.mouseEvent(with: .leftMouseDown, location: pWin, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1)!
                        let up = NSEvent.mouseEvent(with: .leftMouseUp, location: pWin, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 0)!
                        NSApp.postEvent(up, atStart: true)   // so tracking loops see the release
                        w.sendEvent(down)
                        if NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: false) != nil { w.sendEvent(NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true)!) }
                    }
                }
                func titlePoint(row: Int) -> NSPoint {
                    let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as! TrackCell
                    return cell.title.convert(NSPoint(x: 10, y: cell.title.bounds.midY), to: nil)
                }
                let name = { (i: Int) in panel.tracks[i].displayName }
                print("playing:", pl.nowPlayingTrackID.flatMap { id in panel.tracks.first { $0.id == id }?.displayName } ?? "-")
                click(titlePoint(row: 1), count: 1)
                print("after single click on \(name(1)): playing:", pl.nowPlayingTrackID.flatMap { id in panel.tracks.first { $0.id == id }?.displayName } ?? "-")
                click(titlePoint(row: 2), count: 2)
                let cell2 = table.view(atColumn: 0, row: 2, makeIfNecessary: false) as! TrackCell
                print("double-click title of \(name(2)): renaming=\(cell2.title.editingName)")
                w.makeFirstResponder(w.contentView)
                let np = panel.nameField.convert(NSPoint(x: 8, y: panel.nameField.bounds.midY), to: nil)
                let hit = w.contentView?.superview?.hitTest(np)
                print("name field frame in window: \(panel.nameField.convert(panel.nameField.bounds, to: nil)), close button: \(w.standardWindowButton(.closeButton)!.convert(w.standardWindowButton(.closeButton)!.bounds, to: nil)), hit view at name: \(hit.map { String(describing: type(of: $0)) } ?? "nil")")
                click(np, count: 2)
                print("double-click playlist name: renaming=\(panel.nameField.editingName)")
                fflush(stdout); NSApp.terminate(nil)
            }
        }
        if let out = ProcessInfo.processInfo.environment["REEL_EXPORT_TEST"] {
            let pl = self.player!
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                let src = Library.shared.playlist(pl.panel.shownID)!
                try! pl.panel.exportData(src).write(to: URL(fileURLWithPath: out))
                print("exported \(src.name) (\(src.tracks.count) tracks) to \(URL(fileURLWithPath: out).lastPathComponent)")
                let pb = NSPasteboard(name: NSPasteboard.Name("reel-export-test-\(getpid())"))
                pb.clearContents(); pb.writeObjects([URL(fileURLWithPath: out) as NSURL])
                pl.panel.acceptExternal(pb, at: nil, playFirst: true)   // same path as dropping on the video
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    for p in Library.shared.playlists { print("playlist:", p.name, "tracks:", p.tracks.map(\.displayName), "loop:", p.tracks.map(\.loop)) }
                    print("now showing:", Library.shared.playlist(pl.panel.shownID)!.name, " playing:", pl.nowPlayingTrackID.flatMap { id in Library.shared.playlists.flatMap(\.tracks).first { $0.id == id }?.displayName } ?? "-")
                    pb.releaseGlobally(); fflush(stdout); NSApp.terminate(nil)
                }
            }
        }
        if ProcessInfo.processInfo.environment["REEL_RESIZE_TEST"] == "panel" {
            let pl = self.player!
            pl.setPanel(open: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                let w = pl.window, f = w.frame.size
                print("open: \(Int(f.width))x\(Int(f.height))  (video 16:9 + playlist)")
                for (label, sz) in [("wider +150", NSSize(width: f.width + 150, height: f.height)),
                                    ("taller +80", NSSize(width: f.width, height: f.height + 80)),
                                    ("narrower -250", NSSize(width: f.width - 250, height: f.height)),
                                    ("huge width", NSSize(width: f.width + 2000, height: f.height))] {
                    let r = pl.windowWillResize(w, to: sz)
                    let vw = (r.height * 16 / 9).rounded()
                    print("\(label): proposed \(Int(sz.width))x\(Int(sz.height)) -> \(Int(r.width))x\(Int(r.height))  video≈\(Int(min(vw, r.width - 220)))  playlist≈\(Int(r.width - min(vw, r.width - 220)))")
                }
                fflush(stdout); NSApp.terminate(nil)
            }
        } else if ProcessInfo.processInfo.environment["REEL_RESIZE_TEST"] != nil {
            let w = player.window
            NotificationCenter.default.post(name: NSWindow.willStartLiveResizeNotification, object: w)
            player.windowWillStartLiveResize(Notification(name: NSWindow.willStartLiveResizeNotification, object: w))
            let f = w.frame.size
            var out: [String] = []
            // diagonal corner drag with cursor jitter: width/height grow unevenly step to step
            for i in 1...12 {
                let jw = CGFloat(i * 20 + (i % 2 == 0 ? 9 : -9)), jh = CGFloat(i * 14 + (i % 2 == 0 ? -8 : 8))
                let r = player.windowWillResize(w, to: NSSize(width: f.width + jw, height: f.height + jh))
                out.append("\(Int(r.width))x\(Int(r.height))")
            }
            print("start \(Int(f.width))x\(Int(f.height)) ->", out.joined(separator: " ")); fflush(stdout)
            NSApp.terminate(nil)
        }
        if let text = ProcessInfo.processInfo.environment["REEL_PASTE_TEST"] {
            let pb = NSPasteboard(name: NSPasteboard.Name("reel-test-\(getpid())"))
            pb.clearContents(); pb.setString(text, forType: .string)
            player.panel.acceptExternal(pb, at: nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                for t in self.player.panel.tracks { print("added:", t.kind.rawValue, t.displayName) }
                pb.releaseGlobally(); fflush(stdout); NSApp.terminate(nil)
            }
        }
        if let dir = ProcessInfo.processInfo.environment["REEL_GESTURE_TEST"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.player.runGestureTest(snapshotDir: dir) }
        }
        if ProcessInfo.processInfo.environment["REEL_RCLICK_TEST"] != nil {
            let pl = self.player!
            pl.setPanel(open: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let w = pl.window, table = pl.panel.table
                func ev(_ t: NSEvent.EventType, _ p: NSPoint) -> NSEvent {
                    NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                }
                print("window focused: \(w.isKeyWindow)")
                // 1. right-drag on the video → seek (through the window's real event routing)
                let video = w.contentView!.subviews.first!
                let b = video.convert(video.bounds, to: nil)
                let t0 = pl.debugCurrentTime
                w.sendEvent(ev(.rightMouseDown, NSPoint(x: b.minX + b.width * 0.1, y: b.midY)))
                w.sendEvent(ev(.rightMouseDragged, NSPoint(x: b.minX + b.width * 0.4, y: b.midY + 2)))
                w.sendEvent(ev(.rightMouseDragged, NSPoint(x: b.minX + b.width * 0.8, y: b.midY + 2)))
                w.sendEvent(ev(.rightMouseUp, NSPoint(x: b.minX + b.width * 0.8, y: b.midY + 2)))
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    print(String(format: "unfocused right-drag to 80%%: t %.1f -> %.1f", t0, pl.debugCurrentTime))
                    // 2. right-click a partially visible track row → menu opens for that row
                    guard let clip = table.enclosingScrollView?.contentView else { return }
                    clip.scroll(to: NSPoint(x: 0, y: table.rect(ofRow: 1).minY + 21)); table.enclosingScrollView?.reflectScrolledClipView(clip)
                    let r = table.rect(ofRow: 1).intersection(clip.documentVisibleRect)
                    let p = table.convert(NSPoint(x: r.midX, y: r.midY), to: nil)
                    w.sendEvent(ev(.rightMouseDown, p))
                    w.sendEvent(ev(.rightMouseUp, p))
                    print("unfocused right-click on half-hidden row 1: icon menu showing=\(IconMenu.shared.isShowing) selected row=\(table.selectedRow)")
                    fflush(stdout)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {   // time for a screenshot
                        IconMenu.shared.close()
                        let vp = NSPoint(x: b.midX, y: b.midY)
                        w.sendEvent(ev(.rightMouseDown, vp)); w.sendEvent(ev(.rightMouseUp, vp))
                        print("unfocused right-click on video: icon menu showing=\(IconMenu.shared.isShowing)")
                        fflush(stdout)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { NSApp.terminate(nil) }
                    }
                }
            }
        }
        if ProcessInfo.processInfo.environment["REEL_FOLLOW_TEST"] != nil {
            let pl = self.player!, panel = pl.panel, table = panel.table
            pl.setPanel(open: true)
            func vis() -> String {
                let v = table.enclosingScrollView!.contentView.documentVisibleRect
                let rows = table.rows(in: v)
                return "visible rows \(rows.location)…\(rows.location + rows.length - 1)"
            }
            func playing() -> String { pl.nowPlayingTrackID.flatMap { id in panel.tracks.first { $0.id == id }?.displayName } ?? "-" }
            var steps: [() -> Void] = []
            steps.append { for _ in 0..<10 { pl.nextTrack() } }
            steps.append { print("after ↓×10: playing \(playing()), \(vis()), following=\(panel.followsCurrent)") }
            steps.append {   // user scrolls back to the top (a live scroll)
                let clip = table.enclosingScrollView!.contentView
                clip.setBoundsOrigin(.zero); table.enclosingScrollView!.reflectScrolledClipView(clip)
                NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: table.enclosingScrollView)
                print("user scrolled to top: \(vis()), following=\(panel.followsCurrent)")
                pl.nextTrack()
            }
            steps.append { print("↓ while scrolled away: playing \(playing()), \(vis()) (should stay put)") }
            steps.append {   // play next: pick row 2 → should land right after the current track
                table.selectRowIndexes([2], byExtendingSelection: false)
                let name = panel.tracks[2].displayName
                panel.playNext()
                let cur = panel.tracks.firstIndex { $0.id == pl.nowPlayingTrackID }!
                print("play next '\(name)': current at \(cur), next is '\(panel.tracks[cur + 1].displayName)'")
            }
            for (i, st) in steps.enumerated() { DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 + Double(i) * 0.6, execute: st) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 + Double(steps.count) * 0.6) { fflush(stdout); NSApp.terminate(nil) }
        }
        if ProcessInfo.processInfo.environment["REEL_SKIP_TEST"] != nil {
            let pl = self.player!, panel = pl.panel
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                func playing() -> String { pl.nowPlayingTrackID.flatMap { id in panel.tracks.first { $0.id == id }?.displayName } ?? "-" }
                print("loaded old library: \(panel.tracks.count) tracks, playing \(playing())")
                // strike Track 0, Track 1 (rows 1, 2) and the last one
                for r in [1, 2, panel.tracks.count - 1] { Library.shared.mutateTrack(panel.tracks[r].id) { $0.skip = true } }
                pl.nextTrack()
                print("↓ from Long clip with Track 0 & 1 struck: \(playing())")
                pl.prevTrack()
                print("↑ back: \(playing())")
                pl.panelPlay(playlist: panel.shownID, track: panel.tracks[1].id)
                print("click struck Track 0: \(playing())")
                pl.panelPlay(playlist: panel.shownID, track: panel.tracks[panel.tracks.count - 2].id)
                pl.nextTrack(auto: true)
                print("auto-advance from 2nd-to-last with last struck: still \(playing()) (stops)")
                print("saved skip flags:", Library.shared.playlists[0].tracks.map { $0.isSkipped ? "S" : "." }.joined())
                fflush(stdout); NSApp.terminate(nil)
            }
        }
        if let out = ProcessInfo.processInfo.environment["REEL_FLASH_TEST"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                self.player.togglePlay()   // → paused, flashes ⏸
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                    p.arguments = ["-x", "-o", "-l\(self.player.window.windowNumber)", out]
                    try? p.run(); p.waitUntilExit()
                    NSApp.terminate(nil)
                }
            }
        }
        if let dir = ProcessInfo.processInfo.environment["REEL_AUDIO_TEST"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                let files = (try? FileManager.default.contentsOfDirectory(atPath: dir))!.sorted().map { URL(fileURLWithPath: dir + "/" + $0) }
                for f in files { print("isMedia(\(f.lastPathComponent)) =", MediaResolver.isMedia(f)) }
                let pb = NSPasteboard(name: NSPasteboard.Name("reel-audio-\(getpid())"))
                pb.clearContents(); pb.writeObjects(files as [NSURL])
                let ok = self.player.panel.acceptExternal(pb, at: nil, playFirst: true)
                print("drop accepted:", ok, " playlist now:", self.player.panel.tracks.map(\.displayName))
                var i = 0
                func next() {
                    guard i < self.player.panel.tracks.count else { pb.releaseGlobally(); NSApp.terminate(nil); return }
                    let t = self.player.panel.tracks[i]; i += 1
                    self.player.panelPlay(playlist: self.player.panel.shownID, track: t.id)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        print(String(format: "  %@ → playing=%@ t=%.1f", t.displayName, self.player.debugIsPlaying ? "yes" : "no", self.player.debugCurrentTime)); fflush(stdout)
                        next()
                    }
                }
                next()
            }
        }
        if ProcessInfo.processInfo.environment["REEL_ALIGN_TEST"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let w = self.player.window
                let close = w.standardWindowButton(.closeButton)!
                let dot = close.superview!.subviews.first { $0 is PlaylistDot } ?? w.contentView!.superview!.subviews.flatMap { $0.subviews }.flatMap { [$0] + $0.subviews }.first { $0 is PlaylistDot }
                let c = close.convert(close.bounds, to: nil), d = dot!.convert(dot!.bounds, to: nil)
                print(String(format: "window %.0f wide · close center (%.1f, %.1f) · dot center (%.1f, %.1f) · left gap %.1f vs right gap %.1f · nesting: close in %@", w.frame.width, c.midX, c.midY, d.midX, d.midY, c.minX, w.frame.width - d.maxX, String(describing: type(of: close.superview!))))
                fflush(stdout); NSApp.terminate(nil)
            }
        }
        if let mode = ProcessInfo.processInfo.environment["REEL_UPDATE_TEST"] {
            // "report": what the next launch says after a rolled-back update
            if mode == "report" { if !Updater.finishUpdate(window: nil) { print("nothing to report"); NSApp.terminate(nil) } }
            else { Task { @MainActor in
                let cur = Updater.currentVersionString ?? "none"
                guard let rel = await Updater.latest() else { print("lookup failed"); fflush(stdout); NSApp.terminate(nil); return }
                print("latest on GitHub: \(rel.tag) via \(rel.zipURL == nil ? "gh (private repo)" : "public API")  this build: \(cur)  newer? \(Updater.isNewer(rel.version, than: Updater.parse(cur)))")
                print("compare checks:", Updater.isNewer([26,48,3], than: [26,48,2]), Updater.isNewer([26,49,1], than: [26,48,9]), Updater.isNewer([27,1,1], than: [26,52,40]), !Updater.isNewer([26,48,3], than: [26,48,3]))
                fflush(stdout)
                if mode == "install" { await Updater.install(rel, window: nil) } else { NSApp.terminate(nil) }
            } }
        }
        if let out = ProcessInfo.processInfo.environment["REEL_FLASH2_TEST"] {
            // flash several times (as repeated clicks would), then capture one held frame
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                for _ in 0..<3 { self.player.togglePlay() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    self.player.togglePlay()
                    self.player.debugHoldFlash()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                        p.arguments = ["-x", "-o", "-l\(self.player.window.windowNumber)", out]; try? p.run(); p.waitUntilExit()
                        NSApp.terminate(nil)
                    }
                }
            }
        }
        if let clip = ProcessInfo.processInfo.environment["REEL_BATCH_TEST"] {
            NSApp.activate(ignoringOtherApps: true); self.player.window.makeKeyAndOrderFront(nil)
            let pl = self.player!, panel = pl.panel
            func playing() -> String { pl.nowPlayingTrackID.flatMap { id in Library.shared.playlists.flatMap(\.tracks).first { $0.id == id }?.displayName } ?? (pl.nowPlayingTrackID == nil ? "-" : "(opened file)") }
            func key(_ code: UInt16) {
                let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: pl.window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
                NSApp.sendEvent(e)
            }
            var steps: [(Double, () -> Void)] = []
            steps.append((1.0, {
                let before = Library.shared.playlists.flatMap(\.tracks).count
                pl.open(files: [URL(fileURLWithPath: clip)])
                print("1. opened from Finder: playing \(playing()), library tracks \(before) → \(Library.shared.playlists.flatMap(\.tracks).count), lastPlaylist unchanged: \(Prefs.lastPlaylist == ProcessInfo.processInfo.environment["REEL_EXPECT_LAST"])")
            }))
            steps.append((5.0, { print("   after the 3 s clip ended: still playing? \(pl.debugIsPlaying)  (should be false — played once, no loop)") }))
            steps.append((0.5, {
                print("2. playlist open before paste: \(pl.panelOpen)")
                let pb = NSPasteboard(name: NSPasteboard.Name("reel-batch-\(getpid())")); pb.clearContents(); pb.writeObjects([URL(fileURLWithPath: clip) as NSURL])
                _ = panel.acceptExternal(pb, at: nil, playFirst: false)
            }))
            steps.append((0.8, { print("   after paste: playlist open \(pl.panelOpen), selected row \(panel.table.selectedRow) of \(panel.tracks.count) in “\(Library.shared.playlist(panel.shownID)!.name)”") }))
            steps.append((0.3, { key(125) }))
            steps.append((0.5, { print("3. ⌘↓ → showing “\(Library.shared.playlist(panel.shownID)!.name)”, playing \(playing())"); key(124) }))
            steps.append((0.5, { print("   ⌘→ → playing \(playing())"); key(126) }))
            steps.append((0.5, { print("   ⌘↑ → showing “\(Library.shared.playlist(panel.shownID)!.name)”") }))
            steps.append((0.1, { Task { @MainActor in
                print("4. YouTube playlist title:", await MediaResolver.youtubePlaylistTitle("PL0BAFA2DA294B0900") ?? "nil")
                print("   playlist links found in a paste:", MediaResolver.youtubePlaylistLinks(in: "see https://www.youtube.com/watch?v=dhzPnX07jAs&list=PL0BAFA2DA294B0900 and https://youtu.be/abc").map { "\($0.video ?? "-")/\($0.list)" })
                fflush(stdout); NSApp.terminate(nil) } }))
            var t = 0.0
            for (d, f) in steps { t += d; DispatchQueue.main.asyncAfter(deadline: .now() + t) { f(); fflush(stdout) } }
        }
        if let mode = ProcessInfo.processInfo.environment["REEL_RESUME_TEST"] {
            if mode == "quit" {   // a normal quit (not an update) at 0:23 on the second track
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    let pl = self.player!
                    pl.panelPlay(playlist: pl.panel.shownID, track: pl.panel.tracks[1].id)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        pl.debugSeek(23.0)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                            print(String(format: "before quit: %@ t=%.1f playing=%@", pl.panel.tracks[1].displayName, pl.debugCurrentTime, pl.debugIsPlaying ? "yes" : "no"))
                            fflush(stdout); NSApp.terminate(nil)
                        }
                    }
                }
            } else if mode == "save" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    self.player.debugSeek(23.0)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        print(String(format: "before restart: t=%.1f playing=%@", self.player.debugCurrentTime, self.player.debugIsPlaying ? "yes" : "no"))
                        Updater.isRelaunching = true; Updater.willRelaunch?(); fflush(stdout); NSApp.terminate(nil)
                    }
                }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    let name = self.player.nowPlayingTrackID.flatMap { id in Library.shared.playlists.flatMap(\.tracks).first { $0.id == id }?.displayName } ?? "-"
                    print(String(format: "after restart: track=%@ t=%.1f playing=%@  (saved point cleared: %@)", name, self.player.debugCurrentTime, self.player.debugIsPlaying ? "yes" : "no",
                                 UserDefaults.standard.dictionary(forKey: "resumePoint") == nil ? "yes" : "no"))
                    fflush(stdout); NSApp.terminate(nil)
                }
            }
        }
        if let clip = ProcessInfo.processInfo.environment["REEL_AUTOCLOSE_TEST"] {
            let pl = self.player!
            let pb = NSPasteboard(name: NSPasteboard.Name("reel-ac-\(getpid())")); pb.clearContents(); pb.writeObjects([URL(fileURLWithPath: clip) as NSURL])
            let ia = pl.debugInteraction
            let steps: [(Double, () -> Void)] = [
                (1.0, { _ = ia.onDragEnter?(pb); print("A. drag over video → playlist open: \(pl.panelOpen)") }),
                (0.6, { ia.onDragExit?(); _ = ia.onDrop?(pb); print("   dropped on video") }),
                (1.5, { print("   1.5 s after drop → open: \(pl.panelOpen)  (played it, added nothing: closes right away)") }),
                (2.0, { print("   3.5 s after drop → open: \(pl.panelOpen)  (closed again)") }),
                (0.5, { _ = ia.onDragEnter?(pb); print("B. drag over video → open: \(pl.panelOpen)") }),
                (0.6, { ia.onDragExit?(); print("   dragged away without dropping") }),
                (1.8, { print("   1.8 s later → open: \(pl.panelOpen)  (closed again)") }),
                (0.3, { pl.togglePlaylist(); print("C. opened by you → open: \(pl.panelOpen)") }),
                (0.6, { _ = pl.panel.acceptExternal(pb, at: nil, playFirst: false); print("   pasted a file") }),
                (3.5, { print("   3.5 s later → open: \(pl.panelOpen)  (stays open — you opened it)"); pb.releaseGlobally(); fflush(stdout); NSApp.terminate(nil) }),
            ]
            var t = 0.0
            for (d, f) in steps { t += d; DispatchQueue.main.asyncAfter(deadline: .now() + t) { f(); fflush(stdout) } }
        }
        if ProcessInfo.processInfo.environment["REEL_SUBPREF_TEST"] != nil {
            // Subtitles start off; your choice (or off) is remembered per track. Playlist: Two languages.mkv, Sidecar.mp4, Aurora
            let pl = self.player!, x = pl.extras, p = Library.shared.playlists[0]
            func t(_ n: String) -> UUID { p.tracks.first { $0.displayName == n }!.id }
            func state() -> String { "choices \(x.subtitleChoices.map(\.name)), showing: \(x.subtitleChoice.map { x.subtitleChoices[$0].name } ?? "off")" }
            let steps: [(Double, () -> Void)] = [
                (0.8, { pl.panelPlay(playlist: p.id, track: t("Sidecar")) }),
                (1.2, { print("1. Sidecar.mp4 (with Sidecar.srt beside it), first time: \(state())"); x.selectSubtitle(0)
                        pl.panelPlay(playlist: p.id, track: t("Two languages")) }),
                (2.0, { print("2. MKV, first time: \(state())"); if let i = x.subtitleChoices.firstIndex(where: { $0.name == "French" }) { x.selectSubtitle(i) }
                        pl.panelPlay(playlist: p.id, track: t("Aurora")) }),
                (1.0, { pl.panelPlay(playlist: p.id, track: t("Sidecar")) }),
                (1.2, { print("3. back to Sidecar.mp4: \(state())"); x.toggleSubtitles()
                        pl.panelPlay(playlist: p.id, track: t("Two languages")) }),
                (2.0, { print("4. back to the MKV: \(state())"); pl.panelPlay(playlist: p.id, track: t("Sidecar")) }),
                (1.2, { print("5. Sidecar.mp4 after turning them off with V: \(state())")
                        pl.panelPlay(playlist: p.id, track: t("Aurora")) }),
                (1.0, { x.toggleSubtitles(); print("6. V on Aurora (no subtitles): \(pl.toast.text)") }),
                (2.0, { print("   then: \(pl.toast.text), \(state())"); fflush(stdout); NSApp.terminate(nil) }),
            ]
            var tt = 0.0
            for (d, f) in steps { tt += d; DispatchQueue.main.asyncAfter(deadline: .now() + tt) { f(); fflush(stdout) } }
        }
        if let dir = ProcessInfo.processInfo.environment["REEL_MENUS_TEST"] {
            // Opens the video's right-click menu, then a track's, and screenshots each.
            let pl = self.player!, p = Library.shared.playlists[0]
            func snapMenu(_ name: String) {
                guard let n = IconMenu.shared.debugWindowNumber else { print("no menu"); return }
                let t = Process(); t.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                t.arguments = ["-x", "-o", "-l\(n)", dir + "/" + name + ".png"]; try? t.run(); t.waitUntilExit()
            }
            print("tooltip delay: \(UserDefaults.standard.integer(forKey: "NSInitialToolTipDelay")) ms")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) { IconMenu.debugAnchor = NSPoint(x: pl.window.frame.midX - 150, y: pl.window.frame.midY) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { pl.panelPlay(playlist: p.id, track: p.tracks[0].id); pl.setPanel(open: true) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                let e = NSEvent.mouseEvent(with: .rightMouseUp, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: pl.window.windowNumber,
                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                pl.debugInteraction.onContextMenu?(e) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { snapMenu("menu-video"); IconMenu.shared.close()
                let e = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: pl.window.windowNumber,
                                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                pl.panel.showContextMenu(row: 1, event: e) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { snapMenu("menu-track"); fflush(stdout); NSApp.terminate(nil) }
        }
        if let scene = ProcessInfo.processInfo.environment["REEL_DEMO"] {
            // Website animations (recorded with scripts/site/record-window). Each scene ends as it began, so the GIF loops.
            let pl = self.player!, panel = pl.panel, lib = Library.shared, ia = pl.debugInteraction
            let width = Double(ProcessInfo.processInfo.environment["REEL_DEMO_WIDTH"] ?? "") ?? 960
            let p = lib.playlists[0]
            // REEL_DEMO_TRACK: the track a scene starts on (instead of its default)
            let startOverride = ProcessInfo.processInfo.environment["REEL_DEMO_TRACK"]
            func track(_ n: String) -> UUID { let want = startOverride ?? n; return p.tracks.first { $0.displayName == want }?.id ?? p.tracks[0].id }
            func clickTitle() {
                let f = pl.panel.mode == .playlists ? nil : panel.nameField
                if let f { f.onClick?() } else { panel.toggleMode() }
            }
            func pb(_ path: String) -> NSPasteboard { let b = NSPasteboard(name: .init("reel-demo-\(UUID().uuidString)")); b.clearContents(); b.writeObjects([URL(fileURLWithPath: path) as NSURL]); return b }
            var steps: [(Double, () -> Void)] = []
            let t0 = 3.0                                  // gives the recorder time to attach
            switch scene {
            case "hero":
                // just playing, with the playlist open (for the page's opening shot)
                let seconds = Double(ProcessInfo.processInfo.environment["REEL_DEMO_SECONDS"] ?? "") ?? 9
                steps = [(0.6, { pl.panelPlay(playlist: p.id, track: track("Crystal Cave")); pl.setPanel(open: true) }),
                         (1.6, { pl.debugResize(width: width) }),
                         (t0 + seconds, { NSApp.terminate(nil) })]
            case "slide":
                steps = [(0.6, { pl.panelPlay(playlist: p.id, track: track("Golden Hour")); pl.setPanel(open: true) }),
                         (1.6, { pl.debugResize(width: width) }),
                         (t0, { clickTitle() }),
                         (t0 + 1.7, { panel.playlistTable.onPlay?(1) }),
                         (t0 + 3.4, { clickTitle() }),
                         (t0 + 5.1, { panel.playlistTable.onPlay?(0) }),
                         (t0 + 7.0, { NSApp.terminate(nil) })]
            case "drop":
                let file = ProcessInfo.processInfo.environment["REEL_DEMO_FILE"] ?? ""
                steps = [(0.6, { pl.panelPlay(playlist: p.id, track: track("Starfall Street")) }),
                         (1.6, { pl.debugResize(width: width) }),
                         (t0, { _ = ia.onDragEnter?(pb(file)) }),
                         (t0 + 1.6, { ia.onDragExit?(); panel.acceptExternal(pb(file), at: 2) }),
                         (t0 + 6.5, { NSApp.terminate(nil) })]
            case "scrub":
                steps = [(0.6, { pl.panelPlay(playlist: p.id, track: track("Moonlit Stage")) }),
                         (1.6, { pl.debugResize(width: width) }),
                         (t0, { pl.debugRoot.onMouseMoved?(); ia.onGestureBegin?(.scrub) })]
                let path: [CGFloat] = (0...36).map { 0.18 + 0.5 * CGFloat($0) / 36 } + (0...24).map { 0.68 - 0.32 * CGFloat($0) / 24 }
                for (i, f) in path.enumerated() { steps.append((t0 + 0.4 + Double(i) / 30, { ia.onScrub?(f, false) })) }
                steps.append((t0 + 0.4 + Double(path.count) / 30, { ia.onScrub?(path.last!, true) }))
                steps.append((t0 + 5.0, { NSApp.terminate(nil) }))
            default: print("unknown demo \(scene)")
            }
            for (t, f) in steps { DispatchQueue.main.asyncAfter(deadline: .now() + t) { f() } }
        }
        if ProcessInfo.processInfo.environment["REEL_HW_TEST"] != nil {
            // Plays the first track; reports which engine and whether the video is decoded on the Mac's media engine.
            let pl = self.player!, p = Library.shared.playlists[0]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { pl.panelPlay(playlist: p.id, track: p.tracks[0].id) }
            var t0 = 0.0
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { t0 = pl.backend?.currentTime ?? 0 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 13.0) {
                let ff = pl.backend as? FFBackend
                print("engine: \(pl.backend.map { String(describing: type(of: $0)) } ?? "-"), hardware decoding: \(ff?.decodingOnHardware ?? false), shown as transparent: \(pl.debugTransparent)")
                print(String(format: "played %.1f s of video in 10 s", (pl.backend?.currentTime ?? 0) - t0))
                fflush(stdout); NSApp.terminate(nil)
            }
        }
        if let path = ProcessInfo.processInfo.environment["REEL_SUBPROBE"] {
            let u = URL(fileURLWithPath: path)
            print("streams:", SubtitleReader.streams(in: u).map { "\($0.index) \($0.name)" })
            print("cues:", SubtitleReader.read(u).map { String(format: "%.2f–%.2f %@", $0.start, $0.end, $0.text ?? "(picture)") })
            fflush(stdout); NSApp.terminate(nil)
        }
        if ProcessInfo.processInfo.environment["REEL_EXTRAS_TEST"] != nil {
            // Audio tracks, subtitles (inside MKV / MP4, beside the file), speed, frame step, shuffle, stop after,
            // per-video resume, search and sort. Playlist order: Two languages.mkv, Built-in subs.mp4, Sidecar.mp4,
            // Long lecture.mp4, then a few short clips.
            let pl = self.player!, panel = pl.panel, x = pl.extras, lib = Library.shared
            let p = lib.playlists[0]
            func t(_ name: String) -> Track { p.tracks.first { $0.displayName == name }! }
            func now() -> String { pl.currentTrack?.displayName ?? "-" }
            func time() -> String { String(format: "%.2f", pl.backend?.currentTime ?? -1) }
            func say(_ s: String) { print(s); fflush(stdout) }
            var steps: [(Double, () -> Void)] = []
            func at(_ d: Double, _ f: @escaping () -> Void) { steps.append((d, f)) }
            at(0.8) { pl.panelPlay(playlist: p.id, track: t("Two languages").id) }
            at(2.5) {
                say("1. MKV: backend \(type(of: pl.backend!)), audio tracks \(pl.backend!.audioTrackNames) (playing #\(pl.backend!.selectedAudioTrack))")
                say("   subtitles found: \(x.subtitleChoices.map(\.name)), showing: \(x.subtitleChoice.map { String($0) } ?? "none")")
                pl.backend?.selectAudioTrack(1); x.selectSubtitle(1); pl.backend?.seek(to: 0.9)
            }
            at(1.2) { say("   chose audio 2 → playing #\(pl.backend!.selectedAudioTrack); ASS subtitles at \(self.player.backend!.currentTime > 0 ? "t=\(time())" : "") show: \(x.overlay.debugText.map { "\"\($0)\"" } ?? "nothing")")
                x.selectSubtitle(0); pl.backend?.seek(to: 2.8) }
            at(0.8) { say("   SRT stream at t=\(time()) shows: \(x.overlay.debugText.map { "\"\($0)\"" } ?? "nothing")") }
            at(0.3) { pl.panelPlay(playlist: p.id, track: t("Built-in subs").id) }
            at(2.0) { say("2. MP4 built-in: subtitles \(x.subtitleChoices.map(\.name)), audio tracks \(pl.backend!.audioTrackNames)")
                x.selectSubtitle(0); pl.backend?.seek(to: 1.0) }
            at(1.0) { say("   at t=\(time()) shows: \(x.overlay.debugText.map { "\"\($0)\"" } ?? "nothing")")
                pl.panelPlay(playlist: p.id, track: t("Sidecar").id) }
            at(1.5) { pl.backend?.seek(to: 3.0) }
            at(0.8) { say("3. Sidecar.mp4 + Sidecar.srt: choices \(x.subtitleChoices.map(\.name)), auto-on: \(x.subtitleChoice != nil), at t=\(time()) shows \(x.overlay.debugText.map { "\"\($0)\"" } ?? "nothing")")
                x.toggleSubtitles(); say("   V → off: \(x.subtitleChoice == nil), showing \(x.overlay.debugText ?? "nothing")")
                pl.backend?.seek(to: 0) ; x.setSpeed(2); pl.backend?.play() }
            var t0 = 0.0
            at(0.5) { t0 = pl.backend!.currentTime }
            at(1.0) { say(String(format: "4. speed 2× → %.2f s of video in 1 s (rate %.2f)", pl.backend!.currentTime - t0, pl.backend!.rate)); x.setSpeed(1) }
            var f0 = 0.0
            at(0.5) { pl.backend?.pause() }
            at(0.4) { f0 = pl.backend!.currentTime; x.step(1) }
            at(0.6) { say(String(format: "5. one frame forward: +%.3f s, paused: %@", pl.backend!.currentTime - f0, pl.backend!.isPlaying ? "no" : "yes")) }
            // shuffle
            at(0.3) { if !x.shuffle { x.toggleShuffle() }; pl.panelPlay(playlist: p.id, track: p.tracks[0].id) }
            var order: [String] = []
            for _ in 0..<6 { at(0.5) { pl.nextTrack(); order.append(now()) } }
            at(0.5) { say("6. shuffle: \(order) (\(Set(order).count) different of \(order.count))")
                let before = now(); pl.prevTrack(); say("   ⏮ from \(before) → \(now()) (the one before it: \(order.dropLast().last ?? "?"))")
                x.toggleShuffle() }
            // stop after this
            at(0.6) { pl.panelPlay(playlist: p.id, track: t("Aurora").id) }
            at(1.0) { x.toggleStopAfter(); pl.backendDidEnd()
                say("7. stop after this: still on \(now()), playing: \(pl.backend!.isPlaying), flag cleared: \(!x.stopAfterCurrent)") }
            // per-video resume
            at(0.5) { pl.panelPlay(playlist: p.id, track: t("Long lecture").id) }
            at(2.0) { pl.backend?.seek(to: 300) }
            at(1.0) { say("8. long video at t=\(time()); switching away…"); pl.panelPlay(playlist: p.id, track: t("Aurora").id) }
            at(1.0) { say("   remembered: \(PlaybackExtras.position(for: t("Long lecture")).map { String(format: "%.0f s", $0) } ?? "nothing")")
                pl.panelPlay(playlist: p.id, track: t("Long lecture").id) }
            at(2.5) { say("   back to it → t=\(time()) (toast: \(pl.toast.text))") }
            // search + sort
            at(0.3) { pl.setPanel(open: true); panel.beginSearch()
                let f = panel.subviews.compactMap { $0 as? NSView }.isEmpty ? nil : panel
                _ = f; panel.debugSearch("sub") }
            at(0.5) { say("9. search 'sub': \(panel.tracks.map(\.displayName)), header '\(panel.debugCount)'")
                panel.endSearch(); panel.sortShown(.titleAZ); say("   sorted A→Z: \(panel.allTracks.map(\.displayName))")
                pl.window.undoManager?.undo(); say("   ⌘Z: \(panel.allTracks.map(\.displayName))") }
            at(0.5) {
                let t0 = pl.currentTrack!, video = pl.trackMenuItems(t0, playlist: p.id, selection: [t0])
                let other = p.tracks.first { $0.id != t0.id }!, row = pl.trackMenuItems(other, playlist: p.id, selection: [other])
                func names(_ i: [IconMenu.Item]) -> [String] { i.map { $0.isAirPlay ? "AirPlay" : $0.symbol } }
                say("10. shared track actions — playing track: \(names(video))")
                say("    another track: \(names(row)) (AirPlay wired to the player: \(video.last?.airPlayPlayer != nil))")
                NSApp.terminate(nil) }
            var tt = 0.0
            for (d, f) in steps { tt += d; DispatchQueue.main.asyncAfter(deadline: .now() + tt) { f() } }
        }
        if let dir = ProcessInfo.processInfo.environment["REEL_PLAYLISTS_TEST"] {
            // Title click → all playlists (animated); opening one doesn't play; reopening the pane shows what's playing.
            let pl = self.player!, panel = pl.panel, w = pl.window
            func snap(_ name: String) {
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = ["-x", "-o", "-l\(w.windowNumber)", dir + "/" + name + ".png"]; try? p.run(); p.waitUntilExit()
            }
            func state() -> String {
                let playing = pl.nowPlayingTrackID.flatMap { id in Library.shared.playlists.flatMap(\.tracks).first { $0.id == id }?.displayName } ?? "-"
                let lists = panel.mode == .playlists
                return "mode=\(lists ? "playlists" : "tracks") title='\(lists ? "Playlists" : panel.nameField.stringValue)' shown=\(Library.shared.playlist(panel.shownID)?.name ?? "?") rows=\(lists ? panel.playlistTable.numberOfRows : panel.table.numberOfRows) playing=\(playing)"
            }
            let lib = Library.shared
            let steps: [(Double, () -> Void)] = [
                (1.0, { let a = lib.playlists[0]; pl.panelPlay(playlist: a.id, track: a.tracks[1].id); pl.setPanel(open: true)
                        print("1. playing 2nd track of \(a.name), opened pane: \(state())") }),
                (1.0, { snap("1-tracks"); panel.debugSetProgress(0.8) }),
                (0.3, { snap("2-mid-swipe"); panel.debugSetProgress(0)
                        // a real click: whatever the window hit-tests at the title's spot gets the mouse-down
                        let f = panel.nameField, at = f.convert(NSPoint(x: 8, y: f.bounds.midY), to: nil)
                        let frameView = w.contentView!.superview!
                        let hit = frameView.hitTest(frameView.convert(at, from: nil))
                        print("   click on the title lands on: \(hit === f ? "the playlist name" : hit.map { String(describing: type(of: $0)) } ?? "nothing")")
                        if let e = NSEvent.mouseEvent(with: .leftMouseDown, location: at, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber,
                                                      context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { hit?.mouseDown(with: e) } }),
                (0.1, { print("   0.1 s into the slide: the track list is at x=\(Int(panel.debugSlideOffset)) (0 = in place, \(Int(panel.bounds.width)) = slid away)") }),
                (0.5, { snap("3-playlists"); print("2. clicked the title: \(state())")
                        let f = panel.nameField, at = f.convert(NSPoint(x: 8, y: f.bounds.midY), to: nil)
                        let frameView = w.contentView!.superview!
                        let hit = frameView.hitTest(frameView.convert(at, from: nil))
                        print("   clicking there now lands on \(hit is TripleClickField ? "a title (alpha \((hit as! NSView).alphaValue))" : "something else")")
                        panel.playlistTable.onPlay?(1) }),
                (0.6, { snap("4-other-playlist"); print("3. clicked playlist 2: \(state())  (still playing the same track)") }),
                (0.3, { pl.togglePlaylist() }),
                (0.8, { pl.togglePlaylist() }),
                (0.8, { snap("5-reopened"); print("4. closed and reopened the pane: \(state())")
                        panel.newPlaylist() }),
                (0.9, { snap("6-new-playlist")
                        let editing = (0..<panel.playlistTable.numberOfRows).contains { (panel.playlistTable.view(atColumn: 0, row: $0, makeIfNecessary: false) as? TrackCell)?.title.editingName == true }
                        print("5. new playlist: \(state()) name being typed=\(editing)")
                        NSApp.terminate(nil) }),
            ]
            var t = 0.0
            for (d, f) in steps { t += d; DispatchQueue.main.asyncAfter(deadline: .now() + t) { f(); fflush(stdout) } }
        }
        if let file = ProcessInfo.processInfo.environment["REEL_ASK_TEST"] {
            // Dropped .reel / YouTube playlist → the question; click each choice.
            let pl = self.player!, panel = pl.panel, lib = Library.shared, w = pl.window, ia = pl.debugInteraction
            let dir = ProcessInfo.processInfo.environment["REEL_ASK_DIR"] ?? "/tmp"
            func pb(_ fill: (NSPasteboard) -> Void) -> NSPasteboard { let p = NSPasteboard(name: .init("reel-ask-\(getpid())-\(UUID().uuidString)")); p.clearContents(); fill(p); return p }
            let reel = pb { $0.writeObjects([URL(fileURLWithPath: file) as NSURL]) }
            func buttons() -> [NSButton] {
                func all(_ v: NSView) -> [NSButton] { v.subviews.flatMap { ($0 as? NSButton).map { [$0] } ?? all($0) } }
                return w.attachedSheet.flatMap { $0.contentView.map(all) } ?? []
            }
            func ask() -> String {
                let texts: [String] = { func t(_ v: NSView) -> [String] { v.subviews.flatMap { ($0 as? NSTextField).map { [$0.stringValue] } ?? t($0) } }
                    return w.attachedSheet?.contentView.map(t) ?? [] }().filter { !$0.isEmpty }
                return "asks \(texts) buttons \(buttons().map(\.title).filter { !$0.isEmpty })"
            }
            func click(_ prefix: String) { buttons().first { $0.title.hasPrefix(prefix) }?.performClick(nil) }
            func snap(_ name: String) {
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = ["-x", "-o", "-l\(w.windowNumber)", dir + "/" + name + ".png"]; try? p.run(); p.waitUntilExit()
            }
            func state() -> String {
                let playing = pl.nowPlayingTrackID.flatMap { id in lib.playlists.flatMap(\.tracks).first { $0.id == id }?.displayName } ?? "-"
                return "playing=\(playing) shown='\(lib.playlist(panel.shownID)?.name ?? "?")' playlists=\(lib.playlists.map { $0.name + ($0.isUnsaved ? "*" : "") + "(\($0.tracks.count))" })"
            }
            let yt = "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLx0sYbCqOb8TBPRdmBHs5Iftvv9TPboYG"
            let steps: [(Double, () -> Void)] = [
                (1.0, { _ = ia.onDrop?(reel); print("1. .reel dropped on the video: \(ask())") }),
                (0.6, { snap("ask-reel"); click("Play Without"); print("   → Play Without Saving: \(state())") }),
                (1.0, { pl.setPanel(open: true); panel.show(playlist: lib.playlists[0].id); panel.acceptExternal(reel, at: 1); print("2. .reel dropped on row 2 of the playlist: \(ask())") }),
                (0.6, { click("Add Its Items"); print("   → Add: shown tracks \(panel.tracks.map(\.displayName))") }),
                (1.0, { panel.acceptExternal(reel, at: nil); click("Save as"); print("3. → Save as a New Playlist: \(state())") }),
                (1.0, { panel.add(text: yt, at: nil); print("4. YouTube playlist link pasted: \(ask())") }),
                (0.6, { snap("ask-youtube"); click("Cancel"); print("   → Cancel: sheet gone=\(w.attachedSheet == nil)"); NSApp.terminate(nil) }),
            ]
            var t = 0.0
            for (d, f) in steps { t += d; DispatchQueue.main.asyncAfter(deadline: .now() + t) { f(); fflush(stdout) } }
        }
        if let file = ProcessInfo.processInfo.environment["REEL_REELFILE_TEST"] {
            // Opening a .reel file plays it without importing; Save keeps it.
            let pl = self.player!, panel = pl.panel, lib = Library.shared
            func files() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: Library.folder?.path ?? "")) ?? []).sorted() }
            func state() -> String {
                let playing = pl.nowPlayingTrackID.flatMap { id in lib.playlists.flatMap(\.tracks).first { $0.id == id }?.displayName } ?? "-"
                let shown = lib.playlist(panel.shownID)
                return "playing=\(playing) shown='\(shown?.name ?? "?")' unsaved=\(shown?.isUnsaved == true) header='\(panel.countLabelText)' saveBar=\(panel.debugSaveBarShown) pane=\(pl.panelOpen)"
            }
            let before = files()
            let steps: [(Double, () -> Void)] = [
                (1.0, { pl.open(files: [URL(fileURLWithPath: file)])
                        print("1. opened the .reel: \(state())")
                        print("   playlists: \(lib.playlists.map { $0.name + ($0.isUnsaved ? " (unsaved)" : "") })") }),
                (1.0, { print("   files on disk unchanged: \(files() == before) \(files())")
                        pl.open(files: [URL(fileURLWithPath: file)])
                        print("2. opened it again: \(lib.playlists.count) playlists (no duplicate)") }),
                (0.5, { if let own = lib.playlists.first(where: { !$0.isUnsaved }), let f = lib.fileURL(for: own.id) {
                            let n = lib.playlists.count; pl.open(files: [f])
                            print("3. opened one of your own saved files (\(f.lastPathComponent)): \(state()), playlists \(n) → \(lib.playlists.count)")
                        } }),
                (0.5, { if let u = lib.playlists.first(where: { $0.isUnsaved }) { panel.show(playlist: u.id); panel.save(u.id) }
                        print("4. clicked Save: \(state())") }),
                (1.0, { print("   files on disk now: \(files())"); NSApp.terminate(nil) }),
            ]
            var t = 0.0
            for (d, f) in steps { t += d; DispatchQueue.main.asyncAfter(deadline: .now() + t) { f(); fflush(stdout) } }
        }
        if let step = ProcessInfo.processInfo.environment["REEL_STORE_TEST"] {
            // Playlists saved as .reel files: list what loaded, optionally change things, save, quit.
            let lib = Library.shared
            func dump(_ tag: String) {
                print(tag, lib.playlists.map { "\($0.name)(\($0.tracks.count))" }.joined(separator: ", "))
                let files = ((try? FileManager.default.contentsOfDirectory(atPath: Library.folder?.path ?? "")) ?? []).sorted()
                print("   files:", files)
            }
            dump("loaded:")
            if step == "change" {
                let first = lib.playlists[0]
                lib.mutate(first.id) { $0.name = first.name + " renamed" }
                let n = lib.addPlaylist(named: "Brand New")
                lib.mutate(n.id) { $0.tracks = Array(first.tracks.prefix(2)).map { var t = $0; t.id = UUID(); return t } }
                lib.movePlaylists([lib.playlists.count - 1], to: 0)            // newest to the top
                if lib.playlists.count > 3 { lib.removePlaylist(lib.playlists[2].id) }
                lib.saveNow()
                dump("changed:")
            }
            fflush(stdout); NSApp.terminate(nil)
        }
        if let dir = ProcessInfo.processInfo.environment["REEL_LEVEL_TEST"] {
            // A track's own volume on top of Reel's. Playlist: Aurora.mp4 (macOS's player), Two languages.mkv
            // (Reel's decoder). Output is muted after the level is applied, so the boosts aren't heard.
            let pl = self.player!, p = Library.shared.playlists[0], av = pl.avBackend, ff = pl.debugFFBackend
            av.player.isMuted = true; ff.debugMuteOutput()
            func t(_ n: String) -> UUID { p.tracks.first { $0.displayName == n }!.id }
            func row(_ n: String) -> String { Library.shared.playlist(p.id)!.tracks.first { $0.displayName == n }.map { "\($0.levelDB.map { TrackLevel.label($0) } ?? "none") · row '\($0.subtitle)…'" } ?? "-" }
            func avState() -> String { String(format: "player volume %.3f, boost ×%.2f", av.player.volume, av.boost.gain) }
            func ffState() -> String { String(format: "renderer volume %.3f, boost ×%.2f", ff.debugRendererVolume, ff.debugBoost) }
            var peaks: [String: Float] = [:]
            let steps: [(Double, () -> Void)] = [
                (0.8, { pl.debugSetVolume(1); pl.panelPlay(playlist: p.id, track: t("Aurora")) }),
                (1.5, { print("1. Aurora at full volume, level 0: \(avState())")
                        pl.setTrackLevel(-6, tracks: [t("Aurora")], in: p.id) }),
                (0.5, { print("2. level −6 dB: \(avState()) (expect 0.501) · toast '\(pl.toast.text)' · \(row("Aurora"))")
                        pl.setTrackLevel(6, tracks: [t("Aurora")], in: p.id); av.boost.peak = 0 }),
                (2.5, { peaks["av6"] = av.boost.peak
                        print(String(format: "3. level +6 dB at full volume: %@, tap peak %.3f (0 = the tap isn't running)", avState(), av.boost.peak))
                        pl.debugSetVolume(0.5) }),
                (0.5, { print(String(format: "4. Reel at 50%% (gain %.3f), level +6: %@ — no boost needed below full", Loudness.gain(0.5), avState()))
                        pl.debugSetVolume(1); pl.setTrackLevel(0, tracks: [t("Aurora")], in: p.id)
                        pl.panelPlay(playlist: p.id, track: t("Two languages")) }),
                (2.5, { _ = ff.takeDebugPeak() }),
                (2.0, { peaks["ff0"] = ff.takeDebugPeak()
                        print(String(format: "5. MKV (Reel's decoder) level 0: %@, peak %.3f", ffState(), peaks["ff0"]!))
                        pl.setTrackLevel(6, tracks: [t("Two languages")], in: p.id) }),
                (2.0, { _ = ff.takeDebugPeak() }),        // (what was already buffered goes out first)
                (2.0, { peaks["ff6"] = ff.takeDebugPeak()
                        print(String(format: "6. level +6 dB: %@, peak %.3f (×%.2f; +6 dB is ×2, softly limited near full scale) · t=%.1f playing=%@ engine=%@", ffState(), peaks["ff6"]!, peaks["ff6"]! / max(0.0001, peaks["ff0"]!), pl.debugCurrentTime, pl.debugIsPlaying ? "yes" : "no", pl.debugBackendName))
                        pl.nudgeTrackLevel(1); print("7. ⌥⌘↑: \(row("Two languages")) · toast '\(pl.toast.text)'")
                        pl.nudgeTrackLevel(-20); pl.nudgeTrackLevel(-20); print("8. far below: clamped to \(row("Two languages"))")
                        // a .reel export keeps the levels
                        let url = URL(fileURLWithPath: dir + "/levels.reel")
                        try? PlaylistFile(Library.shared.playlist(p.id)!).encoded().write(to: url)
                        let back = PlaylistFile.readNamed(url)?.1 ?? []
                        print("9. exported and read back:", back.map { "\($0.displayName) \($0.levelDB.map { TrackLevel.label($0) } ?? "0 dB")" })
                        print("10. limiter: 0.5 ×4 →", { var a: [Float] = [0.5, -0.5, 0.2]; a.withUnsafeMutableBufferPointer { TrackLevel.amplify($0.baseAddress!, count: 3, gain: 4) }; return a.map { String(format: "%.3f", $0) } }())
                        fflush(stdout); NSApp.terminate(nil) }),
            ]
            var at = 0.0
            for (d, f) in steps { at += d; DispatchQueue.main.asyncAfter(deadline: .now() + at) { f(); fflush(stdout) } }
        }
        if ProcessInfo.processInfo.environment["REEL_LOOPAUDIO_TEST"] != nil {
            // Audio keeps coming across a loop of a short file in Reel's decoder (peak of what's decoded, per second).
            // Decoding runs about a second ahead, so the second just before a loop can be quiet (all of it already
            // decoded); a real gap would be two quiet seconds in a row. Output muted.
            let pl = self.player!, p = Library.shared.playlists[0], ff = pl.debugFFBackend
            ff.debugMuteOutput()
            pl.panelPlay(playlist: p.id, track: p.tracks.first { $0.displayName == "Two languages" }!.id)
            var quietRun = 0, longest = 0
            for i in 1...16 {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(i)) {
                    let peak = ff.takeDebugPeak()
                    quietRun = peak > 0 ? 0 : quietRun + 1; longest = max(longest, quietRun)
                    print(String(format: "%2d s: t=%.1f peak %.3f", i, pl.debugCurrentTime, peak)); fflush(stdout)
                    if i == 16 { print("longest quiet stretch: \(longest) s"); fflush(stdout); NSApp.terminate(nil) }
                }
            }
        }
        if ProcessInfo.processInfo.environment["REEL_STRESS_TEST"] != nil {
            // Rapid track switching, seeking, pausing and volume changes in Reel's own decoder — for Thread
            // Sanitizer (swift build --sanitize=thread). Every track in the first playlist; output muted.
            let pl = self.player!, p = Library.shared.playlists[0], ff = pl.debugFFBackend
            ff.debugMuteOutput()
            var rng = SystemRandomNumberGenerator(), at = 0.3, actions = 0
            for _ in 0..<120 {
                at += Double.random(in: 0.04...0.35, using: &rng)
                DispatchQueue.main.asyncAfter(deadline: .now() + at) {
                    actions += 1
                    switch Int.random(in: 0..<10, using: &rng) {
                    case 0...3: pl.panelPlay(playlist: p.id, track: p.tracks.randomElement(using: &rng)!.id)
                    case 4...6: pl.backend?.seek(to: Double.random(in: 0...6, using: &rng))
                    case 7: pl.togglePlay()
                    case 8: pl.debugSetVolume(Float.random(in: 0.2...1, using: &rng))
                    default: pl.setTrackLevel(Double.random(in: -6...6, using: &rng).rounded(), tracks: [pl.currentTrack?.id].compactMap { $0 }, in: p.id)
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + at + 2) {
                print("stress: \(actions) actions, still playing: \(pl.debugIsPlaying), engine \(pl.debugBackendName), t=\(String(format: "%.1f", pl.debugCurrentTime))")
                fflush(stdout); NSApp.terminate(nil)
            }
        }
        if ProcessInfo.processInfo.environment["REEL_SEEKFAIL_TEST"] != nil {
            // A seek the file refuses: playback carries on from where it was, and a toast says so.
            let pl = self.player!, p = Library.shared.playlists[0], ff = pl.debugFFBackend
            ff.debugMuteOutput()
            var before = 0.0
            let steps: [(Double, () -> Void)] = [
                (0.5, { pl.panelPlay(playlist: p.id, track: p.tracks[0].id) }),
                (3.0, { before = pl.debugCurrentTime; pl.backend?.seek(to: 5) }),
                (1.0, { print(String(format: "asked to seek from %.1f to 5.0 → now %.1f, playing %@, toast '%@'", before, pl.debugCurrentTime,
                                     pl.debugIsPlaying ? "yes" : "no", pl.toast.text))
                        fflush(stdout); NSApp.terminate(nil) }),
            ]
            var at = 0.0
            for (d, f) in steps { at += d; DispatchQueue.main.asyncAfter(deadline: .now() + at) { f(); fflush(stdout) } }
        }
        if let links = TestEnv["REEL_X_TEST"] {
            // Posts on X, against the real service (needs the network; scripts/test.sh --online): each link
            // (separated by spaces) is added the way a paste is, then the first track is played.
            let pl = self.player!
            Task { @MainActor in
                let found = await MediaResolver.tracks(forText: links)
                for t in found { print("x: “\(t.displayName)” · \(t.subtitle) · \(t.source) · \(t.duration.map { String(format: "%.1f s", $0) } ?? "no length")\(t.loop ? " · loops" : "") · \(t.url?.absoluteString ?? "-")") }
                print("x: \(found.count) track(s) from \(MediaResolver.linkCount(in: links)) link(s)")
                guard let first = found.first else { fflush(stdout); NSApp.terminate(nil); return }
                let p = Library.shared.playlists[0]
                Library.shared.mutate(p.id) { $0.tracks.insert(contentsOf: found, at: 0) }
                pl.panelPlay(playlist: p.id, track: first.id)
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
                    let size = pl.nativeSize.map { "\(Int($0.width))×\(Int($0.height))" } ?? "no picture"
                    print(String(format: "x: playing “%@” at %.1f s, %@, %@", pl.currentTrack?.displayName ?? "-", pl.debugCurrentTime, size,
                                 pl.backend === pl.avBackend ? "macOS's player" : "another player"))
                    fflush(stdout); NSApp.terminate(nil)
                }
            }
        }
        if TestEnv["REEL_LETTERBOX_TEST"] != nil {
            // Black bars in the picture are found and cut, in macOS's player and in Reel's decoder; picture turning up
            // where bars were un-cuts at once; a video with no bars is left alone; what was found is remembered.
            // Playlist: Letterboxed.mp4, Pillarboxed.mkv, Bars then full.mp4, Aurora.mp4.
            let pl = self.player!, p = Library.shared.playlists[0]
            func t(_ n: String) -> UUID { p.tracks.first { $0.displayName == n }!.id }
            func state(_ n: String) -> String {
                let c = pl.crop, a = pl.debugVideoArea.bounds, v = pl.backend?.view.frame ?? .zero
                let saved = Library.shared.playlist(p.id)!.tracks.first { $0.displayName == n }?.crop.map { "\($0)" } ?? "none"
                return String(format: "shows x %.3f–%.3f y %.3f–%.3f, window %.2f:1, picture drawn %.0f×%.0f in %.0f×%.0f, remembered %@, %@",
                              c.minX, c.maxX, c.minY, c.maxY, a.width / max(1, a.height), v.width, v.height, a.width, a.height, saved,
                              pl.backend === pl.avBackend ? "macOS's player" : "Reel's decoder")
            }
            let steps: [(Double, () -> Void)] = [
                (0.8, { pl.panelPlay(playlist: p.id, track: t("Letterboxed")) }),
                (4.0, { print("1. wide film in a 16:9 frame: \(state("Letterboxed"))")
                        pl.panelPlay(playlist: p.id, track: t("Pillarboxed")) }),
                (4.0, { print("2. bars down the sides: \(state("Pillarboxed"))")
                        pl.panelPlay(playlist: p.id, track: t("Bars then full")) }),
                (4.0, { print("3. bars for five seconds: \(state("Bars then full"))") }),
                (3.0, { print("4. …then the picture fills the frame: \(state("Bars then full"))")
                        pl.panelPlay(playlist: p.id, track: t("Aurora")) }),
                (4.0, { print("5. no bars: \(state("Aurora"))")
                        pl.panelPlay(playlist: p.id, track: t("Letterboxed")) }),
                (0.5, { print("6. played again, half a second in: \(state("Letterboxed"))")
                        pl.menuCropBars(nil) }),
                (1.0, { print("7. Cut Black Bars off: \(state("Letterboxed")) · toast '\(pl.toast.text)'")
                        pl.menuCropBars(nil) }),
                (1.0, { print("8. on again: \(state("Letterboxed")) · toast '\(pl.toast.text)'") }),
            ]
            var at = 0.0
            for (delay, step) in steps { at += delay; DispatchQueue.main.asyncAfter(deadline: .now() + at) { step(); fflush(stdout) } }
            DispatchQueue.main.asyncAfter(deadline: .now() + at + 0.3) { NSApp.terminate(nil) }
        }
        if TestEnv["REEL_HOVERFIX_TEST"] != nil {
            // An update cost Reel the Accessibility permission: Reel offers to switch hover hotkeys back on, and
            // "Leave Off" turns the setting off. The test copy isn't an installed app, so nothing in Privacy &
            // Security is touched (and it's told it has no permission, whatever the terminal running it has).
            let pl = self.player!
            HoverHotkeys.debugTrusted = false
            Prefs.hoverHotkeys = true; self.hoverMenuItem?.state = .on
            print("hoverfix: at launch → \(HoverHotkeys.launchState(wanted: true, trusted: HoverHotkeys.isTrusted, lastVersion: "26.49.03", version: "26.50.01"))")
            self.requestHoverPermission(afterUpdate: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                guard let sheet = pl.window.attachedSheet else { print("hoverfix: no sheet"); fflush(stdout); NSApp.terminate(nil); return }
                var all: [NSView] = [sheet.contentView!], texts: [String] = [], buttons: [String] = []
                while let v = all.popLast() {
                    all += v.subviews
                    if let b = v as? NSButton, !b.title.isEmpty { buttons.append(b.title) }
                    else if let t = v as? NSTextField, !t.stringValue.isEmpty { texts.append(t.stringValue) }
                }
                print("hoverfix: sheet says \(texts.sorted { $0.count < $1.count }.first ?? "-") · buttons \(buttons.sorted())")
                if TestEnv["REEL_HOVERFIX_TEST"] == "show" {   // left up for a few seconds, to look at
                    let f = pl.window.frame, top = NSScreen.screens[0].frame.maxY
                    print("hoverfix: window at \(Int(f.minX)),\(Int(top - f.maxY)) \(Int(f.width))×\(Int(f.height))"); fflush(stdout)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 6) { NSApp.terminate(nil) }
                    return
                }
                pl.window.endSheet(sheet, returnCode: .alertSecondButtonReturn)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    print("hoverfix: after Leave Off → setting \(Prefs.hoverHotkeys ? "on" : "off"), menu \(self.hoverMenuItem?.state == .on ? "ticked" : "unticked"), hook \(self.hoverHotkeys?.isActive == true ? "running" : "stopped"), toast '\(pl.toast.text)'")
                    fflush(stdout); NSApp.terminate(nil)
                }
            }
        }
        if ProcessInfo.processInfo.environment["REEL_A11Y_TEST"] != nil {
            // Accessibility: every button, field and table in the window (playlist open) and in the right-click menu
            // must have a name VoiceOver can say; the window must be reachable by keyboard (Tab).
            let pl = self.player!
            func audit(_ root: NSView, _ place: String) -> [String] {
                var missing: [String] = [], all: [NSView] = [root]
                while let v = all.popLast() {
                    all += v.subviews
                    guard !v.isHidden else { continue }
                    // buttons, the lists, the video, and pictures that stand for something (an image with a name)
                    let isButton = v is NSButton && !(v.superview is NSTableCellView) && !(String(describing: type(of: v)).hasPrefix("_NSTheme"))
                    let interesting = isButton || v is NSTableView || v is InteractionView || (v is NSImageView && (v as! NSImageView).image != nil && v.superview is NSTableCellView)
                    guard interesting else { continue }
                    let name = [v.accessibilityLabel(), v.accessibilityTitle(), (v as? NSButton)?.title].compactMap { $0 }.first { !$0.isEmpty }
                    let what = "\(place): \(type(of: v)) tip='\(v.toolTip ?? "")'"
                    if name == nil { missing.append(what + " — no name") }
                    else if name!.wholeMatch(of: #/[a-z0-9]+(\.[a-z0-9]+)+/#) != nil { missing.append(what + " — says the symbol name '\(name!)'") }
                    else { print("  \(place): \(type(of: v)) says “\(name!)”") }
                }
                return missing
            }
            pl.setPanel(open: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                var missing = audit(pl.window.contentView!.superview ?? pl.window.contentView!, "window")
                let items = pl.currentTrack.map { pl.trackMenuItems($0, playlist: pl.current!.playlist, selection: []) } ?? []
                IconMenu.debugAnchor = NSPoint(x: pl.window.frame.midX, y: pl.window.frame.midY)
                IconMenu.shared.show(items, at: .zero)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    if let n = IconMenu.shared.debugWindowNumber, let w = NSApp.window(withWindowNumber: n), let v = w.contentView { missing += audit(v, "right-click menu") }
                    IconMenu.shared.close()
                    print("controls without a name: \(missing.count)"); missing.forEach { print("  " + $0) }
                    // Tab order from the first responder round
                    pl.window.recalculateKeyViewLoop()
                    var chain: [String] = [], v: NSView? = pl.window.initialFirstResponder ?? pl.window.contentView?.nextValidKeyView
                    var seen = Set<ObjectIdentifier>()
                    while let k = v, seen.insert(ObjectIdentifier(k)).inserted, chain.count < 30 {
                        chain.append("\(type(of: k))"); v = k.nextValidKeyView
                    }
                    print("Tab reaches: \(chain.joined(separator: " → "))")
                    fflush(stdout); NSApp.terminate(nil)
                }
            }
        }
        if let dir = ProcessInfo.processInfo.environment["REEL_LARGE_TEST"] {
            // Big playlists: a folder of 5,000 files imported twice (10,000 tracks), then search, scrolling, sorting,
            // saving, reading it back, and a 20,000-channel list. Times in ms.
            let pl = self.player!, panel = pl.panel
            func ms(_ body: () -> Void) -> Int { let t = CFAbsoluteTimeGetCurrent(); body(); return Int((CFAbsoluteTimeGetCurrent() - t) * 1000) }
            // generous limits (about ten times what an M-series Mac takes), so only a real slowdown trips them
            var slow: [String] = []
            func limit(_ what: String, _ took: Int, _ max: Int) { if took > max { slow.append("\(what) \(took) ms (limit \(max))") } }
            pl.setPanel(open: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                let folder = URL(fileURLWithPath: dir)
                let importMs = ms { panel.add(files: [folder], at: nil) }
                let again = ms { panel.add(files: [folder], at: nil) }
                let n = panel.allTracks.count
                print("import a folder of 5,000 files: \(importMs) ms (again: \(again) ms) → \(n) tracks")
                limit("import", max(importMs, again), 3000)
                let scroll = ms { for r in stride(from: 0, to: n, by: 250) { panel.table.scrollRowToVisible(r); panel.table.displayIfNeeded() } }
                print("scroll through \(n) tracks: \(scroll) ms"); limit("scroll", scroll, 2500)
                let search = ms { panel.debugSearch("clip 4321") }
                print("search: \(search) ms → \(panel.tracks.count) matches"); limit("search", search, 1000)
                let searchScroll = ms { panel.debugSearch("clip"); for r in stride(from: 0, to: panel.tracks.count, by: 250) { panel.table.scrollRowToVisible(r); panel.table.displayIfNeeded() } }
                print("search for “clip” and scroll the \(panel.tracks.count) matches: \(searchScroll) ms"); limit("search + scroll", searchScroll, 3000)
                panel.debugSearch("")
                let sort = ms { panel.sortShown(.titleAZ) }
                print("sort by title: \(sort) ms"); limit("sort", sort, 1000)
                let save = ms { Library.shared.saveNow() }
                print("save: \(save) ms"); limit("save", save, 1500)
                if let f = Library.shared.fileURL(for: panel.shownID) {
                    var back = 0
                    let read = ms { back = PlaylistFile.readSaved(f)?.0.tracks.count ?? -1 }
                    print("read the saved playlist back: \(read) ms → \(back) tracks, \((try? Data(contentsOf: f).count) ?? 0) bytes"); limit("read back", read, 1500)
                }
                let m3u = "#EXTM3U\n" + (1...20_000).map { "#EXTINF:-1 tvg-name=\"Ch \($0)\" group-title=\"G\",Channel \($0)\nhttp://iptv.example/live/\($0).ts" }.joined(separator: "\n")
                var channels = 0
                let parse = ms { channels = MediaResolver.tracks(forList: m3u, base: URL(string: "http://iptv.example/list.m3u")!, hlsTitle: "-").count }
                print("parse a 20,000-channel list: \(parse) ms → \(channels) tracks"); limit("channel list", parse, 5000)
                print(slow.isEmpty ? "all within limits" : "TOO SLOW: " + slow.joined(separator: ", "))
                fflush(stdout); NSApp.terminate(nil)
            }
        }
        if let list = ProcessInfo.processInfo.environment["REEL_WHITELIST_TEST"] {
            // FFmpeg opened the way Reel's player opens it (protocol whitelist included): a remote playlist whose
            // segments are file:// paths must be refused. REEL_WHITELIST_TEST="name=url,name=url"
            for e in list.components(separatedBy: ",") {
                let parts = e.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                var opts: OpaquePointer?
                av_dict_set(&opts, "protocol_whitelist", MediaResolver.ffmpegProtocols(for: parts[1]), 0)
                var ctx: UnsafeMutablePointer<AVFormatContext>?
                var r = avformat_open_input(&ctx, parts[1], nil, &opts)
                av_dict_free(&opts)
                var packets = 0
                if r >= 0, let c = ctx {
                    r = avformat_find_stream_info(c, nil)
                    let pkt = av_packet_alloc()
                    while r >= 0 && packets < 400 { r = av_read_frame(c, pkt); if r >= 0 { packets += 1; av_packet_unref(pkt) } }
                    var p = pkt; av_packet_free(&p)
                    avformat_close_input(&ctx)
                }
                var buf = [CChar](repeating: 0, count: 128); av_strerror(r, &buf, 128)
                print("\(parts[0]): \(packets) packets read, then: \(String(cString: buf))")
            }
            fflush(stdout); NSApp.terminate(nil)
        }
        if ProcessInfo.processInfo.environment["REEL_UNREADABLE_TEST"] != nil {
            // Playlist files Reel can't read are reported and never written over, even when a playlist takes their name.
            let lib = Library.shared, dir = Library.folder!, fm = FileManager.default
            func sums() -> String {
                ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted().map { f -> String in
                    let a = try? fm.attributesOfItem(atPath: dir.appendingPathComponent(f).path)
                    let mode = String(((a?[.posixPermissions] as? Int) ?? 0), radix: 8)
                    return "\(f) [\((a?[.size] as? Int) ?? -1) bytes, mode \(mode)]"
                }.joined(separator: ", ")
            }
            print("loaded: \(lib.playlists.map(\.name)) · unreadable: \(lib.unreadableFiles.sorted())")
            print("before: \(sums())")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                print("toast: '\(self.player.toast.text)'")
                if let a = lib.playlists.first(where: { $0.name == "Alpha" }) {
                    lib.mutate(a.id) { $0.name = "Broken" }
                    _ = lib.importPlaylist(named: "Locked", tracks: a.tracks)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    print("after: \(sums())"); fflush(stdout); NSApp.terminate(nil)
                }
            }
        }
        if ProcessInfo.processInfo.environment["REEL_SAVEFAIL_TEST"] != nil {
            // Saving never loses a good file. REEL_LIBRARY = a folder holding "Alpha" and "Beta".
            let lib = Library.shared, dir = Library.folder!, fm = FileManager.default
            var reported: [String] = []
            NotificationCenter.default.addObserver(forName: Library.saveFailed, object: nil, queue: .main) { n in reported.append(n.userInfo?["message"] as? String ?? "?") }
            func files() -> String {
                ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".reel") }.sorted()
                    .map { f in "\(f) (\((try? Data(contentsOf: dir.appendingPathComponent(f)))?.count ?? -1) bytes)" }.joined(separator: ", ")
            }
            func id(_ n: String) -> UUID { lib.playlists.first { $0.name == n }!.id }
            func readOnly(_ on: Bool) { try? fm.setAttributes([.posixPermissions: on ? 0o555 : 0o755], ofItemAtPath: dir.path) }
            let steps: [(Double, () -> Void)] = [
                (0.5, { print("start: \(files())"); readOnly(true); lib.mutate(id("Alpha")) { $0.name = "Alpha renamed" } }),
                (1.2, { print("1. folder read-only, renamed Alpha: \(files())  · reported: \(reported.count == 1 ? "yes — \(reported[0])" : "\(reported.count) times")")
                        lib.mutate(id("Beta")) { $0.name = "Beta" } }),
                (1.2, { print("   saved again, same problem: reported \(reported.count) time(s) in all (once per problem)")
                        readOnly(false); lib.mutate(id("Beta")) { $0.tracks = $0.tracks } }),
                (1.2, { print("2. folder writable again: \(files())")
                        let before = (try? Data(contentsOf: dir.appendingPathComponent("Beta.reel")))?.count ?? -1
                        lib.mutateTrack(lib.playlist(id("Beta"))!.tracks[0].id) { $0.duration = .nan }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                            let after = (try? Data(contentsOf: dir.appendingPathComponent("Beta.reel")))?.count ?? -1
                            print("3. Beta can't be encoded (a NaN length): its file \(before) → \(after) bytes · reported: \(reported.last ?? "-")")
                            lib.mutateTrack(lib.playlist(id("Beta"))!.tracks[0].id) { $0.duration = 6 }
                        } }),
                (2.6, { print("4. fixed: \(files())"); readOnly(false); fflush(stdout); NSApp.terminate(nil) }),
            ]
            var at = 0.0
            for (d, f) in steps { at += d; DispatchQueue.main.asyncAfter(deadline: .now() + at) { f(); fflush(stdout) } }
        }
        if ProcessInfo.processInfo.environment["REEL_LISTPARSE_TEST"] != nil {
            // M3U / PLS lists and stream links, without the network
            func show(_ label: String, _ ts: [Track]) {
                print(label); ts.forEach { print("   \($0.kind) \($0.isLive ? "live " : "")'\($0.displayName)' \($0.duration.map { "\(Int($0))s " } ?? "")\($0.source)") }
            }
            let base = URL(fileURLWithPath: "/Users/test/Lists/radio.m3u")
            show("extended M3U (relative, Windows and absolute paths, quoted comma in attributes, tvg-name fallback):",
                 MediaResolver.tracks(forList: "\u{FEFF}#EXTM3U\n#EXTINF:215,Artist - Song\nMusic/song one.mp3\n#EXTINF:-1 group-title=\"News, World\" tvg-name=\"Channel 7\",\nhttp://tv.example/7.m3u8\n#EXTINF:-1,Cam\nrtsp://cam.local/stream1\nVideos\\clip.mp4\n/Volumes/Media/film.mkv\n#EXTVLCOPT:network-caching=1000\nudp://@239.1.1.1:5000\n", base: base, hlsTitle: "-"))
            show("PLS (internet radio):", MediaResolver.tracks(forList: "[playlist]\nNumberOfEntries=2\nFile1=http://radio.example:8000/stream\nTitle1=Example FM\nLength1=-1\nFile2=http://radio.example:8000/aac\nTitle2=Example FM (AAC)\nVersion=2\n", base: URL(string: "http://radio.example/listen.pls")!, hlsTitle: "-"))
            show("an HLS playlist is one stream:", MediaResolver.tracks(forList: "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\nseg0.ts\n", base: URL(string: "https://cdn.example/live/index.m3u8")!, hlsTitle: "Cdn live"))
            print("links accepted:", ["rtsp://nvr:554/ch1", "udp://@:1234", "rtmp://live.example/app/key", "rtsp://", "ftp://x.example/a.mp4", "notalink"].map { "\($0) → \(MediaResolver.normalizedURL($0) != nil)" })
            print("titles:", ["https://cdn.example/live/hls/index.m3u8", "https://x.example/news/playlist.m3u8", "udp://@:1234", "rtsp://cam.local/Streaming/Channels/101"].map { MediaResolver.title(for: URL(string: $0)!) })
            NSApp.terminate(nil)
        }
        if let dir = ProcessInfo.processInfo.environment["REEL_LIVE_TEST"] {
            // Live streams. REEL_LIVE_URLS = "name=link|name=link…" (opened like Open Location, one after another);
            // REEL_LIVE_SECONDS per stream (default 8). Names starting "pause" also pause 3 s and play again
            // (rejoins live); every stream is asked to seek (refused when live). Window screenshots go to `dir`.
            let pl = self.player!, w = pl.window
            let streams = (ProcessInfo.processInfo.environment["REEL_LIVE_URLS"] ?? "").components(separatedBy: "|").compactMap { e -> (String, String)? in
                let parts = e.split(separator: "=", maxSplits: 1).map(String.init)
                return parts.count == 2 ? (parts[0], parts[1]) : nil
            }
            let per = Double(ProcessInfo.processInfo.environment["REEL_LIVE_SECONDS"] ?? "") ?? 8
            func snap(_ name: String) {
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = ["-x", "-o", "-l\(w.windowNumber)", dir + "/" + name + ".png"]; try? p.run(); p.waitUntilExit()
            }
            func state() -> String {
                let t = pl.currentTrack
                let loose = pl.looseInfo.map { " '\($0.title)' (1 of \($0.count))" } ?? ""
                return "\(loose) audioOnly=\(pl.audioOnly) engine=\(pl.debugBackendName) live=\(pl.debugIsLive) tag=\(pl.debugLiveTag) playing=\(pl.debugIsPlaying) t=\(String(format: "%.1f", pl.debugCurrentTime)) size=\(Int(pl.debugVideoSize.width))x\(Int(pl.debugVideoSize.height)) row='\(t?.subtitle ?? "-")' message='\(pl.debugMessage.replacingOccurrences(of: "\n", with: " "))'"
            }
            var steps: [(Double, () -> Void)] = []
            for (name, link) in streams {
                var t0 = 0.0
                steps.append((0.5, { print("== \(name): \(link)"); pl.playLoose(text: link) }))
                steps.append((per - 3, { print("   after \(Int(per - 3)) s: \(state())"); t0 = pl.debugCurrentTime }))
                steps.append((3, { print(String(format: "   3 s later: advanced %.1f s · %@", pl.debugCurrentTime - t0, state())); snap(name)
                                   let before = pl.debugCurrentTime; pl.skip(30)
                                   print(String(format: "   asked to skip 30 s → moved %.1f s", pl.debugCurrentTime - before)) }))
                if name.hasPrefix("pause") {
                    steps.append((0.5, { pl.togglePlay(); print("   paused: \(state())") }))
                    steps.append((3, { t0 = pl.debugCurrentTime; pl.togglePlay(); print("   play again (toast '\(pl.toast.text)')") }))
                    steps.append((8, { print(String(format: "   8 s after playing again: clock jumped %.1f s (rejoined live if ≈ 11) · %@", pl.debugCurrentTime - t0, state())) }))
                }
            }
            steps.insert((0.3, { print("window on: \(w.screen?.localizedName ?? "?")") }), at: 0)
            steps.append((0.5, { fflush(stdout); NSApp.terminate(nil) }))
            var t = 0.0
            for (d, f) in steps { t += d; DispatchQueue.main.asyncAfter(deadline: .now() + t) { f(); fflush(stdout) } }
        }
        if let dir = ProcessInfo.processInfo.environment["REEL_LOOSE_TEST"] {
            // Drop on the video plays loose; the playlist's Add strip keeps it; ⌘V follows the pointer.
            // REEL_DROP_FILES = three media files (a:b:c). Window screenshots go to `dir`.
            let pl = self.player!, panel = pl.panel, w = pl.window, ia = pl.debugInteraction
            let files = (ProcessInfo.processInfo.environment["REEL_DROP_FILES"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)) }
            func pb(_ u: URL) -> NSPasteboard { let p = NSPasteboard(name: .init("reel-loose-\(getpid())-\(UUID().uuidString)")); p.clearContents(); p.writeObjects([u as NSURL]); return p }
            func snap(_ name: String) {
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = ["-x", "-o", "-l\(w.windowNumber)", dir + "/" + name + ".png"]; try? p.run(); p.waitUntilExit()
            }
            func names() -> [String] { panel.tracks.map(\.displayName) }
            func now() -> String { (pl.looseInfo.map { "LOOSE \($0.title)" }) ?? (pl.nowPlayingTrackID.flatMap { id in panel.tracks.first { $0.id == id }?.displayName } ?? "-") }
            let start = names()
            let steps: [(Double, () -> Void)] = [
                (1.0, { let ok = ia.onDragEnter?(pb(files[0])) ?? false
                        print("1. drag over video: accepted=\(ok) playlist open=\(pl.panelOpen) says '\(pl.dropHighlight.title)' / '\(pl.dropHighlight.detail)'") }),
                (0.5, { snap("1-drag"); ia.onDragExit?(); _ = ia.onDrop?(pb(files[0]))
                        print("   dropped on video → playing: \(now()), playlist unchanged: \(names() == start)") }),
                (1.5, { print("   1.5 s later playlist open=\(pl.panelOpen) (closes again)")
                        pl.togglePlaylist()
                        print("2. open playlist: loose strip shown=\(!panel.debugLooseBar.isHidden)") }),
                (0.8, { snap("2-loose-strip"); panel.debugLooseBar.button.performClick(nil)
                        print("   clicked Add → playing: \(now()) in shown playlist=\(pl.nowPlayingTrackID.map { id in panel.tracks.contains { $0.id == id } } ?? false), strip shown=\(!panel.debugLooseBar.isHidden), loop=\(panel.tracks.last?.loop ?? false)")
                        print("   playlist now: \(names())") }),
                (0.8, { snap("3-added")
                        let r = panel.table.rect(ofRow: 1); let wp = panel.table.convert(NSPoint(x: r.midX, y: r.minY + 4), to: nil)
                        pl.paste(pb(files[1]), pointer: wp)
                        print("3. ⌘V with pointer on the top half of row 2 → playlist: \(names())") }),
                (0.8, { let r = panel.table.rect(ofRow: 0); let wp = panel.table.convert(NSPoint(x: r.midX, y: r.maxY - 4), to: nil)
                        pl.paste(pb(files[2]), pointer: wp)
                        print("4. ⌘V with pointer on the bottom half of row 1 → playlist: \(names())") }),
                (0.8, { let v = pl.debugVideoArea; let wp = v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
                        let before = names(); pl.paste(pb(files[1]), pointer: wp)
                        print("5. ⌘V with pointer over the video → playing: \(now()), playlist unchanged: \(names() == before)") }),
                (0.8, { let before = names().count; pl.paste(pb(files[2]), pointer: nil)
                        print("6. ⌘V with pointer outside Reel → added at the end: \(names().count == before + 1) last='\(names().last ?? "")'") }),
                (0.8, { print("7. (after a loose play) right-click menu offers Add: \(pl.looseInfo != nil)")
                        NSApp.terminate(nil) }),
            ]
            var t = 0.0
            for (d, f) in steps { t += d; DispatchQueue.main.asyncAfter(deadline: .now() + t) { f(); fflush(stdout) } }
        }
        if ProcessInfo.processInfo.environment["REEL_WRAP_TEST"] != nil {
            let pl = self.player!, panel = pl.panel
            func playing() -> String { pl.nowPlayingTrackID.flatMap { id in panel.tracks.first { $0.id == id }?.displayName } ?? "-" }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                print("playlist:", panel.tracks.map(\.displayName), " playing:", playing())
                pl.panelPlay(playlist: panel.shownID, track: panel.tracks.last!.id)
                print("on the last track (\(playing())), loop off, waiting for it to end…"); fflush(stdout)
                DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) {
                    print("after it ended: playing \(playing()) (\(pl.debugIsPlaying ? "playing" : "stopped"))")
                    pl.panelPlay(playlist: panel.shownID, track: panel.tracks.last!.id); pl.nextTrack()
                    print("↓ on the last track: \(playing())"); fflush(stdout); NSApp.terminate(nil)
                }
            }
        }
        if ProcessInfo.processInfo.environment["REEL_FIRSTRUN_TEST"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                print("help window visible: \(NSApp.windows.contains { $0.title == "Reel Help" && $0.isVisible })"); fflush(stdout)
                NSApp.terminate(nil)
            }
        }
        if ProcessInfo.processInfo.environment["REEL_TITLECLICK_TEST"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let w = self.player.window, v = self.player.debugInteraction
                func click(_ y: CGFloat) {
                    let p = v.convert(NSPoint(x: v.bounds.midX, y: y), to: nil)
                    for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        w.sendEvent(NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                    }
                }
                let a = self.player.debugIsPlaying
                click(v.bounds.height - 12)                      // in the title strip
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    let b = self.player.debugIsPlaying
                    click(v.bounds.midY)                         // middle of the video
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        print("title-strip click (strip \(Int(v.titleStripHeight)) pt, focused=\(w.isKeyWindow)): playing \(a) → \(b)")
                        print("video click: playing \(b) → \(self.player.debugIsPlaying)"); fflush(stdout); NSApp.terminate(nil)
                    }
                }
            }
        }
        if ProcessInfo.processInfo.environment["REEL_FF_TEST"] != nil {
            let pl = self.player!
            let t0 = Date()
            var firstMove: Double?
            let timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
                if firstMove == nil, pl.debugCurrentTime > 0.05 { firstMove = Date().timeIntervalSince(t0) }
            }
            let seekTo = Double(ProcessInfo.processInfo.environment["REEL_FF_SEEK"] ?? "") ?? 0
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                print(String(format: "engine: %@ · playing from launch after %.2fs · t=%.1f · audio: %@", pl.debugBackendName, firstMove ?? -1, pl.debugCurrentTime, pl.debugAudio))
                if seekTo > 0 { pl.debugSeek(seekTo) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    if seekTo > 0 { print(String(format: "after seek to %.0f: t=%.1f playing=%@", seekTo, pl.debugCurrentTime, pl.debugIsPlaying ? "yes" : "no")) }
                    let wait = Double(ProcessInfo.processInfo.environment["REEL_FF_WAIT"] ?? "") ?? 0
                    DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                        if wait > 0 { print(String(format: "later: t=%.1f playing=%@", pl.debugCurrentTime, pl.debugIsPlaying ? "yes" : "no")) }
                        timer.invalidate(); fflush(stdout); NSApp.terminate(nil)
                    }
                }
            }
        }
        if ProcessInfo.processInfo.environment["REEL_HOVER_INSTALL_TEST"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                print("hover hook installed:", self.hoverHotkeys?.isActive == true ? "yes" : "no"); fflush(stdout); NSApp.terminate(nil)
            }
        }
        // ⌘-arrow hotkeys end to end: REEL_CMDKEY_TEST=<folder with a.mp4 b.mp4 c.mp4>. Focused keys go through
        // the event queue (the real key handler); then the same ⌘→ from the background through the hover hook.
        if let dir = ProcessInfo.processInfo.environment["REEL_CMDKEY_TEST"] {
            let pl = self.player!, panel = pl.panel, lib = Library.shared
            func clip(_ n: String) -> URL { URL(fileURLWithPath: dir).appendingPathComponent(n + ".mp4") }
            func playing() -> String { pl.nowPlayingTrackID.flatMap { id in lib.playlists.flatMap(\.tracks).first { $0.id == id }?.displayName } ?? "-" }
            func shown() -> String { lib.playlist(panel.shownID)?.name ?? "?" }
            func key(_ code: UInt16, _ mods: NSEvent.ModifierFlags) {
                NSApp.postEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: pl.window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!, atStart: false)
            }
            NSApp.activate(ignoringOtherApps: true); pl.window.makeKeyAndOrderFront(nil)
            let first = panel.shownID
            let second = lib.addPlaylist(named: "Second")
            panel.show(playlist: second.id); panel.add(files: [clip("c")], at: nil)
            panel.show(playlist: first); panel.add(files: [clip("a"), clip("b")], at: nil, playFirst: true)
            var steps: [(Double, () -> Void)] = [
                (2.0, { print("start: showing \(shown()), playing \(playing())"); key(124, .command) }),
                (1.0, { print("⌘→ → \(playing())   (want b)"); key(123, .command) }),
                (1.0, { print("⌘← → \(playing())   (want a)"); key(124, .shift) }),
                (1.0, { print("⇧→ → \(playing()), t=\(Int(pl.debugCurrentTime))   (want a, no jump)"); key(124, []) }),
                (1.0, { print("→  → t=\(Int(pl.debugCurrentTime))   (want about 10+)"); key(125, .command) }),
                (1.0, { print("⌘↓ → showing \(shown()), playing \(playing())   (want Second, c)"); key(126, .command) }),
                (1.0, { print("⌘↑ → showing \(shown()), playing \(playing())   (want first playlist, a)")
                    NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
                    let w = pl.window, mainH = NSScreen.screens.first?.frame.height ?? 0
                    CGWarpMouseCursorPosition(CGPoint(x: w.frame.midX, y: mainH - w.frame.midY)) }),
                (1.0, { print("background: Reel active \(NSApp.isActive), pointer over Reel \(pl.isPointerOverPlayer()), hook \(self.hoverHotkeys?.isActive == true)")
                    let src = CGEventSource(stateID: .hidSystemState)
                    for down in [true, false] { let k = CGEvent(keyboardEventSource: src, virtualKey: 124, keyDown: down); k?.flags = .maskCommand; k?.post(tap: .cghidEventTap) } }),
                (1.0, { print("hover ⌘→ → \(playing())   (want b)")
                    // with REEL_DEBUG these two must NOT be logged: a non-hotkey over Reel, and a hotkey elsewhere
                    print("-- sending A over Reel, then → away from Reel"); fflush(stdout)
                    let src = CGEventSource(stateID: .hidSystemState)
                    for down in [true, false] { CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: down)?.post(tap: .cghidEventTap) }
                    let w = pl.window, mainH = NSScreen.screens.first?.frame.height ?? 0
                    let away = NSScreen.screens.first!.frame.contains(NSPoint(x: w.frame.minX - 60, y: w.frame.midY)) ? w.frame.minX - 60 : w.frame.maxX + 60
                    CGWarpMouseCursorPosition(CGPoint(x: away, y: mainH - w.frame.midY))
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                        for down in [true, false] { CGEvent(keyboardEventSource: src, virtualKey: 124, keyDown: down)?.post(tap: .cghidEventTap) }
                    } }),
                (1.0, { print("-- done"); fflush(stdout); NSApp.terminate(nil) }),
            ]
            func run() {
                guard !steps.isEmpty else { return }
                let (wait, f) = steps.removeFirst()
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { f(); run() }
            }
            run()
        }
        // Live check of the real key hook: Reel in the background, pointer over it, a real → key press.
        if ProcessInfo.processInfo.environment["REEL_HOVER_LIVE_TEST"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let w = self.player.window
                print("hook installed: \(self.hoverHotkeys?.isActive == true) · trusted: \(HoverHotkeys.isTrusted)")
                NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate()
                let before = NSEvent.mouseLocation
                let mainH = NSScreen.screens.first?.frame.height ?? 0
                let c = NSPoint(x: w.frame.midX, y: w.frame.midY)
                CGWarpMouseCursorPosition(CGPoint(x: c.x, y: mainH - c.y))
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    print("Reel active: \(NSApp.isActive) · pointer over Reel: \(self.player.isPointerOverPlayer())")
                    let src = CGEventSource(stateID: .hidSystemState)
                    let cmd = ProcessInfo.processInfo.environment["REEL_HOVER_LIVE_TEST"] == "cmd"
                    let track0 = self.player.nowPlayingTrackID
                    for down in [true, false] {
                        let k = CGEvent(keyboardEventSource: src, virtualKey: 124, keyDown: down)
                        if cmd { k?.flags = .maskCommand }
                        k?.post(tap: .cghidEventTap)
                    }
                    if cmd { DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { print("⌘→ changed track: \(self.player.nowPlayingTrackID != track0)") } }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        CGWarpMouseCursorPosition(CGPoint(x: before.x, y: mainH - before.y))
                        print("Reel handled hover keys: \(HoverHotkeys.handledCount)"); fflush(stdout); NSApp.terminate(nil)
                    }
                }
            }
        }
        if ProcessInfo.processInfo.environment["REEL_OPTIN_TEST"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                print("default setting: \(Prefs.hoverHotkeys ? "on" : "off") · hook installed: \(self.hoverHotkeys?.isActive == true)")
                self.toggleHoverHotkeys(nil)
                print("after turning on: setting \(Prefs.hoverHotkeys ? "on" : "off") · hook installed: \(self.hoverHotkeys?.isActive == true) · menu ✓: \(self.hoverMenuItem?.state == .on)")
                self.toggleHoverHotkeys(nil)
                print("after turning off: setting \(Prefs.hoverHotkeys ? "on" : "off") · hook installed: \(self.hoverHotkeys?.isActive == true) · menu ✓: \(self.hoverMenuItem?.state == .on)")
                let l = CGEvent(keyboardEventSource: nil, virtualKey: 37, keyDown: true)!
                print("L key reads as: \"\(NSEvent(cgEvent: l)?.charactersIgnoringModifiers ?? "nil")\"")
                // right-click while Reel is in the background, through the app object like a real click
                NSApp.deactivate()
                RunLoop.main.run(until: Date().addingTimeInterval(0.6))
                let w = self.player.window, v = self.player.debugInteraction
                let p = v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
                print("Reel active: \(NSApp.isActive) · app object: \(type(of: NSApp!))")
                for t in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
                    NSApp.sendEvent(NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
                }
                print("first right-click in the background → icon menu open: \(IconMenu.shared.isShowing) · Reel became active: \(NSApp.isActive)")
                Prefs.hoverHotkeys = false; fflush(stdout); NSApp.terminate(nil)
            }
        }
        if ProcessInfo.processInfo.environment["REEL_HOVER_TEST"] != nil {
            typealias F = CGEventFlags
            let cases: [(String, UInt16, F, Bool, Bool, Bool)] = [
                ("Space over Reel, Slack active",         49, [], false, true,  true),
                ("Space, mouse elsewhere",                49, [], false, false, false),
                ("Space over Reel, Reel active",          49, [], true,  true,  false),
                ("⌘→ over Reel",                          124, .maskCommand, false, true, true),
                ("⌘↑ over Reel",                          126, .maskCommand, false, true, true),
                ("⇧→ over Reel (left for the other app)", 124, .maskShift, false, true, false),
                ("⌘⇧→ over Reel (left for the other app)", 124, [.maskCommand, .maskShift], false, true, false),
                ("⌥→ over Reel (left for the other app)", 124, .maskAlternate, false, true, false),
                ("⌘L over Reel (left for the other app)", 37, .maskCommand, false, true, false),
                ("⇧L over Reel",                          37, .maskShift, false, true, true),
                ("letter A over Reel (not a hotkey)",     0,  [], false, true,  false),
                ("L over Reel",                           37, [], false, true,  true),
            ]
            var ok = true
            for (name, code, flags, active, over, expect) in cases {
                let got = HoverHotkeys.shouldHandle(keyCode: code, flags: flags, reelIsActive: active, pointerOverPlayer: over)
                ok = ok && got == expect
                print("\(got == expect ? "✓" : "✗") \(name): \(got ? "Reel takes it" : "passes through")")
            }
            print("Accessibility permission for this test build:", HoverHotkeys.isTrusted ? "granted" : "not granted (expected)")
            print(ok ? "all cases pass" : "FAILURES"); fflush(stdout); NSApp.terminate(nil)
        }
        if ProcessInfo.processInfo.environment["REEL_NOWPLAYING_TEST"] != nil {
            let pl = self.player!, np = pl.debugNowPlaying
            func show(_ label: String) {
                pl.updateNowPlaying(force: true)
                let i = np.debugInfo ?? [:]
                print(String(format: "%@: \"%@\" in \"%@\" · %.0fs long · at %.1fs · %@", label,
                             (i[MPMediaItemPropertyTitle] as? String) ?? "-", (i[MPMediaItemPropertyAlbumTitle] as? String) ?? "-",
                             (i[MPMediaItemPropertyPlaybackDuration] as? Double) ?? 0, (i[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double) ?? 0,
                             np.debugState == .playing ? "playing" : np.debugState == .paused ? "paused" : "stopped"))
                fflush(stdout)
            }
            let steps: [(Double, () -> Void)] = [
                (2.0, { show("after launch + play") }),
                (0.1, { np.actions.toggle() }),
                (0.6, { show("headset ⏯") }),
                (0.1, { np.actions.toggle() }),
                (0.6, { show("headset ⏯ again") }),
                (0.1, { np.actions.skip(10) }),
                (0.6, { show("skip +10") }),
                (0.1, { np.actions.next() }),
                (1.2, { show("headset ⏭") }),
                (0.1, { np.actions.previous() }),
                (1.2, { show("headset ⏮"); print("commands enabled:", MPRemoteCommandCenter.shared().togglePlayPauseCommand.isEnabled, MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled); fflush(stdout); NSApp.terminate(nil) }),
            ]
            var t = 0.0
            for (d, f) in steps { t += d; DispatchQueue.main.asyncAfter(deadline: .now() + t, execute: f) }
        }
        if ProcessInfo.processInfo.environment["REEL_AUTOPLAY_TEST"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                print(String(format: "3s after launch: playing=%@ t=%.2f", self.player.debugIsPlaying ? "yes" : "no", self.player.debugCurrentTime)); fflush(stdout)
                NSApp.terminate(nil)
            }
        }
        if ProcessInfo.processInfo.environment["REEL_SPACE_TEST"] != nil {
            NSApp.activate(ignoringOtherApps: true)
            self.player.window.makeKeyAndOrderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let w = self.player.window
                for (label, setup) in [("video focused", { _ = w.makeFirstResponder(w.contentView) }),
                                       ("after clicking a playlist button", { self.player.setPanel(open: true); _ = w.makeFirstResponder(self.player.panel.table) })] as [(String, () -> Void)] {
                    setup()
                    let before = self.player.debugToggleCount
                    let down = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!
                    let up = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!
                    NSApp.sendEvent(down); NSApp.sendEvent(up)
                    print("space (\(label), key=\(w.isKeyWindow), first responder \(type(of: w.firstResponder!))): togglePlay ran \(self.player.debugToggleCount - before)x"); fflush(stdout)
                }
                NSApp.terminate(nil)
            }
        }
        if ProcessInfo.processInfo.environment["REEL_FIT_TEST"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                print("before fit: \(self.player.window.frame) screen \(self.player.window.screen?.visibleFrame ?? .zero)"); fflush(stdout)
                self.player.menuActualAspect(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { print("after fit: \(self.player.window.frame)"); fflush(stdout); NSApp.terminate(nil) }
            }
        }
        if ProcessInfo.processInfo.environment["REEL_FIRSTCLICK_TEST"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                let w = self.player.window
                let video = w.contentView!.subviews.first!
                let p = video.convert(NSPoint(x: video.bounds.midX, y: video.bounds.midY), to: nil)
                let before = self.player.debugIsPlaying
                let down = NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
                let up = NSEvent.mouseEvent(with: .leftMouseUp, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
                w.sendEvent(down); w.sendEvent(up)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    print("unfocused (key=\(w.isKeyWindow)) click on video: playing \(before) -> \(self.player.debugIsPlaying)"); fflush(stdout); NSApp.terminate(nil)
                }
            }
        }
        if let dir = ProcessInfo.processInfo.environment["REEL_IO_TEST"] {
            let pl = self.player!, panel = pl.panel
            pl.setPanel(open: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let src = Library.shared.playlist(panel.shownID)!
                let out = URL(fileURLWithPath: dir + "/slim.json")
                try! panel.exportData(src).write(to: out)
                print("exported \(src.tracks.count) tracks")
                panel.add(files: [out], at: nil)
                let imp = Library.shared.playlist(panel.shownID)!
                print("imported '\(imp.name)':")
                for t in imp.tracks { print("  \(t.kind.rawValue) | \(t.displayName) | loop=\(t.loop) skip=\(t.isSkipped) available=\(t.isAvailable) | \(t.source)") }
                // the moved file: relink one, and the folder-mate gets fixed too
                let missing = imp.tracks.filter { !$0.isAvailable }
                if let first = missing.first {
                    let n = panel.relink(first.id, to: URL(fileURLWithPath: dir + "/moved/" + first.url!.lastPathComponent.removingPercentEncoding!))
                    print("relinked '\(first.displayName)' + \(n) other(s); still missing: \(Library.shared.playlist(panel.shownID)!.tracks.filter { !$0.isAvailable }.count)")
                }
                // play the imported Bilibili entry (needs the part-id lookup)
                if let bb = Library.shared.playlist(panel.shownID)!.tracks.first(where: { $0.kind == .bilibili }) {
                    pl.panelPlay(playlist: panel.shownID, track: bb.id)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 7) {
                    print(String(format: "bilibili after import: t=%.1f", pl.debugCurrentTime)); fflush(stdout); NSApp.terminate(nil)
                }
                fflush(stdout)
            }
        }
        if ProcessInfo.processInfo.environment["REEL_DISMISS_TEST"] != nil {
            // A click that only closes a popup (icon menu, rename) must not also play/pause or pick a track.
            let pl = self.player!, panel = pl.panel, table = panel.table, w = pl.window
            pl.setPanel(open: true)
            func click(_ p: NSPoint, right: Bool = false) {   // through NSApp, so event monitors see it like a real click
                let (d, u): (NSEvent.EventType, NSEvent.EventType) = right ? (.rightMouseDown, .rightMouseUp) : (.leftMouseDown, .leftMouseUp)
                func ev(_ t: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == d ? 1 : 0)!
                }
                if right { NSApp.sendEvent(ev(d)); NSApp.sendEvent(ev(u)) }
                else { NSApp.postEvent(ev(u), atStart: true); NSApp.sendEvent(ev(d)) }   // queued up-event lets the table's tracking loop finish

            }
            func videoPoint() -> NSPoint { let v = w.contentView!.subviews.first!; return v.convert(NSPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil) }
            func rowPoint(_ r: Int) -> NSPoint { let rr = table.rect(ofRow: r); return table.convert(NSPoint(x: rr.midX, y: rr.midY), to: nil) }
            func state() -> String {
                let name = pl.nowPlayingTrackID.flatMap { id in panel.tracks.first { $0.id == id }?.displayName } ?? "-"
                return "playing=\(pl.debugIsPlaying) track='\(name)'"
            }
            func later(_ f: @escaping () -> Void) { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { f(); fflush(stdout) } }
            var steps: [() -> Void] = []
            steps.append { print("start: \(state())") }
            steps.append { click(videoPoint(), right: true); later { print("right-click video → icon menu showing=\(IconMenu.shared.isShowing)") } }
            steps.append { click(videoPoint()); later { print("click video to dismiss → menu showing=\(IconMenu.shared.isShowing), \(state())") } }
            steps.append { click(rowPoint(1), right: true); later { print("right-click row 1 → icon menu showing=\(IconMenu.shared.isShowing)") } }
            steps.append { click(rowPoint(2)); later { print("click row 2 to dismiss → menu showing=\(IconMenu.shared.isShowing), \(state())") } }
            steps.append {
                (table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? TrackCell)?.title.beginRename()
                print("renaming row 1: \((table.view(atColumn: 0, row: 1, makeIfNecessary: false) as? TrackCell)?.title.editingName ?? false)")
            }
            steps.append {
                click(videoPoint())
                later { print("click video to finish rename → renaming=\((table.view(atColumn: 0, row: 1, makeIfNecessary: false) as? TrackCell)?.title.editingName ?? false), \(state())") }
            }
            steps.append { click(videoPoint()); later { print("ordinary click on video still toggles → \(state())") } }
            steps.append { click(rowPoint(2)); later { print("ordinary click on row 2 still plays → \(state())") } }
            for (i, st) in steps.enumerated() { DispatchQueue.main.asyncAfter(deadline: .now() + 2.0 + Double(i) * 0.7) { st(); fflush(stdout) } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5 + Double(steps.count) * 0.7) { NSApp.terminate(nil) }
        }
        if let dir = ProcessInfo.processInfo.environment["REEL_DROP_TEST"] {
            // Drag-over outlines and the "Added …" message, with window screenshots in `dir`.
            // (A real drag can't be synthesized, so this calls the same handlers the drag does.)
            let pl = self.player!, panel = pl.panel, w = pl.window
            let files = (ProcessInfo.processInfo.environment["REEL_DROP_FILES"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)) }
            func pb(_ fill: (NSPasteboard) -> Void) -> NSPasteboard {
                let p = NSPasteboard(name: NSPasteboard.Name("reel-drop-test-\(getpid())-\(UUID().uuidString)")); p.clearContents(); fill(p); return p
            }
            func snap(_ name: String) {
                let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = ["-x", "-o", "-l\(w.windowNumber)", dir + "/" + name + ".png"]; try? p.run(); p.waitUntilExit()
            }
            let enter = { (p: NSPasteboard) -> Bool in
                // same closure InteractionView.draggingEntered calls
                let v = w.contentView!.subviews.first!.subviews.compactMap { $0 as? InteractionView }.first!
                return v.onDragEnter?(p) ?? false
            }
            pl.setPanel(open: true)
            var steps: [() -> Void] = []
            steps.append {
                let ok = enter(pb { $0.writeObjects(files as [NSURL]) })
                print("drag \(files.count) files over video: accepted=\(ok) shows '\(pl.dropHighlight.title)' / '\(pl.dropHighlight.detail)'")
            }
            steps.append { snap("1-video-drag"); pl.dropHighlight.hide()
                let ok = panel.showDropHighlight(pb { $0.setString("https://www.youtube.com/watch?v=dQw4w9WgXcQ", forType: .string) })
                print("drag a link over playlist: accepted=\(ok) shows '\(panel.dropHighlight.title)' / '\(panel.dropHighlight.detail)'")
            }
            steps.append { snap("2-panel-drag"); panel.dropHighlight.hide()
                let ok = enter(pb { $0.setString("just some words", forType: .string) })
                print("drag plain text over video: accepted=\(ok) highlight showing=\(pl.dropHighlight.isShowing)")
            }
            steps.append {
                panel.acceptExternal(pb { $0.writeObjects(Array(files.prefix(2)) as [NSURL]) }, at: nil)
                print("drop 2 files (while playing): toast '\(pl.toast.text)', selected rows \(Array(panel.table.selectedRowIndexes))")
            }
            steps.append { snap("3-added-toast")
                let gp = NSPasteboard.general; let saved = gp.string(forType: .string)
                gp.clearContents(); gp.setString("nothing useful here", forType: .string)
                pl.paste(nil)
                print("⌘V with plain text: toast '\(pl.toast.text)'")
                gp.clearContents(); if let saved { gp.setString(saved, forType: .string) }
            }
            steps.append {
                panel.add(text: "https://example.com/a/clip.mp4 https://example.com/b/other.mp4", at: nil)
                print("paste 2 links: toast right away '\(pl.toast.text)'")
            }
            steps.append { print("…then '\(pl.toast.text)'"); snap("4-links-toast") }
            for (i, st) in steps.enumerated() { DispatchQueue.main.asyncAfter(deadline: .now() + 2.0 + Double(i) * 1.0) { st(); fflush(stdout) } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5 + Double(steps.count) * 1.0) { NSApp.terminate(nil) }
        }
        if ProcessInfo.processInfo.environment["REEL_VOLUME_TEST"] != nil {
            // The % is a perceptual level; the player gets a decibel-scaled gain.
            for p: Float in [1, 0.9, 0.75, 0.5, 0.25, 0.1, 0.05, 0.02, 0] {
                let g = Loudness.gain(p)
                print(String(format: "level %3.0f%% -> gain %.4f (%@)", p * 100, g, g > 0 ? String(format: "%.1f dB", 20 * log10f(g)) : "silent"))
            }
            for g: Float in [1, 0.5, 0.25, 0.1] {
                print(String(format: "old saved gain %.2f -> shows %.0f%%, plays at gain %.4f", g, Loudness.level(forGain: g) * 100, Loudness.gain(Loudness.level(forGain: g))))
            }
            let pl = self.player!
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                print(String(format: "playing at level %.0f%%: player gain %.4f", pl.debugVolumeLevel * 100, pl.debugPlayerGain))
                for _ in 0..<10 { pl.debugScrollVolume(-1) }   // 10 wheel notches down = -50%
                print(String(format: "10 notches down: level %.0f%%, player gain %.4f (%.1f dB)", pl.debugVolumeLevel * 100, pl.debugPlayerGain, 20 * log10f(pl.debugPlayerGain)))
                fflush(stdout); NSApp.terminate(nil)
            }
        }
        if ProcessInfo.processInfo.environment["REEL_ABOUT_TEST"] != nil {
            AboutWindow.shared.show()
            // on the test display, next to the player (REEL_ABOUT_TEST=show keeps it up a little longer, to look at)
            if let w = NSApp.windows.first(where: { $0.isVisible && $0 !== self.player.window && $0.contentView != nil && $0.frame.width > 200 }),
               let screen = self.player.window.screen {
                w.setFrameOrigin(NSPoint(x: screen.frame.midX - w.frame.width / 2, y: screen.frame.midY - w.frame.height / 2))
                print("about: window at \(Int(w.frame.minX)),\(Int(NSScreen.screens[0].frame.maxY - w.frame.maxY)) \(Int(w.frame.width))×\(Int(w.frame.height))"); fflush(stdout)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + (TestEnv["REEL_ABOUT_TEST"] == "show" ? 6 : 2.5)) { NSApp.terminate(nil) }
        }
        if ProcessInfo.processInfo.environment["REEL_HELP_TEST"] != nil {
            HelpWindow.shared.show()
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { NSApp.terminate(nil) }
        }
        // REEL_SHOT="[panel][,<width>]" for README screenshots: opens the playlist, then resizes to that width
        if let shot = ProcessInfo.processInfo.environment["REEL_SHOT"] {
            let parts = shot.split(separator: ",")
            if parts.contains("panel") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { self.player.setPanel(open: true) }
            }
            if parts.contains("lists") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) { self.player.panel.toggleMode() }
            }
            if let width = parts.compactMap({ Double($0) }).first {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.player.debugResize(width: CGFloat(width)) }
            }
        }
        if ProcessInfo.processInfo.environment["REEL_PANEL_TEST"] == "resize" {
            let w = player.window
            func log(_ s: String) { print(s, w.frame); fflush(stdout) }
            log("start")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.player.setPanel(open: true) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                log("opened")
                // user resizes while open (through the real resize rule)
                let sz = self.player.windowWillResize(w, to: NSSize(width: w.frame.width + 200, height: w.frame.height + 150))
                w.setFrame(NSRect(origin: NSPoint(x: w.frame.minX, y: w.frame.maxY - sz.height), size: sz), display: true)
                let tooShort = self.player.windowWillResize(w, to: NSSize(width: w.frame.width, height: 120))
                log("resized while open (asking for 120 tall gives \(Int(tooShort.width))x\(Int(tooShort.height)))")
                self.player.setPanel(open: false)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { log("closed"); NSApp.terminate(nil) }
        } else if ProcessInfo.processInfo.environment["REEL_PANEL_TEST"] != nil {
            let w = player.window
            func log(_ s: String) { print(s, w.frame, "screen", w.screen?.visibleFrame ?? .zero); fflush(stdout) }
            log("start")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.player.setPanel(open: true) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { log("opened") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { self.player.setPanel(open: false) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { log("closed"); NSApp.terminate(nil) }
        }
    }
}
#else
extension AppDelegate {
    func runTestHooks() {}      // production builds have no test scenarios
}
#endif
