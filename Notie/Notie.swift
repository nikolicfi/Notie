import AppKit
import SwiftUI
import QuartzCore
import Combine
import Carbon.HIToolbox
import ServiceManagement

let kAboutURL = URL(string: "https://github.com/nikolicfi/Notie")!

let kDefaultTitle = "✏️ Notie"
let kIconAssetName = "NotieIcon"   // name of the image set in Assets.xcassets
let kTransparencyOptions: [Double] = [1.0, 0.9, 0.8, 0.7, 0.6, 0.5]

enum StatusDisplay: String {
    case title      // "✏️ Notie"
    case firstLine  // first row of the notepad
    case icon       // custom icon file in the Notie folder
}

// MARK: - Storage (plain .txt in ~/Documents/Notie/)

final class NoteStore: ObservableObject {
    static let shared = NoteStore()

    let folder: URL
    let fileURL: URL
    private var saveWork: DispatchWorkItem?
    private var lastModDate: Date?
    private var watchTimer: Timer?
    private var isLoadingFromDisk = false

    // Fires after the text was changed by an edit made outside the app
    let externalChange = PassthroughSubject<Void, Never>()

    // Holds the text that was just cleared so Clear can turn into Undo
    @Published var clearedBackup: String? = nil

    @Published var text: String {
        didSet {
            if !text.isEmpty { clearedBackup = nil }
            if !isLoadingFromDisk { scheduleSave() }
        }
    }

    var canUndoClear: Bool { clearedBackup != nil && text.isEmpty }

    func clearOrUndo() {
        if canUndoClear, let backup = clearedBackup {
            text = backup
        } else if !text.isEmpty {
            let old = text
            text = ""
            clearedBackup = old
        }
    }

    init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        folder = docs.appendingPathComponent("Notie", isDirectory: true)
        fileURL = folder.appendingPathComponent("Notie.txt")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        if let saved = try? String(contentsOf: fileURL, encoding: .utf8) {
            text = saved
        } else {
            // One-time migration from the old @AppStorage version
            text = UserDefaults.standard.string(forKey: "note") ?? ""
            try? text.write(to: fileURL, atomically: true, encoding: .utf8)
        }
        startWatching()
    }

    // MARK: Watch the .txt for edits made outside the app (Finder, TextEdit, etc.)

    private func modDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: fileURL.path))?[.modificationDate] as? Date
    }

    private func startWatching() {
        lastModDate = modDate()
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            self?.checkExternalChange()
        }
        RunLoop.main.add(timer, forMode: .common)   // keeps running while a menu is open
        watchTimer = timer
    }

    private func checkExternalChange() {
        let current = modDate()
        guard current != lastModDate else { return }
        lastModDate = current

        guard let disk = try? String(contentsOf: fileURL, encoding: .utf8), disk != text else { return }
        saveWork?.cancel()              // drop any pending save of older text
        isLoadingFromDisk = true        // don't write it straight back to the file
        text = disk
        isLoadingFromDisk = false
        externalChange.send()
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    func saveNow() {
        try? text.write(to: fileURL, atomically: true, encoding: .utf8)
        lastModDate = modDate()   // so our own save isn't mistaken for an outside edit
    }
}

// MARK: - Editor (scroll bar only appears when content overflows)

struct NoteEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let tv = scroll.documentView as! NSTextView
        tv.delegate = context.coordinator
        tv.font = .systemFont(ofSize: 13)
        tv.drawsBackground = false
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        if tv.string != text { tv.string = text }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NoteEditor
        init(_ parent: NoteEditor) { self.parent = parent }
        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
        }
    }
}

// MARK: - UI

struct ContentView: View {
    @ObservedObject var store: NoteStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NoteEditor(text: $store.text)
                .frame(width: 300, height: 240)
                .background(Color.primary.opacity(0.05))
                .cornerRadius(6)

            HStack {
                Text("\(store.text.count) characters")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(store.canUndoClear ? "Undo" : "Clear") { store.clearOrUndo() }
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(12)
    }
}

// MARK: - App + status item

@main
struct NotieApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        Settings { EmptyView() }
    }
}

