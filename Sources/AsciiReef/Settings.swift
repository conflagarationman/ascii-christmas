import AppKit
import ScreenSaver
import os

private let settingsLog = Logger(subsystem: "com.conflagarationman.AsciiChristmas", category: "options")

/// What the user can change in "Options…".
///
/// Kept in a small property list of our own, not in ScreenSaverDefaults. The
/// saver runs inside the sandboxed legacyScreenSaver, and on macOS 26 the
/// preferences it gets there come up empty whatever was written to them, so
/// "Play ambient music" was never seen as off. A file in Application Support
/// is something both the options sheet and the saver itself can read back.
enum Settings {
    static let module = "com.conflagarationman.AsciiChristmas"

    private struct Values: Equatable {
        var music = true
        var volume: Float = 0.6
        var hud = false
        /// The lowest level the fish swims at, as a share of the highest:
        /// 0 lets it go all the way down, 1 keeps it at the top.
        var lowest: Float = 0

        /// Whatever `source` has a value for replaces what is here.
        mutating func take(_ source: (String) -> Any?) {
            if let v = source("music") as? Bool { music = v }
            if let v = source("volume") as? NSNumber { volume = v.floatValue }
            if let v = source("hud") as? Bool { hud = v }
            if let v = source("lowest") as? NSNumber { lowest = v.floatValue }
        }
    }

    /// `~/Library/Application Support/com.conflagarationman.AsciiChristmas/settings.plist`.
    /// Inside the sandbox "~" is the host's container,
    /// `~/Library/Containers/com.apple.ScreenSaver.Engine.legacyScreenSaver/Data`,
    /// the one place the saver is allowed to write to.
    static let file: URL = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent(module).appendingPathComponent("settings.plist")
    }()

    /// Tells one version of the file from the next without opening it. An
    /// atomic write puts a new file in place of the old one, hence the inode.
    private struct Stamp: Equatable {
        var inode: UInt64
        var seconds: Int
        var nanoseconds: Int
        var size: Int64
    }

    private static func stamp() -> Stamp? {
        var s = stat()
        guard stat(file.path, &s) == 0 else { return nil }
        return Stamp(inode: UInt64(s.st_ino), seconds: s.st_mtimespec.tv_sec,
                     nanoseconds: s.st_mtimespec.tv_nsec, size: Int64(s.st_size))
    }

    /// What was read last, and the state of the file at that moment.
    private static var cached: (stamp: Stamp?, values: Values)?

    /// What 1.0.2 and earlier saved, for as long as there is no file yet.
    /// Where the system preferences do work, an upgrade should not turn the
    /// music back on.
    private static let legacy: Values = {
        var values = Values()
        if let old = ScreenSaverDefaults(forModuleWithName: module) {
            values.take { old.object(forKey: $0) }
        }
        return values
    }()

    /// The options sheet and the saver can be different processes, and the
    /// host process is kept between runs, so the file is looked at every
    /// time. That is one `stat`: the view asks on every frame while it is
    /// deciding about the music, and the file is read again only after it
    /// has changed.
    private static func current() -> Values {
        let now = stamp()
        if let c = cached, c.stamp == now { return c.values }
        var values = Values()
        if now == nil {
            values = legacy
        } else if let data = try? Data(contentsOf: file),
                  let saved = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] {
            values.take { saved[$0] }
        }
        cached = (now, values)
        return values
    }

    private static func save(_ values: Values) {
        // the sliders report every step of a drag, and the sheet sets
        // everything at once
        guard values != current() else { return }
        let saved: [String: Any] = [
            "music": values.music, "volume": values.volume, "hud": values.hud, "lowest": values.lowest,
        ]
        if let data = try? PropertyListSerialization.data(fromPropertyList: saved, format: .xml, options: 0) {
            try? FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        // If the write failed, the choice still holds while this process lives.
        cached = (stamp(), values)
    }

    static var music: Bool {
        get { current().music }
        set { var v = current(); v.music = newValue; save(v) }
    }

    static var volume: Float {
        get { min(max(current().volume, 0), 1) }
        set { var v = current(); v.volume = newValue; save(v) }
    }

    static var hud: Bool {
        get { current().hud }
        set { var v = current(); v.hud = newValue; save(v) }
    }

    static var lowest: Float {
        get { min(max(current().lowest, 0), 1) }
        set { var v = current(); v.lowest = newValue; save(v) }
    }
}

