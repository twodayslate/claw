import SwiftUI
import SimpleCommon

struct SettingsIconLabel: View {
    @Environment(\.self) private var environment

    var background: Color
    var systemImage: String
    var text: String

    var body: some View {
        SimpleIconLabel(
            iconBackgroundColor: background,
            iconColor: background.contrastingForeground(
                over: Color(uiColor: .secondarySystemGroupedBackground),
                in: environment
            ),
            systemImage: systemImage,
            text: text
        )
    }
}
