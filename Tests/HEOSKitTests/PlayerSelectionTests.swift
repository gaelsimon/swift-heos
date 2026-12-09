import Testing
import Foundation
@testable import HEOSKit
import NeosDomain

@Suite("Following the selected speaker")
@MainActor
struct PlayerSelectionTests {

    @Test func choosingAReceiverPointsThePowerButtonAtIt() async throws {
        let receiver = try FakeReceiver()
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }

        await choose(2, at: "127.0.0.1", on: service, state: state)

        #expect(state.powerControlHost == "127.0.0.1")
        await waitUntil { receiver.received.contains("ZM?") }
        #expect(receiver.received.prefix(2) == ["PW?", "ZM?"])
        await waitUntil { state.receiverZones != nil }
        #expect(state.isPoweredOn)
        let commands = await service.avrPower.onCommands
        #expect(commands == ["ZMON"])
    }

    @Test func aReceiverWithZone2ShowsBothZones() async throws {
        let receiver = try FakeReceiver(answers: ["PW?": "PWON", "ZM?": "ZMOFF", "Z2?": "Z2ON\rZ2NET\rZ214"])
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }

        await choose(2, at: "127.0.0.1", on: service, state: state)

        await waitUntil { state.receiverZones?.zone2Volume != nil }
        #expect(state.receiverZones == ReceiverZones(mainZoneOn: false, zone2On: true, zone2Volume: 14))
    }

    @Test func switchingZone2OnSetsItToTheNetworkStream() async throws {
        let receiver = try FakeReceiver()
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }
        await choose(2, at: "127.0.0.1", on: service, state: state)
        await waitUntil { state.receiverZones != nil }

        try await service.setZone(.zone2, on: true)

        await waitUntil { receiver.received.contains("Z2NET") }
        #expect(receiver.received.suffix(2) == ["Z2ON", "Z2NET"])
        #expect(state.receiverZones?.zone2On == true)
    }

    @Test func zone2VolumeIsSentAsTwoDigitsWithinTheReceiversRange() async throws {
        let receiver = try FakeReceiver()
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }
        await choose(2, at: "127.0.0.1", on: service, state: state)
        _ = await service.applyAVRLine("ZMON")

        try await service.sendZone2Volume(7)
        try await service.sendZone2Volume(120)

        await waitUntil { receiver.received.contains("Z298") }
        #expect(receiver.received.suffix(2) == ["Z207", "Z298"])
        #expect(state.receiverZones?.zone2Volume == 98)
    }

    @Test func turningAReceiverOffWithZone2OnStopsZone2First() async throws {
        let receiver = try FakeReceiver(answers: ["PW?": "PWON", "ZM?": "ZMON", "Z2?": "Z2ON"])
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }
        await choose(2, at: "127.0.0.1", on: service, state: state)
        await waitUntil { state.receiverZones?.zone2On == true }

        try await service.powerOff()

        await waitUntil { receiver.received.contains("ZMOFF") }
        #expect(receiver.received.suffix(2) == ["Z2OFF", "ZMOFF"])
        #expect(state.isPoweredOn == false)
    }

    @Test func mutingZone2ReachesTheReceiver() async throws {
        let receiver = try FakeReceiver(answers: ["PW?": "PWON", "ZM?": "ZMON", "Z2MU?": "Z2MUOFF"])
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }
        await choose(2, at: "127.0.0.1", on: service, state: state)
        await waitUntil { state.receiverZones?.zone2Muted == false }

        try await service.setZone2Muted(true)

        await waitUntil { receiver.received.contains("Z2MUON") }
        #expect(state.receiverZones?.zone2Muted == true)
    }

    @Test func switchingAZoneWithoutAReceiverFails() async {
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)

        await #expect(throws: HEOSServiceError.self) {
            try await service.setZone(.main, on: false)
        }
    }

    @Test func choosingASpeakerWithoutPort23HidesThePowerButton() async {
        let state = MockStateUpdater()
        state.powerControlHost = "192.0.2.10"
        state.maxVolume = 40
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(1)

        await choose(2, at: "127.0.0.1", on: service, state: state)

        #expect(state.powerControlHost == nil)
        #expect(state.maxVolume == nil)
    }

    @Test func choosingAnotherSpeakerAtTheSameAddressKeepsTheReceiverConnection() async throws {
        let receiver = try FakeReceiver()
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }

        await choose(2, at: "127.0.0.1", on: service, state: state)
        await choose(3, at: "127.0.0.1", on: service, state: state)

        try await Task.sleep(for: .milliseconds(100))
        #expect(receiver.connectionCount == 1)
    }

    @Test func choosingTheSessionsOwnSpeakerLeavesItsControlsAlone() async {
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useSessionHost("192.0.2.10")
        state.calls = []

        await choose(1, at: "192.0.2.10", on: service, state: state)

        #expect(!state.calls.contains { $0.hasPrefix("setPowerControlHost") })
    }

    @Test func aReceiverOtherThanTheSessionsNeverWakesTheSession() async throws {
        let receiver = try FakeReceiver()
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(try await receiver.start())
        await service.useSessionHost("192.0.2.10")
        defer { receiver.stop() }
        await choose(2, at: "127.0.0.1", on: service, state: state)

        await #expect(throws: HEOSServiceError.self) {
            try await service.ensureConnected()
        }
        #expect(!receiver.received.contains("PWON"))
    }

    @Test func choosingASpeakerReadsItsPlayback() async throws {
        let state = MockStateUpdater()
        state.selectedPlayerID = 1
        let transport = SpeakerTransport()
        let connection = HEOSConnection(transport: transport)
        try await connection.connect(host: "test", port: 1255)
        await waitUntil { await transport.isReceiving }
        let service = HEOSService(stateUpdater: state)
        await service.useServices(connection)
        await service.useLiveConnection(connection)
        await service.useAVRPort(1)

        await choose(1, at: "", on: service, state: state)

        #expect(state.snapshot?.media.song == "Song 1")
        #expect(state.snapshot?.volume == 3)
        await connection.disconnect()
    }

    @Test func aChoiceOvertakenByAnotherShowsNothingAndMovesNothing() async throws {
        let receiver = try FakeReceiver()
        let state = MockStateUpdater()
        let transport = SpeakerTransport()
        let connection = HEOSConnection(transport: transport)
        try await connection.connect(host: "test", port: 1255)
        await waitUntil { await transport.isReceiving }
        let service = HEOSService(stateUpdater: state)
        await service.useServices(connection)
        await service.useLiveConnection(connection)
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }
        state.selectedPlayerID = 9

        await service.selectPlayer(pid: 1, host: "127.0.0.1")

        #expect(state.snapshot == nil)
        #expect(state.powerControlHost == nil)
        #expect(receiver.connectionCount == 0)
        await connection.disconnect()
    }

    /// Suspended or reconnecting, every read would fail and show a stopped, silent, empty player.
    @Test func choosingASpeakerWithoutALiveConnectionReadsNothing() async throws {
        let state = MockStateUpdater()
        let transport = SpeakerTransport()
        let connection = HEOSConnection(transport: transport)
        let service = HEOSService(stateUpdater: state)
        await service.useServices(connection)
        await service.useAVRPort(1)

        await choose(1, at: "", on: service, state: state)

        #expect(state.snapshot == nil)
    }

    @Test func twoReceiverChangesNeverRunAtOnce() async throws {
        let receiver = try FakeReceiver()
        let service = HEOSService(stateUpdater: MockStateUpdater())
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }
        let gate = Gate()
        let started = Recorder()
        await service.useOnControlsChange { change in
            await started.add(change)
            await gate.holdFirst()
        }

        async let first: Void = service.pointControls(at: "127.0.0.1")
        await waitUntil { await gate.isHolding }
        async let second: Void = service.pointControls(at: "localhost")
        try await Task.sleep(for: .milliseconds(100))
        let whileHeld = await started.changes
        await gate.release()
        _ = await (first, second)

        #expect(whileHeld == [.attach("127.0.0.1")])
        let all = await started.changes
        #expect(all == [.attach("127.0.0.1"), .attach("localhost")])
    }

    @Test func theLastReceiverChosenWinsWhileAnEarlierOneIsStillConnecting() async throws {
        let receiver = try FakeReceiver()
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }
        let gate = Gate()
        await service.useAfterAVRConnect { await gate.holdFirst() }

        async let first: Void = service.pointControls(at: "127.0.0.1")
        await waitUntil { await gate.isHolding }
        async let second: Void = service.pointControls(at: "localhost")
        try await Task.sleep(for: .milliseconds(50))
        await gate.release()
        _ = await (first, second)

        let host = await service.avrHost
        let controlled = await service.controlledAVR
        #expect(host == "localhost")
        #expect(controlled != nil)
        #expect(state.powerControlHost == "localhost")
        try await Task.sleep(for: .milliseconds(200))
        #expect(receiver.received.filter { $0 == "PW?" }.count == 1)
    }

    @Test func aReceiverStillConnectingStaysClosedAfterDisconnect() async throws {
        let receiver = try FakeReceiver()
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }
        let gate = Gate()
        await service.useAfterAVRConnect { await gate.holdFirst() }

        async let slow: Void = service.pointControls(at: "127.0.0.1")
        await waitUntil { await gate.isHolding }
        async let leaving: Void = service.disconnect()
        try await Task.sleep(for: .milliseconds(50))
        await gate.release()
        _ = await (slow, leaving)

        let client = await service.avrClient
        #expect(client == nil)
        #expect(state.powerControlHost == nil)
        #expect(!receiver.received.contains("PW?"))
    }

    @Test func aSpeakerChosenDuringDisconnectOpensNothing() async throws {
        let receiver = try FakeReceiver()
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }
        let gate = Gate()
        await service.useAfterAVRConnect { await gate.holdFirst() }
        async let slow: Void = service.pointControls(at: "127.0.0.1")
        await waitUntil { await gate.isHolding }

        async let leaving: Void = service.disconnect()
        try await Task.sleep(for: .milliseconds(50))
        async let late: Void = service.pointControls(at: "localhost")
        try await Task.sleep(for: .milliseconds(50))
        await gate.release()
        _ = await (slow, leaving, late)

        let client = await service.avrClient
        #expect(client == nil)
        #expect(receiver.connectionCount == 1)
    }

    /// The receiver repeats the zones it already reported, so they used to stay hidden after Disconnect.
    @Test func zonesComeBackAfterDisconnectingAndChoosingTheSameReceiver() async throws {
        let receiver = try FakeReceiver(answers: ["PW?": "PWON", "ZM?": "ZMON", "Z2?": "Z2ON"])
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }
        await choose(2, at: "127.0.0.1", on: service, state: state)
        await waitUntil { state.receiverZones?.zone2On == true }

        await service.disconnect()
        #expect(state.receiverZones == nil)
        await service.useSessionHost("192.0.2.10")
        await choose(2, at: "127.0.0.1", on: service, state: state)

        await waitUntil { state.receiverZones?.zone2On == true }
    }

    /// A reconnect reopens the same receiver: its power button and volume cap stay on screen meanwhile.
    @Test func reopeningTheSameReceiverKeepsItsButtonShown() async throws {
        let receiver = try FakeReceiver(answers: ["PW?": "PWON", "ZM?": "ZMON"])
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }
        await choose(2, at: "127.0.0.1", on: service, state: state)
        await waitUntil { state.receiverZones != nil }
        state.calls = []

        await service.changeControls(.attach("127.0.0.1"))

        #expect(!state.calls.contains("setPowerControlHost:nil"))
        #expect(!state.calls.contains("setMaxVolume:-1"))
        #expect(state.powerControlHost == "127.0.0.1")
        #expect(state.receiverZones != nil)
    }

    @Test func aLineFromAReceiverAlreadyLeftIsDropped() async {
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        let left = AVRControlClient()
        await service.useAVRClient(AVRControlClient())

        let kept = await service.receive("MVMAX 50", from: left)
        _ = await service.receive("PWSTANDBY", from: left)

        #expect(!kept)
        #expect(state.maxVolume == nil)
        #expect(!state.calls.contains { $0.hasPrefix("setPowerState") })
    }

    /// The app cancels a selection when another one replaces it; one that nothing replaced still finishes.
    @Test func aCancelledCallerStillGetsTheReceiverItAskedFor() async throws {
        let receiver = try FakeReceiver()
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }

        let caller = Task { await service.pointControls(at: "127.0.0.1") }
        caller.cancel()
        await caller.value

        await waitUntil { state.powerControlHost == "127.0.0.1" }
        #expect(!state.nonFatalReports.contains { $0.source == "avr.connect" })
    }

    @Test func aChoiceMadeAfterDisconnectOpensNothing() async throws {
        let receiver = try FakeReceiver()
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }
        await service.disconnect()

        await choose(2, at: "127.0.0.1", on: service, state: state)

        #expect(receiver.connectionCount == 0)
    }

    @Test func zone2VolumeGoesThroughToTheReceiver() async throws {
        let receiver = try FakeReceiver()
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }
        await choose(2, at: "127.0.0.1", on: service, state: state)

        try await service.setZone2Volume(7)

        await waitUntil { receiver.received.contains("Z207") }
    }

    @Test func aZone2LevelStillWaitingIsDroppedWhenAnotherSpeakerIsChosen() async throws {
        let receiver = try FakeReceiver()
        let state = MockStateUpdater()
        let service = HEOSService(stateUpdater: state)
        await service.useAVRPort(try await receiver.start())
        defer { receiver.stop() }
        await choose(2, at: "127.0.0.1", on: service, state: state)
        try await service.setZone2Volume(10)
        await waitUntil { receiver.received.contains("Z210") }
        try await service.setZone2Volume(30)

        await service.pointControls(at: "localhost")
        await waitUntil { receiver.connectionCount == 2 && state.powerControlHost == "localhost" }
        try await Task.sleep(for: .milliseconds(500))

        #expect(receiver.received.contains("Z210"))
        #expect(!receiver.received.contains("Z230"))
    }

    private func choose(_ pid: Int, at host: String, on service: HEOSService, state: MockStateUpdater) async {
        state.selectedPlayerID = pid
        await service.selectPlayer(pid: pid, host: host)
    }

    private func waitUntil(
        timeout: Duration = .seconds(5), sourceLocation: SourceLocation = #_sourceLocation, _ condition: () async -> Bool
    ) async {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("Condition not met within \(timeout)", sourceLocation: sourceLocation)
    }
}

