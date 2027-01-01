import Foundation

public enum EchoProtocol {
    public static let version = 1
    public static let maxEnvelopeBytes = 512 * 1024
    /// 群 id 前缀：会话 id（peerId）以它开头即群聊
    public static let groupIDPrefix = "g_"

    public static func isGroupID(_ id: String) -> Bool {
        id.hasPrefix(groupIDPrefix)
    }
}

public enum ConversationID {
    public static func make(_ a: String, _ b: String) -> String {
        a <= b ? "\(a):\(b)" : "\(b):\(a)"
    }
}

// MARK: - Frames

public struct ClientFrame: Codable, Equatable, Sendable {
    public let id: String
    public let type: String
    public let data: JSONValue

    public init(id: String, type: String, data: JSONValue = .object([:])) {
        self.id = id
        self.type = type
        self.data = data
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        type = try container.decode(String.self, forKey: .type)
        data = try container.decodeIfPresent(JSONValue.self, forKey: .data) ?? .object([:])
    }

    private enum CodingKeys: String, CodingKey {
        case id, type, data
    }
}

public struct ReplyFrame: Decodable, Equatable, Sendable {
    public let type: String
    public let id: String
    public let ok: Bool
    public let data: JSONValue?
    public let error: APIError?
}

public struct EventFrame: Decodable, Equatable, Sendable {
    public let type: String
    public let event: String
    public let data: JSONValue
}

// MARK: - DTOs

public struct APIError: Codable, Equatable, Sendable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

public struct UserPublic: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let username: String
    public let displayName: String
    public let avatar: String?
    public let signature: String?
    public var online: Bool

    public init(
        id: String,
        username: String,
        displayName: String,
        avatar: String? = nil,
        signature: String? = nil,
        online: Bool = false
    ) {
        self.id = id
        self.username = username
        self.displayName = displayName
        self.avatar = avatar
        self.signature = signature
        self.online = online
    }
}

public struct AuthData: Codable, Equatable, Sendable {
    public let token: String
}

public struct AuthOkData: Codable, Equatable, Sendable {
    public let user: UserPublic
    public let contacts: [UserPublic]
}

public struct KeyPublishData: Codable, Equatable, Sendable {
    public let identityKey: String
    public let signingKey: String
    public let oneTimeKeys: [String]
}

public struct UserIdData: Codable, Equatable, Sendable {
    public let userId: String
}

public struct KeyBundle: Codable, Equatable, Sendable {
    public let userId: String
    public let identityKey: String
    public let signingKey: String
    public let oneTimeKey: String
}

public struct SearchData: Codable, Equatable, Sendable {
    public let query: String
}

public struct SendData: Codable, Equatable, Sendable {
    public let clientMsgId: String
    public let to: String
    public let envelopeKind: String
    public let envelope: String
}

public struct SyncData: Codable, Equatable, Sendable {
    public let afterId: Int64?
    public let limit: Int?
}

public struct MessageDto: Codable, Equatable, Sendable {
    public let id: Int64
    public let clientMsgId: String?
    public let from: String
    public let to: String
    public let envelopeKind: String
    public let envelope: String
    public let createdAt: Int64
    public let readAt: Int64?
    /// 群消息所属的群 id；私聊为 nil
    public let groupId: String?
}

public struct SyncReply: Codable, Equatable, Sendable {
    public let messages: [MessageDto]
    public let hasMore: Bool
}

public struct NewMessageEvent: Codable, Equatable, Sendable {
    public let messageId: Int64
    public let clientMsgId: String?
    public let from: String
    public let envelopeKind: String
    public let envelope: String
    public let createdAt: Int64
    /// 群消息所属的群 id；私聊为 nil
    public let groupId: String?
}

public struct ReadData: Codable, Equatable, Sendable {
    public let conversationId: String
    public let upToId: Int64
}

public struct ReadEvent: Codable, Equatable, Sendable {
    public let conversationId: String
    public let upToId: Int64
    public let by: String
}

public struct TypingData: Codable, Equatable, Sendable {
    public let to: String
    public let active: Bool
}

public struct TypingEvent: Codable, Equatable, Sendable {
    public let from: String
    public let active: Bool
}

public struct PresenceEvent: Codable, Equatable, Sendable {
    public let userId: String
    public let online: Bool
}

public struct ContactEvent: Codable, Equatable, Sendable {
    public let user: UserPublic
}