/// Draws the scrolling text itself at an exact pixel offset on every screen refresh.
/// One loop = the text plus a short separator; copies are drawn back to back,
/// so the window is always full of text and the loop wraps without a jump.
///
/// Long texts stay smooth: the text is laid out once, and each frame only the few
/// characters that are actually inside the window are drawn.
final class TickerView: NSView {
    private(set) var offset: CGFloat = 0     // how far the text has scrolled into the current loop
    private var ns: NSString = ""            // the loop text
    private var offsets: [CGFloat] = []      // x position of every UTF-16 index in the loop text (count + 1 entries)
    private var attrs: [NSAttributedString.Key: Any] = [:]
    private var lineHeight: CGFloat = 0
    private var speed: CGFloat = 35
    private var unit: CGFloat = 1            // width of one loop in points
    private var timer: Timer?                // fallback for macOS 13
    private var link: AnyObject?             // CADisplayLink on macOS 14+, locked to the screen refresh
    private var startTime: CFTimeInterval = 0
    private var startOffset: CGFloat = 0

    // Clicks fall through to the status bar button underneath
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(text: String, font: NSFont, speed: CGFloat, startOffset: CGFloat) {
        self.speed = speed
        ns = text as NSString
        attrs = [.font: font, .foregroundColor: NSColor.labelColor]
        lineHeight = ("Ag" as NSString).size(withAttributes: [.font: font]).height

        // Lay the text out once and remember where every character sits
        let n = ns.length
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        var offs = [CGFloat](repeating: -1, count: n + 1)
        let runs = CTLineGetGlyphRuns(line) as! [CTRun]
        for run in runs {
            let count = CTRunGetGlyphCount(run)
            if count == 0 { continue }
            var positions = [CGPoint](repeating: .zero, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
            CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &indices)
            for g in 0..<count where indices[g] >= 0 && indices[g] < n {
                offs[indices[g]] = positions[g].x
            }
        }
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        offs[n] = width
        var last: CGFloat = 0
        for i in 0...n {                       // fill gaps (ligatures, emoji) and keep it ascending
            if offs[i] < last { offs[i] = last }
            last = offs[i]
        }
        offsets = offs
        unit = max(1, ceil(width))

        offset = startOffset.truncatingRemainder(dividingBy: unit)
        // If it is already scrolling, carry on from the current spot with the new text
        if isRunning {
            startTime = CACurrentMediaTime()
            self.startOffset = offset
        }
        needsDisplay = true
    }

    var isRunning: Bool { link != nil || timer != nil }