extension HEOSService {
    /// A session on another device, its receiver answering on `port` of the loopback.
    func useAVRPort(_ port: Int) {
        avrPort = port
        avrTimeout = .milliseconds(300)
        if sessionHost == nil { sessionHost = "192.0.2.10" }
    }

    func useSessionHost(_ host: String) {
        sessionHost = host
    }

    func useLiveConnection(_ connection: HEOSConnection) {
        self.connection = connection
    }

    func useAfterAVRConnect(_ hook: @escaping @Sendable () async -> Void) {
        afterAVRConnect = hook
    }

    func useOnControlsChange(_ hook: @escaping @Sendable (ControlsChange) async -> Void) {
        onControlsChange = hook
    }

    func useAVRClient(_ client: AVRControlClient) {
        avrClient = client
    }
}

actor Recorder {
    private(set) var changes: [ControlsChange] = []

    func add(_ change: ControlsChange) {
        changes.append(change)
    }
}

/// Holds the first caller until released; later callers pass straight through.
actor Gate {
    private var waiter: CheckedContinuation<Void, Never>?
    private var used = false
    private(set) var isHolding = false

    func holdFirst() async {
        guard !used else { return }
        used = true
        isHolding = true
        await withCheckedContinuation { waiter = $0 }
    }

    func release() {
        isHolding = false
        waiter?.resume()
        waiter = nil
    }
}

