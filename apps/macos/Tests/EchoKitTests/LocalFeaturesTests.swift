import XCTest
@testable import EchoKit

/// 本机功能（置顶/免打扰、联系人标签、收藏）的数据库层测试
final class LocalFeaturesDBTests: XCTestCase {
    private func openDB(_ dir: URL) throws -> EchoDB {
        let key = try AESGCMBox.randomBytes(32)
        return try EchoDB(path: dir.appendingPathComponent("echo.sqlite").path, key: key)
    }

    func testConversationPrefsPersistAndPrune() throws {
        let dir = try makeTempDir("prefs")
        let key = try AESGCMBox.randomBytes(32)
        let path = dir.appendingPathComponent("echo.sqlite").path
        let db = try EchoDB(path: path, key: key)

        try db.setPinned(peerId: "p1", true)
        try db.setMuted(peerId: "p2", true)
        var prefs = try db.conversationPrefs()
        XCTAssertEqual(prefs.pinned, ["p1"])
        XCTAssertEqual(prefs.muted, ["p2"])

        // 同一会话可同时置顶 + 免打扰；关掉一项不影响另一项
        try db.setPinned(peerId: "p3", true)
        try db.setMuted(peerId: "p3", true)
        try db.setPinned(peerId: "p3", false)
        prefs = try db.conversationPrefs()
        XCTAssertFalse(prefs.pinned.contains("p3"))
        XCTAssertEqual(prefs.muted, ["p2", "p3"])

        // 两项都关后整行删除，不留空行
        try db.setPinned(peerId: "p1", false)
        try db.setMuted(peerId: "p2", false)
        try db.setMuted(peerId: "p3", false)
        prefs = try db.conversationPrefs()
        XCTAssertTrue(prefs.pinned.isEmpty)
        XCTAssertTrue(prefs.muted.isEmpty)
        db.close()

        // 重新打开数据库后偏好仍在
        let again = try EchoDB(path: path, key: key)
        try again.setPinned(peerId: "p1", true)
        try again.setMuted(peerId: "p1", true)
        again.close()
        let reopened = try EchoDB(path: path, key: key)
        XCTAssertEqual(try reopened.conversationPrefs(), ConversationPrefs(pinned: ["p1"], muted: ["p1"]))
        reopened.close()
    }

    func testContactTagsSetRenameDeleteAndRemoveContact() throws {
        let dir = try makeTempDir("tags")
        let db = try openDB(dir)
        try db.upsertContact(UserPublic(id: "u1", username: "bob", displayName: "Bob"))
        try db.upsertContact(UserPublic(id: "u2", username: "carol", displayName: "Carol"))

        // 重复标签自动去重
        try db.setContactTags(userId: "u1", tags: ["同事", "同事", "老友"])
        try db.setContactTags(userId: "u2", tags: ["老友"])
        var map = try db.contactTags()
        XCTAssertEqual(Set(map["u1"] ?? []), ["同事", "老友"])
        XCTAssertEqual(map["u2"], ["老友"])

        // 重命名：同一联系人已有目标标签时合并去重
        try db.renameTag(from: "老友", to: "同事")
        map = try db.contactTags()
        XCTAssertEqual(map["u1"], ["同事"])
        XCTAssertEqual(map["u2"], ["同事"])

        // 整组覆盖 / 清空
        try db.setContactTags(userId: "u1", tags: ["家人"])
        XCTAssertEqual(try db.contactTags()["u1"], ["家人"])
        try db.setContactTags(userId: "u1", tags: [])
        XCTAssertNil(try db.contactTags()["u1"])

        // 删标签只删关联，不删联系人
        try db.setContactTags(userId: "u1", tags: ["家人"])
        try db.deleteTag("同事")
        map = try db.contactTags()
        XCTAssertNil(map["u2"])
        XCTAssertEqual(map["u1"], ["家人"])
        XCTAssertEqual(try db.contacts().count, 2)

        // 删除联系人连带清掉其标签
        try db.removeContact(userId: "u1")
        XCTAssertTrue(try db.contactTags().isEmpty)
        db.close()
    }

