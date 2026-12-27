import CoreBluetooth
import Foundation
import Observation

/// Finds, pairs with and syncs the Spark. While paired, it always has a connection request
/// pending, so pressing the Spark's button is enough to start a sync.
@MainActor
@Observable
final class SparkCentral: NSObject {
    enum Status: Equatable {
        case bluetoothOff, notAllowed, notPaired
        case searching, connecting, pressButton
        case ready
        case syncing(page: Int, total: Int)
        case failed(String)
    }

    private(set) var status: Status = .notPaired
    private(set) var battery: SparkSession.Battery?
    private(set) var lastSync: Date? = UserDefaults.standard.object(forKey: "lastSync") as? Date
    private(set) var log: [String] = []
    private(set) var isPaired = false

    /// Must store the page durably before returning.
    @ObservationIgnored var onPage: ((ReceivedPage) async throws -> Void)?

    private struct Pairing: Codable { var peripheral: UUID; var id: [UInt8] }

    private static let commandService = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let commandTX = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let commandRX = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E")
    private static let pageService = CBUUID(string: "FFEE0001-BBAA-9988-7766-554433221100")
    private static let pageData = CBUUID(string: "FFEE0003-BBAA-9988-7766-554433221100")
    private static let slateOnlyService = CBUUID(string: "3A340720-C572-11E5-86C5-0002A5D5C51B")
    private static let wacomCompanyIDs: Set<Int> = [0x4755, 0x4157, 0x424d]

    @ObservationIgnored private var central: CBCentralManager!
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var tx: CBCharacteristic?
    @ObservationIgnored private var notifying: Set<CBUUID> = []
    @ObservationIgnored private var session: SparkSession?
    @ObservationIgnored private var isPairing = false
    @ObservationIgnored private var searchStarted = Date.distantPast
    @ObservationIgnored private var failures = 0
    /// False while a connection request is only pending.
    @ObservationIgnored private var isConnected = false
    @ObservationIgnored private var pairing: Pairing? {
        didSet {
            isPaired = pairing != nil
            UserDefaults.standard.set(try? JSONEncoder().encode(pairing), forKey: "pairing")
        }
    }

