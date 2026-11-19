// QDrop - a menu bar app that sends things with AirDrop.
// Drop things on the menu bar icon, or pick from the menu: the clipboard, the Finder selection,
// files, or a screenshot. Items can go straight to AirDrop, or collect on a Shelf to send together.
// Photos can be made smaller, converted from HEIC to JPEG, and
// stripped of location and camera details on the way out. Global shortcuts work from any app.
import Cocoa
import Carbon
import ImageIO
import ServiceManagement
import UniformTypeIdentifiers

let appVersion = "1.4.3"

// MARK: - Model

/// One thing to send. Files are referenced by path; text is turned into a file only when it is sent.
enum QItem: Codable, Equatable {
    case file(String)
    case link(String)
    case text(String)

    var displayName: String {
        switch self {
        case .file(let p): return (p as NSString).lastPathComponent
        case .link(let s): return s.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
        case .text(let s):
            let one = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            return "“" + (one.count > 40 ? one.prefix(40) + "…" : one) + "”"
        }
    }

    var icon: NSImage {
        switch self {
        case .file(let p): return NSWorkspace.shared.icon(forFile: p)
        case .link: return NSImage(systemSymbolName: "link", accessibilityDescription: "Link")!
        case .text: return NSImage(systemSymbolName: "text.alignleft", accessibilityDescription: "Text")!
        }
    }
}


/// Sends scheduled by QDrop 1.2–1.3; only read so their items can be moved back to the Shelf.
struct OldJob: Codable { var items: [QItem] }

struct SavedState: Codable {
    var shelf: [QItem] = []
    var jobs: [OldJob]? = nil
}

enum PhotoSize: Int, CaseIterable {
    case original = 0, large = 3072, medium = 2048, small = 1024
    var title: String {
        switch self {
        case .original: return "Original Size"
        case .large: return "Large (3072 pixels)"
        case .medium: return "Medium (2048 pixels)"
        case .small: return "Small (1024 pixels)"
        }
    }
}

// MARK: - Global shortcuts (⌃⌥⇧ + key; ⌃⌥⌘ is used by Flache, Stache and PixProGrid)

struct Shortcut {
    let id: UInt32
    let keyCode: Int
    let key: String          // menu key equivalent
}
let shortcutMods: NSEvent.ModifierFlags = [.control, .option, .shift]
let shortcuts: [String: Shortcut] = [
    "clipboard": Shortcut(id: 1, keyCode: kVK_ANSI_V, key: "v"),
    "finder":    Shortcut(id: 2, keyCode: kVK_ANSI_F, key: "f"),
    "area":      Shortcut(id: 3, keyCode: kVK_ANSI_4, key: "4"),
    "window":    Shortcut(id: 4, keyCode: kVK_ANSI_W, key: "w"),
    "shelf":     Shortcut(id: 5, keyCode: kVK_ANSI_S, key: "s"),
]

weak var hotKeyTarget: AppDelegate?

