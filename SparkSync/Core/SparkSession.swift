// The Bamboo Spark's command protocol, independent of Bluetooth so it can be tested.
// Protocol knowledge comes from the Tuhi project (GPL-2.0-or-later).
import Foundation

enum SparkError: LocalizedError, Equatable {
    case timeout(String)
    case notPaired
    case notReady
    case device(UInt8)
    case unexpected(String)
    case badChecksum
    case disconnected
    case unsupportedModel

    var errorDescription: String? {
        switch self {
        case .timeout(let step): "The Spark didn't answer (\(step))."
        case .notPaired: "The Spark is paired with another app. Pair it again here."
        case .notReady: "The Spark isn't ready. Press its button and try again."
        case .device(let code): "The Spark reported error \(code)."
        case .unexpected(let what): "Unexpected reply from the Spark: \(what)"
        case .badChecksum: "A page arrived damaged. It's still on the Spark, so sync again."
        case .disconnected: "The Spark disconnected."
        case .unsupportedModel: "This looks like a Bamboo Slate or Folio. Yazçiz! only supports the Spark."
        }
    }
}

struct SparkMessage: Equatable, Sendable {
    var opcode: UInt8
    var data: [UInt8]
    var hex: String { ([opcode] + data).map { String(format: "%02x", $0) }.joined(separator: " ") }
}

struct ReceivedPage: Sendable {
    var date: Date
    var crc: UInt32
    var raw: [UInt8]
}

@MainActor
final class SparkSession {
    private let send: ([UInt8]) throws -> Void
    private let timeout: Double

    private var rxBuffer: [UInt8] = []
    private var queue: [SparkMessage] = []
    private var waiter: (id: Int, continuation: CheckedContinuation<SparkMessage?, Never>)?
    private var waiterID = 0
    private var failure: SparkError?

    private var penData: [UInt8] = []
    private var lastPenData = Date.distantPast

    init(timeout: Double = 5, send: @escaping ([UInt8]) throws -> Void) {
        self.timeout = timeout
        self.send = send
    }

    // MARK: Input from Bluetooth

    func receive(_ bytes: [UInt8]) {
        rxBuffer += bytes
        while rxBuffer.count >= 2, rxBuffer.count >= 2 + Int(rxBuffer[1]) {
            let end = 2 + Int(rxBuffer[1])
            let message = SparkMessage(opcode: rxBuffer[0], data: Array(rxBuffer[2..<end]))
            rxBuffer.removeFirst(end)
            if waiter != nil { resume(with: message) } else { queue.append(message) }
        }
    }

    func receivePen(_ bytes: [UInt8]) {
        penData += bytes
        lastPenData = Date()
    }

    func fail(_ error: SparkError) {
        failure = error
        resume(with: nil)
    }

    private func resume(with message: SparkMessage?) {
        guard let current = waiter else { return }
        waiter = nil
        current.continuation.resume(returning: message)
    }

    // MARK: Messaging

