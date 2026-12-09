import Foundation
import NeosDomain
import os

// MARK: - Player Selection

/// Picks the default player: cached choice if still present, else the player at the address
/// connected to, else a standalone speaker over an AVR zone. Grouped members collapse to their
/// leader so a pair is never picked.
func preferredPlayer(from players: [Player], groups: [SpeakerGroup], cachedPID: Int?, host: String? = nil) -> Player? {
    guard !players.isEmpty else { return nil }

    // Never default to a stereo pair/group member; pick from the collapsed (leader) list.
    let collapsed = players.collapsingGroups(groups)
    let pool = collapsed.isEmpty ? players : collapsed

    let wantedPID = cachedPID ?? players.first(where: { !$0.ip.isEmpty && $0.ip == host })?.pid
    if let wantedPID {
        let resolvedPID = groups.leaderPID(for: wantedPID)
        if let wanted = pool.first(where: { $0.pid == resolvedPID }) {
            return wanted
        }
    }

    // Prefer standalone speakers (lineout == 0) over AVR zones
    if let standalone = pool.first(where: { $0.lineout == 0 }) {
        return standalone
    }

    return pool.first
}

// MARK: - Lifecycle & State Loading

extension HEOSService {

    /// Drops the socket but keeps the target and the discovery, so `resume()` brings the session back.
    public func suspend() async {
        guard await connectionCoordinator.lastHost != nil else { return }
        await tearDownSession()
        await stateUpdater.setConnectionState(.reconnecting)
        HEOSLogger.service.info("Suspended")
    }

    /// A dropped connection keeps its dead `HEOSConnection`, so reconnecting must not read as healthy.
    static func shouldResume(hasTarget: Bool, hasConnection: Bool, isReconnecting: Bool) -> Bool {
        hasTarget && (!hasConnection || isReconnecting)
    }

    /// Wake or a restored network: retry the suspended target now instead of waiting out the backoff.
    public func resume() async {
        let hasTarget = await connectionCoordinator.lastHost != nil
        let isReconnecting = await connectionCoordinator.isReconnecting
        guard Self.shouldResume(hasTarget: hasTarget, hasConnection: connection != nil, isReconnecting: isReconnecting)
        else { return }
        HEOSLogger.service.info("Resuming")
        await connectionCoordinator.retryNow { [weak self] host, port, cachedPlayerID in
            try await self?.connect(host: host, port: port, cachedPlayerID: cachedPlayerID)
        }
    }

    /// Closes the socket and everything hanging off it, leaving discovery and the target alone.
    func tearDownSession() async {
        eventTask?.cancel()
        eventTask = nil
        await eventRouter?.cancelPendingFetches()
        await connectionCoordinator.cancelReconnection()
        await resetVolumeThrottles()
        await changeControls(.detach)
        await connection?.disconnect()
        connection = nil
        await searchChannel?.close()
        searchChannel = nil
    }

    /// Runs inside `changeControls` only, after the previous clients were closed.
    func connectUPnP(host: String) {
        do {
            upnpTransport = try UPnPAVTransportClient(host: host)
            HEOSLogger.upnp.info("UPnP AVTransport client ready for \(host):60006")
        } catch {
            HEOSLogger.upnp.warning("UPnP AVTransport setup failed: \(error.localizedDescription)")
            self.upnpTransport = nil
        }

        do {
            let actClient = try UPnPACTClient(host: host)
            self.upnpACT = actClient
            volumeLimitTask = Task { await self.queryVolumeLimit(actClient) }
        } catch {
            HEOSLogger.upnp.warning("UPnP ACT setup failed: \(error.localizedDescription)")
            self.upnpACT = nil
        }
    }