private func hotKeyHandler(_ next: EventHandlerCallRef?, _ event: EventRef?, _ data: UnsafeMutableRawPointer?) -> OSStatus {
    var hk = EventHotKeyID()
    GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                      nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
    let id = hk.id
    DispatchQueue.main.async { hotKeyTarget?.hotKey(id) }
    return noErr
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSSharingServiceDelegate {
    var statusItem: NSStatusItem!
    var state = SavedState()
    var shelfWindow: ShelfController?
    var hotKeyRefs: [EventHotKeyRef] = []
    var failedShortcuts: [String] = []
    /// Sends waiting for AirDrop to finish: the items (to put back on the Shelf if cancelled) and a temp folder.
    var active: [ObjectIdentifier: (service: NSSharingService, items: [QItem], restore: Bool, temp: URL)] = [:]

    let fm = FileManager.default
    lazy var supportDir: URL = {
        let d = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("QDrop", isDirectory: true)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    /// Screenshots, copied images and the like live here, each in its own folder, until nothing refers to them.
    lazy var ownedDir: URL = {
        let d = supportDir.appendingPathComponent("Items", isDirectory: true)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    var stateFile: URL { supportDir.appendingPathComponent("state.json") }
    let tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("QDrop", isDirectory: true)
    let defaults = UserDefaults.standard

    var collect: Bool { get { defaults.bool(forKey: "collect") } set { defaults.set(newValue, forKey: "collect") } }
    var photoSize: PhotoSize {
        get { PhotoSize(rawValue: defaults.integer(forKey: "photoSize")) ?? .original }
        set { defaults.set(newValue.rawValue, forKey: "photoSize") }
    }
    var heicToJpeg: Bool { get { defaults.bool(forKey: "heicToJpeg") } set { defaults.set(newValue, forKey: "heicToJpeg") } }
    var stripMeta: Bool { get { defaults.bool(forKey: "stripMeta") } set { defaults.set(newValue, forKey: "stripMeta") } }
    var shortcutsOn: Bool {
        get { defaults.object(forKey: "shortcuts") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "shortcuts") }
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        hotKeyTarget = self
        try? fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        loadState()
        sweepOwned()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let b = statusItem.button {
            // The Q-drop from the app icon, drawn as a one-color template so it matches the menu bar.
            b.image = Bundle.main.image(forResource: "MenuIcon")
                ?? NSImage(systemSymbolName: "dot.radiowaves.left.and.right", accessibilityDescription: "QDrop")
            b.image?.accessibilityDescription = "QDrop"
            b.image?.isTemplate = true
            b.toolTip = "QDrop: drop things here to AirDrop them"
            // A transparent view over the icon accepts drops; clicks on it still open the menu.
            let dv = DropView(frame: b.bounds)
            dv.autoresizingMask = [.width, .height]
            dv.owner = self
            b.addSubview(dv)
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotKeyHandler, 1, &spec, nil, nil)
        registerShortcuts()

    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let head = NSMenuItem(title: collect ? "Add to Shelf…" : "AirDrop…", action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        let clip = item("Clipboard" + clipboardSummary(), #selector(sendClipboard), shortcut: "clipboard")
        clip.isEnabled = !items(from: NSPasteboard.general, save: false).isEmpty
        menu.addItem(clip)
        menu.addItem(item("Finder Selection", #selector(sendFinderSelection), shortcut: "finder"))
        menu.addItem(item("Files…", #selector(sendFiles)))
        menu.addItem(item("Screenshot of an Area…", #selector(sendScreenshotArea), shortcut: "area"))
        menu.addItem(item("Screenshot of a Window…", #selector(sendScreenshotWindow), shortcut: "window"))

        menu.addItem(.separator())
        let c = item("Collect on Shelf Instead of Sending", #selector(toggleCollect))
        c.state = collect ? .on : .off
        menu.addItem(c)
        let n = state.shelf.count
        menu.addItem(item(n == 0 ? "Show Shelf" : "Show Shelf (\(n) item\(n == 1 ? "" : "s"))", #selector(showShelf), shortcut: "shelf"))
        let now = item("Send Shelf Now", #selector(sendShelfNow)); now.isEnabled = n > 0
        menu.addItem(now)

        menu.addItem(.separator())
        let photos = NSMenuItem(title: "Photos", action: nil, keyEquivalent: "")
        let pm = NSMenu()
        for s in PhotoSize.allCases {
            let p = item(s.title, #selector(setPhotoSize(_:)))
            p.tag = s.rawValue
            p.state = photoSize == s ? .on : .off
            pm.addItem(p)
        }
        pm.addItem(.separator())
        let h = item("Convert HEIC to JPEG", #selector(toggleHeic)); h.state = heicToJpeg ? .on : .off
        let m = item("Remove Location and Camera Info", #selector(toggleStrip)); m.state = stripMeta ? .on : .off
        pm.addItem(h)
        pm.addItem(m)
        pm.addItem(.separator())
        let note = NSMenuItem(title: "Applies to photos sent on their own, not inside folders", action: nil, keyEquivalent: "")
        note.isEnabled = false
        pm.addItem(note)
        photos.submenu = pm
        menu.addItem(photos)

        let k = item("Keyboard Shortcuts (⌃⌥⇧)", #selector(toggleShortcuts))
        k.state = shortcutsOn ? .on : .off
        if shortcutsOn && !failedShortcuts.isEmpty { k.toolTip = "In use by another app: " + failedShortcuts.joined(separator: ", ") }
        menu.addItem(k)
        let login = item("Open at Login", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(login)
        menu.addItem(item("About QDrop", #selector(about)))
        let q = NSMenuItem(title: "Quit QDrop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        q.target = NSApp
        menu.addItem(q)
    }

    func item(_ title: String, _ sel: Selector, shortcut: String? = nil) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        i.target = self
        if let s = shortcut, shortcutsOn, let sc = shortcuts[s] {
            i.keyEquivalent = sc.key
            i.keyEquivalentModifierMask = shortcutMods
        }
        return i
    }


    // MARK: Sources

    /// Reads a pasteboard (the clipboard or a drag) as things AirDrop can send. With save, images become PNG files.
    func items(from pb: NSPasteboard, save: Bool) -> [QItem] {
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            return urls.map { .file($0.path) }
        }
        if let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           let u = URL(string: s), let scheme = u.scheme, ["http", "https"].contains(scheme.lowercased()), !s.contains(" ") {
            return [.link(s)]
        }
        if pb.availableType(from: [.png, .tiff]) != nil {
            if !save { return [.file("image.png")] }
            if let img = NSImage(pasteboard: pb), let f = savePNG(img) { return [.file(f.path)] }
        }
        if let s = pb.string(forType: .string), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return [.text(s)] }
        return []
    }

    func clipboardSummary() -> String {
        let its = items(from: NSPasteboard.general, save: false)
        guard let first = its.first else { return " (empty)" }
        switch first {
        case .file(let p): return p == "image.png" ? " (image)" : its.count == 1 ? " (\((p as NSString).lastPathComponent))" : " (\(its.count) files)"
        case .link: return " (link)"
        case .text(let s):
            let one = s.replacingOccurrences(of: "\n", with: " ")
            return " (\"" + (one.count > 24 ? one.prefix(24) + "…" : one) + "\")"
        }
    }

    @objc func sendClipboard() { deliver(items(from: NSPasteboard.general, save: true)) }

    @objc func sendFinderSelection() {
        let src = """
        tell application "Finder"
            set out to ""
            repeat with f in (get selection)
                set out to out & POSIX path of (f as alias) & linefeed
            end repeat
            return out
        end tell
        """
        var err: NSDictionary?
        let result = NSAppleScript(source: src)?.executeAndReturnError(&err)
        if let err = err {
            let n = err[NSAppleScript.errorNumber] as? Int ?? 0
            alert("Couldn't read the Finder selection.",
                  n == -1743 ? "Allow QDrop to control Finder in System Settings ▸ Privacy & Security ▸ Automation, then try again."
                             : (err[NSAppleScript.errorMessage] as? String ?? "Error \(n)"))
            return
        }
        let paths = (result?.stringValue ?? "").split(separator: "\n").map { QItem.file(String($0)) }
        if paths.isEmpty { alert("Nothing is selected in Finder.", "Select one or more files or folders in a Finder window first."); return }
        deliver(paths)
    }

    @objc func sendFiles() {
        NSApp.activate(ignoringOtherApps: true)
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.canChooseFiles = true
        p.prompt = collect ? "Add to Shelf" : "AirDrop"
        p.message = collect ? "Choose files or folders to add to the Shelf" : "Choose files or folders to send with AirDrop"
        if p.runModal() == .OK, !p.urls.isEmpty { deliver(p.urls.map { .file($0.path) }) }
    }

    @objc func sendScreenshotArea() { screenshot(["-i"]) }
    @objc func sendScreenshotWindow() { screenshot(["-i", "-w", "-o"]) }

    func screenshot(_ args: [String]) {
        let file = newOwnedFile("Screenshot \(stamp()).png")
        let t = Process()
        t.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        t.arguments = args + [file.path]
        t.terminationHandler = { _ in
            DispatchQueue.main.async {
                // Esc cancels the capture and leaves no file.
                guard self.fm.fileExists(atPath: file.path) else { self.sweepOwned(); return }
                self.deliver([.file(file.path)])
            }
        }
        do { try t.run() } catch { alert("Couldn't take a screenshot.", error.localizedDescription) }
    }

    func hotKey(_ id: UInt32) {
        switch id {
        case 1: sendClipboard()
        case 2: sendFinderSelection()
        case 3: sendScreenshotArea()
        case 4: sendScreenshotWindow()
        case 5: showShelf()
        default: break
        }
    }

    // MARK: Drag and drop onto the icon

    func canAccept(_ sender: NSDraggingInfo) -> Bool { !items(from: sender.draggingPasteboard, save: false).isEmpty }

    func acceptDrop(_ sender: NSDraggingInfo, toShelf: Bool) -> Bool {
        let its = items(from: sender.draggingPasteboard, save: true)
        guard !its.isEmpty else { return false }
        // Let the drag finish before any window opens.
        DispatchQueue.main.async { toShelf ? self.addToShelf(its) : self.deliver(its) }
        return true
    }

    // MARK: Shelf

    /// Everything gathered goes here: onto the Shelf when collecting, otherwise straight to AirDrop.
    func deliver(_ its: [QItem]) {
        guard !its.isEmpty else { NSSound.beep(); return }
        if collect { addToShelf(its) } else { send(its, restoreOnCancel: false) }
    }

    func addToShelf(_ its: [QItem]) {
        for i in its where !state.shelf.contains(i) { state.shelf.append(i) }
        saveState()
        showShelf()
    }

    @objc func showShelf() {
        if shelfWindow == nil { shelfWindow = ShelfController(app: self) }
        shelfWindow?.show()
    }

    func shelfChanged() {
        saveState()
        shelfWindow?.reload()
    }

    @objc func toggleCollect() { collect.toggle(); if collect { showShelf() } }

    @objc func sendShelfNow() {
        guard !state.shelf.isEmpty else { return }
        let its = state.shelf
        state.shelf = []
        shelfChanged()
        send(its, restoreOnCancel: true)
    }


    // MARK: AirDrop

    func send(_ its: [QItem], restoreOnCancel: Bool) {
        guard !its.isEmpty else { NSSound.beep(); return }
        guard let svc = NSSharingService(named: .sendViaAirDrop) else {
            alert("AirDrop isn't available.", "Turn on Wi-Fi and Bluetooth, and make sure AirDrop is allowed on this Mac.")
            return
        }
        let temp = tempRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? fm.createDirectory(at: temp, withIntermediateDirectories: true)
        var payload: [Any] = []
        var textCount = 0
        for i in its {
            switch i {
            case .file(let p): payload.append(prepareFile(URL(fileURLWithPath: p), into: temp))
            case .link(let s): if let u = URL(string: s) { payload.append(u) }
            case .text(let s):
                // AirDrop from a Mac doesn't take plain text, so text goes as a file.
                textCount += 1
                let f = temp.appendingPathComponent(textCount == 1 ? "Text.txt" : "Text \(textCount).txt")
                try? s.write(to: f, atomically: true, encoding: .utf8)
                payload.append(f)
            }
        }
        guard svc.canPerform(withItems: payload) else {
            alert("AirDrop can't send that.", "Try files, a link, an image or text.")
            return
        }
        svc.delegate = self
        active[ObjectIdentifier(svc)] = (svc, its, restoreOnCancel, temp)
        NSApp.activate(ignoringOtherApps: true)
        svc.perform(withItems: payload)
    }

    func sharingService(_ s: NSSharingService, didShareItems items: [Any]) { finished(s, ok: true) }
    func sharingService(_ s: NSSharingService, didFailToShareItems items: [Any], error: Error) { finished(s, ok: false) }

    func finished(_ s: NSSharingService, ok: Bool) {
        guard let a = active.removeValue(forKey: ObjectIdentifier(s)) else { return }
        // A cancelled Shelf send goes back on the Shelf so nothing is lost.
        if !ok && a.restore {
            for i in a.items where !state.shelf.contains(i) { state.shelf.append(i) }
            shelfChanged()
        }
        // Give AirDrop time to finish reading before temporary copies are removed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) {
            try? self.fm.removeItem(at: a.temp)
            self.sweepOwned()
        }
    }

    // MARK: Photos

    /// Returns the file to send: the original, or a resized / converted / cleaned copy in `dir` for photos.
    func prepareFile(_ url: URL, into dir: URL) -> URL {
        guard photoSize != .original || heicToJpeg || stripMeta,
              let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
              !type.conforms(to: .gif), !type.conforms(to: .svg),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(src) == 1,
              let srcType = CGImageSourceGetType(src) as String?,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return url }
        let longest = max(w, h)
        let isHeic = type.conforms(to: .heic) || type.conforms(to: .heif)
        let resize = photoSize != .original && longest > photoSize.rawValue
        let convert = heicToJpeg && isHeic
        guard resize || convert || stripMeta else { return url }

        let writable = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        var outType = convert ? UTType.jpeg.identifier : srcType
        if !writable.contains(outType) { outType = UTType.jpeg.identifier }   // e.g. camera RAW
        let ext = outType == UTType.jpeg.identifier && UTType(srcType) != .jpeg ? "jpg"
                : (UTType(outType)?.preferredFilenameExtension ?? url.pathExtension)
        let outExt = outType == srcType ? url.pathExtension : ext
        let out = dir.appendingPathComponent(url.deletingPathExtension().lastPathComponent).appendingPathExtension(outExt)

        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: resize ? photoSize.rawValue : longest,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary),
              let dest = CGImageDestinationCreateWithURL(out as CFURL, outType as CFString, 1, nil) else { return url }
        var outProps: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9,
                                         kCGImagePropertyOrientation: 1]
        if !stripMeta {
            // Keep date, camera and location details; the picture is already turned upright.
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
                if let d = props[key] { outProps[key] = d }
            }
            if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1
                outProps[kCGImagePropertyTIFFDictionary] = tiff
            }
        }
        CGImageDestinationAddImage(dest, img, outProps as CFDictionary)
        return CGImageDestinationFinalize(dest) ? out : url
    }

    // MARK: Files QDrop makes

    func stamp() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return f.string(from: Date())
    }

    func newOwnedFile(_ name: String) -> URL {
        let d = ownedDir.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent(name)
    }

    func savePNG(_ img: NSImage) -> URL? {
        guard let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        let file = newOwnedFile("Image \(stamp()).png")
        return (try? png.write(to: file)) != nil ? file : nil
    }

    /// Removes screenshots and copied images that nothing (the Shelf or a send in progress) uses any more.
    func sweepOwned() {
        var used = Set<String>()
        let all = state.shelf + active.values.flatMap { $0.items }
        for case .file(let p) in all where p.hasPrefix(ownedDir.path + "/") {
            used.insert(URL(fileURLWithPath: p).deletingLastPathComponent().lastPathComponent)
        }
        let cutoff = Date().addingTimeInterval(-60)   // leave brand-new folders alone (a screenshot in progress)
        for d in (try? fm.contentsOfDirectory(at: ownedDir, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            let made = (try? d.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            if !used.contains(d.lastPathComponent) && made < cutoff { try? fm.removeItem(at: d) }
        }
    }

    // MARK: Saved state

    func loadState() {
        if let data = try? Data(contentsOf: stateFile), let s = try? JSONDecoder().decode(SavedState.self, from: data) { state = s }
        // Anything still scheduled from an older version goes back on the Shelf.
        if let jobs = state.jobs {
            for i in jobs.flatMap({ $0.items }) where !state.shelf.contains(i) { state.shelf.append(i) }
            state.jobs = nil
            saveState()
        }
    }

    func saveState() {
        if let data = try? JSONEncoder().encode(state) { try? data.write(to: stateFile, options: .atomic) }
    }

    // MARK: Settings

    @objc func setPhotoSize(_ sender: NSMenuItem) { photoSize = PhotoSize(rawValue: sender.tag) ?? .original }
    @objc func toggleHeic() { heicToJpeg.toggle() }
    @objc func toggleStrip() { stripMeta.toggle() }

    @objc func toggleShortcuts() {
        shortcutsOn.toggle()
        registerShortcuts()
    }

    func registerShortcuts() {
        for r in hotKeyRefs { UnregisterEventHotKey(r) }
        hotKeyRefs = []
        failedShortcuts = []
        guard shortcutsOn else { return }
        let carbonMods = UInt32(controlKey | optionKey | shiftKey)
        for (name, s) in shortcuts {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x5144_5250), id: s.id)   // 'QDRP'
            if RegisterEventHotKey(UInt32(s.keyCode), carbonMods, id, GetApplicationEventTarget(), 0, &ref) == noErr, let r = ref {
                hotKeyRefs.append(r)
            } else {
                failedShortcuts.append("⌃⌥⇧" + s.key.uppercased() + " (" + name + ")")
            }
        }
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { alert("Couldn't change Open at Login.", error.localizedDescription) }
    }

    @objc func about() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationVersion: appVersion, .version: "",
            .credits: NSAttributedString(string: "Drop things on the menu bar icon, or choose what to send from its menu. Collect items on the Shelf to send them together."),
        ])
    }

    func alert(_ msg: String, _ info: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert()
        a.messageText = msg
        a.informativeText = info
        a.runModal()
    }
}


// MARK: - Shelf window

final class ShelfTable: NSTableView {
    var onDelete: (() -> Void)?
    override func keyDown(with e: NSEvent) {
        if e.keyCode == 51 || e.keyCode == 117 { onDelete?() } else { super.keyDown(with: e) }
    }
}

final class ShelfController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    unowned let app: AppDelegate
    let panel: NSPanel
    let table = ShelfTable()
    let empty = NSTextField(labelWithString: "Drop files, links or text here,\nor on the QDrop icon in the menu bar.")
    var buttons: [NSButton] = []

    init(app: AppDelegate) {
        self.app = app
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 320),
                        styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        super.init()
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 320, height: 200)
        panel.delegate = self
        panel.setFrameAutosaveName("QDropShelf")
        let content = panel.contentView!

        let col = NSTableColumn(identifier: .init("item"))
        col.resizingMask = .autoresizingMask
        table.addTableColumn(col)
        table.headerView = nil
        table.rowHeight = 24
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.registerForDraggedTypes([.fileURL, .URL, .string, .png, .tiff])
        table.onDelete = { [weak self] in self?.removeSelected() }
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 48, width: 400, height: 272))
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autoresizingMask = [.width, .height]
        content.addSubview(scroll)
        table.sizeLastColumnToFit()

        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        empty.frame = NSRect(x: 20, y: 160, width: 360, height: 40)
        empty.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        content.addSubview(empty)

        func button(_ title: String, _ sel: Selector, x: CGFloat, w: CGFloat, right: Bool) -> NSButton {
            let b = NSButton(title: title, target: self, action: sel)
            b.bezelStyle = .rounded
            b.frame = NSRect(x: x, y: 10, width: w, height: 28)
            b.autoresizingMask = right ? [.minXMargin] : [.maxXMargin]
            content.addSubview(b)
            buttons.append(b)
            return b
        }
        _ = button("Remove", #selector(removeSelected), x: 10, w: 80, right: false)
        _ = button("Clear", #selector(clear), x: 92, w: 70, right: false)
        let send = button("Send", #selector(sendNow), x: 310, w: 80, right: true)
        send.keyEquivalent = "\r"
        reload()
    }

    func show() {
        NSApp.activate(ignoringOtherApps: true)
        if !panel.isVisible && !panel.setFrameUsingName("QDropShelf") { panel.center() }
        reload()
        panel.makeKeyAndOrderFront(nil)
    }

    func close() { panel.orderOut(nil) }

    func reload() {
        table.reloadData()
        let n = app.state.shelf.count
        panel.title = n == 0 ? "QDrop Shelf" : "QDrop Shelf — \(n) item\(n == 1 ? "" : "s")"
        empty.isHidden = n > 0
        for b in buttons where b.title != "Remove" { b.isEnabled = n > 0 }
    }

    @objc func removeSelected() {
        let rows = table.selectedRowIndexes
        guard !rows.isEmpty else { NSSound.beep(); return }
        for r in rows.reversed() where r < app.state.shelf.count { app.state.shelf.remove(at: r) }
        app.shelfChanged()
        app.sweepOwned()
    }

    @objc func clear() {
        app.state.shelf = []
        app.shelfChanged()
        app.sweepOwned()
    }

    @objc func sendNow() { close(); app.sendShelfNow() }

    func numberOfRows(in t: NSTableView) -> Int { app.state.shelf.count }

    func tableView(_ t: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = t.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let c = NSTableCellView()
            c.identifier = id
            let iv = NSImageView(frame: NSRect(x: 4, y: 2, width: 20, height: 20))
            let tf = NSTextField(labelWithString: "")
            tf.frame = NSRect(x: 30, y: 3, width: 340, height: 18)
            tf.autoresizingMask = [.width]
            tf.lineBreakMode = .byTruncatingMiddle
            c.addSubview(iv); c.addSubview(tf)
            c.imageView = iv; c.textField = tf
            return c
        }()
        let it = app.state.shelf[row]
        cell.imageView?.image = it.icon
        cell.textField?.stringValue = it.displayName
        if case .file(let p) = it { cell.toolTip = p } else { cell.toolTip = nil }
        return cell
    }

    func tableView(_ t: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingSource as? NSTableView !== t, app.canAccept(info) else { return [] }
        t.setDropRow(-1, dropOperation: .on)
        return .copy
    }

    func tableView(_ t: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        app.acceptDrop(info, toShelf: true)
    }
}

// MARK: - Drop target over the menu bar icon

/// Sits over the menu bar icon: highlights it while something is dragged over, takes what's dropped,
/// and passes ordinary clicks to the icon so its menu opens.
final class DropView: NSView {
    weak var owner: AppDelegate?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL, .URL, .string, .png, .tiff])
    }
    required init?(coder: NSCoder) { fatalError() }

    var button: NSStatusBarButton? { superview as? NSStatusBarButton }

    override func mouseDown(with event: NSEvent) { button?.performClick(nil) }
    override func rightMouseDown(with event: NSEvent) { button?.performClick(nil) }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let ok = owner?.canAccept(sender) ?? false
        button?.highlight(ok)
        return ok ? .copy : []
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { owner?.canAccept(sender) == true ? .copy : [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { button?.highlight(false) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        button?.highlight(false)
        // Holding Option while dropping adds to the Shelf even when not collecting.
        let shelf = NSEvent.modifierFlags.contains(.option)
        return owner?.acceptDrop(sender, toShelf: shelf) ?? false
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
