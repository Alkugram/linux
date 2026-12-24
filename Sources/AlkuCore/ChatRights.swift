import Foundation
import TDClient

/// What the account may do in a group or channel, from its member status there (`updateSupergroup`, `updateBasicGroup`)
/// and the chat's default permissions. The administration pages show only what this allows, as the Mac's do.
public struct ChatRights: Equatable {
    public enum Kind: String { case basicGroup, supergroup, gigagroup, channel }

    public var kind: Kind
    /// The supergroup's or basic group's own id.
    public var groupId: Int64
    public var isCreator = false
    public var isAdmin = false
    public var isMember = false
    public var isForum = false
    /// The chat is public: it has an active username.
    public var isPublic = false
    /// The administrator rights the account has, by the Mac's names (`names`).
    public var rights: Set<String> = []
    /// What every member may do (`chatPermissions`), by the Mac's names (`permissionNames`).
    public var permissions: Set<String> = []

    /// `chatAdministratorRights`: the names the Mac's documents use, and TDLib's.
    public static let names: [(name: String, field: String)] = [
        ("changeInfo", "can_change_info"), ("postMessages", "can_post_messages"), ("editMessages", "can_edit_messages"), ("deleteMessages", "can_delete_messages"),
        ("inviteUsers", "can_invite_users"), ("banUsers", "can_restrict_members"), ("pinMessages", "can_pin_messages"), ("manageTopics", "can_manage_topics"),
        ("addAdmins", "can_promote_members"), ("manageCalls", "can_manage_video_chats"), ("postStories", "can_post_stories"), ("editStories", "can_edit_stories"),
        ("deleteStories", "can_delete_stories"), ("manageDirect", "can_manage_direct_messages"), ("manageTags", "can_manage_tags"),
        ("manageWelcomeMessages", "can_send_welcome_messages"), ("anonymous", "is_anonymous"),
    ]

    /// `chatPermissions`: the names peer.permission_titles.loom uses, and TDLib's, in the Mac's order; `media` ones are
    /// under "Send media".
    public static let permissionNames: [(name: String, field: String, media: Bool)] = [
        ("text", "can_send_basic_messages", false), ("photos", "can_send_photos", true), ("videos", "can_send_videos", true), ("stickers", "can_send_other_messages", true),
        ("music", "can_send_audios", true), ("files", "can_send_documents", true), ("voice", "can_send_voice_notes", true), ("videoMessages", "can_send_video_notes", true),
        ("links", "can_add_link_previews", true), ("polls", "can_send_polls", true), ("reactions", "can_react_to_messages", true),
        ("addMembers", "can_invite_users", false), ("pinMessages", "can_pin_messages", false), ("editRank", "can_edit_tag", false),
        ("topics", "can_create_topics", false), ("changeInfo", "can_change_info", false),
    ]

    public static func rights(_ object: TDObject?) -> Set<String> { Set(names.filter { object?.bool($0.field) == true }.map(\.name)) }
    public static func permissions(_ object: TDObject?) -> Set<String> { Set(permissionNames.filter { object?.bool($0.field) == true }.map(\.name)) }
    public static func td(rights: Set<String>) -> [String: Any] {
        var fields: [String: Any] = ["@type": "chatAdministratorRights", "can_manage_chat": true]
        for right in names { fields[right.field] = rights.contains(right.name) }
        return fields
    }
    public static func td(permissions: Set<String>) -> [String: Any] {
        var fields: [String: Any] = ["@type": "chatPermissions"]
        for permission in permissionNames { fields[permission.field] = permissions.contains(permission.name) }
        return fields
    }

    public init(kind: Kind, groupId: Int64) {
        self.kind = kind
        self.groupId = groupId
    }