    func start() {
        stop()
        startTime = CACurrentMediaTime()
        startOffset = offset

        // Redraw in step with the screen refresh, so every frame moves by the same amount
        if #available(macOS 14.0, *) {
            let dl = displayLink(target: self, selector: #selector(displayLinkFired))
            dl.add(to: .main, forMode: .common)
            link = dl
        } else {
            let t = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if #available(macOS 14.0, *) { (link as? CADisplayLink)?.invalidate() }
        link = nil
    }

    @available(macOS 14.0, *)
    @objc private func displayLinkFired(_ sender: CADisplayLink) { tick() }

    // Position comes from the clock, not from adding up frame times, so the
    // speed stays constant even if a frame arrives late.
    private func tick() {
        let elapsed = CGFloat(CACurrentMediaTime() - startTime)
        offset = (startOffset + speed * elapsed).truncatingRemainder(dividingBy: unit)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard ns.length > 0, offsets.count == ns.length + 1 else { return }

        // Snap to whole device pixels so the text moves evenly instead of shimmering
        let scale = window?.backingScaleFactor ?? 2
        let base = -(offset * scale).rounded() / scale   // offset 0 = the very start of the text
        let y = (bounds.height - lineHeight) / 2

        var k = 0
        while true {
            let copyX = base + CGFloat(k) * unit
            if copyX >= bounds.width { break }
            if copyX + unit > 0 { drawCopy(at: copyX, y: y) }
            k += 1
        }
    }

    // Draws only the characters of this copy that are inside (or just next to) the window
    private func drawCopy(at copyX: CGFloat, y: CGFloat) {
        let n = ns.length
        let margin: CGFloat = 60
        let lo = -copyX - margin
        let hi = -copyX + bounds.width + margin

        var a = max(0, firstIndex(greaterThan: lo) - 1)
        var b = min(n, firstIndex(atLeast: hi))

        // Whole 32-character blocks, so the drawn slice only changes now and then (and off screen)
        a = (a / 32) * 32
        b = min(n, ((b + 31) / 32) * 32)
        if a > 0 { a = ns.rangeOfComposedCharacterSequence(at: a).location }
        if b < n {
            let r = ns.rangeOfComposedCharacterSequence(at: b)
            if r.location < b { b = NSMaxRange(r) }
        }
        guard b > a else { return }

        let slice = ns.substring(with: NSRange(location: a, length: b - a))
        NSAttributedString(string: slice, attributes: attrs)
            .draw(at: NSPoint(x: copyX + offsets[a], y: y))
    }

    // First index whose x position is > value
    private func firstIndex(greaterThan value: CGFloat) -> Int {
        var lo = 0, hi = offsets.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if offsets[mid] > value { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    // First index whose x position is >= value
    private func firstIndex(atLeast value: CGFloat) -> Int {
        var lo = 0, hi = offsets.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if offsets[mid] >= value { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }
}

// MARK: - Global shortcuts (⌘⌥N open, ⌘⌥V paste clipboard into note)

final class HotKeys {
    static let shared = HotKeys()
    var onOpen: (() -> Void)?
    var onPaste: (() -> Void)?
    private var refs: [EventHotKeyRef?] = []
    private var handler: EventHandlerRef?

    func register() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            DispatchQueue.main.async {
                if id.id == 1 { HotKeys.shared.onOpen?() }
                if id.id == 2 { HotKeys.shared.onPaste?() }
            }
            return noErr
        }, 1, &spec, nil, &handler)

        let mods = UInt32(cmdKey | optionKey)
        add(id: 1, key: UInt32(kVK_ANSI_N), mods: mods)
        add(id: 2, key: UInt32(kVK_ANSI_V), mods: mods)
    }

    private func add(id: UInt32, key: UInt32, mods: UInt32) {
        var ref: EventHotKeyRef?
        RegisterEventHotKey(key, mods, EventHotKeyID(signature: OSType(0x4E4F5445), id: id),
                            GetApplicationEventTarget(), 0, &ref)
        refs.append(ref)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private let store = NoteStore.shared
    private var cancellables = Set<AnyCancellable>()
    private var typingTimer: Timer?
    private var animating = false
    private var tickerView: TickerView?
    private var tickerShownText: String?
    private var flashing = false

    private var display: StatusDisplay {
        get { StatusDisplay(rawValue: UserDefaults.standard.string(forKey: "statusDisplay") ?? "") ?? .title }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "statusDisplay") }
    }

    // ⌘⌥V target: false = bottom of the note (default), true = top
    private var pasteToTop: Bool {
        get { UserDefaults.standard.bool(forKey: "pasteToTop") }
        set { UserDefaults.standard.set(newValue, forKey: "pasteToTop") }
    }

    private var transparency: Double {
        get {
            let v = UserDefaults.standard.double(forKey: "transparency")
            return v == 0 ? 1.0 : v
        }
        set { UserDefaults.standard.set(newValue, forKey: "transparency") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu bar only: no Dock icon
        NSApplication.shared.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(
            rootView: ContentView(store: store)
        )

        store.$text
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateStatusItem() }
            .store(in: &cancellables)

        // Edits made in the .txt file from outside: type the new status text in
        store.externalChange
            .sink { [weak self] in self?.animateStatusTitle() }
            .store(in: &cancellables)

        updateStatusItem()

        HotKeys.shared.onOpen = { [weak self] in self?.togglePopover() }
        HotKeys.shared.onPaste = { [weak self] in self?.pasteClipboardIntoNote() }
        HotKeys.shared.register()
    }

    // ⌘⌥V: append the clipboard text to the note without opening the popover
    private func pasteClipboardIntoNote() {
        guard let clip = NSPasteboard.general.string(forType: .string), !clip.isEmpty else { return }
        if pasteToTop {
            store.text = store.text.isEmpty ? clip : clip + (clip.hasSuffix("\n") ? "" : "\n") + store.text
        } else {
            if !store.text.isEmpty && !store.text.hasSuffix("\n") { store.text += "\n" }
            store.text += clip
        }
        DispatchQueue.main.async { [weak self] in self?.flashSaved() }
    }

