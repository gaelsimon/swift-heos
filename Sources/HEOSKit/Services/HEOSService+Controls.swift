import Foundation

/// What the receiver and UPnP clients should do: open on an address, or close.
enum ControlsChange: Sendable, Equatable {
    case attach(String)
    case detach
}

extension HEOSService {
    /// The one way the receiver (port 23) and UPnP clients change: one change at a time, each waiting for the
    /// one before it, and a newer one cancelling those not finished. Selection, connect, reconnect, suspend
    /// and disconnect all come through here, so none of them sees another half done.
    func changeControls(_ change: ControlsChange) async {
        let previous = controlsChange
        previous?.cancel()
        let next = Task {
            await previous?.value
            guard !Task.isCancelled else { return }
            await self.perform(change)
        }
        controlsChange = next
        await next.value
    }

    private func perform(_ change: ControlsChange) async {
        await onControlsChange(change)
        // Reopening the same receiver (a reconnect) keeps its power button and volume cap on screen meanwhile.
        let reopening = change == .attach(avrHost ?? "")
        await closeControls(keepingWhatIsShown: reopening)
        guard case .attach(let host) = change, !Task.isCancelled else { return }
        // Before the AVR connection, which can wait its whole timeout on a speaker without port 23.
        connectUPnP(host: host)
        await connectAVR(host: host)
    }

    /// Silences the receiver first, so neither its buffered lines nor a pending Zone 2 level reach the next one.
    private func closeControls(keepingWhatIsShown: Bool) async {
        // Before any await: a line the old listener still drains must already fail the `receive` check.
        let old = avrClient
        avrClient = nil
        avrEventTask?.cancel()
        avrEventTask = nil
        await zone2VolumeThrottle.cancel()
        await old?.disconnect()
        volumeLimitTask?.cancel()
        volumeLimitTask = nil
        if let old = upnpACT { Task { await old.invalidateSession() } }
        upnpACT = nil
        if let old = upnpTransport { Task { await old.invalidateSession() } }
        upnpTransport = nil
        guard !keepingWhatIsShown else { return }
        await stateUpdater.setPowerControlHost(nil)
        await stateUpdater.setMaxVolume(nil)
    }
}
