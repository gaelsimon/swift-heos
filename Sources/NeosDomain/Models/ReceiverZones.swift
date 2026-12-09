import Foundation

/// The zones of a receiver that has them, as port 23 reports them.
public struct ReceiverZones: Sendable, Equatable {
    public var mainZoneOn: Bool
    /// Nil on a receiver without a Zone 2.
    public var zone2On: Bool?
    /// On the receiver's own scale, 0 to 98, where 80 is 0 dB.
    public var zone2Volume: Int?
    public var zone2Muted: Bool?

    public static let zone2VolumeRange = 0...98
    /// 0 dB: the app's slider stops here, so one tap at its end cannot send +18 dB.
    public static let zone2ReferenceLevel = 80

    public init(mainZoneOn: Bool, zone2On: Bool? = nil, zone2Volume: Int? = nil, zone2Muted: Bool? = nil) {
        self.mainZoneOn = mainZoneOn
        self.zone2On = zone2On
        self.zone2Volume = zone2Volume
        self.zone2Muted = zone2Muted
    }
}

public enum ReceiverZone: Sendable {
    case main
    case zone2
}
