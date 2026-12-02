import Foundation

/// Decides every Screens Off. Pure: events and times in, effects out, so traces replay exactly.
public struct PresenceEngine {
    public private(set) var state: PresenceState = .off
    /// Why the engine is in `state`, for the one-line explanation in the menu.
    public private(set) var reason: PresenceReason = .turnedOff
    private var settings: Settings

    // What the outside world is currently doing, so each effect is emitted only when it changes.
    private var sampling: SamplingMode = .off
    private var listening = false
    private var graceShown = false
    private var screensDark = false

    private var lastIdle: Double = 0
    /// When the last keyboard or mouse input happened, from the latest idle reading.
    private var lastInputAt: Double?
    private var micBusy = false
    private var mediaPlaying = false
    /// When the current check started; a check that finds nobody close for `absenceBeforeAway` leads to grace.
    private var checkStarted: Double = 0
    /// After a close sighting the camera rests until this time.
    private var recheckNotBefore: Double = -.infinity
    /// Set by "go to sleep" said at the desk: a close face must not undo it until the person has left once.
    private var sleptAtDesk = false
    private var deskEmptySince: Double?
    /// When the current Away began; watching stops `stopWatchingAfterMinutes` later (overnight, say).
    private var awayStarted: Double = 0
    /// Why the current Away began, so watching again after `stoppedWatching` says so again.
    private var awayReason: PresenceReason = .nobodySeen
    /// When the camera last recognised the Owner, in any state. Nil until it has.
    private var ownerSeenAt: Double?
    /// Graces undone by camera motion since the person was last seen or typed. Capped so a fan or a
    /// curtain cannot keep the monitors on forever.
    private var motionReturns = 0
    static let maxMotionReturns = 3

    /// The linked phone or watch: near or far by its signal, with hysteresis between the two levels.
    private var phoneNear: Bool?
    private var phoneReadAt: Double?
    /// A phone not heard from for this long may be off or out of range, so it says nothing.
    static let phoneStaleAfter = 30.0
    /// After "go to sleep", nobody seen for this long means the person has left, so coming back wakes the
    /// screens. Unlike `absenceBeforeAway`, it need not cover a short break: the person chose to leave.
    static let leftAfterSleepFor = 15.0

    /// The latest Command dropped because the Owner was not seen recently, so the app can say why.
    /// Cleared by the next accepted Command.
    public private(set) var lastIgnoredCommand: Command?

    public init(settings: Settings) {
        self.settings = settings
    }

    public mutating func update(settings: Settings) {
        if settings.phone != self.settings.phone { forgetPhone() }
        self.settings = settings
    }

    public mutating func handle(_ event: Event, at now: Double) -> [Effect] {
        var out: [Effect] = []
        switch event {
        case .enable:
            if state == .off {
                state = .present
                reason = .typing
            }
        case .disable:
            disable(&out)
            return out
        default:
            guard state != .off else {
                // Facts still count while off, so enabling later starts from the real idle time.
                if case .idle(let seconds) = event { _ = recordIdle(seconds, at: now) }
                if case .micBusy(let busy) = event { micBusy = busy }
                if case .mediaPlaying(let playing) = event { mediaPlaying = playing }
                if case .observation(let o) = event {
                    if o.source == .ble { notePhone(o, at: now) } else { noteOwner(o, at: now) }
                }
                return []
            }
            // Evidence first: input or a close sighting that arrives just after a deadline still wins,
            // so the screens never flash off and straight back on.
            react(to: event, at: now, &out)
            advanceDeadlines(now, &out)
        }
        updateListening(&out)
        return out
    }

    // MARK: - Transitions

