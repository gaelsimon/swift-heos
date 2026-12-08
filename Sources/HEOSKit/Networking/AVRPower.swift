/// A receiver's power as port 23 reports it: the whole unit (`PW`) and, on a receiver with zones, its main zone (`ZM`).
struct AVRPower: Sendable, Equatable {
    private(set) var unitOn = true
    /// Learned from a `ZM` line: a receiver without zones answers `ZM?` with `PW` or not at all.
    private(set) var hasMainZone = false

    /// `PWON` wakes every zone that was on last time, so the power button acts on the main zone where there is one.
    var onCommand: String { hasMainZone ? "ZMON" : "PWON" }
    var offCommand: String { hasMainZone ? "ZMOFF" : "PWSTANDBY" }

    /// Takes one line the receiver sent, or a command just sent; returns what the power button now shows, when that changes.
    mutating func apply(_ line: String) -> Bool? {
        switch line {
        case "PWON":
            unitOn = true
            return hasMainZone ? nil : true
        case "PWSTANDBY":
            unitOn = false
            return false
        case "ZMON":
            hasMainZone = true
            unitOn = true
            return true
        case "ZMOFF":
            hasMainZone = true
            return false
        default:
            return nil
        }
    }
}
