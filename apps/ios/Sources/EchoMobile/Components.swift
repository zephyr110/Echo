import SwiftUI
import UIKit
import EchoKit

/// 头像：优先渲染图片头像（data URL），否则首字母渐变；参考设计统一圆角方形
struct AvatarView: View {
    let name: String
    let id: String
    var avatar: String? = nil
    var online: Bool? = nil
    var size: CGFloat = 36

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let image = AvatarImageCache.shared.image(for: avatar) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Theme.avatarGradient(seed: id.isEmpty ? name : id)
                        .overlay {
                            Text(Theme.initials(name))
                                .font(.system(size: size * 0.38, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white)
                                .minimumScaleFactor(0.5)
                                .lineLimit(1)
                                .padding(4)
                        }
                }
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            if online == true {
                Circle()
                    .fill(Color.green)
                    .frame(width: presenceDot, height: presenceDot)
                    .overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: presenceDot > 12 ? 2 : 1.5))
                    .offset(x: 1, y: 1)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(online == true ? "\(name)，在线" : name)
    }

    /// 圆角取边长 0.28，与参考设计的圆角方形头像一致
    private var cornerRadius: CGFloat { Self.cornerRadius(for: size) }

    static func cornerRadius(for size: CGFloat) -> CGFloat { (size * 0.28).rounded() }

    /// 固定 0.3× 在 28–32pt 头像上圆点过大，改 0.25× 并设 8pt 下限
    private var presenceDot: CGFloat { max(8, (size * 0.25).rounded()) }
}

/// 群头像：成员头像拼成的圆角方形（≤4 人 2×2，超过 4 人 3×3）；没有成员时回退群图标
struct GroupAvatarView: View {
    let members: [UserPublic]
    var size: CGFloat = 48

    private var columns: Int { members.count > 4 ? 3 : 2 }
    private var gap: CGFloat { size >= 64 ? 2 : 1 }
    private var cellSize: CGFloat { (size - gap * CGFloat(columns - 1)) / CGFloat(columns) }

    var body: some View {
        Group {
            if members.isEmpty {
                Color(uiColor: .systemGray5)
                    .overlay {
                        Image(systemName: "person.3.fill")
                            .font(.system(size: size * 0.34, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
            } else {
                grid
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: AvatarView.cornerRadius(for: size), style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("群聊头像")
    }

    private var grid: some View {
        VStack(spacing: gap) {
            ForEach(0..<columns, id: \.self) { row in
                HStack(spacing: gap) {
                    ForEach(0..<columns, id: \.self) { column in
                        cell(row * columns + column)
                    }
                }
            }
        }
        .frame(width: size, height: size)
    }

    @ViewBuilder
    private func cell(_ index: Int) -> some View {
        if index < members.count {
            let member = members[index]
            AvatarView(name: member.displayName, id: member.id, avatar: member.avatar, size: cellSize)
        } else {
            Color(uiColor: .systemGray5)
                .frame(width: cellSize, height: cellSize)
        }
    }
}

/// 头像 data URL → UIImage 解码缓存（列表滚动时避免每次渲染都 base64 解码）
final class AvatarImageCache {
    static let shared = AvatarImageCache()
    private let cache = NSCache<NSString, UIImage>()

    func image(for avatar: String?) -> UIImage? {
        guard let avatar, !avatar.isEmpty else { return nil }
        let key = avatar as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let image = Self.decode(avatar) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }

    static func decode(_ avatar: String) -> UIImage? {
        guard avatar.hasPrefix("data:"), let comma = avatar.firstIndex(of: ",") else { return nil }
        let base64 = String(avatar[avatar.index(after: comma)...])
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else { return nil }
        return UIImage(data: data)
    }
}

/// 头像压缩上传格式：居中裁方 → 256×256 → JPEG 0.7 → data URL（服务端上限 256KB）
enum AvatarImage {
    static let pixel: CGFloat = 256
    static let quality: CGFloat = 0.7

    static func makeDataURL(from image: UIImage) -> String? {
        let side = min(image.size.width, image.size.height)
        guard side > 0 else { return nil }
        let scale = pixel / side
        let originX = (image.size.width - side) / 2
        let originY = (image.size.height - side) / 2
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: pixel, height: pixel), format: format)
        let squared = renderer.image { _ in
            image.draw(in: CGRect(
                x: -originX * scale,
                y: -originY * scale,
                width: image.size.width * scale,
                height: image.size.height * scale
            ))
        }
        guard let jpeg = squared.jpegData(compressionQuality: quality) else { return nil }
        return "data:image/jpeg;base64," + jpeg.base64EncodedString()
    }
}

/// 卡片底色与描边（参考设计里的深色圆角卡片）
enum CardStyle {
    static let fill = Color(uiColor: .secondarySystemGroupedBackground)
    static let stroke = Color.primary.opacity(0.06)
    static let radius: CGFloat = 16
}

/// 参考设计中的「快捷方式」方形磁贴：图标在上、文字在下
struct QuickTile: View {
    let title: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(height: 26)
                Text(title)
                    .font(Theme.secondaryMedium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .padding(.horizontal, 4)
            .background(CardStyle.fill, in: RoundedRectangle(cornerRadius: CardStyle.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: CardStyle.radius, style: .continuous).strokeBorder(CardStyle.stroke, lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: CardStyle.radius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

/// 参考设计中的三列入口卡：图标 + 标题 + 副标题（不传 action 时仅作展示，可包进 NavigationLink）
struct ActionCard: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    var action: (() -> Void)? = nil

    var body: some View {
        if let action {
            Button(action: action) { label }.buttonStyle(.plain)
        } else {
            label
        }
    }

    private var label: some View {
        VStack(alignment: .leading, spacing: 5) {
            Image(systemName: systemImage)
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(tint)
                .frame(height: 26)
            Text(title)
                .font(Theme.listTitle)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Text(subtitle)
                .font(Theme.meta)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(CardStyle.fill, in: RoundedRectangle(cornerRadius: CardStyle.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: CardStyle.radius, style: .continuous).strokeBorder(CardStyle.stroke, lineWidth: 0.5))
        .contentShape(RoundedRectangle(cornerRadius: CardStyle.radius, style: .continuous))
    }
}

/// 设置类行首的彩色线性图标（参考设计里轻工具列表的彩色图标）
struct RowIcon: View {
    let systemName: String
    let tint: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: 26)
    }
}

extension View {
    /// 分组卡上/下的小字（section header/footer）贴齐卡片左缘。
    /// insetGrouped 默认把它们缩进到行内容处（比卡片左缘多缩 20pt），参考设计里小标题与卡片左缘对齐。
    func cardEdgeAligned() -> some View {
        padding(.leading, -20)
    }
}

struct UnreadBadge: View {
    let count: Int

    var body: some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(Theme.metaSemibold)
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Color.accentColor, in: Capsule())
            .accessibilityLabel("\(count) 条未读")
    }
}