    private mutating func react(to event: Event, at now: Double, _ out: inout [Effect]) {
        switch event {
        case .idle(let seconds):
            if recordIdle(seconds, at: now) {
                motionReturns = 0
                userIsBack(now, &out)
            }
            if state == .present, seconds >= settings.idleBeforeCheck, now >= recheckNotBefore {
                if mediaKeepsOn { reason = .mediaPlaying } else { startChecking(now, &out) }
            }
        case .observation(let o) where o.source == .ble:
            // A phone can be left on the desk, so its signal only adds to what the camera and input say.
            notePhone(o, at: now)
        case .observation(let o):
            noteOwner(o, at: now)
            guard o.person && (o.distanceCm ?? 0) <= settings.deskRadiusCm else {
                // "Go to sleep" means "I'm heading out": once nobody has been seen for a short while, sitting
                // down again wakes the screens. One missed frame while still at the desk is not leaving.
                if sleptAtDesk {
                    let since = deskEmptySince ?? now
                    deskEmptySince = since
                    if now - since >= Self.leftAfterSleepFor { sleptAtDesk = false }
                }
                // Someone looking down at a phone often shows no face, but they still move.
                if case .grace = state, o.motion == true, motionReturns < Self.maxMotionReturns {
                    motionReturns += 1
                    setGrace(false, &out)
                    startChecking(now, &out)
                }
                return
            }
            motionReturns = 0
            deskEmptySince = nil
            if state == .away && sleptAtDesk { return }
            // Only waking from Away is gated: before Away any close person counts, so a mismatch
            // can never be what turns the screens off.
            let phoneVouches = state == .away && settings.onlyWakeForMe && o.owner != true && phoneIsNear(at: now)
            if state == .away && settings.onlyWakeForMe && o.owner != true && !phoneVouches { return }
            switch state {
            case .checking, .grace, .away, .hold(until: nil):
                backAtDesk(now, o.owner == true ? .ownerSeen : phoneVouches ? .phoneNear : .seenClose, &out)
                recheckNotBefore = now + settings.recheckAfterSeen
            default:
                break
            }
        case .command(let command) where !acceptsCommand(at: now):
            lastIgnoredCommand = command
            if state == .away {
                // Someone spoke, so the camera looks again (even past the cutoff) and the Owner's face
                // can make the next Command count.
                awayStarted = now
                reason = awayReason
                setSampling(.watching, &out)
            }
        case .command(.sleep):
            lastIgnoredCommand = nil
            goAway(now, .sleepCommand, &out)
            sleptAtDesk = true
            deskEmptySince = nil
        case .command(.wake):
            lastIgnoredCommand = nil
            switch settings.wakeUpMode {
            case .untilSleepOrDesk: startHold(until: nil, .command, &out)
            case .timedHold: startHold(until: now + Double(settings.wakeUpHoldMinutes) * 60, .command, &out)
            }
        case .command(.hold(let minutes)):
            lastIgnoredCommand = nil
            startHold(until: now + Double(minutes) * 60, .holdCommand, &out)
        case .micBusy(let busy):
            micBusy = busy
        case .mediaPlaying(let playing):
            // `advanceDeadlines` ends a running check or grace; Away is left alone so a video that
            // autoplays in the dark never lights the room.
            mediaPlaying = playing
            // Once the media stops, the menu must not keep blaming it.
            if !mediaKeepsOn, state == .present, reason == .mediaPlaying { reason = .typing }
        case .tick, .enable, .disable:
            break
        }
    }

    private mutating func noteOwner(_ o: Observation, at now: Double) {
        if o.owner == true { ownerSeenAt = now }
    }

    private mutating func notePhone(_ o: Observation, at now: Double) {
        guard let phone = settings.phone, let rssi = o.rssi else { return }
        if let read = phoneReadAt, now - read > Self.phoneStaleAfter { forgetPhone() }
        phoneReadAt = now
        if rssi >= phone.nearRssi {
            phoneNear = true
        } else if rssi <= phone.farRssi {
            phoneNear = false
        }
    }

    private mutating func forgetPhone() {
        phoneNear = nil
        phoneReadAt = nil
    }

    private func phoneIsFresh(at now: Double) -> Bool {
        settings.phone != nil && phoneReadAt.map { now - $0 <= Self.phoneStaleAfter } == true
    }

    private func phoneIsNear(at now: Double) -> Bool { phoneIsFresh(at: now) && phoneNear == true }


    /// With "Voice needs me" on, a Command counts only from someone recently recognised as the Owner,
    /// so a voice from across the room cannot drive the screens.
    private func acceptsCommand(at now: Double) -> Bool {
        guard settings.voiceNeedsMe else { return true }
        guard let seen = ownerSeenAt else { return false }
        return now - seen <= settings.voiceAfterSeenMinutes * 60
    }

    /// Stores the reading and says whether it shows new input. Comparing input times rather than
    /// idle values catches a keypress between two small readings; the margin absorbs timer jitter.
    private mutating func recordIdle(_ seconds: Double, at now: Double) -> Bool {
        let inputAt = now - seconds
        let isNew = lastInputAt.map { inputAt > $0 + 0.05 } ?? false
        if isNew || lastInputAt == nil { lastInputAt = inputAt }
        lastIdle = seconds
        return isNew
    }

    /// Input means someone is at the keyboard.
    private mutating func userIsBack(_ now: Double, _ out: inout [Effect]) {
        recheckNotBefore = -.infinity
        switch state {
        case .checking, .grace, .away, .hold(until: nil):
            backAtDesk(now, .typing, &out)
        default:
            break
        }
    }

