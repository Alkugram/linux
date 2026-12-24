import Foundation
import TDClient

/// What the user may do with a forum's topics (ForumTopicActionPermissions): TDLib's `can_create_topics` permission and
/// the administrator's `can_manage_topics`, `can_delete_messages` and `can_pin_messages` rights.
public struct TopicRights: Equatable {
    public var canCreate = false
    public var canManage = false
    public var canDelete = false
    public var canPin = false
    /// Administrators write in closed topics too.
    public var isAdmin = false

    public init(_ store: Store, _ chatId: Int64) {
        guard let chat = store.chats[chatId], let type = chat.raw.object("type"),
              let status = store.supergroups[type.int("supergroup_id") ?? 0]?.object("status") else { return }
        let permissions = chat.raw.object("permissions")
        switch status.type {
        case "chatMemberStatusCreator":
            (canCreate, canManage, canDelete, canPin, isAdmin) = (true, true, true, true, true)
        case "chatMemberStatusAdministrator":
            let rights = status.object("rights")
            isAdmin = true
            canManage = rights?.bool("can_manage_topics") ?? false
            canDelete = rights?.bool("can_delete_messages") ?? false
            canPin = canManage
            canCreate = canManage || permissions?.bool("can_create_topics") == true
        case "chatMemberStatusMember":
            canCreate = permissions?.bool("can_create_topics") ?? false
        case "chatMemberStatusRestricted":
            canCreate = (permissions?.bool("can_create_topics") ?? false) && status.object("permissions")?.bool("can_create_topics") == true
        default: break
        }
    }

    public func canClose(_ topic: TopicSummary) -> Bool { !topic.isGeneral && (topic.isOutgoing || canManage) }
    public func canEdit(_ topic: TopicSummary) -> Bool { topic.isOutgoing || canManage }
    public func canDelete(_ topic: TopicSummary) -> Bool { !topic.isGeneral && canDelete }
    /// Whether one may write into a topic that may be closed.
    public func canWrite(_ topic: TopicSummary?) -> Bool { topic?.isClosed != true || isAdmin || topic?.isOutgoing == true }
}
