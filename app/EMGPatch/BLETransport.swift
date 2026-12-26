import CoreBluetooth
import EMGPatchKit
import Foundation

/// The patch over CoreBluetooth. Everything, delegate callbacks included, runs on `queue`,
/// which is the session's queue.
final class BLETransport: NSObject, PatchTransport {
    weak var delegate: PatchTransportDelegate?
    private(set) var state: TransportState = .disconnected
    private(set) var deviceName: String?

    private let queue: DispatchQueue
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var controlCharacteristic: CBCharacteristic?
    private var statusCharacteristic: CBCharacteristic?
    private var dataCharacteristic: CBCharacteristic?
    /// The user asked to be connected, so reconnect after a drop.
    private var wantsConnection = false
    private var pendingWrites: [Data] = []
    private var writeInFlight = false

    private let serviceID = CBUUID(string: EMGProtocol.serviceUUID)
    private let controlID = CBUUID(string: EMGProtocol.controlUUID)
    private let statusID = CBUUID(string: EMGProtocol.statusUUID)
    private let dataID = CBUUID(string: EMGProtocol.dataUUID)

    init(queue: DispatchQueue) {
        self.queue = queue
        super.init()
    }

    /// The write-without-response length is MTU - 3, the most that fits in one packet. The
    /// patch refuses long (split) writes, so the larger with-response length is not used.
    var maximumWriteLength: Int {
        peripheral?.maximumWriteValueLength(for: .withoutResponse) ?? 20
    }

    func connect() {
        wantsConnection = true
        guard state == .disconnected else { return }
        if let central {
            if central.state == .poweredOn { search() } else { report(central.state) }
        } else {
            // Made on first use, which is when iOS asks for permission.
            // centralManagerDidUpdateState follows.
            setState(.scanning)
            central = CBCentralManager(delegate: self, queue: queue)
        }
    }

    func disconnect() {
        wantsConnection = false
        central?.stopScan()
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        forget()
        setState(.disconnected)
    }

    func writeControl(_ data: Data) {
        guard state == .connected else {
            delegate?.transport(self, didFail: "Not connected to the patch.")
            return
        }
        pendingWrites.append(data)
        writeNext()
    }

    private func writeNext() {
        guard !writeInFlight, !pendingWrites.isEmpty,
              let peripheral, let controlCharacteristic else { return }
        writeInFlight = true
        peripheral.writeValue(pendingWrites.removeFirst(), for: controlCharacteristic,
                              type: .withResponse)
    }

    private func setState(_ new: TransportState) {
        guard new != state else { return }
        state = new
        delegate?.transport(self, didChange: new)
    }

    private func forget() {
        peripheral?.delegate = nil
        peripheral = nil
        deviceName = nil
        resetLink()
    }

    private func resetLink() {
        controlCharacteristic = nil
        statusCharacteristic = nil
        dataCharacteristic = nil
        pendingWrites = []
        writeInFlight = false
    }

    private func search() {
        guard let central, central.state == .poweredOn else { return }
        // A patch already connected to the phone (by another app) does not advertise.
        if let known = central.retrieveConnectedPeripherals(withServices: [serviceID]).first {
            open(known)
        } else {
            setState(.scanning)
            central.scanForPeripherals(withServices: [serviceID], options: nil)
        }
    }

    private func open(_ found: CBPeripheral) {
        central?.stopScan()
        peripheral = found
        deviceName = found.name ?? EMGProtocol.deviceName
        found.delegate = self
        setState(.connecting)
        central?.connect(found, options: nil)
    }

    private func report(_ managerState: CBManagerState) {
        let message: String
        switch managerState {
        case .poweredOff: message = "Bluetooth is off. Turn it on in Settings or Control Center."
        case .unauthorized: message = "Allow Bluetooth for EMG Patch in Settings."
        case .unsupported: message = "This device has no Bluetooth. Use the mock patch."
        default: return
        }
        delegate?.transport(self, didFail: message)
    }

    private func abandon(_ message: String) {
        delegate?.transport(self, didFail: message)
        // didDisconnectPeripheral follows and retries.
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
    }
}

extension BLETransport: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            if wantsConnection { search() }
        } else {
            // Peripherals from before are no longer valid.
            forget()
            setState(.disconnected)
            report(central.state)
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard wantsConnection, self.peripheral == nil else { return }
        open(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === self.peripheral else { return }
        setState(.connecting)
        peripheral.discoverServices([serviceID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        guard peripheral === self.peripheral, wantsConnection else { return }
        queue.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.wantsConnection, peripheral === self.peripheral else { return }
            self.central?.connect(peripheral, options: nil)
        }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard peripheral === self.peripheral else { return }
        resetLink()
        // The session ends its measurement on this.
        setState(.disconnected)
        if wantsConnection {
            // A pending connection has no timeout and works in the background.
            setState(.connecting)
            central.connect(peripheral, options: nil)
        }
    }
}

extension BLETransport: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == serviceID }) else {
            return abandon("The patch's service was not found.")
        }
        peripheral.discoverCharacteristics([controlID, statusID, dataID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        for characteristic in service.characteristics ?? [] {
            if characteristic.uuid == controlID { controlCharacteristic = characteristic }
            if characteristic.uuid == statusID { statusCharacteristic = characteristic }
            if characteristic.uuid == dataID { dataCharacteristic = characteristic }
        }
        guard controlCharacteristic != nil, let statusCharacteristic, let dataCharacteristic else {
            return abandon("The patch is missing a characteristic.")
        }
        peripheral.setNotifyValue(true, for: statusCharacteristic)
        peripheral.setNotifyValue(true, for: dataCharacteristic)
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        if let error { return abandon("Could not subscribe: \(error.localizedDescription)") }
        if statusCharacteristic?.isNotifying == true && dataCharacteristic?.isNotifying == true,
           state != .connected {
            setState(.connected)
            if let statusCharacteristic { peripheral.readValue(for: statusCharacteristic) }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard error == nil, let value = characteristic.value else { return }
        if characteristic.uuid == dataID {
            delegate?.transport(self, didReceiveData: value)
        } else if characteristic.uuid == statusID {
            delegate?.transport(self, didReceiveStatus: value)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        writeInFlight = false
        if let error {
            delegate?.transport(self, didFail: "Write failed: \(error.localizedDescription)")
        }
        writeNext()
    }
}
