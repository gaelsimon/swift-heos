import NeosDomain

/// A receiver's power as port 23 reports it: the whole unit (`PW`) and, on a receiver with zones, its main zone (`ZM`) and Zone 2 (`Z2`).
struct AVRPower: Sendable, Equatable {
    private(set) var unitOn = true
    /// Learned from a `ZM` line: a receiver without zones answers `ZM?` with `PW` or not at all.
    private(set) var hasMainZone = false
    private(set) var mainZoneOn = false
    /// Nil until a `Z2ON` or `Z2OFF` line: a receiver without a Zone 2 never sends one.
    private(set) var zone2On: Bool?
    private(set) var zone2Volume: Int?
    private(set) var zone2Muted: Bool?

    /// On a receiver with zones the power button stands for all of them: on while any plays.
    var shownOn: Bool { hasMainZone ? mainZoneOn || zone2On == true : unitOn }

    /// `PWON` wakes every zone that was on last time, so the button wakes the main zone where there is one.
    var onCommands: [String] { hasMainZone ? ["ZMON"] : ["PWON"] }

    /// Zone 2 before the main zone: with Zone 2 on, some receivers ignore a standby.
    var offCommands: [String] {
        guard hasMainZone else { return ["PWSTANDBY"] }
        return zone2On == true ? ["Z2OFF", "ZMOFF"] : ["ZMOFF"]
    }

    var zones: ReceiverZones? {
        guard hasMainZone else { return nil }
        return ReceiverZones(mainZoneOn: mainZoneOn, zone2On: zone2On, zone2Volume: zone2Volume, zone2Muted: zone2Muted)
    }

    /// Takes one line the receiver sent, or a command just sent; returns what the power button shows when the line is about power.
    @discardableResult
    mutating func apply(_ line: String) -> Bool? {
        switch line {
        case "PWON":
            unitOn = true
        case "PWSTANDBY":
            unitOn = false
            mainZoneOn = false
            if zone2On != nil { zone2On = false }
        case "ZMON":
            hasMainZone = true
            mainZoneOn = true
            unitOn = true
        case "ZMOFF":
            hasMainZone = true
            mainZoneOn = false
        case "Z2ON":
            zone2On = true
            unitOn = true
        case "Z2OFF":
            zone2On = false
        case "Z2MUON", "Z2MUOFF":
            zone2Muted = line == "Z2MUON"
            return nil
        default:
            if let level = Self.zone2Volume(in: line) {
                zone2Volume = level
            }
            return nil
        }
        return shownOn
    }

    /// `Z214` is level 14; a third digit is a half step (`Z2455`), dropped.
    static func zone2Volume(in line: String) -> Int? {
        guard line.hasPrefix("Z2") else { return nil }
        let digits = line.dropFirst(2)
        guard (2...3).contains(digits.count), digits.allSatisfy(\.isASCIIDigit) else { return nil }
        return Int(digits.prefix(2))
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