    override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: "pairing") {
            pairing = try? JSONDecoder().decode(Pairing.self, from: data)
        }
        isPaired = pairing != nil
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: Actions

    func startPairing() {
        guard central.state == .poweredOn else { return updateForBluetoothState() }
        dropConnection()
        isPairing = true
        searchStarted = Date()
        status = .searching
        note("Searching for a Spark in pairing mode")
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func cancelPairing() {
        guard isPairing else { return }
        central.stopScan()
        isPairing = false
        dropConnection()
        waitForSpark()
    }

    func retry() {
        failures = 0
        dropConnection()
        waitForSpark()
    }

    func forget() {
        dropConnection()
        pairing = nil
        battery = nil
        status = .notPaired
    }

    // MARK: Connection

    private func waitForSpark() {
        guard central.state == .poweredOn else { return updateForBluetoothState() }
        guard let pairing else { status = .notPaired; return }
        guard let known = central.retrievePeripherals(withIdentifiers: [pairing.peripheral]).first else {
            status = .failed("iOS no longer knows this Spark. Pair it again.")
            return
        }
        status = .ready
        connect(known)
    }

    private func connect(_ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
        tx = nil
        notifying = []
        isConnected = false
        central.connect(p)   // never times out: completes when the Spark's button is pressed
    }

    private func dropConnection() {
        let old = peripheral
        peripheral = nil
        session?.fail(.disconnected)
        session = nil
        if let old { central.cancelPeripheralConnection(old) }
    }

    private func updateForBluetoothState() {
        switch central.state {
        case .poweredOn: waitForSpark()
        case .unauthorized: status = .notAllowed
        default: status = .bluetoothOff
        }
    }

    // MARK: Running a session

    private func startSessionIfReady() {
        guard session == nil, let p = peripheral, let tx,
              notifying.isSuperset(of: [Self.commandRX, Self.pageData]) else { return }
        let type: CBCharacteristicWriteType = tx.properties.contains(.write) ? .withResponse : .withoutResponse
        let session = SparkSession { [weak self] bytes in
            self?.note("→ " + Self.hex(bytes))
            p.writeValue(Data(bytes), for: tx, type: type)
        }
        self.session = session
        Task { await run(session, on: p) }
    }

    private func run(_ session: SparkSession, on p: CBPeripheral) async {
        do {
            if isPairing {
                let id = (0..<6).map { _ in UInt8.random(in: 0...255) }
                try await session.pair(id: id) { status = .pressButton }
                pairing = Pairing(peripheral: p.identifier, id: id)
                note("Paired")
            } else if let pairing {
                let count = try await session.sync(
                    id: pairing.id,
                    onBattery: { battery = $0 },
                    onProgress: { status = .syncing(page: $0, total: $1) },
                    save: { page in
                        guard let onPage else { throw SparkError.unexpected("no storage") }
                        try await onPage(page)
                    })
                note("Synced \(count) page(s)")
                lastSync = Date()
                UserDefaults.standard.set(lastSync, forKey: "lastSync")
            }
            guard self.session === session else { return }
            failures = 0
            isPairing = false
            dropConnection()
            waitForSpark()
        } catch {
            guard self.session === session else { return }
            finish(with: error)
        }
    }

    private func finish(with error: Error) {
        note("Failed: \(error.localizedDescription)")
        let wasPairing = isPairing
        isPairing = false
        dropConnection()
        failures += 1
        let canRetry = (error as? SparkError).map { $0 != .notPaired && $0 != .unsupportedModel } ?? false
        if !wasPairing, canRetry, failures < 4 {
            waitForSpark()
        } else {
            status = .failed(error.localizedDescription)
        }
    }

    // MARK: Log

    private func note(_ line: String) {
        log.append(Date().formatted(date: .omitted, time: .standard) + "  " + line)
        if log.count > 1000 { log.removeFirst(200) }
    }

    private static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    // MARK: Delegate events, already on the main actor

    private func found(_ p: CBPeripheral, name: String?, manufacturer: [UInt8]?) {
        guard isPairing, peripheral == nil else { return }
        let company = manufacturer.flatMap { $0.count >= 2 ? Int($0[0]) | Int($0[1]) << 8 : nil }
        let isWacom = company.map(Self.wacomCompanyIDs.contains) ?? false
        let isNamedSpark = (name ?? "").localizedCaseInsensitiveContains("bamboo spark")
        guard isWacom || isNamedSpark else { return }
        // In pairing mode the Spark advertises 4 bytes after the company ID, otherwise 7.
        // After 20 seconds, try anyway in case this firmware differs.
        if let manufacturer, manufacturer.count != 6, Date().timeIntervalSince(searchStarted) < 20 { return }
        note("Found \(name ?? "Wacom device"), advertising \(Self.hex(manufacturer ?? []))")
        central.stopScan()
        status = .connecting
        connect(p)
    }

    private func gotServices(_ p: CBPeripheral) {
        let services = p.services ?? []
        if services.contains(where: { $0.uuid == Self.slateOnlyService }) {
            return finish(with: SparkError.unsupportedModel)
        }
        for s in services where s.uuid == Self.commandService || s.uuid == Self.pageService {
            p.discoverCharacteristics(nil, for: s)
        }
    }

    private func gotCharacteristics(_ p: CBPeripheral, _ service: CBService) {
        for c in service.characteristics ?? [] {
            if c.uuid == Self.commandTX { tx = c }
            if c.uuid == Self.commandRX || c.uuid == Self.pageData { p.setNotifyValue(true, for: c) }
        }
        startSessionIfReady()
    }

    private func gotValue(_ uuid: CBUUID, _ bytes: [UInt8]) {
        if uuid == Self.commandRX {
            note("← " + Self.hex(bytes))
            session?.receive(bytes)
        } else if uuid == Self.pageData {
            session?.receivePen(bytes)
        }
    }

    private func lost(_ p: CBPeripheral, _ error: Error?) {
        guard p === peripheral else { return }   // we ended this connection ourselves
        note("Disconnected" + (error.map { ": \($0.localizedDescription)" } ?? ""))
        if let session {
            session.fail(.disconnected)          // run() handles the rest
        } else {
            finish(with: SparkError.disconnected)
        }
    }
}

// Bluetooth callbacks arrive on the main queue (see init), hence assumeIsolated.
extension SparkCentral: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            if central.state != .poweredOn {
                session?.fail(.disconnected)
                session = nil
                peripheral = nil
                isPairing = false
            }
            updateForBluetoothState()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        let manufacturer = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data).map { [UInt8]($0) }
        MainActor.assumeIsolated { found(peripheral, name: name, manufacturer: manufacturer) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard peripheral === self.peripheral else { return }
            isConnected = true
            note("Connected")
            status = isPairing ? .connecting : .syncing(page: 0, total: 0)
            peripheral.discoverServices(nil)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated { lost(peripheral, error) }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            // The disconnect we asked for can arrive after the next request is already pending.
            guard isConnected else { return }
            isConnected = false
            lost(peripheral, error)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated { gotServices(peripheral) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated { gotCharacteristics(peripheral, service) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            if let error { note("Notifications failed: \(error.localizedDescription)") }
            if characteristic.isNotifying { notifying.insert(characteristic.uuid) }
            startSessionIfReady()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let bytes = characteristic.value.map { [UInt8]($0) } ?? []
        MainActor.assumeIsolated { gotValue(characteristic.uuid, bytes) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let error else { return }
        MainActor.assumeIsolated { note("Write failed: \(error.localizedDescription)") }
    }
}
