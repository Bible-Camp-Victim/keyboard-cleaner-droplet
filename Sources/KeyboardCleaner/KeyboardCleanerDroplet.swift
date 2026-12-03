//
//  KeyboardCleanerDroplet.swift
//  KeyboardCleaner
//
//  Locks the keyboard, and the trackpad and mouse, while you wipe them.
//  Holding a mouse or trackpad button unlocks.
//

import AppKit
import Combine
import DroppyKit
import SwiftUI

/// The class Droppy's loader instantiates, named in the bundle's
/// `NSPrincipalClass`. Keep it empty: it runs before the host is ready.
@objc(KeyboardCleanerPrincipal)
public final class KeyboardCleanerPrincipal: NSObject, DropletPrincipal {
    public override init() { super.init() }

    @MainActor public func makeDroplet() -> AnyObject { KeyboardCleanerDroplet() }
}

/// Where the lock is.
enum KeyboardCleanerPhase: Equatable {
    case idle
    case locked
    /// Just let go; shown for a few seconds.
    case unlocked
}

/// Keyboard Cleaner.
@MainActor
public final class KeyboardCleanerDroplet: NSObject, ObservableObject, Droplet {
    /// Must equal `DroppyDropletID` in the bundle's Info.plist and `id` in
    /// droplet.json. The loader refuses the bundle if the three disagree.
    public nonisolated static let id: DropletID = "keyboard-cleaner"

    private(set) var host: DropletHost?

    @Published private(set) var phase: KeyboardCleanerPhase = .idle
    /// When the lock went on.
    @Published private(set) var lockedAt: Date?
    /// When a button went down, while one is held.
    @Published private(set) var holdStartedAt: Date?
    /// The lock could not be placed: Accessibility is off for Droppy.
    @Published private(set) var needsPermission = false
    /// What the last lock held back and for how long, for the goodbye.
    @Published private(set) var lastBlockedKeys = 0
    @Published private(set) var lastDuration: TimeInterval = 0
    /// The options the running lock was started with.
    @Published private(set) var activeOptions = InputLock.Options()

    /// A fixed moment to draw, for pictures of the widget. `nil` in Droppy.
    @Published var renderDate: Date?
    /// How far a hold has come, for pictures of the widget.
    @Published var renderHold: Double?
    /// The pointer is on the icon, for pictures of the widget.
    @Published var renderHover = false

    private var inputLock: InputLock?
    private var awakeActivity: NSObjectProtocol?
    private var goodbyeTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var cancellables: Set<AnyCancellable> = []
    private let activitySubject = CurrentValueSubject<LiveActivityState?, Never>(nil)

    // MARK: Lifecycle

    public func activate(host: DropletHost) throws {
        self.host = host
        host.preferences.didChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
                self?.publishActivity()
            }
            .store(in: &cancellables)
        // A Mac that sleeps or locks its screen takes its keyboard back.
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.willSleepNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.unlock() }
            })
        }
        host.log.info("Keyboard Cleaner activated")
    }

    public func deactivate() {
        // Everything activate() started is torn down here, the lock first.
        inputLock?.stop()
        inputLock = nil
        endSession()
        goodbyeTask?.cancel()
        goodbyeTask = nil
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers.removeAll()
        cancellables.removeAll()
        phase = .idle
        activitySubject.send(nil)
        host = nil
    }

    // MARK: Preferences

    var blocksPointer: Bool { preference("blocksPointer", true) }
    var holdSeconds: Double { min(10, max(1, preference("holdSeconds", 3.0))) }
    /// Seconds until the lock lets go by itself; 0 never does.
    var autoUnlockSeconds: Double { max(0, preference("autoUnlockSeconds", 0.0)) }
    var showsLiveActivity: Bool { preference("showsLiveActivity", true) }
    var holdsShelfOpen: Bool { preference("holdsShelfOpen", true) }
    var keepsDisplayAwake: Bool { preference("keepsDisplayAwake", true) }
    var playsFeedback: Bool { preference("playsFeedback", true) }

    private func preference<Value: Codable>(_ key: String, _ defaultValue: Value) -> Value {
        host?.preferences.value(forKey: key, default: defaultValue) ?? defaultValue
    }

    func set<Value: Codable>(_ value: Value, for key: String) {
        host?.preferences.setValue(value, forKey: key)
        objectWillChange.send()
    }

    func binding(_ key: String, default defaultValue: Bool) -> Binding<Bool> {
        Binding(
            get: { [weak self] in self?.preference(key, defaultValue) ?? defaultValue },
            set: { [weak self] in self?.set($0, for: key) }
        )
    }

    func feedback(_ cue: DropletFeedbackCue) {
        guard playsFeedback else { return }
        host?.feedback.play(cue)
    }

    // MARK: The lock

    var isAccessibilityGranted: Bool {
        host?.permissions.status(for: .accessibility) == .granted
    }

    /// The big icon was pressed.
    func heroPressed() {
        switch phase {
        case .idle, .unlocked:
            if needsPermission || !isAccessibilityGranted {
                needsPermission = !isAccessibilityGranted
                if needsPermission {
                    _ = host?.workspace.openSettings()
                    return
                }
            }
            lock()
        case .locked:
            // Only reachable when the pointer is left free.
            unlock()
        }
    }

    func lock() {
        guard phase != .locked, host != nil else { return }
        guard isAccessibilityGranted else {
            needsPermission = true
            return
        }
        needsPermission = false
        goodbyeTask?.cancel()
        let auto = autoUnlockSeconds
        let options = InputLock.Options(
            blocksPointer: blocksPointer,
            holdSeconds: holdSeconds,
            autoUnlockAfter: auto > 0 ? auto : nil
        )
        let lock = InputLock(options: options) { [weak self] event in
            Task { @MainActor [weak self] in self?.lockDid(event) }
        }
        inputLock = lock
        activeOptions = options
        lockedAt = Date()
        holdStartedAt = nil
        phase = .locked
        lock.start()
        if keepsDisplayAwake {
            awakeActivity = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .userInitiated],
                reason: "Keyboard Cleaner is locked"
            )
        }
        if holdsShelfOpen { _ = host?.shelf.setHoldsOpen(true) }
        feedback(.tick)
        publishActivity()
    }

    func unlock() {
        inputLock?.stop()
    }

    /// Key presses the running lock has held back.
    var blockedKeys: Int { inputLock?.blockedKeys ?? lastBlockedKeys }

    private func lockDid(_ event: InputLock.Event) {
        switch event {
        case .holdBegan:
            guard phase == .locked else { return }
            holdStartedAt = Date()
            publishActivity()
        case .holdCancelled:
            holdStartedAt = nil
            publishActivity()
        case .unlocked(let reason):
            guard phase == .locked else { return }
            lastBlockedKeys = inputLock?.blockedKeys ?? 0
            lastDuration = lockedAt.map { Date().timeIntervalSince($0) } ?? 0
            inputLock = nil
            endSession()
            if reason == .failed {
                needsPermission = true
                phase = .idle
            } else {
                phase = .unlocked
                feedback(.success)
                goodbyeTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(4))
                    guard !Task.isCancelled, let self, self.phase == .unlocked else { return }
                    self.phase = .idle
                    self.publishActivity()
                }
            }
            publishActivity()
        }
    }

    private func endSession() {
        holdStartedAt = nil
        lockedAt = nil
        if let awakeActivity { ProcessInfo.processInfo.endActivity(awakeActivity) }
        awakeActivity = nil
        _ = host?.shelf.setHoldsOpen(false)
    }

    // MARK: Pictures

    /// Puts the droplet in a state to draw, without a lock or a host.
    func stage(phase: KeyboardCleanerPhase, lockedFor: TimeInterval = 0, hold: Double? = nil, at date: Date, keys: Int = 0) {
        self.phase = phase
        renderDate = date
        renderHold = hold
        lockedAt = phase == .locked ? date.addingTimeInterval(-lockedFor) : nil
        holdStartedAt = hold != nil ? date : nil
        lastBlockedKeys = keys
        lastDuration = lockedFor
    }
}

