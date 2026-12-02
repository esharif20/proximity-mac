import Foundation

// The shared contract between the engine, the sensors and the app.
// Owned by the Lead: ask before changing a signature here.
// Times are monotonic seconds (for example `ProcessInfo.processInfo.systemUptime`), never wall-clock dates.

/// Where an observation came from. New hardware adds a case; the engine treats every source the same way.
public enum SourceKind: String, Codable, Sendable, CaseIterable {
    case camera
    case radar
    case ble
}

/// One reading from a presence source. Numbers only: never images, audio or device names.
public struct Observation: Codable, Sendable, Equatable {
    public var source: SourceKind
    /// A face or an upper body was detected.
    public var person: Bool
    /// Estimated distance from the screen in centimetres, when the source can tell.
    public var distanceCm: Double?
    /// Head yaw and pitch are within the "looking at the screen" limits, when the source can tell.
    public var facingScreen: Bool?
    /// The closest face matched the Owner's Face signature. Nil when recognition is off or no face was measured.
    public var owner: Bool?
    /// Mean brightness of the frame, 0 (black) to 1, so "too dark to see you" can be told apart from "nobody there".
    public var brightness: Double?
    /// Bluetooth signal strength of the linked phone or watch in dBm (`source == .ble` only).
    public var rssi: Double?
    /// The camera saw movement in front of the screen since its previous Observation.
    public var motion: Bool?
    /// The score `owner` was decided on: mean cosine of the check's frames against the Face signature.
    public var ownerScore: Double?

    public init(
        source: SourceKind, person: Bool, distanceCm: Double? = nil, facingScreen: Bool? = nil, owner: Bool? = nil,
        brightness: Double? = nil, rssi: Double? = nil, motion: Bool? = nil, ownerScore: Double? = nil
    ) {
        self.source = source
        self.person = person
        self.distanceCm = distanceCm
        self.facingScreen = facingScreen
        self.owner = owner
        self.brightness = brightness
        self.rssi = rssi
        self.motion = motion
        self.ownerScore = ownerScore
    }
}

/// A spoken command, already parsed. "Screen, wake up" / "Screen, go to sleep" / "Screen, keep it on for 10 minutes".
public enum Command: Codable, Sendable, Equatable {
    case wake
    case sleep
    case hold(minutes: Int)
}

/// Everything the engine reacts to. The app feeds these in; traces record them.
public enum Event: Codable, Sendable, Equatable {
    /// The menu-bar toggle.
    case enable
    case disable
    /// Seconds since the last keyboard or mouse input, polled about once a second.
    case idle(seconds: Double)
    case observation(Observation)
    case command(Command)
    /// Another app is using the microphone (a call), so the app must not listen.
    case micBusy(Bool)
    /// A timer tick so deadlines (grace, hold, absence) fire without new input.
    case tick
    /// Another app is playing video or presenting (it holds a display-sleep assertion), so screens stay on.
    case mediaPlaying(Bool)
}

/// How often a presence source samples. Off costs nothing.
public enum SamplingMode: String, Codable, Sendable {
    /// Source stopped: camera and Vision fully off.
    case off
    /// Idle at the desk: about 1 sample per second to decide whether the person left.
    case checking
    /// Away: about 1 sample every 2 seconds to notice the person coming back.
    case watching
}

/// What the engine asks the outside world to do. The app executes these and nothing else.
public enum Effect: Codable, Sendable, Equatable {
    /// All displays dark, Mac stays awake. Never System Sleep.
    case screensOff
    case screensOn
    /// Lock the session. Only when `Settings.lockWhenAway` is on.
    case lock
    case sample(SamplingMode)
    case listen(Bool)
    case showGrace(seconds: Int)
    case hideGrace
}