    private mutating func backAtDesk(_ now: Double, _ why: PresenceReason, _ out: inout [Effect]) {
        state = .present
        reason = why
        setGrace(false, &out)
        setScreensDark(false, &out)
        setSampling(.off, &out)
    }

    private mutating func startChecking(_ now: Double, _ out: inout [Effect]) {
        state = .checking
        reason = .checking
        checkStarted = now
        setSampling(.checking, &out)
    }

    private mutating func goAway(_ now: Double, _ why: PresenceReason, _ out: inout [Effect]) {
        // "Go to sleep" said while already Away must not restart the timer and turn watching back on.
        if state == .away { return }
        awayStarted = now
        state = .away
        reason = why
        awayReason = why
        sleptAtDesk = false
        setGrace(false, &out)
        if !screensDark {
            screensDark = true
            out.append(.screensOff)
            if settings.lockWhenAway { out.append(.lock) }
        }
        setSampling(.watching, &out)
    }

    private mutating func startHold(until deadline: Double?, _ why: PresenceReason, _ out: inout [Effect]) {
        state = .hold(until: deadline)
        reason = why
        setGrace(false, &out)
        setScreensDark(false, &out)
        // An open-ended hold ends when the person is seen back at the desk, so the camera keeps watching.
        setSampling(deadline == nil ? .watching : .off, &out)
    }

    /// A video or presentation is on screen and the person asked for that to keep the screens on.
    private var mediaKeepsOn: Bool { mediaPlaying && settings.respectMediaPlaying }

    private mutating func advanceDeadlines(_ now: Double, _ out: inout [Effect]) {
        if mediaKeepsOn {
            switch state {
            case .checking, .grace:
                backAtDesk(now, .mediaPlaying, &out)
                return
            default:
                break
            }
        }
        switch state {
        // A phone that left does not shorten this: a short break away from the desk keeps the screens on.
        case .checking where now - checkStarted >= settings.absenceBeforeAway:
            reason = .nobodySeen
            state = .grace(until: now + Double(settings.graceSeconds))
            setGrace(true, &out)
        case .grace(let until) where now >= until:
            goAway(now, reason, &out)
        case .away where now - awayStarted >= settings.stopWatchingAfterMinutes * 60:
            // Long gone: stop paying for the camera. Input, "wake up" and "keep it on" still wake.
            if sampling != .off { reason = .stoppedWatching }
            setSampling(.off, &out)
        case .hold(let until?) where now >= until:
            // Someone typing when the hold runs out is at the desk; checking now would time absence too early.
            if lastIdle < settings.idleBeforeCheck {
                backAtDesk(now, .typing, &out)
            } else if mediaKeepsOn {
                backAtDesk(now, .mediaPlaying, &out)
            } else {
                startChecking(now, &out)
            }
        default:
            break
        }
    }

    private mutating func disable(_ out: inout [Effect]) {
        state = .off
        reason = .turnedOff
        motionReturns = 0
        setSampling(.off, &out)
        setListening(false, &out)
        setGrace(false, &out)
        setScreensDark(false, &out)
    }

    // MARK: - Effects, emitted only on change

    private mutating func updateListening(_ out: inout [Effect]) {
        let wanted: Bool
        switch state {
        case .off:
            wanted = false
        case .present:
            // The resource rule: an active person at the desk never pays for the microphone.
            wanted = lastIdle >= settings.listenAfterIdle && lastIdle >= settings.idleBeforeCheck
        case .checking:
            wanted = lastIdle >= settings.listenAfterIdle
        case .grace, .away, .hold(until: nil):
            wanted = true
        case .hold:
            // A timed hold keeps the screens on for someone who may be typing; listen only once they stop.
            wanted = lastIdle >= settings.listenAfterIdle
        }
        setListening(wanted && settings.voiceEnabled && !micBusy, &out)
    }

    private mutating func setSampling(_ mode: SamplingMode, _ out: inout [Effect]) {
        guard sampling != mode else { return }
        sampling = mode
        out.append(.sample(mode))
    }

    private mutating func setListening(_ on: Bool, _ out: inout [Effect]) {
        guard listening != on else { return }
        listening = on
        out.append(.listen(on))
    }

    private mutating func setGrace(_ shown: Bool, _ out: inout [Effect]) {
        guard graceShown != shown else { return }
        graceShown = shown
        out.append(shown ? .showGrace(seconds: settings.graceSeconds) : .hideGrace)
    }

    private mutating func setScreensDark(_ dark: Bool, _ out: inout [Effect]) {
        guard screensDark != dark else { return }
        screensDark = dark
        out.append(dark ? .screensOff : .screensOn)
    }
}