    private func flashSaved() {
        guard let button = statusItem.button else { return }
        flashing = true
        hideTicker()
        button.image = nil
        button.imagePosition = .noImage
        statusItem.length = NSStatusItem.variableLength
        button.title = "✓ Saved"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.flashing = false
            self?.updateStatusItem()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.saveNow()
    }

    // MARK: Status bar appearance

    private func customIcon() -> NSImage? {
        // Add your image to Assets.xcassets as an image set named "NotieIcon"
        guard let img = NSImage(named: kIconAssetName) else { return nil }
        let height: CGFloat = 18
        let ratio = img.size.height > 0 ? img.size.width / img.size.height : 1
        img.size = NSSize(width: height * ratio, height: height)
        // img.isTemplate = true   // uncomment for a one-colour icon that tints in light/dark mode
        return img
    }

    private func firstLine() -> String? {
        let line = store.text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        guard let line else { return nil }
        return line.count > 24 ? String(line.prefix(24)) + "…" : line
    }

    // MARK: Scrolling text (ticker) — shows everything in the file, teletext style

    private let tickerViewWidth: CGFloat = 200   // width of the scrolling window in the menu bar
    private let tickerSpeed: CGFloat = 35        // points per second
    private let tickerSeparator = "  •  "        // short marker between the end and the restart of the text

