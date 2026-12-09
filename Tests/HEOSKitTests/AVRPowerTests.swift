import Testing
@testable import HEOSKit
import NeosDomain

@Suite("AVRPower")
struct AVRPowerTests {

    @Test func aReceiverWithoutZonesPowersTheWholeUnit() {
        var power = AVRPower()
        #expect(power.apply("PWON") == true)
        #expect(power.onCommands == ["PWON"])
        #expect(power.offCommands == ["PWSTANDBY"])
    }

    /// The CEOL answers `ZM?` with `PWON`.
    @Test func aPowerLineDoesNotTeachAMainZone() {
        var power = AVRPower()
        power.apply("PWON")
        power.apply("PWON")
        #expect(!power.hasMainZone)
    }

    /// NR1200 with Zone 2 playing: the button shows on and turns Zone 2 off before the main zone.
    @Test func zone2PlayingAloneKeepsTheButtonOn() {
        var power = AVRPower()
        #expect(power.apply("PWON") == true)
        #expect(power.apply("ZMOFF") == false)
        #expect(power.apply("Z2ON") == true)
        #expect(power.offCommands == ["Z2OFF", "ZMOFF"])
    }

    @Test func aReceiverWithZonesWakesOnlyItsMainZone() {
        var power = AVRPower()
        power.apply("ZMON")
        #expect(power.onCommands == ["ZMON"])
        #expect(power.offCommands == ["ZMOFF"])
    }

    @Test func standbyTurnsEverythingOff() {
        var power = AVRPower()
        power.apply("ZMON")
        #expect(power.apply("PWSTANDBY") == false)
        #expect(!power.unitOn)
    }

    @Test func theMainZoneComingOnWakesTheUnit() {
        var power = AVRPower()
        power.apply("PWSTANDBY")
        #expect(power.apply("ZMON") == true)
        #expect(power.unitOn)
    }

    @Test func otherLinesChangeNothing() {
        var power = AVRPower()
        for line in ["MV315", "SINET", "Z2NET", "ZM", ""] {
            #expect(power.apply(line) == nil)
        }
        #expect(power == AVRPower())
    }
}

@Suite("Receiver zones")
struct ReceiverZonesTests {
    @Test func aReceiverWithoutZonesShowsNone() {
        var power = AVRPower()
        _ = power.apply("PWON")
        #expect(power.zones == nil)
    }

    /// NR1200 and DRA-800H in ShadowTD's report: Zone 2 on NET, main zone off.
    @Test func zone2PlayingAloneShowsBothZones() {
        var power = AVRPower()
        _ = power.apply("PWON")
        _ = power.apply("ZMOFF")
        _ = power.apply("Z2ON")
        #expect(power.zones == ReceiverZones(mainZoneOn: false, zone2On: true))
    }

    @Test func aReceiverWithoutZone2ShowsOnlyItsMainZone() {
        var power = AVRPower()
        _ = power.apply("ZMON")
        #expect(power.zones == ReceiverZones(mainZoneOn: true, zone2On: nil))
    }

    @Test func standbyTurnsBothZonesOff() {
        var power = AVRPower()
        _ = power.apply("ZMON")
        _ = power.apply("Z2ON")
        _ = power.apply("PWSTANDBY")
        #expect(power.zones == ReceiverZones(mainZoneOn: false, zone2On: false))
    }

    @Test func zone2SourceAndMuteLinesLeaveThePowerAlone() {
        var power = AVRPower()
        _ = power.apply("ZMON")
        _ = power.apply("Z2OFF")
        _ = power.apply("Z2NET")
        _ = power.apply("Z214")
        _ = power.apply("Z2MUOFF")
        #expect(power.zones == ReceiverZones(mainZoneOn: true, zone2On: false, zone2Volume: 14, zone2Muted: false))
    }
}

@Suite("Zone 2 volume")
struct Zone2VolumeTests {
    @Test func readsTheLevelFromAZone2Line() {
        #expect(AVRPower.zone2Volume(in: "Z214") == 14)
        #expect(AVRPower.zone2Volume(in: "Z280") == 80)
        #expect(AVRPower.zone2Volume(in: "Z2455") == 45)
    }

    @Test func otherZone2LinesAreNotALevel() {
        for line in ["Z2ON", "Z2OFF", "Z2NET", "Z2MUON", "Z2SLP120X", "Z2", "Z21", "Z23456", "MV45"] {
            #expect(AVRPower.zone2Volume(in: line) == nil, "\(line)")
        }
    }

    @Test func theLevelShowsWithTheZones() {
        var power = AVRPower()
        _ = power.apply("ZMOFF")
        _ = power.apply("Z2ON")
        _ = power.apply("Z214")
        #expect(power.zones == ReceiverZones(mainZoneOn: false, zone2On: true, zone2Volume: 14))
    }
}
