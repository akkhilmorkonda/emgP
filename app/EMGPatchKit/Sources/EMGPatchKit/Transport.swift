import Foundation

public enum TransportState: Equatable, Sendable {
    case disconnected
    case scanning
    case connecting
    /// Services found and both notifications subscribed: ready for commands.
    case connected
}

/// The link to a patch: CoreBluetooth in the app, `MockPatch` in tests and the simulator.
///
/// Implementations call their delegate on the same serial queue that the session is used on.
public protocol PatchTransport: AnyObject {
    var delegate: PatchTransportDelegate? { get set }
    var state: TransportState { get }
    var deviceName: String? { get }
    /// Largest control write that fits in one ATT packet (MTU - 3).
    var maximumWriteLength: Int { get }
    func connect()
    func disconnect()
    /// Writes to the control characteristic, with response. Writes are delivered in order.
    func writeControl(_ data: Data)
}

public protocol PatchTransportDelegate: AnyObject {
    func transport(_ transport: PatchTransport, didChange state: TransportState)
    func transport(_ transport: PatchTransport, didReceiveStatus data: Data)
    func transport(_ transport: PatchTransport, didReceiveData data: Data)
    /// A write or the link failed; the message is for the user.
    func transport(_ transport: PatchTransport, didFail message: String)
}
