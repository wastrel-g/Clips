import Foundation

/// Shared output for the release tests and the instrumented measurements. Only
/// numeric samples and fixed scenario names belong in these files.
struct Measurements {
    static let header = "scenario\tunit\tn\tmedian\tp95\tsamples"
    let median: Double
    let row: String

    init(_ name: String, _ series: [Double], _ unit: String = "ms") {
        precondition(!series.isEmpty && series.allSatisfy(\.isFinite))
        let sorted = series.sorted()
        let count = sorted.count
        median = (sorted[(count - 1) / 2] + sorted[count / 2]) / 2
        let p95 = sorted[Int(ceil(Double(count) * 0.95)) - 1]
        func format(_ value: Double) -> String { String(format: "%.5f", value) }
        row = [
            name, unit, String(count), format(median), count >= 20 ? format(p95) : "-",
            series.map(format).joined(separator: ","),
        ].joined(separator: "\t")
    }
}
