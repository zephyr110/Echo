import SwiftUI
import EchoKit

struct AvatarView: View {
    let name: String
    let id: String
    var online: Bool? = nil
    var size: CGFloat = 36

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Circle()
                .fill(Theme.avatarGradient(seed: id.isEmpty ? name : id))
                .frame(width: size, height: size)
                .overlay {
                    Text(Theme.initials(name))
                        .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                        .padding(4)
                }
            if online == true {
                Circle()
                    .fill(Color.green)
                    .frame(width: size * 0.3, height: size * 0.3)
                    .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                    .offset(x: 1, y: 1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(online == true ? "\(name)，在线" : name)
    }
}

struct UnreadBadge: View {
    let count: Int

    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(.system(size: 11, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Color.accentColor, in: Capsule())
            .accessibilityLabel("\(count) 条未读")
    }
}
