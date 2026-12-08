import AppKit
import MediaPlayer
import VideoToolbox

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var playbackMenu: NSMenu?
    var player: PlayerController!
    var hoverHotkeys: HoverHotkeys?
    var hoverMenuItem: NSMenuItem?
    private var pendingOpen: [URL] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        buildMenu()
        Updater.willRelaunch = { [weak self] in self?.player.saveResumePoint(forUpdate: true) }
        showWelcomeIfFreshInstall()
        player = PlayerController()
        if TestEnv["REEL_TEST_MUTE"] != nil { player.debugMuteOutputs() }   // scripts/test.sh
        if TestEnv["REEL_SCREEN"] != nil { player.debugPlaceOnTestScreen() }
        // Speed / Audio Track / Subtitles fill themselves in each time the menu opens
        if let m = playbackMenu {
            let at = (m.items.firstIndex { $0.action == #selector(PlayerController.menuNextFrame(_:)) } ?? m.items.count)
            m.insertItem(PlaybackExtras.submenu("Speed", .speed, delegate: player.extras), at: at)
            m.insertItem(PlaybackExtras.submenu("Audio Track", .audio, delegate: player.extras), at: m.items.count - 1)
            m.insertItem(PlaybackExtras.submenu("Subtitles", .subtitles, delegate: player.extras), at: m.items.count - 1)
            m.insertItem(.separator(), at: m.items.count - 1)
        }
        player.showWindow()
        // Hotkeys while the mouse is over Reel, even when another app is active (needs Accessibility).
        hoverHotkeys = HoverHotkeys(player: player)
        let testingLaunch = TestEnv.values.keys.contains(where: { $0.hasPrefix("REEL_") && $0 != "REEL_DEBUG" })
        // Never chosen either way: wait quietly, since allowing Reel in Accessibility switches it on.
        let hoverUnset = UserDefaults.standard.object(forKey: "hoverHotkeys") == nil
        if (Prefs.hoverHotkeys || hoverUnset) && (!testingLaunch || TestEnv["REEL_HOVER_INSTALL_TEST"] != nil
                                                    || TestEnv["REEL_HOVER_LIVE_TEST"] != nil
                                                    || TestEnv["REEL_CMDKEY_TEST"] != nil) {
            hoverHotkeys?.start()
            switch HoverHotkeys.launchState(wanted: !hoverUnset, trusted: HoverHotkeys.isTrusted,
                                            lastVersion: Prefs.lastRunVersion, version: Updater.currentVersionString) {
            case .fine: break
            case .lostToUpdate: DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.requestHoverPermission(afterUpdate: true) }
            case .switchedOffInSettings: noteHoverPermissionMissing()
            }
        }
        if !testingLaunch, let v = Updater.currentVersionString { Prefs.lastRunVersion = v
        }
        if !pendingOpen.isEmpty { player.open(files: pendingOpen); pendingOpen = [] }
        // REEL_PLAY="<url or path>" adds it to the shown playlist and plays it (handy from a terminal)
        let env = TestEnv.values
        if Bundle.main.bundleURL.pathExtension == "app",
           !env.keys.contains(where: { $0.hasPrefix("REEL_") }) || env["REEL_STARTUP_UPDATE_TEST"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                // a rolled-back update is reported instead of being offered again straight away
                if Updater.finishUpdate(window: self.player.window) { return }
                Task { @MainActor in await Updater.check(interactive: false, window: self.player.window) }
            }
        }
        if env["REEL_PLAY"] == nil && !env.keys.contains(where: { $0.hasSuffix("_TEST") }) || env["REEL_AUTOPLAY_TEST"] != nil || env["REEL_RESUME_TEST"] == "check" {
            // Give a file opened from Finder/Dock a moment to arrive first; it wins.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if !self.player.resumeIfSaved() { self.player.autoplayLastPlaylist() }
            }
        }
        if let u = TestEnv["REEL_PLAY"] {
            if u == "first" { player.nextTrack() } else { player.panel.add(text: u, at: nil, playFirst: true) }
        }
        let testing = ["REEL_DEBUG", "REEL_PANEL_TEST", "REEL_GESTURE_TEST", "REEL_DOT_TEST", "REEL_RESIZE_TEST", "REEL_CLICK_TEST", "REEL_HELP_TEST", "REEL_RCLICK_TEST", "REEL_FOLLOW_TEST", "REEL_SKIP_TEST", "REEL_FLASH_TEST", "REEL_IO_TEST", "REEL_FIRSTCLICK_TEST", "REEL_FIT_TEST", "REEL_ABOUT_TEST", "REEL_DISMISS_TEST", "REEL_DROP_TEST", "REEL_VOLUME_TEST", "REEL_LOOSE_TEST", "REEL_PLAYLISTS_TEST", "REEL_REELFILE_TEST", "REEL_ASK_TEST", "REEL_EXTRAS_TEST", "REEL_SUBPREF_TEST", "REEL_HW_TEST", "REEL_MENUS_TEST", "REEL_LIVE_TEST", "REEL_LISTPARSE_TEST", "REEL_LEVEL_TEST", "REEL_LOOPAUDIO_TEST", "REEL_SAVEFAIL_TEST", "REEL_STRESS_TEST", "REEL_SEEKFAIL_TEST", "REEL_UNREADABLE_TEST", "REEL_WHITELIST_TEST", "REEL_LARGE_TEST", "REEL_A11Y_TEST", "REEL_HOVERFIX_TEST", "REEL_X_TEST", "REEL_LETTERBOX_TEST", "REEL_DEMO"].contains { TestEnv[$0] != nil }
        if !testing { NSApp.activate(ignoringOtherApps: true) }
        runTestHooks()   // REEL_…_TEST scenarios (TestHooks.swift)
    }

    func application(_ app: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        if player == nil { pendingOpen += files } else { player.open(files: files) }
    }

    @objc func showHelp(_ sender: Any?) { HelpWindow.shared.show() }

    /// Fresh install → open Reel Help once on first launch. Existing users (they already have a saved
    /// library or window position) never see it, even right after updating to this version.
    private func showWelcomeIfFreshInstall() {
        let d = UserDefaults.standard
        let env = TestEnv.values
        let fresh = !d.bool(forKey: "seenWelcome") && !Library.shared.existedAtLaunch && d.object(forKey: "videoFrame") == nil
        let testing = env.keys.contains { $0.hasPrefix("REEL_") } && env["REEL_FIRSTRUN_TEST"] == nil
        guard !testing else { return }
        d.set(true, forKey: "seenWelcome")
        guard fresh else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            HelpWindow.shared.show()
            if env["REEL_FIRSTRUN_TEST"] != nil { print("welcome: Help shown"); fflush(stdout) }
        }
    }
    @objc func showAbout(_ sender: Any?) { AboutWindow.shared.show() }
    @objc func checkForUpdates(_ sender: Any?) {
        Task { @MainActor in await Updater.check(interactive: true, window: self.player.window) }
    }

    /// Reel → Hotkeys While Hovering: off by default. Turning it on asks for the Accessibility permission
    /// if needed (and starts as soon as it's granted); turning it off removes the key hook entirely.
    @objc func toggleHoverHotkeys(_ sender: Any?) {
        let on = !Prefs.hoverHotkeys
        Prefs.hoverHotkeys = on
        hoverMenuItem?.state = on ? .on : .off
        guard on else {
            hoverHotkeys?.stop()
            player.panelNotice("Hotkeys while hovering: off", symbol: "keyboard", sticky: false)
            return
        }
        if HoverHotkeys.isTrusted {
            hoverHotkeys?.start()
            player.panelNotice("Hotkeys while hovering: on", symbol: "keyboard", sticky: false)
            return
        }
        requestHoverPermission(afterUpdate: false)
    }

    /// Sends the user to Privacy & Security → Accessibility with one thing left to do there: switch Reel on.
    /// Any entry macOS is holding for an older build is cleared first (it shows as ticked but no longer
    /// counts, and would otherwise have to be removed with − and added again). `afterUpdate`: Reel is asking
    /// by itself because an update cost it the permission, rather than because the setting was just chosen.
    func requestHoverPermission(afterUpdate: Bool) {
        DispatchQueue.global(qos: .userInitiated).async {
            let cleared = HoverHotkeys.clearStalePermission()
            DispatchQueue.main.async {
                guard Prefs.hoverHotkeys, !HoverHotkeys.isTrusted else { return }
                let a = NSAlert()
                a.messageText = HoverHotkeys.permissionTitle(afterUpdate: afterUpdate)
                a.informativeText = HoverHotkeys.permissionText(afterUpdate: afterUpdate, cleared: cleared)
                a.addButton(withTitle: "Open Settings"); a.addButton(withTitle: afterUpdate ? "Leave Off" : "Cancel")
                a.beginSheetModal(for: self.player.window) { r in
                    guard r == .alertFirstButtonReturn else {
                        Prefs.hoverHotkeys = false; self.hoverMenuItem?.state = .off; self.hoverHotkeys?.stop()
                        if afterUpdate { self.player.panelNotice("Hotkeys while hovering: off", symbol: "keyboard", sticky: false) }
                        return
                    }
                    self.hoverHotkeys?.onGranted = { [weak self] in
                        self?.player.panelNotice("Hotkeys while hovering: on", symbol: "keyboard", sticky: false)
                    }
                    self.hoverHotkeys?.askForPermission()   // lists Reel in Accessibility, switched off
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
                    self.hoverHotkeys?.start(eager: true)   // keeps checking, and switches on once allowed
                }
            }
        }
    }

    /// The setting is on but macOS isn't letting Reel see keys (an older build's permission went stale,
    /// or it was switched off in Settings). Say so instead of silently doing nothing.
    func noteHoverPermissionMissing() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard Prefs.hoverHotkeys, !HoverHotkeys.isTrusted else { return }
            self.player.panelNotice("Hover hotkeys need Accessibility: Reel → Hotkeys While Hovering to fix",
                                    symbol: "keyboard", sticky: false)
        }
    }

    /// Reel → Default Video Player / Default Music Player (checked while Reel is the default).
    @objc func toggleDefaultPlayer(_ sender: NSMenuItem) {
        let kind: DefaultPlayer.Kind = sender.tag == 0 ? .video : .music
        guard DefaultPlayer.appURL != nil else {
            player.panelNotice("Only the installed Reel app can be the default player", symbol: "exclamationmark.triangle.fill", sticky: false)
            return
        }
        let on = !DefaultPlayer.isDefault(kind)
        let what = kind == .video ? "video" : "music"
        let symbol = kind == .video ? "film" : "music.note"
        if on { player.panelNotice("macOS will ask you to confirm each \(what) file type", symbol: symbol, sticky: false) }
        Task { @MainActor in
            switch await DefaultPlayer.set(kind, on: on) {
            case .done:
                self.player.panelNotice(on ? "Reel now opens your \(what) files" : "\(what.capitalized) files open in your previous apps again",
                                        symbol: symbol, sticky: false)
            case .declined(let n):
                self.player.panelNotice(n == 0 ? "Nothing changed" : "Stopped: \(n) \(what) type\(n == 1 ? "" : "s") changed",
                                        symbol: symbol, sticky: false)
            case .failed(let n):
                self.player.panelNotice("macOS wouldn't change it" + (n > 0 ? " (\(n) changed first)" : ""),
                                        symbol: "exclamationmark.triangle.fill", sticky: false)
            }
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleDefaultPlayer(_:)) {
            item.state = DefaultPlayer.isDefault(item.tag == 0 ? .video : .music) ? .on : .off
            return DefaultPlayer.appURL != nil
        }
        if item.action == #selector(toggleHoverHotkeys(_:)) { item.state = Prefs.hoverHotkeys ? .on : .off }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ n: Notification) {
        Subprocess.terminateAll()         // a conversion mustn't carry on after Reel has gone
        player.saveResumePoint()          // reopen on this track, at this spot
        player.saveState()
    }

    private func buildMenu() {
        let main = NSMenu()
        func menu(_ title: String, _ items: [NSMenuItem]) {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let m = NSMenu(title: title)
            items.forEach(m.addItem)
            top.submenu = m
            main.addItem(top)
        }
        func item(_ t: String, _ a: Selector?, _ k: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: t, action: a, keyEquivalent: k)
            i.keyEquivalentModifierMask = mods
            return i
        }
        menu("Reel", [
            { let i = item("About Reel", #selector(AppDelegate.showAbout(_:))); i.target = self; return i }(),
            { let i = item("Check for Updates…", #selector(AppDelegate.checkForUpdates(_:))); i.target = self; return i }(),
            .separator(),
            { let i = item("Hotkeys While Hovering", #selector(AppDelegate.toggleHoverHotkeys(_:))); i.target = self
              i.state = Prefs.hoverHotkeys ? .on : .off; hoverMenuItem = i; return i }(),
            { let i = item("Default Video Player", #selector(AppDelegate.toggleDefaultPlayer(_:))); i.target = self; i.tag = 0; return i }(),
            { let i = item("Default Music Player", #selector(AppDelegate.toggleDefaultPlayer(_:))); i.target = self; i.tag = 1; return i }(),
            .separator(),
            item("Hide Reel", #selector(NSApplication.hide(_:)), "h"),
            item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("Quit Reel", #selector(NSApplication.terminate(_:)), "q"),
        ])
        menu("File", [
            item("Open…", #selector(PlayerController.openDocument(_:)), "o"),
            item("Open Location…", #selector(PlayerController.openLocation(_:)), "o", [.command, .shift]),
            item("New Playlist", #selector(PlayerController.newPlaylist(_:)), "n"),
            .separator(),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])
        menu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Find in Playlist…", #selector(PlayerController.menuFind(_:)), "f"),
        ])
        menu("Playback", [
            // Plain keys (Space, arrows) are handled once by the player's key handler; giving these
            // menu items the same keys made every press fire twice.
            item("Play / Pause    Space", #selector(PlayerController.menuTogglePlay(_:))),
            item("Forward 10 Seconds    →", #selector(PlayerController.menuSkipFwd(_:))),
            item("Back 10 Seconds    ←", #selector(PlayerController.menuSkipBack(_:))),
            item("Next Track    ↓", #selector(PlayerController.menuNext(_:))),
            item("Previous Track    ↑", #selector(PlayerController.menuPrev(_:))),
            .separator(),
            item("Loop This Track", #selector(PlayerController.menuLoop(_:)), "l"),
            item("Shuffle    S", #selector(PlayerController.menuShuffle(_:))),
            item("Stop After This Track", #selector(PlayerController.menuStopAfter(_:))),
            .separator(),
            item("Next Frame    .", #selector(PlayerController.menuNextFrame(_:))),
            item("Previous Frame    ,", #selector(PlayerController.menuPrevFrame(_:))),
            .separator(),
            item("Mute", #selector(PlayerController.menuMute(_:)), "m", [.command, .shift]),
            item("Track Louder", #selector(PlayerController.menuTrackLouder(_:)), String(Character(UnicodeScalar(NSUpArrowFunctionKey)!)), [.command, .option]),
            item("Track Quieter", #selector(PlayerController.menuTrackQuieter(_:)), String(Character(UnicodeScalar(NSDownArrowFunctionKey)!)), [.command, .option]),
            item("Reset Track Volume", #selector(PlayerController.menuTrackLevelReset(_:))),
        ])
        playbackMenu = main.items.last?.submenu
        menu("View", [
            item("Show Playlist", #selector(PlayerController.menuPlaylist(_:)), "p"),
            item("Always on Top", #selector(PlayerController.menuPin(_:)), "t"),
            item("Actual Size (or Fit Screen)", #selector(PlayerController.menuActualAspect(_:)), "0"),
            item("Cut Black Bars", #selector(PlayerController.menuCropBars(_:)), "b", [.command, .shift]),
            .separator(),
            item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control]),
        ])
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        let wm = NSMenuItem(title: "Window", action: nil, keyEquivalent: ""); wm.submenu = windowMenu
        main.addItem(wm)
        NSApp.windowsMenu = windowMenu
        let helpMenu = NSMenu(title: "Help")
        let helpItem = NSMenuItem(title: "Reel Help", action: #selector(AppDelegate.showHelp(_:)), keyEquivalent: "?")
        helpItem.target = self
        helpMenu.addItem(helpItem)
        let hm = NSMenuItem(title: "Help", action: nil, keyEquivalent: ""); hm.submenu = helpMenu
        main.addItem(hm)
        NSApp.helpMenu = helpMenu
        NSApp.mainMenu = main
    }
}

// Debug: REEL_RESOLVE="<url>" prints what a URL expands to, then exits.
if let u = TestEnv["REEL_RESOLVE"] {
    let sem = DispatchSemaphore(value: 0)
    Task {
        let ts = await MediaResolver.tracks(forText: u)
        print("resolved \(ts.count) tracks")
        for t in ts.prefix(8) { print(" -", t.kind.rawValue, t.source, "|", t.autoTitle, "|", t.duration ?? 0) }
        sem.signal()
    }
    sem.wait()
    exit(0)
}

// Let AVFoundation decode VP9 (and AV1 where the Mac supports it) — e.g. VP9 inside .mp4 files,
// which otherwise play as sound over a black picture. Safari does the same.
VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)
if #available(macOS 14.0, *) { VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_AV1) }

// A test run (REEL_…_TEST) that never finishes quits by itself instead of sitting open.
if TestEnv.values.keys.contains(where: { $0.hasPrefix("REEL_") && $0.hasSuffix("_TEST") }) {
    let limit = Double(TestEnv["REEL_TEST_TIMEOUT"] ?? "") ?? 90   // longer runs set their own
    DispatchQueue.main.asyncAfter(deadline: .now() + limit) { print("test timed out after \(Int(limit)) s"); fflush(stdout); exit(3) }
}
// Tooltips show after a short pause rather than macOS's default (about a second and a half).
UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 350])
let app = ReelApplication.shared   // right-clicks reach the player even while Reel is in the background
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