    /// nil for a chat that is not a group or channel, or one TDLib has said nothing about.
    public init?(_ chatId: Int64, _ store: Store) {
        guard let chat = store.chats[chatId]?.raw, let type = chat.object("type") else { return nil }
        let group: TDObject?
        if type.type == "chatTypeSupergroup" {
            let id = type.int("supergroup_id") ?? 0
            group = store.supergroups[id]
            self.init(kind: type.bool("is_channel") ? .channel : group?.bool("is_broadcast_group") == true ? .gigagroup : .supergroup, groupId: id)
        } else if type.type == "chatTypeBasicGroup" {
            let id = type.int("basic_group_id") ?? 0
            group = store.basicGroups[id]
            self.init(kind: .basicGroup, groupId: id)
        } else { return nil }
        guard let group else { return nil }
        isForum = group.bool("is_forum")
        isPublic = !((group.object("usernames")?["active_usernames"] as? [Any]) ?? []).isEmpty
        permissions = Self.permissions(chat.object("permissions"))
        let status = group.object("status")
        switch status?.type {
        case "chatMemberStatusCreator": isCreator = true; isAdmin = true; isMember = status?.bool("is_member") != false; rights = Set(Self.names.map(\.name))
        case "chatMemberStatusAdministrator": isAdmin = true; isMember = true; rights = Self.rights(status?.object("rights"))
        case "chatMemberStatusMember": isMember = true
        case "chatMemberStatusRestricted":
            isMember = status?.bool("is_member") == true
            permissions.formIntersection(Self.permissions(status?.object("permissions")))
        default: permissions = []
        }
    }

    public var isChannel: Bool { kind == .channel }
    public func has(_ right: String) -> Bool { isCreator || rights.contains(right) }

    // MARK: What the pages may offer

    /// Name, photo and description; every member of a group may when its permissions say so.
    public var canChangeInfo: Bool { has("changeInfo") || !isChannel && isMember && permissions.contains("changeInfo") }
    /// The profile's Edit button.
    public var canEdit: Bool { isAdmin || canChangeInfo }
    /// Members' permissions, exceptions and removed users.
    public var canRestrict: Bool { has("banUsers") }
    /// Invite links and join requests.
    public var canInviteByLink: Bool { has("inviteUsers") }
    public var canAddMembers: Bool { has("inviteUsers") || !isChannel && isMember && permissions.contains("addMembers") }
    public var canPin: Bool { has("pinMessages") || !isChannel && isMember && permissions.contains("pinMessages") }
    public var canPromote: Bool { has("addAdmins") }
    /// Public or private, the link, protected content.
    public var canSetType: Bool { isCreator }
    public var canDelete: Bool { isCreator }
    public var canSeeAdmins: Bool { isAdmin || !isChannel }
    /// Topics on or off.
    public var canSetForum: Bool { isCreator && (kind == .supergroup || kind == .basicGroup) }
}

/// What members may not do, as a bit mask over `ChatRights.permissionNames`: peer.restricted.loom works with one.
public enum Restrictions {
    public static func mask(_ names: some Sequence<String>) -> Int {
        let names = Set(names)
        return ChatRights.permissionNames.enumerated().reduce(0) { names.contains($1.element.name) ? $0 | 1 << $1.offset : $0 }
    }
    public static func names(_ mask: Int) -> Set<String> { Set(ChatRights.permissionNames.enumerated().filter { mask & 1 << $0.offset != 0 }.map(\.element.name)) }
    public static let all = mask(ChatRights.permissionNames.map(\.name))
    public static let media = mask(ChatRights.permissionNames.filter(\.media).map(\.name))
    static let text = mask(["text"]), links = mask(["links"])
    /// The restrictions with a right (or several) allowed or taken away. A link is written: links need text.
    public static func toggle(_ flags: Int, _ mask: Int, allowed: Bool) -> Int {
        if allowed { return flags & ~(mask & links != 0 && mask != media ? mask | text : mask & text == 0 && flags & text != 0 ? mask & ~links : mask) }
        return flags | mask | (mask & text != 0 ? links : 0)
    }
    /// "gifs" and "media" for the texts that name what is not allowed, in the Mac's order.
    public static func kinds(_ flags: Int) -> [String] {
        let missing = names(flags)
        var kinds: [String] = []
        for permission in ChatRights.permissionNames where missing.contains(permission.name) {
            if permission.media, flags & media == media { if !kinds.contains("media") { kinds.append("media") }; continue }
            kinds.append(permission.name == "stickers" ? "gifs" : permission.name)
        }
        return kinds
    }
}
