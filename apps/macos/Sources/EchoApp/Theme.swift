import SwiftUI
import AppKit
import EchoKit

enum Theme {
    /// 用稳定哈希（FNV-1a）取头像渐变色，避免 Swift hashValue 每次启动变化
    private static let avatarPalette: [Color] = [.blue, .indigo, .purple, .pink, .orange, .teal, .green, .red]

    static func avatarGradient(seed: String) -> LinearGradient {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in seed.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        let color = avatarPalette[Int(hash % UInt64(avatarPalette.count))]
        return LinearGradient(
            colors: [color.opacity(0.95), color.opacity(0.65)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static func initials(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "?" }
        let parts = trimmed.split(separator: " ")
        if parts.count >= 2, let first = parts.first?.first, let last = parts.last?.first {
            return String([first, last]).uppercased()
        }
        return String(trimmed.prefix(2)).uppercased()
    }

    static func date(_ millis: Int64) -> Date {
        Date(timeIntervalSince1970: Double(millis) / 1000)
    }

    static func dayHeader(_ millis: Int64) -> String {
        let date = date(millis)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "今天" }
        if calendar.isDateInYesterday(date) { return "昨天" }
        return date.formatted(.dateTime.year().month().day())
    }

    static func time(_ millis: Int64) -> String {
        date(millis).formatted(date: .omitted, time: .shortened)
    }

    static func conversationTimestamp(_ millis: Int64) -> String {
        let date = date(millis)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return time(millis) }
        if calendar.isDateInYesterday(date) { return "昨天" }
        if calendar.component(.year, from: date) == calendar.component(.year, from: Date()) {
            return date.formatted(.dateTime.month().day())
        }
        return date.formatted(.dateTime.year().month().day())
    }

    static func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// Messages 风格出站气泡：顶部略亮、底部略深的 accent 渐变（白字对比度维持在 accent 本身附近）
    static var outgoingBubble: LinearGradient {
        let base = NSColor.controlAccentColor
        let top = base.blended(withFraction: 0.18, of: .white) ?? base
        let bottom = base.blended(withFraction: 0.08, of: .black) ?? base
        return LinearGradient(
            colors: [Color(nsColor: top), Color(nsColor: bottom)],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

// MARK: - 设计系统 token（HIG 语义化：字号 30/15/13/12/11/10，4pt 间距栅格）

extension Theme {
    // 字体
    static let wordmark = Font.system(size: 30, weight: .bold, design: .rounded)
    static let heading = Font.system(size: 15, weight: .semibold)
    static let body = Font.system(size: 13)
    static let bodyMedium = Font.system(size: 13, weight: .medium)
    static let bodyEmphasis = Font.system(size: 13, weight: .semibold)
    static let secondary = Font.system(size: 12)
    static let secondaryMedium = Font.system(size: 12, weight: .medium)
    static let caption = Font.system(size: 11)
    static let captionMedium = Font.system(size: 11, weight: .medium)
    static let captionSemibold = Font.system(size: 11, weight: .semibold)
    static let micro = Font.system(size: 10)
    static let microSemibold = Font.system(size: 10, weight: .semibold)
    static let mono = Font.system(size: 12, design: .monospaced)

    // 圆角：控件对齐系统分段控件与列表选中的 ~6pt；媒体取气泡 18 − 内边距 8（同心）
    static let radiusControl: CGFloat = 6
    static let radiusMedia: CGFloat = 10
    static let radiusField: CGFloat = 12
    static let radiusCard: CGFloat = 16

    // 填充
    static let fillSubtle = Color.primary.opacity(0.06)
    static let fillMuted = Color.primary.opacity(0.04)
    static let fillHover = Color.primary.opacity(0.08)
}

/// 苹果 Messages 风格气泡：统一大圆角，仅组末气泡在靠作者一侧收小圆角
struct BubbleShape: Shape {
    let direction: StoredMessage.Direction
    var isLast = true

    func path(in rect: CGRect) -> Path {
        let large: CGFloat = 18
        let small: CGFloat = 6
        let radii: RectangleCornerRadii
        if !isLast {
            radii = RectangleCornerRadii(topLeading: large, bottomLeading: large, bottomTrailing: large, topTrailing: large)
        } else if direction == .outgoing {
            radii = RectangleCornerRadii(topLeading: large, bottomLeading: large, bottomTrailing: small, topTrailing: large)
        } else {
            radii = RectangleCornerRadii(topLeading: large, bottomLeading: small, bottomTrailing: large, topTrailing: large)
        }
        return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous).path(in: rect)
    }
}
