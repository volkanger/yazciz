import Foundation

/// Turns the Spark's landscape sensor coordinates into an upright page.
struct PageLayout: Sendable {
    static let sensorWidth = 21000.0    // 210 mm in 10 µm units
    static let sensorHeight = 14800.0   // 148 mm
    static let pointsPerUnit = 72.0 / 2540.0

    var quarterTurns = 0                // clockwise, on top of upright portrait

    private var turns: Int { ((quarterTurns % 4) + 4) % 4 }

    var size: (width: Double, height: Double) {
        turns % 2 == 0 ? (Self.sensorHeight, Self.sensorWidth) : (Self.sensorWidth, Self.sensorHeight)
    }

    func position(_ p: InkPoint) -> (x: Double, y: Double) {
        var x = Self.sensorHeight - Double(p.y), y = Double(p.x)
        var height = Self.sensorWidth, width = Self.sensorHeight
        for _ in 0..<turns {
            (x, y) = (height - y, x)
            swap(&width, &height)
        }
        return (x, y)
    }

    /// Line width in sensor units: 0.25 mm for a light touch up to 0.6 mm at full pressure.
    static func lineWidth(_ pressure: Int) -> Double {
        25 + 35 * min(max(Double(pressure) / 1023, 0), 1)
    }
}