    func queryVolumeLimit(_ client: UPnPACTClient) async {
        do {
            let limit = try await client.getVolumeLimit()
            guard !Task.isCancelled else { return }
            HEOSLogger.upnp.info("Volume limit from ACT: \(limit)")
            await stateUpdater.setMaxVolume(limit)
        } catch {
            guard !Task.isCancelled else { return }
            HEOSLogger.upnp.debug("ACT GetVolumeLimit unavailable: \(error.localizedDescription)")
        }
    }

    /// Runs inside `changeControls` only, so no other receiver change can interleave with it.
    func connectAVR(host: String) async {
        if host != avrHost {
            avrPower = AVRPower()
            avrHost = host
            await stateUpdater.setReceiverZones(nil)
        }
        let client = AVRControlClient()
        do {
            try await client.connect(host: host, port: avrPort, timeout: avrTimeout)
            await afterAVRConnect()
            guard !Task.isCancelled else {
                await client.disconnect()
                return
            }
            self.avrClient = client
            await stateUpdater.setPowerControlHost(host)
            // What was learned before: the receiver's answers below may repeat it and so change nothing.
            await stateUpdater.setReceiverZones(avrPower.zones)

            // Start event listener FIRST (the sole reader on the connection)
            startAVREventListening(client)

            // Query power state; response flows through the event stream
            do {
                try await client.queryPower()
                try await client.queryMainZone()
                try await client.send("Z2?")
                try await client.send("Z2MU?")
            } catch {
                await stateUpdater.reportNonFatal(source: "avr.queryPower", message: error.localizedDescription)
            }

        } catch {
            await client.disconnect()
            // Superseded by a newer change: that one publishes its own state.
            guard !Task.isCancelled else { return }
            HEOSLogger.avr.warning("AVR connection failed (power control unavailable): \(error.localizedDescription)")
            await stateUpdater.reportNonFatal(source: "avr.connect", message: error.localizedDescription)
            await stateUpdater.setPowerControlHost(nil)
        }
    }

    func startAVREventListening(_ client: AVRControlClient) {
        avrEventTask = Task {
            do {
                for try await message in client.receiveStream() {
                    guard await receive(message, from: client) else { break }
                }
            } catch {
                HEOSLogger.avr.warning("AVR event stream ended: \(error.localizedDescription)")
            }
        }
    }

    /// A line already buffered from a receiver the controls have left is dropped; returns false once it has been left.
    @discardableResult
    func receive(_ message: String, from client: AVRControlClient) async -> Bool {
        guard avrClient === client else { return false }
        if let heosMax = AVRControlClient.parseMaxVolume(from: message) {
            HEOSLogger.avr.info("AVR max volume: \(message) → HEOS cap: \(heosMax)")
            await stateUpdater.setMaxVolume(heosMax)
        } else {
            await applyAVRLine(message)
        }
        return true
    }