    private var tickerEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "tickerEnabled") }
        set { UserDefaults.standard.set(newValue, forKey: "tickerEnabled") }
    }

    // true: scroll only the first row of the note. false: scroll the whole text.
    private var tickerFirstLineOnly: Bool {
        get { UserDefaults.standard.bool(forKey: "tickerFirstLineOnly") }
        set { UserDefaults.standard.set(newValue, forKey: "tickerFirstLineOnly") }
    }

    private func flatText() -> String {
        let lines = store.text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if tickerFirstLineOnly { return lines.first ?? "" }
        return lines.joined(separator: "  •  ")
    }

    // Smooth scroll: TickerView draws the text at an exact pixel offset 60 times a second.
    private func showTicker() {
        guard let button = statusItem.button else { return }
        let flat = flatText()

        // Already scrolling this exact text: leave it running
        if tickerView != nil, flat == tickerShownText { return }

        guard !flat.isEmpty else { hideTicker(); button.title = kDefaultTitle; return }

        let font = button.font ?? NSFont.menuBarFont(ofSize: 0)
        let textWidth = ceil((flat as NSString).size(withAttributes: [.font: font]).width)

        // Fits in the window: show it normally, no scrolling needed
        if textWidth <= tickerViewWidth { hideTicker(); button.title = flat; return }

        button.title = ""

        if let view = tickerView {
            // Already scrolling: update the text in place. Nothing is removed or re-created
            // and the status item keeps its width, so there is no flicker while typing.
            view.configure(text: flat + tickerSeparator, font: font, speed: tickerSpeed, startOffset: view.offset)
            if !view.isRunning { view.start() }   // e.g. after the typing animation
        } else {
            statusItem.length = tickerViewWidth
            let view = TickerView(frame: NSRect(x: 0, y: 0, width: tickerViewWidth, height: button.bounds.height))
            view.autoresizingMask = [.height]
            view.configure(text: flat + tickerSeparator, font: font, speed: tickerSpeed, startOffset: 0)
            button.addSubview(view)
            view.start()
            tickerView = view
        }
        tickerShownText = flat
    }

    private func hideTicker() {
        tickerView?.stop()
        tickerView?.removeFromSuperview()
        tickerView = nil
        tickerShownText = nil
        statusItem.length = NSStatusItem.variableLength
    }

    private func stopTyping() {
        typingTimer?.invalidate()
        typingTimer = nil
        animating = false
    }

    // Types the first row out character by character, starting from the part
    // that is already the same as what is currently shown.
    // In scrolling mode the whole text is typed in the same way; once it is typed,
    // the scroll carries on from where the typing ended.
    private func animateStatusTitle() {
        guard let button = statusItem.button else { return }
        let ticker = tickerEnabled
        guard ticker || display == .firstLine else { return }

        let flat = flatText()
        guard let target = ticker ? (flat.isEmpty ? nil : flat) : firstLine() else { return }

        stopTyping()
        let currentText = ticker ? (tickerShownText ?? button.title) : button.title
        let current = Array(currentText)
        let targetChars = Array(target)

        var shown = 0
        while shown < min(current.count, targetChars.count), current[shown] == targetChars[shown] {
            shown += 1
        }
        if shown >= targetChars.count {   // nothing new to type (e.g. text got shorter)
            updateStatusItem()
            return
        }

        animating = true
        renderTyped(String(targetChars[0..<shown]))

        scheduleTyping(after: 0.25) { [weak self] in
            self?.typeNext(targetChars, shown: shown)
        }
    }

    // Shows the part typed so far. Normal mode: just the status item title.
    // Scrolling mode: the title while it fits; once it is wider than the window,
    // the window follows the newest character.
    private func renderTyped(_ prefix: String) {
        guard let button = statusItem.button else { return }
        guard tickerEnabled else { button.title = prefix; return }

        tickerShownText = nil   // so the final showTicker() rebuilds and continues from here
        let font = button.font ?? NSFont.menuBarFont(ofSize: 0)
        let width = ceil((prefix as NSString).size(withAttributes: [.font: font]).width)

        if width <= tickerViewWidth {
            tickerView?.stop()
            tickerView?.removeFromSuperview()
            tickerView = nil
            statusItem.length = NSStatusItem.variableLength
            button.title = prefix
            return
        }

        button.title = ""
        statusItem.length = tickerViewWidth
        if tickerView == nil {
            let view = TickerView(frame: NSRect(x: 0, y: 0, width: tickerViewWidth, height: button.bounds.height))
            view.autoresizingMask = [.height]
            button.addSubview(view)
            tickerView = view
        }
        tickerView?.stop()   // typing, not scrolling: no timer
        tickerView?.configure(text: prefix, font: font, speed: tickerSpeed, startOffset: width - tickerViewWidth)
    }

    private func scheduleTyping(after delay: TimeInterval, _ block: @escaping () -> Void) {
        let timer = Timer(timeInterval: delay, repeats: false) { _ in block() }
        RunLoop.main.add(timer, forMode: .common)
        typingTimer = timer
    }

    private func typeNext(_ chars: [Character], shown: Int) {
        guard animating else { return }
        let n = min(shown + 1, chars.count)
        renderTyped(String(chars[0..<n]))

        if n >= chars.count {
            stopTyping()
            updateStatusItem()   // settle on the final, current text
            return
        }
        scheduleTyping(after: humanDelay(after: chars[n - 1])) { [weak self] in
            self?.typeNext(chars, shown: n)
        }
    }

    // Same pace for every character. Change this one number to speed up or slow down.
    private let typingInterval: TimeInterval = 0.09   // seconds per character

    private func humanDelay(after ch: Character) -> TimeInterval {
        typingInterval
    }

    private func updateStatusItem() {
        guard !animating, !flashing, let button = statusItem.button else { return }
        button.image = nil
        button.imagePosition = .noImage

        if tickerEnabled {
            showTicker()
            return
        }

        hideTicker()
        button.title = kDefaultTitle

        switch display {
        case .title:
            break
        case .firstLine:
            if let line = firstLine() { button.title = line }
        case .icon:
            if let img = customIcon() {
                button.title = ""
                button.image = img
                button.imagePosition = .imageOnly
            }
        }
    }

    // MARK: Click handling

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            if popover.isShown { popover.performClose(nil) }
            showContextMenu()
        } else {
            togglePopover()
        }
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else if let button = statusItem.button {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func popoverDidShow(_ notification: Notification) {
        applyTransparency()
    }

    private func applyTransparency() {
        popover.contentViewController?.view.window?.alphaValue = CGFloat(transparency)
    }

    // MARK: Right-click menu

    private func showContextMenu() {
        let menu = NSMenu()

        menu.addItem(item("About Notie", #selector(openAbout)))
        menu.addItem(.separator())

        // Status bar display
        let displayItem = NSMenuItem(title: "Status Bar Shows", action: nil, keyEquivalent: "")
        let displayMenu = NSMenu()
        let options: [(String, StatusDisplay)] = [
            (kDefaultTitle, .title),
            ("First Row of Note", .firstLine),
            ("Icon", .icon)
        ]
        for (title, mode) in options {
            let i = item(title, #selector(setDisplay(_:)))
            i.representedObject = mode.rawValue
            i.state = (display == mode) ? .on : .off
            displayMenu.addItem(i)
        }
        displayItem.submenu = displayMenu
        menu.addItem(displayItem)

        // Visibility (submenu opens on hover)
        let transItem = NSMenuItem(title: "Visibility", action: nil, keyEquivalent: "")
        let transMenu = NSMenu()
        for value in kTransparencyOptions {
            let i = item("\(Int(value * 100))%", #selector(setTransparency(_:)))
            i.representedObject = value
            i.state = abs(transparency - value) < 0.001 ? .on : .off
            transMenu.addItem(i)
        }
        transItem.submenu = transMenu
        menu.addItem(transItem)

        // Scrolling text (submenu opens on hover)
        let tickerItem = NSMenuItem(title: "Scrolling Text", action: nil, keyEquivalent: "")
        let tickerMenu = NSMenu()
        for (title, on) in [("On", true), ("Off", false)] {
            let i = item(title, #selector(setTicker(_:)))
            i.representedObject = on
            i.state = (tickerEnabled == on) ? .on : .off
            tickerMenu.addItem(i)
        }
        tickerItem.submenu = tickerMenu
        menu.addItem(tickerItem)

        // What the scrolling text shows (submenu opens on hover)
        let scopeItem = NSMenuItem(title: "Scroll", action: nil, keyEquivalent: "")
        let scopeMenu = NSMenu()
        for (title, firstOnly) in [("First Line Only", true), ("Whole Text", false)] {
            let i = item(title, #selector(setTickerScope(_:)))
            i.representedObject = firstOnly
            i.state = (tickerFirstLineOnly == firstOnly) ? .on : .off
            scopeMenu.addItem(i)
        }
        scopeItem.submenu = scopeMenu
        menu.addItem(scopeItem)

        // Where ⌘⌥V puts the clipboard text (submenu opens on hover)
        let pasteItem = NSMenuItem(title: "⌘⌥V Pastes To", action: nil, keyEquivalent: "")
        let pasteMenu = NSMenu()
        for (title, top) in [("Bottom", false), ("Top", true)] {
            let i = item(title, #selector(setPasteTarget(_:)))
            i.representedObject = top
            i.state = (pasteToTop == top) ? .on : .off
            pasteMenu.addItem(i)
        }
        pasteItem.submenu = pasteMenu
        menu.addItem(pasteItem)

        menu.addItem(.separator())
        let loginItem = item("Launch at Login", #selector(toggleLaunchAtLogin))
        loginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(loginItem)
        menu.addItem(item("Show Note in Finder", #selector(showInFinder)))
        menu.addItem(item(store.canUndoClear ? "Undo Clear" : "Clear", #selector(clearNote)))
        menu.addItem(item("Quit", #selector(quit), key: "q"))

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil   // so left click keeps opening the popover
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        return i
    }

    @objc private func openAbout() { NSWorkspace.shared.open(kAboutURL) }

    @objc private func setDisplay(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = StatusDisplay(rawValue: raw) else { return }
        stopTyping()
        display = mode
        updateStatusItem()
    }

    @objc private func setTransparency(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Double else { return }
        transparency = value
        applyTransparency()
    }

    @objc private func setTicker(_ sender: NSMenuItem) {
        guard let on = sender.representedObject as? Bool else { return }
        tickerEnabled = on
        stopTyping()
        updateStatusItem()
    }

    @objc private func setTickerScope(_ sender: NSMenuItem) {
        guard let firstOnly = sender.representedObject as? Bool else { return }
        tickerFirstLineOnly = firstOnly
        stopTyping()
        hideTicker()            // start the new text from its beginning
        updateStatusItem()
    }

    @objc private func setPasteTarget(_ sender: NSMenuItem) {
        guard let top = sender.representedObject as? Bool else { return }
        pasteToTop = top
    }

    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
                if service.status == .requiresApproval {
                    SMAppService.openSystemSettingsLoginItems()
                }
            }
        } catch {
            NSSound.beep()
        }
    }

    @objc private func showInFinder() {
        store.saveNow()
        NSWorkspace.shared.activateFileViewerSelecting([store.fileURL])
    }

    @objc private func clearNote() { store.clearOrUndo() }

    @objc private func quit() { NSApplication.shared.terminate(nil) }
}
