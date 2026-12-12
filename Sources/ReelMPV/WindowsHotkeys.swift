#if os(Windows)
import Foundation
import WinSDK

/// Hover hotkeys, as the Mac's "Hotkeys While Hovering": with the pointer over Reel's window while another app
/// is active, Reel's playing keys (Space, the arrows, L, S, M, F, V, K, [ ] =, , .) work on Reel instead of that
/// app. A low-level keyboard hook in this launcher (which waits for mpv anyway) sees each key first; when the
/// pointer is over mpv's window and mpv isn't the active app, the key goes to mpv through its control pipe and
/// isn't passed on. Keys with Ctrl (other than Reel's arrow combinations), Alt or the Windows key are never taken,
/// so copy, paste and the system's shortcuts keep working. Ctrl+H in Reel turns it off and on (remembered).
enum HoverKeys {
    nonisolated(unsafe) static var mpvProcess: DWORD = 0
    nonisolated(unsafe) static var pipeName = ""
    nonisolated(unsafe) static var pipe: HANDLE? = nil
    nonisolated(unsafe) static var enabled = true

    /// The pipe mpv listens on (given to mpv as --input-ipc-server): one per person, so a second Reel can find
    /// the first.
    static let user = (ProcessInfo.processInfo.environment["USERNAME"] ?? "me").filter { $0.isLetter || $0.isNumber }
    static let pipePath = #"\\.\pipe\reel-mpv-"# + user

    /// One Reel at a time, as on the Mac: when one is already open (or starting), these files go to it and this
    /// one ends. Explorer starts a Reel for each of several files opened at once; they all arrive together, so
    /// the first to claim the name starts mpv and the rest wait for its pipe. Started with nothing to open while
    /// Reel is open: Reel's already there (it stays on top), so this one just ends. Returns when this is the first.
    static func handOff(_ arguments: [String]) {
        let claimed = ("Local\\ReelMPV-" + user).withCString(encodedAs: UTF16.self) { CreateMutexW(nil, false, $0) }
        guard claimed != nil, GetLastError() == DWORD(ERROR_ALREADY_EXISTS) else { return }  // first: keep the name while running
        if arguments.isEmpty { exit(0) }
        let cwd = FileManager.default.currentDirectoryPath
        let paths = arguments.map { a -> String in
            if a.contains("://") || a.hasPrefix("\\\\") || (a.count > 1 && a.dropFirst().first == ":") { return a }
            return nativePath(URL(fileURLWithPath: a, relativeTo: URL(fileURLWithPath: cwd, isDirectory: true)).standardizedFileURL)
        }
        guard let list = try? JSONSerialization.data(withJSONObject: paths),
              let message = try? JSONSerialization.data(withJSONObject: ["command": ["script-message-to", "reel", "open", String(decoding: list, as: UTF8.self)]])
        else { return }
        // the first may still be starting: give its pipe a few seconds to appear
        for _ in 0..<40 {
            if write(message + [10]) { exit(0) }
            Thread.sleep(forTimeInterval: 0.2)
        }
        // no answer: play them in a Reel of their own
    }

    /// One message down mpv's pipe; false if it isn't there.
    static func write(_ bytes: Data) -> Bool {
        let h = pipePath.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        guard let h, h != HANDLE(bitPattern: -1) else { return false }
        defer { CloseHandle(h) }
        var written: DWORD = 0
        return bytes.withUnsafeBytes { WriteFile(h, $0.baseAddress, DWORD($0.count), &written, nil).boolValue }
    }

    static func start(mpv pid: Int32) {
        mpvProcess = DWORD(bitPattern: pid)
        pipeName = pipePath
        enabled = State.load().hoverKeys ?? true
        let hookThread = Thread {
            guard SetWindowsHookExW(WH_KEYBOARD_LL, hoverHook, GetModuleHandleW(nil), 0) != nil else { return }
            var msg = MSG()
            while GetMessageW(&msg, nil, 0, 0).boolValue {
                TranslateMessage(&msg)
                DispatchMessageW(&msg)
            }
        }
        hookThread.start()
        // the setting can change while Reel runs (Ctrl+H): look again every couple of seconds
        Thread {
            while true {
                Thread.sleep(forTimeInterval: 2)
                enabled = State.load().hoverKeys ?? true
            }
        }.start()
    }