    private func next(_ step: String, timeout seconds: Double? = nil) async throws -> SparkMessage {
        if !queue.isEmpty { return queue.removeFirst() }
        if let failure { throw failure }
        waiterID += 1
        let id = waiterID
        let limit = seconds ?? timeout
        let timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(limit * 1_000_000_000))
            guard !Task.isCancelled, let self, self.waiter?.id == id else { return }
            self.resume(with: nil)
        }
        let message = await withCheckedContinuation { waiter = (id, $0) }
        timer.cancel()
        if let message { return message }
        throw failure ?? SparkError.timeout(step)
    }

    private func write(_ opcode: UInt8, _ args: [UInt8]) throws {
        if let failure { throw failure }
        try send([opcode, UInt8(args.count)] + args)
    }

    /// Waits for one of `opcodes`. 0xb3 is the generic status reply: a stray "OK" is ignored.
    private func reply(_ opcodes: Set<UInt8>, _ step: String, timeout: Double? = nil) async throws -> SparkMessage {
        while true {
            let m = try await next(step, timeout: timeout)
            if opcodes.contains(m.opcode) { return m }
            guard m.opcode == 0xb3 else { throw SparkError.unexpected("\(step): \(m.hex)") }
            try check(m)
        }
    }

    private func check(_ status: SparkMessage) throws {
        switch status.data.first ?? 0 {
        case 0: return
        case 2: throw SparkError.notReady
        case let code: throw SparkError.device(code)
        }
    }

    /// Sends a command that is answered with a plain status.
    private func command(_ opcode: UInt8, _ args: [UInt8], _ step: String) async throws {
        try write(opcode, args)
        try check(try await reply([0xb3], step))
    }

    private func query(_ opcode: UInt8, expecting: Set<UInt8>, _ step: String) async throws -> SparkMessage {
        try write(opcode, [0])
        return try await reply(expecting, step)
    }

    // MARK: Pairing

    /// The Spark must be in pairing mode (LED blinking blue). `id` is six random bytes that
    /// the Spark will require from now on.
    func pair(id: [UInt8], buttonTimeout: Double = 30, onPressButton: () -> Void) async throws {
        try write(0xe6, id)
        // In pairing mode the Spark rejects the new ID with error 1. That is expected.
        let m = try await reply([0xb3], "pairing")
        if let code = m.data.first, code > 1 { try check(m) }

        try write(0xe3, [0x01])
        onPressButton()
        _ = try await reply([0xe4], "waiting for the button press", timeout: buttonTimeout)
        try await command(0xe5, [0], "finishing pairing")
        try await setTime()
    }

    // MARK: Sync

    struct Battery: Equatable, Sendable { var percent: Int; var isCharging: Bool }

    /// Downloads every page. `save` must store the page durably: the Spark only hands over
    /// the next page after the previous one is deleted, so a page is deleted once `save` returns.
    func sync(id: [UInt8],
              onBattery: (Battery) -> Void = { _ in },
              onProgress: (_ page: Int, _ total: Int) -> Void = { _, _ in },
              save: (ReceivedPage) async throws -> Void) async throws -> Int {
        try write(0xe6, id)
        let connected = try await reply([0xb3], "connecting")
        if connected.data.first == 1 { throw SparkError.notPaired }
        try check(connected)

        try await command(0xe3, [0], "starting")
        try await setTime()

        let b = try await query(0xb9, expecting: [0xba], "battery")
        if b.data.count >= 2 { onBattery(Battery(percent: Int(b.data[0]), isCharging: b.data[1] == 1)) }

        try await command(0xb1, [0x01], "paper mode")
        var waiting = try await pageCount()

        // Count again after every delete. A real Spark rejects a page request that directly
        // follows a delete, and the first count may not cover every page.
        var synced = 0
        while waiting > 0 {
            onProgress(synced + 1, synced + waiting)
            let page = try await downloadOldest()
            try await save(page)
            try await deleteOldest()
            synced += 1
            // This also makes sure the last delete is handled before we disconnect.
            waiting = (try? await pageCount()) ?? 0
        }
        return synced
    }

    /// Gives the Spark a moment, and swallows a status if one comes back for the delete.
    private func deleteOldest() async throws {
        try write(0xca, [0])
        do {
            let m = try await next("delete", timeout: min(timeout, 1))
            guard m.opcode == 0xb3 else { throw SparkError.unexpected("delete: \(m.hex)") }
        } catch SparkError.timeout {}
    }

    private func pageCount() async throws -> Int {
        let c = try await query(0xc1, expecting: [0xc2], "page count")
        guard c.data.count >= 2 else { throw SparkError.unexpected("page count: \(c.hex)") }
        return Int(c.data[0]) << 8 | Int(c.data[1])
    }

    /// The oldest page's date. On error 1, sets paper mode and counts again before retrying.
    private func pageInfo() async throws -> SparkMessage {
        var attempt = 1
        while true {
            do {
                // Sometimes a size (c7) comes before the timestamp (cd).
                let info = try await query(0xc5, expecting: [0xc7, 0xcd], "page info")
                return info.opcode == 0xc7 ? try await reply([0xcd], "page date") : info
            } catch SparkError.device(1) where attempt < 4 {
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(min(timeout, 1) * 1_000_000_000))
                try await command(0xb1, [0x01], "paper mode")
                _ = try await pageCount()
            }
        }
    }

    private func downloadOldest() async throws -> ReceivedPage {
        let info = try await pageInfo()
        let date = Self.decodeTime(info.data) ?? Date()

        penData = []
        lastPenData = Date()
        let start = try await query(0xc3, expecting: [0xc8], "download")
        guard start.data.first == 0xbe else { throw SparkError.unexpected("download: \(start.hex)") }

        let end = try await replyDuringTransfer(0xc8, "end of page")
        guard end.data.first == 0xed else { throw SparkError.unexpected("end of page: \(end.hex)") }
        let sum = try await replyDuringTransfer(0xc9, "checksum")
        guard sum.data.count == 4 else { throw SparkError.unexpected("checksum: \(sum.hex)") }
        let expected = sum.data.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }

        // Pen data uses its own channel, so its last packet can arrive after the checksum.
        for _ in 0..<10 where CRC32.checksum(penData) != expected {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard CRC32.checksum(penData) == expected else { throw SparkError.badChecksum }
        return ReceivedPage(date: date, crc: expected, raw: penData)
    }

    /// A long page can take a while: only time out once pen data has stopped arriving.
    private func replyDuringTransfer(_ opcode: UInt8, _ step: String) async throws -> SparkMessage {
        while true {
            do {
                return try await reply([opcode], step)
            } catch SparkError.timeout(let s) {
                if Date().timeIntervalSince(lastPenData) > timeout { throw SparkError.timeout(s) }
            }
        }
    }

    // MARK: Time (UTC, one BCD byte each for yy MM dd HH mm ss)

    private func setTime() async throws {
        try await command(0xb6, Self.encodeTime(Date()), "setting the clock")
    }

    private nonisolated static var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }

    nonisolated static func encodeTime(_ date: Date) -> [UInt8] {
        let c = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return [c.year! % 100, c.month!, c.day!, c.hour!, c.minute!, c.second!].map { UInt8($0 / 10 * 16 + $0 % 10) }
    }

    nonisolated static func decodeTime(_ bytes: [UInt8]) -> Date? {
        guard bytes.count == 6, bytes.allSatisfy({ $0 >> 4 < 10 && $0 & 0xf < 10 }) else { return nil }
        let v = bytes.map { Int($0 >> 4) * 10 + Int($0 & 0xf) }
        let c = DateComponents(year: 2000 + v[0], month: v[1], day: v[2], hour: v[3], minute: v[4], second: v[5])
        guard (1...12).contains(v[1]), (1...31).contains(v[2]), v[3] < 24, v[4] < 60, v[5] < 60 else { return nil }
        return utc.date(from: c)
    }
}