    func testFavoritesRoundTripOrderAndEncryptAtRest() throws {
        let dir = try makeTempDir("fav")
        let key = try AESGCMBox.randomBytes(32)
        let path = dir.appendingPathComponent("echo.sqlite").path
        let db = try EchoDB(path: path, key: key)

        let text = StoredMessage(
            clientMsgId: "m1", peerId: "bob", direction: .incoming,
            payload: .makeText("SECRET-FAVORITE-1234"), status: .received, createdAt: 1000
        )
        let image = StoredMessage(
            clientMsgId: "m2", peerId: "g_grp", senderId: "carol", direction: .incoming,
            payload: .makeImage(FileRef(id: "f1", key: "k", nonce: "n", name: "cat.png", mime: "image/png", size: 10)),
            status: .received, createdAt: 2000
        )
        try db.addFavorite(text)
        usleep(5_000)
        try db.addFavorite(image)

        // 按收藏时间倒序
        let items = try db.favorites()
        XCTAssertEqual(items.map(\.clientMsgId), ["m2", "m1"])
        XCTAssertEqual(items[0].peerId, "g_grp")
        XCTAssertEqual(items[0].senderId, "carol")
        XCTAssertEqual(items[0].direction, .incoming)
        XCTAssertEqual(items[0].payload.kind, "image")
        XCTAssertEqual(items[0].payload.file?.id, "f1")
        XCTAssertEqual(items[1].payload.text, "SECRET-FAVORITE-1234")

        // 重复收藏幂等：不改变顺序
        try db.addFavorite(text)
        XCTAssertEqual(try db.favorites().map(\.clientMsgId), ["m2", "m1"])

        try db.removeFavorite(clientMsgId: "m2")
        XCTAssertEqual(try db.favorites().map(\.clientMsgId), ["m1"])
        db.close()

        // 收藏内容加密落盘
        let raw = readAllBytes(in: dir)
        XCTAssertFalse(raw.containsBytes(Data("SECRET-FAVORITE-1234".utf8)))
    }

    func testClearUserDataAndWipeClearNewTables() throws {
        let dir = try makeTempDir("clear")
        let db = try openDB(dir)

        func seed() throws {
            try db.upsertContact(UserPublic(id: "u1", username: "bob", displayName: "Bob"))
            try db.setContactTags(userId: "u1", tags: ["同事"])
            try db.setPinned(peerId: "u1", true)
            try db.setMuted(peerId: "u1", true)
            try db.addFavorite(StoredMessage(
                clientMsgId: "m1", peerId: "u1", direction: .incoming,
                payload: .makeText("x"), status: .received, createdAt: 1
            ))
        }

        try seed()
        try db.clearUserData()
        XCTAssertEqual(try db.conversationPrefs(), ConversationPrefs())
        XCTAssertTrue(try db.contactTags().isEmpty)
        XCTAssertTrue(try db.favorites().isEmpty)

        try seed()
        try db.wipe()
        XCTAssertEqual(try db.conversationPrefs(), ConversationPrefs())
        XCTAssertTrue(try db.contactTags().isEmpty)
        XCTAssertTrue(try db.favorites().isEmpty)
        db.close()
    }
}

/// 引擎层：置顶排序、重启持久化、标签计数只算联系人、收藏增删
@MainActor
final class LocalFeaturesEngineTests: XCTestCase {
    private func makeEngine(dir: URL) throws -> ChatEngine {
        try ChatEngine(config: .init(
            serverURL: URL(string: "http://127.0.0.1:9")!,
            dataDir: dir,
            keychainService: "echo-test-local-\(UUID().uuidString)",
            keychainUseSecurity: false,
            autoReconnect: false
        ))
    }

    /// 引擎的 db 是私有的：拿同一主密钥另开一条 SQLite 连接造数据，再用公开 API 触发 refreshFromDB
    private func openSideDB(dir: URL) throws -> EchoDB {
        let key = try Data(contentsOf: dir.appendingPathComponent("master.key"))
        return try EchoDB(path: dir.appendingPathComponent("echo.sqlite").path, key: key)
    }

