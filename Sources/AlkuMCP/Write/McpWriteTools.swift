/// The changing tools that have files of their own. A new group: a line here.
enum McpWriteTools {
    static let groups: [McpToolGroup] = [
        McpWriteMessages.group, McpWriteMedia.group, McpWriteChats.group, McpWriteFolders.group, McpWriteGroups.group,
        McpWritePeople.group, McpWriteProfile.group, McpWriteStories.group, McpWriteBusiness.group, McpWriteSettings.group, McpWriteExports.group, McpNews.changing,
    ]
}
