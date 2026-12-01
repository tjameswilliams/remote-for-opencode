import XCTest
@testable import RemoteKit

final class UDPSocketTests: XCTestCase {
    /// The listener asks for the port it had last launch, so a restart keeps
    /// the endpoint the phone already proved.
    func testBindsThePreferredPortWhenItIsFree() throws {
        let first = try UDPSocket()
        let port = first.localPort()
        XCTAssertNotEqual(port, 0)
        first.close()

        let second = try UDPSocket(preferredPort: port)
        XCTAssertEqual(second.localPort(), port)
        second.close()
    }

    /// A taken port (a second copy of the app, say) must not stop the
    /// listener from coming up at all.
    func testFallsBackToAnEphemeralPortWhenThePreferredOneIsTaken() throws {
        let holder = try UDPSocket()
        let taken = holder.localPort()

        let other = try UDPSocket(preferredPort: taken)
        XCTAssertNotEqual(other.localPort(), 0)
        XCTAssertNotEqual(other.localPort(), taken)
        holder.close()
        other.close()
    }

    func testDeliversADatagramAndReportsARefusedSend() throws {
        let receiver = try UDPSocket()
        let sender = try UDPSocket()
        let delivered = expectation(description: "datagram delivered")
        receiver.onDatagram = { data, _, port in
            XCTAssertEqual(data, Data("hello".utf8))
            XCTAssertEqual(port, sender.localPort())
            delivered.fulfill()
        }
        sender.send(Data("hello".utf8), toHost: "127.0.0.1", port: receiver.localPort())
        wait(for: [delivered], timeout: 2)

        // A datagram larger than UDP can carry is refused by the kernel on
        // the spot, which is the cheapest reliable way to provoke an errno.
        var refused: Int32?
        sender.onSendError = { code, _ in refused = code }
        sender.send(Data(count: 70000), toHost: "127.0.0.1", port: receiver.localPort())
        XCTAssertEqual(refused, EMSGSIZE)
        receiver.close()
        sender.close()
    }
}
