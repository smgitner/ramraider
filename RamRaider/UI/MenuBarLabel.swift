import SwiftUI

struct MenuBarLabel: View {
    let model: HeadroomModel

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: StatusDot.image(for: model.status))
            Text(model.menuBarText)
                .monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("RamRaider: \(model.menuBarText) headroom, \(model.status.accessibilityName)")
    }
}