/// The engine's state, shown in the menu bar.
public enum PresenceState: Codable, Sendable, Equatable {
    /// Toggled off in the menu bar: no sensing at all.
    case off
    /// The person is at the desk (recent input or seen close).
    case present
    /// Idle long enough that the camera is checking whether anyone is still there.
    case checking
    /// Nobody seen for long enough; the countdown overlay is up until `until`.
    case grace(until: Double)
    /// Screens Off; watching for the person to come back.
    case away
    /// Screens kept on by a command. `until == nil` means until "go to sleep" or back at the desk.
    case hold(until: Double?)
}

/// Why the engine is in its current state, shown as one line in the menu.
public enum PresenceReason: String, Codable, Sendable {
    case turnedOff, typing, seenClose, ownerSeen, phoneNear, mediaPlaying, command, holdCommand
    case checking, nobodySeen, sleepCommand, stoppedWatching
}

/// The phone or watch chosen in Setup. Signal levels are measured there, standing at the desk and across the room.
public struct PhoneLink: Codable, Sendable, Equatable {
    /// CoreBluetooth peripheral identifier.
    public var identifier: String
    /// Shown in Settings only; never logged.
    public var name: String
    public var nearRssi: Double
    public var farRssi: Double

    public init(identifier: String, name: String, nearRssi: Double, farRssi: Double) {
        self.identifier = identifier
        self.name = name
        self.nearRssi = nearRssi
        self.farRssi = farRssi
    }
}

/// What "Screen, wake up" does after waking.
public enum WakeUpMode: String, Codable, Sendable {
    /// Stay on until "go to sleep" or the person sits back at the desk (default).
    case untilSleepOrDesk
    /// Same as a Hold of `Settings.wakeUpHoldMinutes`.
    case timedHold
}

/// One user's camera calibration: face width in pixels while sitting normally.
public struct Calibration: Codable, Sendable, Equatable {
    public var faceWidthPx: Double
    public var imageWidthPx: Double
    /// The distance the person was sitting at when calibrating.
    public var distanceCm: Double

    public init(faceWidthPx: Double, imageWidthPx: Double, distanceCm: Double = 60) {
        self.faceWidthPx = faceWidthPx
        self.imageWidthPx = imageWidthPx
        self.distanceCm = distanceCm
    }
}

public struct Settings: Codable, Sendable, Equatable {
    /// Seconds without input before the camera starts checking.
    public var idleBeforeCheck: Double = 30
    /// Seconds of continuous absence while checking before the grace countdown.
    public var absenceBeforeAway: Double = 30
    /// Length of the countdown overlay before Screens Off.
    public var graceSeconds: Int = 10
    /// After seeing the person while checking, seconds before checking again (camera off meanwhile).
    public var recheckAfterSeen: Double = 60
    /// A person counts as Present only within this distance of the screen.
    public var deskRadiusCm: Double = 120
    public var voiceEnabled: Bool = true
    /// Seconds without input before the microphone listens for commands.
    public var listenAfterIdle: Double = 30
    /// Commands must start with this word ("Screen, wake up").
    public var triggerWord: String = "screen"
    public var lockWhenAway: Bool = false
    public var wakeUpMode: WakeUpMode = .untilSleepOrDesk
    public var wakeUpHoldMinutes: Int = 30
    /// Minutes into Away after which the camera stops watching (overnight); input or "wake up" still wakes.
    public var stopWatchingAfterMinutes: Double = 15
    public var calibration: Calibration?
    /// While Away, only a close face that matches the Owner wakes the screens. Input still wakes them for anyone.
    public var onlyWakeForMe: Bool = false
    /// Commands count only if the Owner was recognised within `voiceAfterSeenMinutes`.
    public var voiceNeedsMe: Bool = false
    public var voiceAfterSeenMinutes: Double = 30
    /// The first-run Setup has been finished (or skipped) once.
    public var setupDone: Bool = false
    /// Monitors Off: only external displays go dark and the built-in shows the Away screen, so macOS never
    /// sleeps the displays (no password on return) and the built-in can light a face for the camera.
    public var keepBuiltInOn: Bool = true
    /// A video or presentation that keeps the display awake also keeps Proximity Mac from turning screens off.
    public var respectMediaPlaying: Bool = true
    public var phone: PhoneLink?

