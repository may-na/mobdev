import SwiftUI
import UIKit

/// Кружок с инициалами, как в приложении «Контакты».
struct ContactAvatar: View {
    let initials: String
    let diameter: CGFloat

    var body: some View {
        Circle()
            .fill(Color(uiColor: .systemGray2).gradient)
            .overlay {
                if initials.isEmpty {
                    Image(systemName: "person.fill")
                        .font(.system(size: diameter * 0.45))
                } else {
                    Text(verbatim: initials)
                        .font(.system(size: diameter * 0.4, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .padding(diameter * 0.1)
                }
            }
            .foregroundStyle(.white)
            .frame(width: diameter, height: diameter)
            .accessibilityHidden(true)
    }
}