    func ensureConnected() async throws {
        let reconnecting = await connectionCoordinator.isReconnecting
        if connection != nil, !reconnecting {
            return
        }

        // Auto wake-up: if amp is in standby but AVR is reachable, power on and wait. Only the session's own
        // receiver brings the session back.
        guard let avrClient, avrHost == sessionHost, await avrClient.isConnected, !isWakingUp else {
            throw HEOSServiceError.notConnected
        }

        isWakingUp = true
        defer { isWakingUp = false }

        HEOSLogger.avr.info("Auto-powering on amp for pending command...")
        try await avrClient.powerOn()
        await applyAVRLine("PWON")

        // Poll for HEOS reconnection (amp boot takes 3-15s)
        let deadline = ContinuousClock.now + .seconds(15)
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(500))
            let stillReconnecting = await connectionCoordinator.isReconnecting
            if connection != nil, !stillReconnecting {
                HEOSLogger.avr.info("Amp powered on, HEOS reconnected")
                return
            }
        }

        throw HEOSServiceError.notConnected
    }

    /// The speaker chosen in this session, as it is: a group member stays a member across a reconnect.
    func chosenPlayer(in players: [Player]) -> Player? {
        chosenPID.flatMap { pid in players.first { $0.pid == pid } }
    }

    func ensurePoweredOn() async throws {
        guard let avrClient = controlledAVR, await avrClient.isConnected else { return }
        // The whole unit: a receiver playing in Zone 2 with its main zone off is already on.
        if !avrPower.unitOn {
            HEOSLogger.avr.info("Auto-powering on amp for play action...")
            try await avrClient.powerOn()
            await applyAVRLine("PWON")
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    func applyAVRLine(_ line: String) async {
        let zones = avrPower.zones
        if let shown = avrPower.apply(line) {
            await stateUpdater.setPowerState(shown)
        }
        if avrPower.zones != zones {
            await stateUpdater.setReceiverZones(avrPower.zones)
        }
    }

    /// One command per target per interval: the speaker firmware is not built for a 10 Hz stream.
    static let volumeThrottleInterval: Duration = .milliseconds(300)

    /// Returns the throttle for one player, creating it lazily so each pid debounces independently.
    func volumeThrottle(for pid: Int) -> Throttle<Int> {
        if let throttle = volumeThrottles[pid] { return throttle }
        let throttle = Throttle<Int>(interval: Self.volumeThrottleInterval, action: { [weak self] level in
            try await self?.playerService?.setVolume(pid: pid, level: level)
        }, onError: { [weak self] error in
            guard let self else { return }
            await self.stateUpdater.reportNonFatal(source: "volumeThrottle", message: error.localizedDescription)
        })
        volumeThrottles[pid] = throttle
        return throttle
    }

    /// Returns the throttle for one group, creating it lazily so each gid debounces independently.
    func groupVolumeThrottle(for gid: Int) -> Throttle<Int> {
        if let throttle = groupVolumeThrottles[gid] { return throttle }
        let throttle = Throttle<Int>(interval: Self.volumeThrottleInterval, action: { [weak self] level in
            try await self?.groupService?.setGroupVolume(gid: gid, level: level)
        }, onError: { [weak self] error in
            guard let self else { return }
            await self.stateUpdater.reportNonFatal(source: "groupVolumeThrottle", message: error.localizedDescription)
        })
        groupVolumeThrottles[gid] = throttle
        return throttle
    }

    func resetVolumeThrottles() async {
        for throttle in volumeThrottles.values { await throttle.cancel() }
        for throttle in groupVolumeThrottles.values { await throttle.cancel() }
        volumeThrottles.removeAll()
        groupVolumeThrottles.removeAll()
    }

    func loadInitialState(cachedPlayerID: Int? = nil) async {
        if let cachedPID = cachedPlayerID {
            // Fast path: fire all 10 queries in a single parallel burst
            await loadAllStateParallel(cachedPID: cachedPID)
        } else {
            // No cached PID: two-phase approach (need PID from getPlayers first)
            await loadStateTwoPhase()
        }
    }

    func loadAllStateParallel(cachedPID: Int) async {
        // 9 commands fired concurrently; queue is deferred to avoid starvation
        // when HomeViewModel's browse storm starts after setMusicSources.
        async let playersResult = { [playerService] in try? await playerService?.getPlayers() }()
        async let groupsResult = { [groupService] in try? await groupService?.getGroups() }()
        async let sourcesResult = { [browseService] in try? await browseService?.getMusicSources() }()
        async let accountResult = Self.account(from: systemService)
        async let playStateResult = { [playerService] in try? await playerService?.getPlayState(pid: cachedPID) }()
        async let mediaAndOptionsResult = { [playerService] in try? await playerService?.getNowPlayingMedia(pid: cachedPID) }()
        async let volumeResult = { [playerService] in try? await playerService?.getVolume(pid: cachedPID) }()
        async let mutedResult = { [playerService] in try? await playerService?.getMute(pid: cachedPID) }()
        async let playModeResult = { [playerService] in try? await playerService?.getPlayMode(pid: cachedPID) }()

        // Phase 1: UI-critical state; apply as soon as available so the sidebar
        // renders sources without waiting for slower queries (account, queue).
        // Left optional: a failed fetch must not read as "no players" or "no groups", which would empty the
        // sidebar and un-collapse a stereo pair until the next players_changed or groups_changed.
        let fetchedPlayers = await playersResult
        let fetchedGroups = await groupsResult
        let sources = await sourcesResult
        let players = fetchedPlayers ?? []

        if let fetchedPlayers { await stateUpdater.setPlayers(fetchedPlayers) }
        if let fetchedGroups { await stateUpdater.setGroups(fetchedGroups) }
        if let sources { await stateUpdater.setMusicSources(sources) }

        // Non-blocking: classify pairs vs multi-room groups over UPnP and expand the latter.
        if let fetchedPlayers {
            Task { await self.refreshGroupTopology(groups: fetchedGroups, players: fetchedPlayers) }
        }
        Task { [groupService, stateUpdater] in await groupService?.pushLevels(of: fetchedGroups ?? [], to: stateUpdater) }

        // Phase 2: remaining global state (account check may hit cloud servers)
        if case .success(let signedInUser) = await accountResult {
            await stateUpdater.setSignedInUser(signedInUser)
        }
        if sources == nil { await retryMusicSources() }

        let host = await connectionCoordinator.lastHost
        guard let preferred = chosenPlayer(in: players)
            ?? preferredPlayer(from: players, groups: fetchedGroups ?? [], cachedPID: cachedPID, host: host) else {
            HEOSLogger.service.warning("getPlayers returned empty during parallel load; skipping player state")
            return
        }

        let resolvedPID = preferred.pid
        await connectionCoordinator.updateLastPlayerID(resolvedPID)
        await stateUpdater.setSelectedPlayerID(resolvedPID)
        followAddress(of: preferred)

        // Phase 3: player-specific state
        if resolvedPID != cachedPID {
            // PID changed; re-fetch player state with correct PID
            HEOSLogger.service.info("Cached PID \(cachedPID) stale, reloading for \(resolvedPID)")
            await loadPlayerState(pid: resolvedPID)
        } else {
            // Cached PID was correct; apply the results we already have
            let playState = await playStateResult ?? .stop
            let mediaAndOptions = await mediaAndOptionsResult
            let media = mediaAndOptions?.media ?? NowPlayingMedia()
            let nowPlayingOptions = mediaAndOptions?.options ?? []
            let volume = await volumeResult ?? 0
            let muted = await mutedResult ?? false
            let playMode = await playModeResult

            let snapshot = PlayerSnapshot(
                playState: playState,
                media: media,
                volume: volume,
                muted: muted,
                repeatMode: playMode?.repeat ?? .off,
                shuffleMode: playMode?.shuffle ?? .off,
                queue: nil,
                nowPlayingOptions: nowPlayingOptions
            )
            await apply(snapshot: snapshot)
        }

        // Phase 4: Queue; fetched after player state is applied so it doesn't
        // compete with the browse storm triggered by setMusicSources above.
        if let queue = try? await playerService?.getQueue(pid: resolvedPID) {
            await stateUpdater.setQueue(queue)
        }
    }

    func loadStateTwoPhase() async {
        async let playersResult = { [playerService] in try? await playerService?.getPlayers() }()
        async let groupsResult = { [groupService] in try? await groupService?.getGroups() }()
        async let sourcesResult = { [browseService] in try? await browseService?.getMusicSources() }()
        async let accountResult = Self.account(from: systemService)

        // Apply UI-critical state first without waiting for account check
        // Left optional: a failed fetch must not read as "no players" or "no groups", which would empty the
        // sidebar and un-collapse a stereo pair until the next players_changed or groups_changed.
        let fetchedPlayers = await playersResult
        let fetchedGroups = await groupsResult
        let sources = await sourcesResult
        let players = fetchedPlayers ?? []

        if let fetchedPlayers { await stateUpdater.setPlayers(fetchedPlayers) }
        if let fetchedGroups { await stateUpdater.setGroups(fetchedGroups) }
        if let sources { await stateUpdater.setMusicSources(sources) }

        // Non-blocking: classify pairs vs multi-room groups over UPnP and expand the latter.
        if let fetchedPlayers {
            Task { await self.refreshGroupTopology(groups: fetchedGroups, players: fetchedPlayers) }
        }
        Task { [groupService, stateUpdater] in await groupService?.pushLevels(of: fetchedGroups ?? [], to: stateUpdater) }

        if case .success(let signedInUser) = await accountResult {
            await stateUpdater.setSignedInUser(signedInUser)
        }
        if sources == nil { await retryMusicSources() }

        let host = await connectionCoordinator.lastHost
        if let player = chosenPlayer(in: players)
            ?? preferredPlayer(from: players, groups: fetchedGroups ?? [], cachedPID: nil, host: host) {
            await connectionCoordinator.updateLastPlayerID(player.pid)
            await stateUpdater.setSelectedPlayerID(player.pid)
            followAddress(of: player)
            await loadPlayerState(pid: player.pid)
        }
    }

    /// `.success(nil)` is the speaker saying nobody is signed in; a failed request says nothing about the account.
    static func account(from systemService: SystemService?) async -> Result<String?, any Error> {
        guard let systemService else { return .failure(HEOSServiceError.notConnected) }
        do {
            return .success(try await systemService.checkAccount())
        } catch {
            return .failure(error)
        }
    }

    // A device busy with the connect burst can refuse the sources request; asked alone, it answers.
    func retryMusicSources() async {
        guard let browseService else { return }
        do {
            let sources = try await browseService.getMusicSources()
            await stateUpdater.setMusicSources(sources)
        } catch {
            await stateUpdater.reportNonFatal(source: "connect.sources", message: error.localizedDescription)
        }
    }

    func loadPlayerState(pid: Int) async {
        let snapshot = await fetchPlayerSnapshot(pid: pid)
        await apply(snapshot: snapshot)
    }

    func fetchPlayerSnapshot(pid: Int) async -> PlayerSnapshot {
        // Fire all 6 player queries concurrently; each has a unique command path
        // so HEOSConnection's FIFO matching handles them correctly.
        // Each wrapped in try? so one failure doesn't cancel siblings.
        async let playStateResult = { [playerService] in try? await playerService?.getPlayState(pid: pid) }()
        async let mediaAndOptionsResult = { [playerService] in try? await playerService?.getNowPlayingMedia(pid: pid) }()
        async let volumeResult = { [playerService] in try? await playerService?.getVolume(pid: pid) }()
        async let mutedResult = { [playerService] in try? await playerService?.getMute(pid: pid) }()
        async let playModeResult = { [playerService] in try? await playerService?.getPlayMode(pid: pid) }()
        async let queueResult = { [playerService] in try? await playerService?.getQueue(pid: pid) }()

        let playState = await playStateResult ?? .stop
        let mediaAndOptions = await mediaAndOptionsResult
        let media = mediaAndOptions?.media ?? NowPlayingMedia()
        let nowPlayingOptions = mediaAndOptions?.options ?? []
        let volume = await volumeResult ?? 0
        let muted = await mutedResult ?? false
        let playMode = await playModeResult
        let queue = await queueResult ?? []

        return PlayerSnapshot(
            playState: playState,
            media: media,
            volume: volume,
            muted: muted,
            repeatMode: playMode?.repeat ?? .off,
            shuffleMode: playMode?.shuffle ?? .off,
            queue: queue,
            nowPlayingOptions: nowPlayingOptions
        )
    }

    func apply(snapshot: PlayerSnapshot) async {
        await stateUpdater.applyPlayerSnapshot(snapshot)
    }

    /// Reclassifies after a groups_changed, on freshly read players: a speaker that just left a
    /// group may have changed address.
    func refreshGroupTopology(groups: [SpeakerGroup]) async {
        let players = (try? await playerService?.getPlayers()) ?? []
        await refreshGroupTopology(groups: groups, players: players)
    }

    /// Asks every player over UPnP which seat it holds: the channels tell plain multi-room groups
    /// from pairs, and a pair the CLI lists as one player still gets its room name. Best-effort: a
    /// failed query leaves the group collapsed. `groups` is nil when the fetch failed; an empty list
    /// is authoritative and clears the pair caches.
    func refreshGroupTopology(groups: [SpeakerGroup]?, players: [Player]) async {
        guard let groups else { return }
        let memberships = await pairMemberships(of: players)
        await stateUpdater.setPairMemberships(memberships)
        guard !groups.isEmpty else {
            await stateUpdater.setMultiRoomGroups([])
            return
        }
        let channels = memberships.mapValues(\.channel)
        await stateUpdater.setMultiRoomGroups(
            groups.multiRoomGroupIDs(channelsByPID: channels),
            unconfirmed: groups.unclassifiedGroupIDs(channelsByPID: channels)
        )
        await stateUpdater.setZoneNames(zoneNames(of: groups, players: players))
    }

    /// Asks each group's leader what its zone is called; a device that answers nothing names nothing.
    func zoneNames(of groups: [SpeakerGroup], players: [Player]) async -> [Int: String] {
        let reader = zoneNameReader
        let leaders = groups.compactMap { group -> (Int, String)? in
            guard let pid = group.leader?.pid,
                  let host = players.first(where: { $0.pid == pid })?.ip, !host.isEmpty else { return nil }
            return (group.gid, host)
        }
        return await withTaskGroup(of: (Int, String?).self) { tasks in
            for (gid, host) in leaders {
                tasks.addTask { (gid, await reader(host)) }
            }
            var names: [Int: String] = [:]
            for await (gid, name) in tasks {
                if let name, !name.isEmpty { names[gid] = name }
            }
            return names
        }
    }

    private func pairMemberships(of players: [Player]) async -> [Int: PairMembership] {
        let reader = pairMembershipReader
        return await withTaskGroup(of: (Int, PairMembership?).self) { group in
            for player in players where !player.ip.isEmpty {
                group.addTask { (player.pid, await reader(player.ip)) }
            }
            var memberships: [Int: PairMembership] = [:]
            for await (pid, membership) in group {
                if let membership { memberships[pid] = membership }
            }
            return memberships
        }
    }

    func startEventListening() {
        guard let connection, let eventRouter else { return }

        eventTask = Task {
            for await event in await connection.makeEventStream() {
                await eventRouter.handle(event)
            }
            // Stream ended; only reconnect if not intentionally disconnected
            guard !Task.isCancelled else { return }
            await handleConnectionLost()
        }
    }

    func handleConnectionLost() async {
        HEOSLogger.service.warning("Connection lost")
        // Reconnecting, not disconnected: the UI keeps the session on screen while we retry.
        await stateUpdater.setConnectionState(.reconnecting)
        await connectionCoordinator.startReconnection { [weak self] host, port, cachedPlayerID in
            try await self?.connect(host: host, port: port, cachedPlayerID: cachedPlayerID)
        }
    }

    func requirePlayerService() throws -> PlayerService {
        guard let playerService else { throw HEOSServiceError.notConnected }
        return playerService
    }

    func requireGroupService() throws -> GroupService {
        guard let groupService else { throw HEOSServiceError.notConnected }
        return groupService
    }

    func requireBrowseService() throws -> BrowseService {
        guard let browseService else { throw HEOSServiceError.notConnected }
        return browseService
    }

    func requireSystemService() throws -> SystemService {
        guard let systemService else { throw HEOSServiceError.notConnected }
        return systemService
    }
}
