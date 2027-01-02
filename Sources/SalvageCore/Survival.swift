import Foundation

/// Decides when a failed switch-on is tried again.
public enum RetryPolicy {
    /// The failures that count are those of the last `window` seconds.
    public static let window: TimeInterval = 600

    /// How long to wait after the given number of recent failures, or nil
    /// when it is time to give up and tell the person.
    public static func delay(afterFailures count: Int) -> TimeInterval? {
        switch count {
        case ...0: return 0
        case 1: return 4
        case 2: return 12
        default: return nil
        }
    }
}

/// Stops a restart loop. launchd starts the app again whenever it dies, so an
/// app that dies on every start would flip the screens for ever.
public enum CrashLoop {
    public static let window: TimeInterval = 600
    public static let limit = 3

    public struct Verdict: Equatable {
        /// Recent starts that followed an unclean end, oldest first.
        public var recent: [TimeInterval]
        /// True when the app should stay off this time and say why.
        public var holdOff: Bool
    }

    /// Call once per start. `previousEndedCleanly` is false when the last run
    /// crashed, was killed, or the Mac lost power.
    public static func record(previousEndedCleanly: Bool, recent: [TimeInterval], now: TimeInterval) -> Verdict {
        guard !previousEndedCleanly else { return Verdict(recent: [], holdOff: false) }
        let kept = recent.filter { now - $0 < window && now >= $0 } + [now]
        if kept.count >= limit {
            // Start counting afresh, so the next start tries again.
            return Verdict(recent: [], holdOff: true)
        }
        return Verdict(recent: kept, holdOff: false)
    }
}

/// Decides whether the working area comes back by itself after it was stopped
/// from the macOS screen sharing menu.
public enum StopReturn {
    /// Seconds the person has to say "Stay Off".
    public static let delay = 10
    /// A second stop this soon after coming back is taken as meant.
    public static let window: TimeInterval = 60

    /// - Parameters:
    ///   - confirmed: false while the person has yet to say they can see the layout.
    ///   - sinceLastReturn: seconds since it last came back by itself, or nil.
    public static func comesBack(confirmed: Bool, sinceLastReturn: TimeInterval?) -> Bool {
        guard confirmed else { return false }
        guard let sinceLastReturn else { return true }
        // Below zero means the clock was set back, which says nothing.
        return sinceLastReturn < 0 || sinceLastReturn >= window
    }
}

/// Tells a quiet stream from a dead one. macOS sends no pictures while the
/// screen is still, so silence alone proves nothing. The app first asks for a
/// sign of life (it redraws one point of the desktop) and only treats the
/// stream as dead when that goes unanswered.
public enum StreamWatch {
    public enum Step: Equatable {
        /// Pictures are arriving.
        case fine
        /// Nothing to do yet.
        case wait
        /// Ask for a sign of life.
        case poke
        /// The sign of life went unanswered: start a fresh stream.
        case restart
        /// Fresh streams did not help: give the full screen back.
        case giveUp
    }

    public static let quietLimit: TimeInterval = 5
    public static let answerTime: TimeInterval = 3
    public static let restartSpacing: TimeInterval = 12
    public static let restartLimit = 2

    /// - Parameters:
    ///   - silence: seconds since the stream last called back.
    ///   - sincePoke: seconds since a sign of life was asked for, or nil when none is pending.
    ///   - sinceRestart: seconds since the stream was last restarted.
    ///   - restarts: restarts so far without a picture in between.
    public static func step(silence: TimeInterval, sincePoke: TimeInterval?, sinceRestart: TimeInterval, restarts: Int) -> Step {
        if silence < quietLimit { return .fine }
        // A fresh stream needs a moment before silence means anything.
        if sinceRestart <= restartSpacing { return .wait }
        guard let sincePoke else { return .poke }
        if sincePoke < answerTime { return .wait }
        return restarts < restartLimit ? .restart : .giveUp
    }
}