    public init() {}

    /// Missing keys keep their defaults, so adding a setting never wipes a person's saved ones.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func load<T: Decodable>(_ key: CodingKeys, into value: inout T) throws {
            if let decoded = try c.decodeIfPresent(T.self, forKey: key) { value = decoded }
        }
        try load(.idleBeforeCheck, into: &idleBeforeCheck)
        try load(.absenceBeforeAway, into: &absenceBeforeAway)
        try load(.graceSeconds, into: &graceSeconds)
        try load(.recheckAfterSeen, into: &recheckAfterSeen)
        try load(.deskRadiusCm, into: &deskRadiusCm)
        try load(.voiceEnabled, into: &voiceEnabled)
        try load(.listenAfterIdle, into: &listenAfterIdle)
        try load(.triggerWord, into: &triggerWord)
        try load(.lockWhenAway, into: &lockWhenAway)
        try load(.wakeUpMode, into: &wakeUpMode)
        try load(.wakeUpHoldMinutes, into: &wakeUpHoldMinutes)
        try load(.stopWatchingAfterMinutes, into: &stopWatchingAfterMinutes)
        calibration = try c.decodeIfPresent(Calibration.self, forKey: .calibration)
        try load(.onlyWakeForMe, into: &onlyWakeForMe)
        try load(.voiceNeedsMe, into: &voiceNeedsMe)
        try load(.voiceAfterSeenMinutes, into: &voiceAfterSeenMinutes)
        try load(.setupDone, into: &setupDone)
        try load(.keepBuiltInOn, into: &keepBuiltInOn)
        try load(.respectMediaPlaying, into: &respectMediaPlaying)
        phone = try c.decodeIfPresent(PhoneLink.self, forKey: .phone)
    }
}

extension Settings {
    private enum CodingKeys: String, CodingKey {
        case idleBeforeCheck, absenceBeforeAway, graceSeconds, recheckAfterSeen, deskRadiusCm, voiceEnabled
        case listenAfterIdle, triggerWord, lockWhenAway, wakeUpMode, wakeUpHoldMinutes, stopWatchingAfterMinutes
        case calibration, onlyWakeForMe, voiceNeedsMe, voiceAfterSeenMinutes, setupDone
        case keepBuiltInOn, respectMediaPlaying, phone
    }
}

/// One line of a trace file (JSONL): an event at a monotonic time.
public struct TraceLine: Codable, Sendable, Equatable {
    public var t: Double
    public var event: Event

    public init(t: Double, event: Event) {
        self.t = t
        self.event = event
    }
}

// MARK: - Seams the app wires together. Sensors implement these; tests use fakes.

/// A presence source (camera now; radar or BLE later).
public protocol PresenceSource: AnyObject, Sendable {
    var kind: SourceKind { get }
    /// Start delivering observations at the given rate; `.off` stops the hardware completely.
    func setMode(_ mode: SamplingMode)
    /// Called on an arbitrary queue for each sample.
    func onObservation(_ handler: @escaping @Sendable (Observation) -> Void)
}

public protocol DisplayControlling: Sendable {
    func screensOff()
    func screensOn()
    func lock()
}

public protocol IdleReading: Sendable {
    /// Seconds since the last keyboard or mouse event.
    func secondsSinceInput() -> Double
}

/// Listens for speech and hands back raw transcripts; parsing is `CommandParser`'s job.
public protocol VoiceListening: AnyObject, Sendable {
    func start()
    func stop()
    func onTranscript(_ handler: @escaping @Sendable (String) -> Void)
}

public protocol MediaReading: Sendable {
    /// True when another app holds a display-sleep assertion (video playback, a presentation, a call).
    func mediaPlaying() -> Bool
}

public protocol MicUsageReading: Sendable {
    /// True when another app is capturing from the default input (for example a call).
    func micInUseByOtherApp() -> Bool
}