    static func down(_ vk: Int32) -> Bool { UInt16(bitPattern: GetAsyncKeyState(vk)) & 0x8000 != 0 }

    /// mpv's name for the key with the modifiers held, or nil when it isn't one of Reel's playing keys.
    static func name(for vk: DWORD) -> String? {
        let ctrl = down(VK_CONTROL), alt = down(VK_MENU), shift = down(VK_SHIFT)
        if down(VK_LWIN) || down(VK_RWIN) { return nil }
        let arrows: [Int32: String] = [VK_LEFT: "LEFT", VK_RIGHT: "RIGHT", VK_UP: "UP", VK_DOWN: "DOWN"]
        if let a = arrows[Int32(vk)] {
            if shift { return nil }
            if ctrl && alt { return (a == "UP" || a == "DOWN") ? "Ctrl+Alt+" + a : nil }   // track volume
            if alt { return nil }
            return ctrl ? "Ctrl+" + a : a                                                    // tracks, playlists
        }
        if ctrl || alt { return nil }
        switch Int32(vk) {
        case VK_SPACE: return "SPACE"
        case VK_OEM_4: return "["
        case VK_OEM_6: return "]"
        case VK_OEM_PLUS: return "="
        case VK_OEM_COMMA: return ","
        case VK_OEM_PERIOD: return "."
        default: break
        }
        if !shift, let c = Unicode.Scalar(vk), "LSMFVK".unicodeScalars.contains(c) { return String(Character(c)).lowercased() }
        return nil
    }

    static func owner(_ window: HWND?) -> DWORD {
        guard let window, let root = GetAncestor(window, UINT(GA_ROOT)) else { return 0 }
        var pid: DWORD = 0
        GetWindowThreadProcessId(root, &pid)
        return pid
    }

    /// The pointer is over mpv's window, and another app is active (when mpv is, it reads its keys itself).
    static func hovering() -> Bool {
        var pt = POINT()
        guard GetCursorPos(&pt).boolValue else { return false }
        return owner(WindowFromPoint(pt)) == mpvProcess && owner(GetForegroundWindow()) != mpvProcess
    }

    static func send(_ key: String) {
        let line = Array(#"{"command":["keypress","\#(key)"]}"#.utf8) + [10]
        for _ in 0..<2 {
            if pipe == nil {
                let h = pipeName.withCString(encodedAs: UTF16.self) {
                    CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING), 0, nil)
                }
                if h == nil || h == HANDLE(bitPattern: -1) { return }
                pipe = h
            }
            var written: DWORD = 0
            let ok = line.withUnsafeBytes { WriteFile(pipe, $0.baseAddress, DWORD($0.count), &written, nil).boolValue }
            if ok { return }
            CloseHandle(pipe)
            pipe = nil          // mpv went away or restarted the pipe: open it again once
        }
    }
}

/// The hook itself: a plain C function, so it reaches its settings through HoverKeys' statics.
private let hoverHook: HOOKPROC = { code, wParam, lParam in
    if code == HC_ACTION, HoverKeys.enabled, wParam == WPARAM(WM_KEYDOWN) || wParam == WPARAM(WM_SYSKEYDOWN),
       let info = UnsafePointer<KBDLLHOOKSTRUCT>(bitPattern: Int(lParam))?.pointee,
       let key = HoverKeys.name(for: info.vkCode), HoverKeys.hovering() {
        HoverKeys.send(key)
        return 1        // taken: the active app doesn't get it
    }
    return CallNextHookEx(nil, code, wParam, lParam)
}
#endif
