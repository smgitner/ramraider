import SwiftUI

/// Horizontal stacked bar: LLM | Apps | System (wired) | Compressed | Free/cached, plus legend.
struct MemoryBarView: View {
    let breakdown: MemoryBreakdown

    private struct Segment: Identifiable {
        let id: String
        let label: String
        let bytes: Int
        let color: Color
    }

    private var segments: [Segment] {
        [
            Segment(id: "llm", label: "LLM", bytes: breakdown.llm, color: SegmentColor.llm),
            Segment(id: "apps", label: "Apps", bytes: breakdown.apps, color: SegmentColor.apps),
            Segment(id: "system", label: "System (wired)", bytes: breakdown.system, color: SegmentColor.system),
            Segment(id: "compressed", label: "Compressed", bytes: breakdown.compressed, color: SegmentColor.compressed),
            Segment(id: "free", label: "Free / cached", bytes: breakdown.freeAndCached, color: SegmentColor.free),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { proxy in
                let total = max(1, breakdown.segmentTotal)
                HStack(spacing: 1) {
                    ForEach(segments.filter { $0.bytes > 0 }) { segment in
                        Rectangle()
                            .fill(segment.color)
                            .frame(width: max(1, proxy.size.width * CGFloat(segment.bytes) / CGFloat(total)))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            .frame(height: 14)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Memory breakdown")
            .accessibilityValue(segments.map { "\($0.label) \(ByteFormat.gigabytes($0.bytes))" }.joined(separator: ", "))

            Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 3) {
                ForEach(segments) { segment in
                    GridRow {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(segment.color)
                            .frame(width: 9, height: 9)
                        Text(segment.label)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Text(ByteFormat.gigabytes(segment.bytes))
                            .monospacedDigit()
                            .gridColumnAlignment(.trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.caption)
        }
    }
}
