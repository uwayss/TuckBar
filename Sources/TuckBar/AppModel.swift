import AppKit
import CoreGraphics
import Foundation
import SwiftUI

/// Central coordinator for TuckBar. Tucks the menu bar on displays you tag by covering
/// it with a per-display overlay (opaque = hidden, semi-transparent = dimmed), while
/// leaving other monitors’ menu bars untouched, regardless of display count.
@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    static let snoozeChoices = [5, 10, 15, 30, 60]

    @Published private(set) var displays: [DisplayInfo] = []
    @Published private(set) var displayNames: [String: String] = [:]

    /// True while protection is actively engaged (covering or auto-hiding).
    @Published private(set) var isProtecting = false

    @Published private(set) var isSnoozing = false
    @Published private(set) var snoozeRemaining: TimeInterval = 0

    /// True when wallpaper mode is active but Screen Recording permission is missing.
    @Published private(set) var needsScreenRecording = false


    // Persisted configuration.
    @Published var isEnabled: Bool {
        didSet { guard ready else { return }; defaults.set(isEnabled, forKey: Keys.enabled); evaluate() }
    }
    @Published var protectedDisplayIDs: Set<String> {
        didSet { guard ready else { return }; defaults.set(Array(protectedDisplayIDs), forKey: Keys.protectedIDs); evaluate() }
    }
    /// Overlay opacity for protected displays: 1 = hidden (black), <1 = dimmed, 0 = off.
    @Published var coverOpacity: Double {
        didSet {
            guard ready else { return }
            defaults.set(coverOpacity, forKey: Keys.coverOpacity)
            if isProtecting { refreshCovers() }
        }
    }
    /// Cover style: true = seamless desktop-wallpaper slice, false = solid black.
    @Published var coverUsesWallpaper: Bool {
        didSet {
            guard ready else { return }
            defaults.set(coverUsesWallpaper, forKey: Keys.coverWallpaper)
            if isProtecting { refreshCovers() }
        }
    }
    @Published var snoozeDurationMinutes: Int {
        didSet { guard ready else { return }; defaults.set(snoozeDurationMinutes, forKey: Keys.snoozeDuration) }
    }
    @Published var launchAtLogin: Bool {
        didSet {
            guard ready else { return }
            if LoginItemManager.setEnabled(launchAtLogin) == false {
                ready = false
                launchAtLogin = LoginItemManager.isEnabled
                ready = true
            }
        }
    }

    // Engine state.
    private let cover = MenuBarCover()
    private var snoozeUntil: Date?
    private var snoozeTimer: Timer?
    private var revealTimer: Timer?        // lets a lingering reveal expire while the pointer is still
    private var mouseMonitors: [Any] = []  // drive the hover-reveal from mouse moves
    private var requestedScreenRecording = false
    private var usageTimer: Timer?         // counts tucked time for the rating prompt

    private let defaults = UserDefaults.standard
    private var ready = false

    private enum Keys {
        static let enabled = "autoProtectEnabled"
        static let protectedIDs = "protectedDisplayIDs"
        static let coverOpacity = "coverOpacity"
        static let coverWallpaper = "coverUsesWallpaper"
        static let snoozeDuration = "snoozeDurationMinutes"
        static let displayNames = "displayNames"
        static let firstUse = "firstUseDate"
        static let protectedSeconds = "protectedSeconds"
        static let reviewAskedVersion = "reviewAskedVersion"
    }

    private init() {
        Self.migrateFromMenuBarHideIfNeeded(into: defaults)

        isEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        protectedDisplayIDs = Set(defaults.array(forKey: Keys.protectedIDs) as? [String] ?? [])
        coverOpacity = defaults.object(forKey: Keys.coverOpacity) as? Double ?? 1.0
        coverUsesWallpaper = defaults.object(forKey: Keys.coverWallpaper) as? Bool ?? true
        snoozeDurationMinutes = defaults.object(forKey: Keys.snoozeDuration) as? Int ?? 10
        displayNames = defaults.dictionary(forKey: Keys.displayNames) as? [String: String] ?? [:]
        launchAtLogin = LoginItemManager.isEnabled

        refreshDisplays()
        startUsageClock()

        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main
        ) { _ in Task { @MainActor in AppModel.shared.handleScreenChange() } }

        // Per-Space wallpapers differ — refresh the cover image when the Space changes.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil, queue: .main
        ) { _ in Task { @MainActor in AppModel.shared.handleSpaceChange() } }

        // Light/Dark switches can swap the wallpaper variant — refresh then too.
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil, queue: .main
        ) { _ in Task { @MainActor in AppModel.shared.handleSpaceChange() } }

        // Re-check Screen Recording when the user returns to the app after granting it.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { _ in Task { @MainActor in AppModel.shared.recheckPermission() } }

        // NB: these observers live for the whole process (AppModel is a true singleton)
        // and capture `AppModel.shared`, not `self`, so there's no retain cycle and no
        // dangling-observer crash. A future de-singleton would need a `deinit` that
        // removes them.

        ready = true
        Task { @MainActor in
            AppModel.shared.evaluate()
        }
    }

    private static func migrateFromMenuBarHideIfNeeded(into defaults: UserDefaults) {
        let migratedFlag = "migratedFromMenuBarHide"
        guard !defaults.bool(forKey: migratedFlag) else { return }
        guard let old = UserDefaults(suiteName: "com.lelanddutcher.MenuBarHide") else {
            defaults.set(true, forKey: migratedFlag)
            return
        }
        for key in [Keys.enabled, Keys.protectedIDs, Keys.snoozeDuration, Keys.displayNames]
        where defaults.object(forKey: key) == nil {
            if let value = old.object(forKey: key) { defaults.set(value, forKey: key) }
        }
        defaults.set(true, forKey: migratedFlag)
    }

    // MARK: - Display tracking

    private func handleScreenChange() {
        refreshDisplays()
        cover.invalidateWallpaper()   // geometry changed → re-render the slice
        evaluate()
    }

    private func handleSpaceChange() {
        cover.invalidateWallpaper()
        cover.invalidatePresence()
        evaluate()
    }

    private func refreshDisplays() {
        let mainID = CGMainDisplayID()
        var list: [DisplayInfo] = []
        for screen in NSScreen.screens {
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            else { continue }
            let displayID = number.uint32Value as CGDirectDisplayID
            let uuid = Self.uuid(for: displayID) ?? "screen-\(displayID)"
            let scale = screen.backingScaleFactor
            list.append(DisplayInfo(
                id: uuid, displayID: displayID, name: screen.localizedName,
                isMain: displayID == mainID,
                widthPx: Int(screen.frame.width * scale), heightPx: Int(screen.frame.height * scale)
            ))
        }
        var names = displayNames
        for display in list { names[display.id] = display.name }
        if names != displayNames {
            displayNames = names
            defaults.set(names, forKey: Keys.displayNames)
        }
        displays = list
    }

    private static func uuid(for id: CGDirectDisplayID) -> String? {
        guard let unmanaged = CGDisplayCreateUUIDFromDisplayID(id) else { return nil }
        return CFUUIDCreateString(nil, unmanaged.takeRetainedValue()) as String?
    }

    // MARK: - Engine

    var protectedDisplaysPresent: [DisplayInfo] {
        displays.filter { protectedDisplayIDs.contains($0.id) }
    }
    var hasTaggedDisplay: Bool { !protectedDisplayIDs.isEmpty }
    var taggedDisplayNames: [String] {
        protectedDisplayIDs.map { displayNames[$0] ?? "a tagged display" }.sorted()
    }

    private func evaluate() {
        guard ready else { return }
        isProtecting = isEnabled && !isSnoozing && !protectedDisplaysPresent.isEmpty
        if isProtecting {
            refreshCovers()
        } else {
            stopRevealTracking()
            cover.removeAll()
            needsScreenRecording = false
        }
    }

    private func refreshCovers() {
        guard isProtecting else { return }
        cover.update(displayIDs: Set(protectedDisplaysPresent.map(\.displayID)), opacity: coverOpacity, usesWallpaper: coverUsesWallpaper)
        updateRevealTracking()
        updatePermissionState()
    }

    /// Track whether wallpaper capture needs Screen Recording permission, requesting it once.
    private func updatePermissionState() {
        let usingCapture = isProtecting && coverUsesWallpaper
        if usingCapture && !ScreenCapture.hasPermission() {
            needsScreenRecording = true
            if !requestedScreenRecording {
                requestedScreenRecording = true
                ScreenCapture.requestPermission()
            }
        } else {
            needsScreenRecording = false
        }
    }

    /// Re-check Screen Recording (e.g. the user just granted it in System Settings and
    /// came back) and re-render the cover in place — no relaunch needed.
    func recheckPermission() {
        guard ready else { return }
        let wasMissing = needsScreenRecording
        updatePermissionState()
        if wasMissing && !needsScreenRecording && isProtecting {
            cover.invalidateWallpaper()
            refreshCovers()
        }
    }

    func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Hover-reveal timer (drives MenuBarCover.tick)

    /// Run the reveal poll only when there's actually a visible cover to reveal.
    private func updateRevealTracking() {
        if coverOpacity > 0.001 { startRevealTracking() } else { stopRevealTracking() }
    }

    /// The reveal reacts to mouse-move events, so the bar comes back on the same frame the
    /// pointer reaches the top edge instead of up to one poll later. A global monitor for
    /// mouse moves needs no Accessibility permission. The timer only lets the linger expire
    /// and catches full-screen changes while the pointer is still, so it can run slowly.
    private func startRevealTracking() {
        guard revealTimer == nil else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { _ in
            Task { @MainActor in AppModel.shared.cover.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        revealTimer = timer

        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: events, handler: { _ in
            MainActor.assumeIsolated { AppModel.shared.cover.tick() }
        }) { mouseMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: events, handler: { event in
            MainActor.assumeIsolated { AppModel.shared.cover.tick() }
            return event
        }) { mouseMonitors.append(local) }
    }

    private func stopRevealTracking() {
        revealTimer?.invalidate()
        revealTimer = nil
        mouseMonitors.forEach(NSEvent.removeMonitor)
        mouseMonitors.removeAll()
    }

    // MARK: - Rating prompt

    /// Counts the time TuckBar spends actually tucking, in one-minute steps. Persisted so it
    /// survives relaunches; a quit loses at most the minute in progress.
    private func startUsageClock() {
        if defaults.object(forKey: Keys.firstUse) == nil { defaults.set(Date(), forKey: Keys.firstUse) }
        let timer = Timer(timeInterval: 60, repeats: true) { _ in
            Task { @MainActor in
                let model = AppModel.shared
                guard model.isProtecting else { return }
                model.defaults.set(model.defaults.double(forKey: Keys.protectedSeconds) + 60,
                                   forKey: Keys.protectedSeconds)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        usageTimer = timer
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// True once TuckBar has earned a rating ask for this version (see `ReviewPolicy`).
    var reviewDue: Bool {
        ReviewPolicy.shouldAsk(
            protectedSeconds: defaults.double(forKey: Keys.protectedSeconds),
            firstUse: defaults.object(forKey: Keys.firstUse) as? Date ?? Date(),
            now: Date(),
            lastAskedVersion: defaults.string(forKey: Keys.reviewAskedVersion),
            currentVersion: appVersion)
    }

    /// Record the ask before making it, so a prompt StoreKit chooses not to show still
    /// counts and we never nag twice in one version.
    func markReviewAsked() { defaults.set(appVersion, forKey: Keys.reviewAskedVersion) }

    // MARK: - Snooze ("Untuck")

    func snooze(minutes: Int) {
        snoozeDurationMinutes = minutes
        snoozeUntil = Date().addingTimeInterval(TimeInterval(minutes * 60))
        snoozeRemaining = TimeInterval(minutes * 60)
        isSnoozing = true
        startSnoozeTimer()
        evaluate()   // reveal everything
    }

    func startSnooze() { snooze(minutes: snoozeDurationMinutes) }

    func endSnooze() {
        snoozeTimer?.invalidate()
        snoozeTimer = nil
        snoozeUntil = nil
        snoozeRemaining = 0
        isSnoozing = false
        evaluate()   // re-protect
    }

    private func startSnoozeTimer() {
        snoozeTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { _ in
            Task { @MainActor in AppModel.shared.tickSnooze() }
        }
        RunLoop.main.add(timer, forMode: .common)
        snoozeTimer = timer
    }

    private func tickSnooze() {
        guard let until = snoozeUntil else { return }
        let remaining = until.timeIntervalSinceNow
        if remaining <= 0 { endSnooze() } else { snoozeRemaining = remaining }
    }

    var snoozeRemainingText: String {
        let total = max(0, Int(snoozeRemaining.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: - UI helpers

    var statusGlyph: NSImage {
        MenuBarGlyph.current(snoozing: isSnoozing, enabled: isEnabled)
    }

    func refreshAll() { refreshDisplays() }
    func isProtected(_ id: String) -> Bool { protectedDisplayIDs.contains(id) }
    func toggleProtected(_ id: String) {
        if protectedDisplayIDs.contains(id) { protectedDisplayIDs.remove(id) }
        else { protectedDisplayIDs.insert(id) }
    }

    // MARK: - Lifecycle

    func restoreForQuit() {
        stopRevealTracking()
        cover.removeAll()
    }

    func quit() {
        restoreForQuit()
        NSApp.terminate(nil)
    }
}
