import Foundation

/// Byte formatting that matches Activity Monitor, which labels binary gigabytes (GiB) as "GB".
enum ByteFormat {
    static let gibibyte = 1_073_741_824
    static let mebibyte = 1_048_576

    static func gigabytes(_ bytes: Int, decimals: Int = 1) -> String {
        let value = Double(bytes) / Double(gibibyte)
        return value.formatted(.number.precision(.fractionLength(decimals))) + " GB"
    }

    /// Uses MB below 1 GB so small processes don't all read "0.0 GB".
    static func adaptive(_ bytes: Int) -> String {
        if bytes < gibibyte {
            let value = Double(bytes) / Double(mebibyte)
            return value.formatted(.number.precision(.fractionLength(0))) + " MB"
        }
        return gigabytes(bytes)
    }

    static func percent(_ part: Int, of whole: Int) -> String {
        guard whole > 0 else { return "–" }
        let value = Double(part) / Double(whole)
        return value.formatted(.percent.precision(.fractionLength(0)))
    }
}

extension Int {
    /// Converts a gigabyte setting (Double) to bytes.
    static func bytes(gigabytes: Double) -> Int {
        Int(gigabytes * Double(ByteFormat.gibibyte))
    }
}
