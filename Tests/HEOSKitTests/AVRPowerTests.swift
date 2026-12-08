import Testing
@testable import HEOSKit

@Suite("AVRPower")
struct AVRPowerTests {

    @Test func aReceiverWithoutZonesPowersTheWholeUnit() {
        var power = AVRPower()
        #expect(power.apply("PWON") == true)
        #expect(power.onCommand == "PWON")
        #expect(power.offCommand == "PWSTANDBY")
    }

    /// The CEOL answers `ZM?` with `PWON`.
    @Test func aPowerLineDoesNotTeachAMainZone() {
        var power = AVRPower()
        _ = power.apply("PWON")
        _ = power.apply("PWON")
        #expect(!power.hasMainZone)
    }

    /// NR1200 with Zone 2 playing: `PW?` says on, `ZM?` says the main zone is off.
    @Test func zone2AloneShowsTheMainZoneOff() {
        var power = AVRPower()
        #expect(power.apply("PWON") == true)
        #expect(power.apply("Z2ON") == nil)
        #expect(power.apply("ZMOFF") == false)
        #expect(power.unitOn)
        #expect(power.apply("PWON") == nil)
    }

    @Test func aReceiverWithZonesUsesTheMainZoneCommands() {
        var power = AVRPower()
        _ = power.apply("ZMON")
        #expect(power.onCommand == "ZMON")
        #expect(power.offCommand == "ZMOFF")
    }

    @Test func standbyTurnsEverythingOff() {
        var power = AVRPower()
        _ = power.apply("ZMON")
        #expect(power.apply("PWSTANDBY") == false)
        #expect(!power.unitOn)
        #expect(power.hasMainZone)
    }

    @Test func theMainZoneComingOnWakesTheUnit() {
        var power = AVRPower()
        _ = power.apply("PWSTANDBY")
        #expect(power.apply("ZMON") == true)
        #expect(power.unitOn)
    }

    @Test func otherLinesChangeNothing() {
        var power = AVRPower()
        for line in ["MV315", "SINET", "Z2ON", "ZM", ""] {
            #expect(power.apply(line) == nil)
        }
        #expect(power == AVRPower())
    }
}