@Suite("The speaker chosen at connect")
struct InitialSelectionTests {
    @Test func aRememberedSpeakerAtAnotherAddressGetsTheControls() async {
        let service = await HEOSService(stateUpdater: MockStateUpdater())
        await service.useSessionHost("192.0.2.10")

        await service.followAddress(of: Player(pid: 2, name: "Lounge", ip: "192.0.2.20"))

        let controls = await service.controlsHost
        #expect(controls == "192.0.2.20")
    }

    @Test func theSessionsOwnSpeakerLeavesTheControlsOnTheSession() async {
        let service = await HEOSService(stateUpdater: MockStateUpdater())
        await service.useSessionHost("192.0.2.10")
        await service.followAddress(of: Player(pid: 2, name: "Lounge", ip: "192.0.2.20"))

        await service.followAddress(of: Player(pid: 1, name: "Kitchen", ip: "192.0.2.10"))

        let controls = await service.controlsHost
        #expect(controls == nil)
    }

    @Test @MainActor func choosingASpeakerMakesItTheOneAReconnectRestores() async {
        let state = MockStateUpdater()
        state.selectedPlayerID = 7
        let service = HEOSService(stateUpdater: state)
        await service.useSessionHost("192.0.2.10")

        await service.selectPlayer(pid: 7, host: "")

        let pid = await service.connectionCoordinator.lastPlayerID
        #expect(pid == 7)
    }

    /// A reconnect used to fold a chosen group member into its leader, and power then went to the leader's receiver.
    @Test @MainActor func aChosenGroupMemberStaysChosenAcrossAReconnect() async {
        let state = MockStateUpdater()
        state.selectedPlayerID = 2
        let service = HEOSService(stateUpdater: state)
        await service.useSessionHost("192.0.2.10")
        await service.selectPlayer(pid: 2, host: "")
        let players = [Player(pid: 1, name: "Study", ip: "192.0.2.10"), Player(pid: 2, name: "Lounge", ip: "192.0.2.20")]

        let chosen = await service.chosenPlayer(in: players)

        #expect(chosen?.pid == 2)
    }
}