    func testPinnedSortsFirstAndSurvivesRestart() throws {
        let dir = try makeTempDir("engine-pin")
        let engine = try makeEngine(dir: dir)
        let db = try openSideDB(dir: dir)
        try db.upsertContact(UserPublic(id: "u1", username: "bob", displayName: "Bob"))
        try db.upsertContact(UserPublic(id: "u2", username: "carol", displayName: "Carol"))
        _ = try db.insertMessage(StoredMessage(
            clientMsgId: "m1", peerId: "u1", direction: .incoming,
            payload: .makeText("hi"), status: .received, createdAt: 1000
        ))
        _ = try db.insertMessage(StoredMessage(
            clientMsgId: "m2", peerId: "u2", direction: .incoming,
            payload: .makeText("yo"), status: .received, createdAt: 2000
        ))
        db.close()

        // 用 setMuted 触发 refreshFromDB 把外部写入的会话读进来
        engine.setMuted(true, for: "u1")
        XCTAssertEqual(engine.conversations.map(\.peerId), ["u2", "u1"], "默认按最近活跃倒序")
        engine.setPinned(true, for: "u1")
        XCTAssertEqual(engine.conversations.map(\.peerId), ["u1", "u2"], "置顶会话排最前")
        XCTAssertTrue(engine.isPinned("u1"))
        XCTAssertTrue(engine.isMuted("u1"))

        // 重启后偏好仍在（重开后首次 refresh 才读库）
        let reopened = try makeEngine(dir: dir)
        reopened.setMuted(true, for: "u1")
        XCTAssertTrue(reopened.isPinned("u1"))
        XCTAssertTrue(reopened.isMuted("u1"))
        XCTAssertEqual(reopened.conversations.map(\.peerId), ["u1", "u2"])
    }

    func testTagsCountOnlyContactsTrimAndRename() throws {
        let dir = try makeTempDir("engine-tags")
        let engine = try makeEngine(dir: dir)
        let db = try openSideDB(dir: dir)
        try db.upsertContact(UserPublic(id: "u1", username: "bob", displayName: "Bob"))
        try db.upsertContact(UserPublic(id: "u2", username: "carol", displayName: "Carol"))
        // 已不是联系人的残留标签不计入分组计数
        try db.setContactTags(userId: "ghost", tags: ["同事"])
        db.close()

        // 引擎层会 trim / 去空 / 去重
        engine.setContactTags([" 同事 ", "", "同事", "老友"], for: "u1")
        engine.setContactTags(["同事"], for: "u2")
        XCTAssertEqual(Set(engine.contactTags["u1"] ?? []), ["同事", "老友"])
        var counts = Dictionary(uniqueKeysWithValues: engine.tagCounts.map { ($0.name, $0.count) })
        XCTAssertEqual(counts, ["同事": 2, "老友": 1])

        // 重命名合并去重
        engine.renameTag("老友", to: "同事")
        XCTAssertEqual(Set(engine.contactTags["u1"] ?? []), ["同事"])
        counts = Dictionary(uniqueKeysWithValues: engine.tagCounts.map { ($0.name, $0.count) })
        XCTAssertEqual(counts, ["同事": 2])

        // 空名/同名重命名被忽略
        engine.renameTag("同事", to: "   ")
        engine.renameTag("同事", to: "同事")
        XCTAssertEqual(engine.tagCounts.map(\.name), ["同事"])

        engine.deleteTag("同事")
        XCTAssertTrue(engine.tagCounts.isEmpty)
        XCTAssertTrue(engine.contactTags.isEmpty)
    }

    func testFavoritesThroughEngine() throws {
        let dir = try makeTempDir("engine-fav")
        let engine = try makeEngine(dir: dir)
        let first = StoredMessage(
            clientMsgId: "m1", peerId: "u1", direction: .incoming,
            payload: .makeText("第一条"), status: .received, createdAt: 1000
        )
        let second = StoredMessage(
            clientMsgId: "m2", peerId: "u1", direction: .outgoing,
            payload: .makeText("第二条"), status: .sent, createdAt: 2000
        )
        XCTAssertFalse(engine.isFavorited("m1"))
        engine.favorite(first)
        usleep(5_000)
        engine.favorite(second)
        XCTAssertTrue(engine.isFavorited("m1"))
        XCTAssertEqual(engine.favorites.map(\.clientMsgId), ["m2", "m1"])

        engine.unfavorite(clientMsgId: "m2")
        XCTAssertEqual(engine.favorites.map(\.clientMsgId), ["m1"])
        XCTAssertFalse(engine.isFavorited("m2"))

        // 重启后收藏仍在
        let reopened = try makeEngine(dir: dir)
        reopened.unfavorite(clientMsgId: "missing")
        XCTAssertEqual(reopened.favorites.map(\.clientMsgId), ["m1"])
        XCTAssertTrue(reopened.isFavorited("m1"))
    }
}
