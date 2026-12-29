import SwiftUI
import EchoKit

/// 与 macOS 端相同的配色/日期/气泡形状辅助；界面字体统一用系统动态字体
enum Theme {
    /// 用稳定哈希（FNV-1a）取头像渐变色，避免 Swift Hashable 每次启动变化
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
}

/// 苹果 Messages 风格气泡：连续大圆角 + 靠作者一侧的小圆角
struct BubbleShape: Shape {
    let direction: StoredMessage.Direction

    func path(in rect: CGRect) -> Path {
        let large: CGFloat = 18
        let small: CGFloat = 6
        let radii = direction == .outgoing
            ? RectangleCornerRadii(topLeading: large, bottomLeading: large, bottomTrailing: small, topTrailing: large)
            : RectangleCornerRadii(topLeading: large, bottomLeading: small, bottomTrailing: large, topTrailing: large)
        return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous).path(in: rect)
    }
}