// MARK: - Shelf widget

extension KeyboardCleanerDroplet: ShelfWidgetCompositionProviding {
    public var widgetDescriptors: [ShelfWidgetDescriptor] {
        [
            ShelfWidgetDescriptor(
                id: "keyboard-cleaner",
                title: "Keyboard Cleaner",
                systemImage: "keyboard",
                layoutTraits: ShelfWidgetLayoutTraits(
                    single: ShelfWidgetModeSize(width: 440, height: .fitting(range: 104...124)),
                    split: ShelfWidgetModeSize(width: 230, contentHeight: 72),
                    header: .standard
                ),
                searchKeywords: ["keyboard", "clean", "lock", "wipe", "trackpad", "mouse"]
            )
        ]
    }

    public func makeWidgetContent(_ id: ShelfWidgetID, layout: ShelfWidgetLayout) -> AnyView {
        AnyView(KeyboardCleanerWidget(droplet: self))
    }

    public func makeWidgetSettingsPopover(_ id: ShelfWidgetID) -> AnyView? { nil }
}

// MARK: - Live activity

extension KeyboardCleanerDroplet: LiveActivityProviding {
    public var liveActivityState: AnyPublisher<LiveActivityState?, Never> {
        activitySubject.eraseToAnyPublisher()
    }

    public func makeCompactLeading() -> AnyView {
        AnyView(KeyboardCleanerCompactLeading(droplet: self))
    }

    public func makeCompactTrailing() -> AnyView {
        AnyView(KeyboardCleanerCompactTrailing(droplet: self))
    }

    fileprivate func publishActivity() {
        guard host != nil, showsLiveActivity else {
            activitySubject.send(nil)
            return
        }
        switch phase {
        case .locked:
            activitySubject.send(
                LiveActivityState(
                    priority: .progress,
                    accessibilityTitle: String(dropletLocalized: "Keyboard locked for cleaning"),
                    accessibilityValue: { [weak self] in
                        guard let lockedAt = self?.lockedAt else { return "" }
                        return KeyboardCleanerFormat.clock(Date().timeIntervalSince(lockedAt))
                    }
                )
            )
        case .unlocked:
            activitySubject.send(
                LiveActivityState(priority: .status, accessibilityTitle: String(dropletLocalized: "Keyboard unlocked"))
            )
        case .idle:
            activitySubject.send(nil)
        }
    }
}

// MARK: - Settings pane

extension KeyboardCleanerDroplet: SettingsPaneProviding {
    public func makeSettingsPane(context: SettingsPaneContext) -> AnyView {
        AnyView(KeyboardCleanerSettings(droplet: self))
    }

    public var settingsSearchEntries: [SettingsSearchEntry] {
        [SettingsSearchEntry(title: "Keyboard Cleaner", keywords: ["keyboard", "clean", "lock", "hold", "trackpad", "accessibility"])]
    }
}

enum KeyboardCleanerFormat {
    /// 0:07, 12:40.
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }

    /// 3 s, 1.5 s.
    static func seconds(_ value: Double) -> String {
        let number = value.formatted(.number.precision(.fractionLength(0...1)))
        return String(dropletLocalized: "\(number) s")
    }
}