public struct ContactRemovedEvent: Codable, Equatable, Sendable {
    public let userId: String
}

public struct ProfileUpdateData: Codable, Equatable, Sendable {
    public let displayName: String?
    public let avatar: String?
    public let signature: String?
}

public struct ContactsReply: Codable, Equatable, Sendable {
    public let contacts: [UserPublic]
}

public struct UsersReply: Codable, Equatable, Sendable {
    public let users: [UserPublic]
}

public struct ContactReply: Codable, Equatable, Sendable {
    public let contact: UserPublic
}

public struct SendReply: Codable, Equatable, Sendable {
    public let messageId: Int64
    public let createdAt: Int64
}

public struct ReadReply: Codable, Equatable, Sendable {
    public let updated: Int
}

public struct KeyPublishReply: Codable, Equatable, Sendable {
    public let otkCount: Int
}

public struct BlocksReply: Codable, Equatable, Sendable {
    public let userIds: [String]
}

// MARK: - 群聊

public struct GroupDto: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let ownerId: String
    public let members: [UserPublic]
    public let createdAt: Int64
    public let updatedAt: Int64

    public init(
        id: String,
        name: String,
        ownerId: String,
        members: [UserPublic],
        createdAt: Int64,
        updatedAt: Int64
    ) {
        self.id = id
        self.name = name
        self.ownerId = ownerId
        self.members = members
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct GroupUpdateData: Codable, Equatable, Sendable {
    public let groupId: String
    public let name: String
}

public struct GroupMembersData: Codable, Equatable, Sendable {
    public let groupId: String
    public let userIds: [String]
}

public struct GroupIdData: Codable, Equatable, Sendable {
    public let groupId: String
}

public struct GroupReply: Codable, Equatable, Sendable {
    public let group: GroupDto
}

public struct GroupsReply: Codable, Equatable, Sendable {
    public let groups: [GroupDto]
}

/// 群消息按成员逐个扇出的密文信封（发件人自己那份只存本地）
public struct GroupEnvelope: Codable, Equatable, Sendable {
    public let to: String
    public let envelopeKind: String
    public let envelope: String

    public init(to: String, envelopeKind: String, envelope: String) {
        self.to = to
        self.envelopeKind = envelopeKind
        self.envelope = envelope
    }
}

public struct GroupSendData: Codable, Equatable, Sendable {
    public let clientMsgId: String
    public let groupId: String
    public let envelopes: [GroupEnvelope]
}

public struct GroupEvent: Codable, Equatable, Sendable {
    public let group: GroupDto
}

public struct GroupRemovedEvent: Codable, Equatable, Sendable {
    public let groupId: String
}

// MARK: - E2EE payload（只存在于密文里）

public struct FileRef: Codable, Equatable, Sendable {
    public let id: String
    public let key: String
    public let nonce: String
    public let name: String
    public let mime: String
    public let size: Int64
    public let w: Int?
    public let h: Int?

    public init(
        id: String,
        key: String,
        nonce: String,
        name: String,
        mime: String,
        size: Int64,
        w: Int? = nil,
        h: Int? = nil
    ) {
        self.id = id
        self.key = key
        self.nonce = nonce
        self.name = name
        self.mime = mime
        self.size = size
        self.w = w
        self.h = h
    }
}

public struct MessagePayload: Codable, Equatable, Sendable {
    public let kind: String
    public let text: String?
    public let file: FileRef?

    public init(kind: String, text: String? = nil, file: FileRef? = nil) {
        self.kind = kind
        self.text = text
        self.file = file
    }

    public static func makeText(_ text: String) -> MessagePayload {
        MessagePayload(kind: "text", text: text)
    }

    public static func makeImage(_ file: FileRef) -> MessagePayload {
        MessagePayload(kind: "image", file: file)
    }

    public static func makeFile(_ file: FileRef) -> MessagePayload {
        MessagePayload(kind: "file", file: file)
    }

    public static let undecryptable = MessagePayload(kind: "text", text: "此消息无法解密（会话已失效）")

    /// 会话列表里的一行预览
    public var preview: String {
        switch kind {
        case "text":
            return text ?? ""
        case "image":
            return "[图片]"
        case "file":
            return "[文件] \(file?.name ?? "")"
        default:
            return text ?? "[消息]"
        }
    }
}