/// The options sheet: built by hand, there is no nib in the bundle.
final class SettingsSheet: NSObject {
    let window: NSWindow
    private let content = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 234))
    private var panel: NSPanel?
    private var watch: Timer?
    private let musicBox = NSButton(checkboxWithTitle: "Play ambient music", target: nil, action: nil)
    private let hudBox = NSButton(checkboxWithTitle: "Show the status line", target: nil, action: nil)
    private let slider = NSSlider(value: 0.6, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let lowestSlider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    var onChange: (() -> Void)?

    override init() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 234),
            styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        window.title = "ASCII Christmas"
        window.isReleasedWhenClosed = false

        let title = NSTextField(labelWithString: "ASCII Christmas")
        title.font = .boldSystemFont(ofSize: 14)
        let volumeLabel = NSTextField(labelWithString: "Volume")
        let lowestLabel = NSTextField(labelWithString: "Fish's lowest level")
        let done = NSButton(title: "Done", target: self, action: #selector(close))
        done.keyEquivalent = "\r"
        done.bezelStyle = .rounded

        musicBox.target = self
        musicBox.action = #selector(changed)
        hudBox.target = self
        hudBox.action = #selector(changed)
        slider.target = self
        slider.action = #selector(changed)
        slider.isContinuous = true
        lowestSlider.target = self
        lowestSlider.action = #selector(changed)
        lowestSlider.isContinuous = true
        lowestSlider.numberOfTickMarks = 3
        lowestSlider.tickMarkPosition = .below
        lowestSlider.toolTip = "How far down the fish swims, as a share of its highest level: "
            + "0.0 lets it go all the way down, 1.0 keeps it at the top."

        let volumeRow = NSStackView(views: [volumeLabel, slider])
        volumeRow.orientation = .horizontal
        volumeRow.spacing = 10
        let lowestRow = NSStackView(views: [lowestLabel, lowestSlider])
        lowestRow.orientation = .horizontal
        lowestRow.spacing = 10
        // what the three tick marks stand for, under the slider
        let marks = NSStackView(views: ["0.0", "0.5", "1.0"].map { text -> NSTextField in
            let mark = NSTextField(labelWithString: text)
            mark.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            mark.textColor = .secondaryLabelColor
            return mark
        })
        marks.orientation = .horizontal
        marks.distribution = .equalSpacing
        let marksIndent = NSView()
        let marksRow = NSStackView(views: [marksIndent, marks])
        marksRow.orientation = .horizontal
        marksRow.spacing = 10
        // room to spare goes to the row with the button, as before
        marksRow.setHuggingPriority(.defaultHigh, for: .vertical)
        let doneRow = NSStackView(views: [NSView(), done])
        doneRow.orientation = .horizontal

        let stack = NSStackView(views: [title, musicBox, volumeRow, hudBox, lowestRow, marksRow, doneRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.setCustomSpacing(2, after: lowestRow)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 18, right: 22)
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            volumeRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -44),
            lowestRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -44),
            marksRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -44),
            doneRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -44),
            // the two sliders start at the same place, the marks under theirs
            volumeLabel.widthAnchor.constraint(equalTo: lowestLabel.widthAnchor),
            marksIndent.widthAnchor.constraint(equalTo: lowestLabel.widthAnchor),
        ])
        window.contentView = content
        load()
    }

    func load() {
        musicBox.state = Settings.music ? .on : .off
        hudBox.state = Settings.hud ? .on : .off
        slider.floatValue = Settings.volume
        slider.isEnabled = Settings.music
        lowestSlider.floatValue = Settings.lowest
    }

    @objc private func changed() {
        Settings.music = musicBox.state == .on
        Settings.hud = hudBox.state == .on
        Settings.volume = slider.floatValue
        Settings.lowest = lowestSlider.floatValue
        slider.isEnabled = Settings.music
        onChange?()
    }

    /// The window to hand to the host, which will begin it as a sheet.
    func prepare() -> NSWindow {
        closePanel()
        window.contentView = content
        load()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.detachIfNotShown() }
        return window
    }

    /// macOS 26: once the Screen Saver sheet of System Settings has been
    /// opened a second time, a sheet the host begins never reaches the
    /// screen, and it blocks "Options…" for as long as it is not ended.
    private func detachIfNotShown() {
        guard let parent = window.sheetParent, !window.occlusionState.contains(.visible) else { return }
        settingsLog.notice("the options sheet was not shown: opening a panel instead")
        parent.endSheet(window)
        window.orderOut(nil)

        let p = NSPanel(contentRect: content.frame, styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.title = window.title
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.isReleasedWhenClosed = false
        p.isFloatingPanel = true
        p.level = .modalPanel
        p.hidesOnDeactivate = false
        p.contentView = content
        p.setFrameOrigin(SettingsSheet.origin(for: p.frame.size))
        // the main window of System Settings and its Screen Saver sheet
        let under = SettingsSheet.settingsWindows().map(\.id)
        p.orderFrontRegardless()
        panel = p
        // nothing tells the host that the sheet under the panel has been closed
        watch = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            let now = Set(SettingsSheet.settingsWindows().map(\.id))
            if !under.allSatisfy(now.contains) { self?.closePanel() }
        }
    }

    /// The windows of System Settings on screen, front to back, in Cocoa coordinates.
    private static func settingsWindows() -> [(id: Int, frame: NSRect)] {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let pids = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences")
            .map { Int($0.processIdentifier) }
        return all.compactMap { w in
            guard let pid = w[kCGWindowOwnerPID as String] as? Int, pids.contains(pid),
                  (w[kCGWindowLayer as String] as? Int) == 0,
                  let id = w[kCGWindowNumber as String] as? Int,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return (id, NSRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height))
        }
    }

    /// Centred on the Screen Saver sheet of System Settings, or on the screen with the pointer.
    private static func origin(for size: NSSize) -> NSPoint {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let area = settingsWindows().first?.frame ?? screen?.visibleFrame ?? .zero
        return NSPoint(x: area.midX - size.width / 2, y: area.midY - size.height / 2)
    }

    func closePanel() {
        watch?.invalidate()
        watch = nil
        panel?.close()
        panel = nil
    }

    @objc private func close() {
        if panel != nil {
            closePanel()
        } else if let parent = window.sheetParent {
            parent.endSheet(window)
        } else {
            window.close()
        }
    }
}
