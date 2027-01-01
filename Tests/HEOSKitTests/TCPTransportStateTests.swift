import Testing
import Network
@testable import HEOSKit

@Suite("TCPTransport Connection State Tests")
struct TCPTransportStateTests {

    @Test func waitingCountsAsADisconnection() {
        #expect(TCPTransport.isDisconnection(.waiting(NWError.posix(.ENETDOWN))))
    }

    @Test func failedCountsAsADisconnection() {
        #expect(TCPTransport.isDisconnection(.failed(NWError.posix(.ECONNRESET))))
    }

    @Test func readyIsNotADisconnection() {
        #expect(TCPTransport.isDisconnection(.ready) == false)
    }

    @Test func preparingIsNotADisconnection() {
        #expect(TCPTransport.isDisconnection(.preparing) == false)
    }

    /// A cancel is our own `disconnect()`; treating it as a drop would kick off a reconnection.
    @Test func cancelledIsNotADisconnection() {
        #expect(TCPTransport.isDisconnection(.cancelled) == false)
    }

    /// 192.0.2.1 is reserved for documentation: nothing ever answers there.
    @Test func aHostThatNeverAnswersIsGivenUpAtTheTimeout() async {
        let transport = TCPTransport(connectTimeout: .milliseconds(300))
        let started = ContinuousClock.now
        await #expect(throws: (any Error).self) {
            try await transport.connect(host: "192.0.2.1", port: 1255)
        }
        #expect(ContinuousClock.now - started < .seconds(5))
    }
}
