#!/usr/bin/env python3
"""Exports the images that Telegram for macOS's chat list / sidebar Loom documents refer to
(chatlist.list.loom, chatlist.row-fields.loom, chatlist.folders.loom, sidebar.folders.loom)
as PNG files a Linux client can tint at runtime. Run on the Mac:

  scripts/export-mac-icons.py ~/AlkuGram-macOS Sources/AlkuLoom/Icons

For every loom image name it writes <name>.png and <name>@2x.png. Where the Mac tints an asset
with a palette colour (`NSImage.precomposed(color)` = clip to the asset's alpha, fill colour) the
PNG is a WHITE alpha mask and icons.json names the palette field in "tint"; multiply white by that
colour at runtime. Where the Mac draws the asset untinted, the PNG keeps its own colours and
"tint" is null. Icons the Mac composes from several pieces carry a "layers" list (draw order,
bottom first); each layer has its own file, tint and rect in points. Tints written "field@0.5"
mean the palette colour with that alpha; tints named in "derivedTints" are computed from the palette.

Mapping source of truth (AlkuGram-macOS):
  packages/ChatListUI/Sources/ChatListUI/ChatListLoomLibrary.swift  namedImages()
  Telegram-Mac/packages-integration/hooks/LoomUIInstall.swift          named[...] / chatListPinned/Muted
  packages/TelegramTheme/Sources/TelegramTheme/Appearance.swift        TelegramIconsTheme(...) builders
  packages/TelegramTheme/Sources/TelegramTheme/TelegramThemeHooks.swift  resource enum -> imageset name
  packages/LocalAnimations/Sources/LocalAnimations/FolderIcons.swift   folder emoji -> Icon_Sidebar_*

Rasterising is done by one `swift` run using CoreGraphics (macOS only). stdlib only otherwise.
"""
import json, os, subprocess, sys, tempfile

SRB_BG = "selectedRowBadgeBackground"
SRB_FG = "selectedRowBadgeForeground"

DERIVED = {
    SRB_BG: "palette.hasSubtleListSelection ? badge : underSelectedColor",
    SRB_FG: "palette.hasSubtleListSelection ? background : accentSelect",
    "selectedRowVerifiedStar": "palette.hasSubtleListSelection ? listSelectionText : underSelectedColor",
    "selectedRowVerifiedCheck": "palette.hasSubtleListSelection ? onFillColor(listSelectionText) : accentIcon",
    "onFillColor(basicAccent)": "ColorPalette.onFillColor(basicAccent): readable colour on top of basicAccent",
}


def L(asset=None, tint=None, rect=None, shape=None, suffix=None, centered=False, flip=False, mirror=False):
    """One drawing layer. asset = imageset name, or shape='ellipse' with rect=(x,y,w,h) in points.
    flip = drawn upside down (the Mac's precomposed(flipVertical: true)); mirror = left to right (flipHorizontal: true)."""
    return {"asset": asset, "tint": tint, "rect": rect, "shape": shape, "suffix": suffix, "centered": centered, "flip": flip, "mirror": mirror}


ICONS = {}  # loom name -> {"size": (w,h) or None (= asset size), "layers": [...], "source": str}


def simple(name, asset, tint, source):
    ICONS[name] = {"size": None, "layers": [L(asset, tint)], "source": source}


def pair(name, asset, tint, active_tint, source):
    simple(name, asset, tint, source)
    simple(name + "Active", asset, active_tint, source.replace("{a}", "Active").replace("{s}", "Selected"))


# --- chat.history.drawn.visual.loom, .audio.loom: a video still loading, and one playing without its sound
simple("icon.videoDownload", "Icon_StreamingDownload", "white", "icons.streamingVideoDownload")
simple("icon.videoDownloadCompact", "Icon_VideoCompactFetching", "white", "icons.videoCompactFetching")
simple("icon.videoCancelCompact", "Icon_CompactStreamingFetchingCancel", "white", "icons.compactStreamingFetchingCancel")
ICONS["icon.roundMuted"] = {"size": (30, 30), "source": "ChatLoomRoundVideo.mutedThumb",
                            "layers": [L(shape="ellipse", rect=(0, 0, 30, 30), tint="#00000099", suffix="bg"),
                                       L("Icon_VideoMessageMutedIcon", None, centered=True)]}

# --- gallery.video.loom: the quality badge and the small window over the others
for _name in ("Auto", "SD", "HD"):
    simple("icon.videoQuality" + _name, "Icon_VideoSettings_" + _name, "white", "LoomUIInstall videoQuality" + _name)
for _name in ("Play", "Pause", "Muted", "Unmuted", "Out", "Close"):
    simple("icon.galleryPip" + _name, "Icon_Pip_" + _name, "white", "LoomUIInstall galleryPip" + _name)

# --- link previews of videos (ExternalVideoLoader.playIcon)
simple("icon.youTubePlay", "icon_YouTubePlay", None, "ExternalVideoLoader youtubeIcon")
simple("icon.vimeoPlay", "Icon_VimeoPlay", None, "ExternalVideoLoader vimeoIcon")

# --- qr.studio.loom (QrStudioLoomLibrary's image source)
for _name in ("close", "share"):
    simple("icon.qrStudio." + _name, "qr_studio_" + _name, "text", "QrStudioImageSource " + _name)
for _name in ("color", "emoji", "gift"):
    simple("icon.qrStudio.tab-" + _name, "qr_studio_tab_" + _name, "text", "QrStudioImageSource tab-" + _name)

# --- stories.stealthmode.loom and the story menus
simple("icon.storyStealthMode", "Icon_Story_StealthMode", None, "LoomUIInstall storyStealthMode")
simple("icon.storyStealthModeRewind5", "Icon_Story_StealthMode_Rewind_5", "accent", "LoomUIInstall storyStealthModeRewind5")
simple("icon.storyStealthModeRewind25", "Icon_Story_StealthMode_Rewind_25", "accent", "LoomUIInstall storyStealthModeRewind25")
simple("icon.story.repostGray", "Icon_StoryView_Repost", "listGrayText", "StoryPrivacyLoomLibrary repostIcon")
for asset in ["menu_eye_slash", "menu_statistics"]:
    simple("icon.menu." + asset, asset, "text@0.85", "MenuAnimation." + asset + " (story menus, text@0.85)")

# --- stars.reaction.loom (LoomUIInstall.swift 760, 876-878)
simple("icon.affiliateExpand", "Icon_Affiliate_Expand", "accent", "LoomUIInstall affiliateExpand")
simple("icon.starReactionPreview", "star_small", "white", "LoomUIInstall starReactionPreview")
simple("icon.starReactionAnonymous", "Icon_AuthorHidden", "white", "icons.chat_hidden_author")
ICONS["icon.starReactionCount"] = {"size": None, "layers": [L("Icon_Peer_Premium", "white")], "source": "LoomUIInstall starReactionCount (zoom 0.875)"}
# --- affiliate.programs, affiliate.program, affiliate.link (LoomUIInstall.swift 754-782, 975, 1013-1019)
for n in ["Shield", "Eye", "Thumb"]:
    simple("icon.affiliate" + n, "Icon_BotAffiliate_" + n, "accent", "LoomUIInstall affiliate" + n)
simple("icon.affiliateNext", "Icon_GeneralNext", "grayIcon@0.5", "icons.generalNext")
simple("icon.affiliatePersonSmall", "Icon_Affiliate_PersonSmall", "underSelectedColor", "LoomUIInstall affiliatePersonSmall")
simple("icon.affiliateChevron", "Icon_Affiliate_Chevron", "grayIcon", "LoomUIInstall affiliateChevron")
ICONS["icon.affiliateLinkBadge"] = {"size": (20, 20), "source": "AffiliateLoomLibrary.linkBadge",
                                    "layers": [L(shape="ellipse", rect=(0, 0, 20, 20), tint="background", suffix="bg"), L(shape="ellipse", rect=(2, 2, 16, 16), tint="accent", suffix="disc"),
                                               L("Icon_Affiliate_LinkSmall_Badge", "underSelectedColor", centered=True)]}
ICONS["icon.affiliateBadge"] = {"size": (35, 35), "source": "AffiliateProgramLoomLibrary.badge",
                                "layers": [L(shape="ellipse", rect=(0, 0, 35, 35), tint="background", suffix="bg"), L("Icon_Affiliate_Badge", None, centered=True)]}
# --- monetization.revenue, monetization.promo (LoomUIInstall.swift 1006-1012, 1076-1084)
simple("icon.fragmentWithdrawLock", "Icon_Fragment_Lock", "underSelectedColor", "LoomUIInstall fragmentAdsIcons balance-lock")
simple("icon.fragmentAffiliate", "Icon_Affiliate_EarnStars", None, "LoomUIInstall fragmentAdsIcons affiliate")
for n, a in [("Stars", "Stars"), ("Android", "Android"), ("PremiumBot", "PremiumBot"), ("Broadcast", "PaidBroadcast"), ("Fragment", "Fragment")]:
    simple("icon.fragmentTransaction" + n, "Icon_StarTransaction_Row_" + a, None, "LoomUIInstall fragmentAdsIcons transactions")
simple("icon.fragmentMonetization", "Icon_Fragment_Monetization", "underSelectedColor", "LoomUIInstall fragmentMonetization")
for n in ["Ads", "SplitRevenue", "TonPayment"]:
    simple("icon.fragment" + n, "Icon_Fragment_" + n, "accent", "LoomUIInstall fragment" + n)
# --- channel.wallpapers, chat.delete_group_messages (LoomUIInstall.swift 706, 707, 1111, 1113)
simple("icon.attachPhotoAccent", "Icon_AttachPhoto", "accent", "LoomUIInstall attachPhotoAccent")
simple("icon.editorDeleteRed", "Icon_Editor_Delete", "redUI", "LoomUIInstall editorDeleteRed")
simple("icon.smallChevronUp", "Icon_Small_Chevron_Up", "text", "LoomUIInstall smallChevronUp")
simple("icon.replyGroup", "Icon_Reply_Group", "text", "LoomUIInstall replyGroup")
# --- community.view.loom
simple("icon.communityAvatarStack", "Icon_Community_AvatarStack", "accent", "community.edit.loom")
ICONS["icon.communityHidden"] = {"size": (20, 20), "source": "generateCommunityHiddenIcon",
                                 "layers": [L(shape="ellipse", rect=(0, 0, 20, 20), tint="background", suffix="bg"), L("Icon_Community_Hidden", "grayIcon", rect=(4, 3, 12, 15))]}
# --- chatlist.list.loom: row marks and states -----------------------------------------------------
pair("icon.chatListSecret", "Icon_SecretChatLock", "accent", "listSelectionText", "icons.secretImage{s}")
pair("icon.chatListMuted", "Icon_DialogMute", "grayIcon", "listSelectionText", "icons.dialogMuteImage{s}")
pair("icon.chatListPinned", "Icon_ChatListPinned", "grayIcon", "listSelectionText", "icons.pinnedImage{s}")
pair("icon.chatListSending", "Icon_ChatStateSending", "grayIcon", "listSelectionText", "icons.sendingImage{s}")
pair("icon.chatListSent", "Icon_MessageCheckMark1", "accentIcon", "listSelectionText", "icons.outgoingMessageImage{s}")
for n, t in (("icon.chatListRead", "accentIcon"), ("icon.chatListReadActive", "listSelectionText")):
    # ChatListLoomLibrary.namedImages read(): sent check at x=0, read check at x=4, canvas (w+4, h)
    ICONS[n] = {"size": (16, 12), "layers": [L("Icon_MessageCheckMark1", t, (0, 0, 12, 12)),
                                             L("Icon_MessageCheckmark2", t, (4, 0, 12, 12))],
                "flatten": True, "source": "read(outgoingMessageImage, readMessageImage)"}
# --- chat.history.list.drawn.loom: checks in outgoing bubbles (icons.chatReadMarkInBubble{1,2}_outgoing) --------
simple("icon.bubbleSent", "Icon_MessageCheckMark1", "grayIconBubble_outgoing", "icons.chatReadMarkInBubble1_outgoing")
simple("icon.bubbleRead", "Icon_MessageCheckmark2", "grayIconBubble_outgoing", "icons.chatReadMarkInBubble2_outgoing")
simple("icon.overlaySent", "Icon_MessageCheckMark1", "white", "icons.chatReadMarkOverlayBubble1")
simple("icon.overlayRead", "Icon_MessageCheckmark2", "white", "icons.chatReadMarkOverlayBubble2")
simple("icon.overlaySending", "Icon_ChatStateSending", "white", "icons.chatSendingOverlayFrame")
simple("icon.bubbleSending", "Icon_ChatStateSending", "grayIconBubble_outgoing", "icons.chatSendingInBubble_outgoing")
# The mention and reaction buttons over the history (generateChatMention: the asset in the text colour). (mac6-reading)
simple("icon.chatMention", "Icon_ChatMention", "text", "icons.chatMention")
simple("icon.chatReactionsBadge", "Icon_ReactionButton", "text", "icons.chat_reactions_badge")
simple("icon.bubbleFailed", "Icon_MessageSentFailed", None, "icons.errorImage (untinted)")
# --- channel posts (ChatCompactChromeChannel / ChatLoomDrawnRowChrome.addComments) ----------------------------------
simple("icon.bubbleViewsIn", "Icon_ChannelViews", "grayIconBubble_incoming", "icons.chatChannelViewsInBubble_incoming")
simple("icon.bubbleViewsOut", "Icon_ChannelViews", "grayIconBubble_outgoing", "icons.chatChannelViewsInBubble_outgoing")
simple("icon.bubbleViewsOverlay", "Icon_ChannelViews", "white", "icons.chatChannelViewsOverlayBubble (precomposed(.white))")
simple("icon.chatShare", "Icon_ChannelShare", "accent", "icons.chat_share_message; over a wallpaper chat_share_bubble")
# The button of a forward that opens the message it came from. (mac9-tail)
simple("icon.chatGoto", "Icon_ChatGoMessage", "accentIcon", "icons.chat_goto_message")
simple("icon.chatGotoBubble", "Icon_GotoBubbleMessage", "white", "chat_goto_message_bubble, tinted with chatServiceItemTextColor")
# precomposed(flipVertical: true), drawn through ChatLoomDrawnPoll.flippedBlock: upright again
simple("icon.channelComments", "Icon_ChannelComments_Bubble", "accentIcon", "icons.channel_comments_bubble (flippedBlock)")
ICONS["icon.channelCommentsNext"] = {"size": None, "layers": [L("Icon_ChannelComments_Next", "accentIcon", flip=True)],
                                     "source": "icons.channel_comments_bubble_next (flipVertical)"}
# --- chat.history.drawn.audio.loom: voice / music / file rows (ChatMediaPresentation.playThumb / fileThumb, bubbled) ----
simple("icon.audioPlayIn", "Icon_ChatMusicPlay", "fileActivityForegroundBubble_incoming", "icons.chatMusicPlayBubble_incoming")
simple("icon.audioPlayOut", "Icon_ChatMusicPlay", "fileActivityForegroundBubble_outgoing", "icons.chatMusicPlayBubble_outgoing")
for n, t in (("icon.fileThumbIn", "fileActivityForegroundBubble_incoming"), ("icon.fileThumbOut", "fileActivityForegroundBubble_outgoing")):
    ICONS[n] = {"size": None, "layers": [L("Icon_MessageFile", t, flip=True)],
                "source": "icons.chatFileThumbBubble_" + ("incoming" if n.endswith("In") else "outgoing") + " (flipVertical)"}
# generatePlayerListAlbumPlaceholder: a 40x40 fileActivityBackground circle, the album-art note centred in fileActivityForeground
ICONS["icon.musicPlaceholder"] = {"size": (40, 40), "source": "icons.chatMusicPlaceholder",
                                  "layers": [L(None, "fileActivityBackground", (0, 0, 40, 40), "ellipse"),
                                             L("Icon_MusicPlayerSmallAlbumArtPlaceholder", "fileActivityForeground", suffix="note", centered=True)]}
# --- AlkuGram for Linux composer (Telegram for macOS chat input: icons.chatSendMessage / chatAttach) -------------
simple("icon.chatSend", "Icon_SendMessage", "accentIcon", "icons.chatSendMessage")
simple("icon.chatAttach", "Icon_ChatAttach", "text", "icons.chat_input_attach (ChatInputAttachView, glass composer)")
simple("icon.chatEntertainment", "Icon_Entertainments", "darkGrayText", "icons.chatEntertainment (ChatInputActionsShared.entertainmentImage)")
simple("icon.chatEntertainmentActive", "Icon_Entertainments", "accent", "icons.chatEntertainment under the pointer (ControlStyle.highlight)")
simple("icon.chatEntertainmentSticker", "Icon_ChatEntertainmentSticker", "darkGrayText", "icons.chatEntertainmentSticker")
simple("icon.chatEntertainmentStickerActive", "Icon_ChatEntertainmentSticker", "accent", "icons.chatEntertainmentSticker under the pointer (ControlStyle.highlight)")
simple("icon.chatSendLarge", "Icon_SendMessage_Large", "underSelectedColor", "icons.send_message_large (ChatInputSendModel.sendIcon, in-field send capsule)")
simple("icon.chatInputDismiss", "Icon_Browser_Close", "text", "icons.chat_header_dismiss (ChatInputAccessory dismiss)")
simple("icon.chatSecretTimer", "Icon_SecretTimer", "darkGrayText", "icons.chatSecretTimer (secret chats)")
simple("icon.chatChannelUnmute", "Icon_InputChannelUnmute", "darkGrayText", "icons.inputChannelUnmute (ChatInputView, channels you post to)")
simple("icon.chatChannelMute", "Icon_InputChannelMute", "darkGrayText", "icons.inputChannelMute (silent posting)")
# --- AlkuGram for Linux chat header cluster (icons.chat_header_search / _call / _actions, tinted text) --------
simple("icon.chatHeaderSearch", "Icon_SearchChatMessages", "text", "icons.chat_header_search")
simple("icon.chatHeaderCall", "Icon_CallNavigationHeader", "text", "icons.chat_header_call")
simple("icon.chatHeaderActions", "Icon_ChatActions", "text", "icons.chat_header_actions")
simple("icon.chatHeaderPinnedList", "Icon_ChatPinnedList", "text", "icons.chat_header_pinned_list")
simple("icon.chatHeaderDismiss", "Icon_Browser_Close", "text", "icons.chat_header_dismiss")
simple("icon.chatHeaderBack", "Icon_ChatNavigationBack", "text", "icons.chat_header_back")
# --- Folder sidebar (sidebar.folders.loom): FolderIcon.icon(for: .sidebar / .sidebarActive) = text@0.75 / accent ----
pair("icon.sidebar.AllChats", "Icon_Sidebar_AllChats", "text@0.75", "accent", "FolderIcon AllChats .sidebar{a}")
pair("icon.sidebar.Animal", "Icon_Sidebar_Animal", "text@0.75", "accent", "FolderIcon Animal .sidebar{a}")
pair("icon.sidebar.Book", "Icon_Sidebar_Book", "text@0.75", "accent", "FolderIcon Book .sidebar{a}")
pair("icon.sidebar.Bot", "Icon_Sidebar_Bot", "text@0.75", "accent", "FolderIcon Bot .sidebar{a}")
pair("icon.sidebar.Channel", "Icon_Sidebar_Channel", "text@0.75", "accent", "FolderIcon Channel .sidebar{a}")
pair("icon.sidebar.Coin", "Icon_Sidebar_Coin", "text@0.75", "accent", "FolderIcon Coin .sidebar{a}")
pair("icon.sidebar.Flash", "Icon_Sidebar_Flash", "text@0.75", "accent", "FolderIcon Flash .sidebar{a}")
pair("icon.sidebar.Folder", "Icon_Sidebar_Folder", "text@0.75", "accent", "FolderIcon Folder .sidebar{a}")
pair("icon.sidebar.Game", "Icon_Sidebar_Game", "text@0.75", "accent", "FolderIcon Game .sidebar{a}")
pair("icon.sidebar.Group", "Icon_Sidebar_Group", "text@0.75", "accent", "FolderIcon Group .sidebar{a}")
pair("icon.sidebar.Home", "Icon_Sidebar_Home", "text@0.75", "accent", "FolderIcon Home .sidebar{a}")
pair("icon.sidebar.Lamp", "Icon_Sidebar_Lamp", "text@0.75", "accent", "FolderIcon Lamp .sidebar{a}")
pair("icon.sidebar.Like", "Icon_Sidebar_Like", "text@0.75", "accent", "FolderIcon Like .sidebar{a}")
pair("icon.sidebar.Lock", "Icon_Sidebar_Lock", "text@0.75", "accent", "FolderIcon Lock .sidebar{a}")
pair("icon.sidebar.Love", "Icon_Sidebar_Love", "text@0.75", "accent", "FolderIcon Love .sidebar{a}")
pair("icon.sidebar.Mask", "Icon_Sidebar_Mask", "text@0.75", "accent", "FolderIcon Mask .sidebar{a}")
pair("icon.sidebar.Math", "Icon_Sidebar_Math", "text@0.75", "accent", "FolderIcon Math .sidebar{a}")
pair("icon.sidebar.Music", "Icon_Sidebar_Music", "text@0.75", "accent", "FolderIcon Music .sidebar{a}")
pair("icon.sidebar.Paint", "Icon_Sidebar_Paint", "text@0.75", "accent", "FolderIcon Paint .sidebar{a}")
pair("icon.sidebar.Personal", "Icon_Sidebar_Personal", "text@0.75", "accent", "FolderIcon Personal .sidebar{a}")
pair("icon.sidebar.Plane", "Icon_Sidebar_Plane", "text@0.75", "accent", "FolderIcon Plane .sidebar{a}")
pair("icon.sidebar.Read", "Icon_Sidebar_Read", "text@0.75", "accent", "FolderIcon Read .sidebar{a}")
pair("icon.sidebar.Sport", "Icon_Sidebar_Sport", "text@0.75", "accent", "FolderIcon Sport .sidebar{a}")
pair("icon.sidebar.Star", "Icon_Sidebar_Star", "text@0.75", "accent", "FolderIcon Star .sidebar{a}")
pair("icon.sidebar.Student", "Icon_Sidebar_Student", "text@0.75", "accent", "FolderIcon Student .sidebar{a}")
pair("icon.sidebar.Telegram", "Icon_Sidebar_Telegram", "text@0.75", "accent", "FolderIcon Telegram .sidebar{a}")
pair("icon.sidebar.Unmuted", "Icon_Sidebar_Unmuted", "text@0.75", "accent", "FolderIcon Unmuted .sidebar{a}")
pair("icon.sidebar.Unread", "Icon_Sidebar_Unread", "text@0.75", "accent", "FolderIcon Unread .sidebar{a}")
pair("icon.sidebar.Wine", "Icon_Sidebar_Wine", "text@0.75", "accent", "FolderIcon Wine .sidebar{a}")
pair("icon.sidebar.Work", "Icon_Sidebar_Work", "text@0.75", "accent", "FolderIcon Work .sidebar{a}")
simple("icon.sidebarEdit", "Icon_LeftSidebarEditFolders", "text@0.75", "icons.folders_sidebar_edit")
# --- The wallet (alku3-wallet): wallet.*.loom. "icon.wallet.<asset>" keep their own colours and are repainted at run time
# (WalletArt, the documents' walletHome:asset:<asset>:<colour>); the rest are the names the documents have.
for asset in ["Wallet_TransactionGram", "Wallet_TransactionCollectible", "Wallet_TransactionArrow", "Wallet_TransactionCard", "Wallet_TransactionWalt",
              "Wallet_CardGram", "Wallet_QrGram", "Wallet_ReceiveCopy", "Wallet_InfoFast", "Wallet_InfoCheap", "Wallet_InfoVerified",
              "Icon_SecretTimer", "Icon_Pip_Close", "WalletStakingEarnings", "WalletTransactionKey", "WalletTransactionKeyLarge"]:
    simple("icon.wallet." + asset, asset, None, "WalletHomeLoomLibrary walletHome:asset")
for asset in ["Wallet_InfoFast", "Wallet_InfoCheap", "Wallet_InfoVerified", "Wallet_InfoUseful", "Wallet_InfoSend", "Wallet_InfoTrade", "Wallet_InfoStore"]:
    simple("icon." + asset, asset, "accent", "WalletInfoLoomLibrary icons")
for asset in ["Wallet_InfoAttach", "Wallet_InfoSettings"]:
    simple("icon." + asset, asset, "grayText", "WalletInfoLoomLibrary icons")
simple("icon.walletTransactionGram", "Wallet_TransactionGram", None, "walletTransactionLoomEnvironment")
simple("icon.walletCollectible.close", "Icon_ChatSearchCancel", "accentIcon", "icons.modalClose")
simple("icon.walletCollectible.close.white", "Icon_Pip_Close", "white", "iconPipClose")
simple("icon.walletCollectible.more", "Icon_ChatActionsActive", "accentIcon", "icons.chatActionsActive")
simple("icon.walletCollectible.more.white", "Icon_ChatActions", "white", "iconChatActions")
simple("icon.walletCollectible.generalNext", "Icon_GeneralNext", "grayIcon@0.5", "icons.generalNext")
simple("icon.menu.menu_globe", "menu_globe", "text@0.85", "MenuAnimation.menu_globe (wallet menu, text@0.85)")
ICONS["icon.settings.money"] = {"size": (24, 24), "layers": [L("Icon_SettingsMoney", None, rect=(0, 0, 24, 24))], "source": "settingsMoneyIcon"}

# --- Main tab bar (main.tabbar.loom). The Mac draws its tabs as Lottie animations tinted text / accentIcon; the
# static Icon_Tab* glyphs stand in for them in the same colours. ---------------------------------------------------
pair("icon.tab.Contacts", "Icon_TabContacts", "text", "accentIcon", "tab_contacts (lottie colours)")
pair("icon.tab.Calls", "Icon_TabRecentCalls", "text", "accentIcon", "tab_calls (lottie colours)")
pair("icon.tab.Chats", "Icon_TabChatList", "text", "accentIcon", "tab_chats (lottie colours)")
pair("icon.tab.Settings", "Icon_TabSettings", "text", "accentIcon", "tab_settings (lottie colours)")
# --- Chat list top bar ---------------------------------------------------------------------------------------------
simple("icon.composeNewChat", "Icon_NewMessage", "accentIcon", "icons.composeNewChat")
# --- The empty chat (widget.emptychat.loom, widget.recentpeers.loom) ------------------------------------------------
simple("icon.emptyChatShowTips", "Icon_Empty_ShowTips", "text", "iconEmptyShowTips, text")
for w in ("Favorite", "Recent", "Both"):
    simple("icon.widgetPeers." + w.lower(), "Icon_Widget_Peers_" + w, "text", "icons.widget_peers_" + w.lower())
    simple("icon.widgetPeers." + w.lower() + ".active", "Icon_Widget_Peers_" + w, "accent", "icons.widget_peers_" + w.lower() + "_active")
simple("icon.searchField", "Icon_SearchField", "grayIcon", "search.searchImage")
simple("icon.chatListFailed", "Icon_MessageSentFailed", None, "icons.errorImage (untinted)")
simple("icon.chatListFailedActive", "Icon_DialogSendingError", None, "icons.errorImageSelected (untinted)")
pair("icon.chatListTopicClosed", "Icon_Forum_ClosedTopic", "grayIcon", "listSelectionText", "icons.chatlist_forum_closed_topic{a}")
pair("icon.chatListTopicArrow", "Icon_ChatList_Arrow", "text", "listSelectionText", "icons.chatlist_arrow{a}")
pair("icon.chatListStoryReply", "Icon_StoryReply", "grayIcon", "listSelectionText", "icons.story_chatlist_reply{a}")
simple("icon.chatListPreviewPlay", "Icon_ChatListThumbPlay", None, "icons.chat_list_thumb_play (untinted)")
simple("icon.chatListCommunityDropdown", "Icon_Community_AvatarDropdown", None, "ChatListLoomRows.communityDropdownImage (untinted)")

# unread marks: generateBadgeMention(image, bg, fg) == image.precomposed(bg)
for base, asset, tint, src in (("icon.chatListMention", "Icon_ChatListMention", "badge", "icons.chatListMention"),
                               ("icon.chatListReaction", "Icon_ReactionBadge", "redUI", "icons.reactions_badge"),
                               ("icon.chatListPoll", "Icon_ChatList_PollBadge", "badge", "icons.chatListPollBadge")):
    simple(base, asset, tint, src)
    simple(base + "Active", asset, SRB_BG, src + " active")
    simple(base + "Archived", asset, "badgeMuted", src + " archived")
    simple(base + "ArchivedActive", asset, SRB_BG, src + " archived active")

# gram badge: chatListGramBadgeIcon (ChatListRowView.swift) bg tinted + fg (untinted unless highlighted)
for suffix, bg, fg in (("", "badge", None), ("Muted", "badgeMuted", None), ("Active", SRB_BG, SRB_FG)):
    ICONS["icon.chatListGram" + suffix] = {"size": None, "source": "chatListGramBadgeIcon",
                                           "layers": [L("Icon_ChatList_GramBadgeBackground", bg),
                                                      L("Icon_ChatList_GramBadgeForeground", fg, suffix="fg")]}

# avatar star badge: generateAvatarStarBadge(color) = fill colour inside Icon_Star_Outline, star on top
for suffix, bg in (("", "background"), ("Active", "listSelectionBackground")):
    ICONS["icon.chatListStar" + suffix] = {"size": None, "source": "icons.avatar_star_badge" + ("_active" if suffix else ""),
                                           "layers": [L("Icon_Star_Outline", bg),
                                                      L("Icon_Star_Currency", None, suffix="star", centered=True)]}

# online dot: generateHitActiveIcon (code-drawn, two ellipses) -- reproduced exactly
for suffix, bg, fg in (("", "background", "accent"), ("Active", "listSelectionBackground", "listSelectionText")):
    ICONS["icon.chatListOnline" + suffix] = {"size": (12, 12), "source": "generateHitActiveIcon (code)",
                                             "layers": [L(None, bg, (0, 0, 12, 12), "ellipse"),
                                                        L(None, fg, (2, 2, 8, 8), "ellipse", suffix="dot")]}

# peer marks
for suffix, under, over in (("", "onFillColor(basicAccent)", "basicAccent"),
                            ("Active", "selectedRowVerifiedCheck", "selectedRowVerifiedStar")):
    ICONS["icon.peerVerified" + suffix] = {"size": (16, 16), "source": "generateDialogVerify(reversed: true)",
                                           "layers": [L(None, under, (4, 4, 8, 8), "ellipse", suffix="check"),
                                                      L("Icon_VerifyDialog", over, (0, 0, 16, 16))]}
pair("icon.peerPremium", "Icon_Peer_Premium", "accent", "listSelectionText", "generatePremium(small: true, color:)")

# banners / archive / notices
simple("icon.chatListArchiveCollapsed", "Icon_FilterArchive", "grayText", "ChatListLoomLibrary.namedImages")
simple("icon.chatListArchiveChevron", "Icon_Peer_Music_Chevron", "grayText", "ChatListLoomLibrary.namedImages")
simple("icon.chatListBannerClose", "Icon_VoiceChat_Tooltip_Close", "grayIcon", "ChatListLoomLibrary.namedImages")
for name, asset, tint in (("Logo", "Icon_Fragment_AdsLogo", "underSelectedColor"), ("Lock", "Icon_Fragment_Lock", "accent"),
                          ("Revenue", "Icon_Fragment_SplitRevenue", "accent"), ("Removal", "Icon_Fragment_NoAds", "accent"),
                          ("More", "Icon_ChatActionsActive", "grayIcon")):
    simple("icon.fragmentAds" + name, asset, tint, "LoomUIInstall fragmentAdsIcons")
simple("icon.chatListNoticeNext", "Icon_GeneralNext", "grayIcon@0.5", "icons.generalNext")
simple("icon.chatListNoticeClose", "Icon_ChatSearchCancel", "accentIcon", "icons.modalClose")

# --- chat list search, contacts, calls and settings tabs (ui-chatlist) ----------------------------------------------
simple("icon.emptySearch", "Icon_EmptySearchResults", "grayIcon", "icons.emptySearch")
simple("next", "Icon_GeneralNext", "grayIcon@0.5", "icons.generalNext (prelude RowNext)")
simple("icon.callOutgoing", "Icon_CallOutgoing", "grayIcon", "icons.callOutgoing")
simple("icon.createPhoneCall", "Icon_CreatePhoneCall", "accent", "LoomUIInstall icon.createPhoneCall")
simple("icon.settings.account_set_status", "Icon_Account_Set_Status", "accent", "icons.account_set_status")
simple("icon.settings.account_change_status", "Icon_Account_Change_Status", "accent", "icons.account_change_status")
simple("icon.settings.profileColor", "Icon_ChannelFeature_CoverColor", "accent", "SettingsRootImages profileColor")
# The Archived Chats row's avatar (ChatListLoomLibrary.RowImages.archive): chat_filter_archive_avatar, white, fitted
# into the 50-point circle less 20, on revealAction_accent_background.
ICONS["icon.chatListArchiveAvatar"] = {"size": (50, 50), "source": "RowImages.archive (chatlist archive avatar)",
                                       "layers": [L(shape="ellipse", rect=(0, 0, 50, 50), tint="revealAction_accent_background", suffix="bg"),
                                                  L("Icon_FilterArchive", "white", rect=(10, 10, 30, 30))]}
simple("icon.settingsQrCode", "Icon_WalletQR", "accentIcon", "icons.wallet_qr")
# --- profiles, New Group / New Channel, shared media (mac7-chats) ------------------------------------------------------
for n, a in (("copy", "Icon_FastCopyLink"), ("gift", "Icon_Gift_Birthday"), ("qr", "Icon_WalletQR")):
    simple("icon.peerRow." + n, a, "accent", "PeerInfoLoomRowsImages " + n)
simple("icon.profileHoursDown", "Icon_HorizontalChevron", "grayIcon", "icons.general_chevron_down")
ICONS["icon.profileHoursUp"] = {"size": None, "layers": [L("Icon_HorizontalChevron", "grayIcon", flip=True)], "source": "icons.general_chevron_up"}
simple("icon.newChatCamera", "Icon_AttachCamera", "grayIcon", "icons.newChatCamera")
simple("icon.channelIntro", "Icon_ChannelIntro", None, "icons.channelIntro (untinted)")
simple("icon.peerInfoAddMember", "Icon_NewContact", "accentIcon", "icons.peerInfoAddMember (upright)")
simple("icon.peerMediaEmpty", "Icon_EmptySharedMedia", "grayIcon", "icons.mediaEmptyShared")
simple("icon.peerMediaEmptyFiles", "Icon_EmptySharedFiles", None, "icons.mediaEmptyFiles (untinted)")
simple("icon.peerMediaEmptyMusic", "Icon_EmptySharedMusic", "grayIcon", "icons.mediaEmptyMusic")
simple("icon.peerMediaEmptyLinks", "Icon_EmptySharedLinks", "grayIcon", "icons.mediaEmptyLinks")
simple("icon.peerMediaDownload", "Icon_MediaDownload", "accentIcon", "icons.peerMediaDownloadFileStart")
# settings.root.loom's "settingsRoot:<g>:<key>" images: TelegramIconsTheme settingsIcon(...) = the coloured asset over
# a white square inset by 3 (generateSettingsIcon), 24 × 24, untinted.
SETTINGS_ICONS = {"settingsGeneral": "Icon_SettingsGeneral", "settingsStories": "Icon_SettingsStories",
                  "settingsNotifications": "Icon_SettingsNotifications", "settingsSecurity": "Icon_SettingsSecurity",
                  "settingsStorage": "Icon_SettingsStorage", "settingsSessions": "Icon_PrivacySettings_ActiveSessions",
                  "settingsAppearance": "Icon_AppearanceSettings", "settingsLanguage": "Icon_SettingsLanguage",
                  "settingsStickers": "Icon_SettingsStickers", "settingsFilters": "Icon_SettingsFilters",
                  "settingsFaq": "Icon_SettingsFaq", "settingsAskQuestion": "Icon_SettingsAskQuestion",
                  "settingsProxy": "Icon_SettingsProxy", "settingsBusiness": "Icon_SettingsBusiness",
                  "settingsStars": "Icon_Settings_Stars", "settingsWallet": "Icon_SettingsWallet"}
for key, asset in SETTINGS_ICONS.items():
    ICONS["icon.settings." + key] = {"size": (24, 24), "flatten": True, "source": "icons." + key + " (settingsIcon)",
                                     "layers": [L(shape="box", rect=(3, 3, 18, 18)), L(asset, None, rect=(0, 0, 24, 24))]}

# --- Settings pages (mac2-settings) --------------------------------------------------------------------------------
# The selected Settings row's icon: generateSettingsActiveIcon = the asset precomposed underSelectedColor over an
# accentSelect square inset by 3.
for key, asset in SETTINGS_ICONS.items():
    ICONS["icon.settings." + key + "Active"] = {"size": (24, 24), "source": "icons." + key + "Active (generateSettingsActiveIcon)",
                                                "layers": [L(shape="box", rect=(3, 3, 18, 18), tint="accentSelect", suffix="bg"),
                                                           L(asset, "underSelectedColor", rect=(0, 0, 24, 24))]}


def settings_icon(name, asset, source):
    """generateSettingsIcon: the coloured asset over a white square inset by 3, 24 x 24, untinted."""
    ICONS[name] = {"size": (24, 24), "flatten": True, "source": source,
                   "layers": [L(shape="box", rect=(3, 3, 18, 18)), L(asset, None, rect=(0, 0, 24, 24))]}


# settings.notifications.loom's CategoryRow icons (LoomUIInstall notifyIcons).
for key, asset in [("privateChats", "Icon_SettingsNotifyPrivateChats"), ("groupChats", "Icon_SettingsNotifyGroupChats"),
                   ("channels", "Icon_SettingsNotifyChannels"), ("stories", "Icon_SettingsNotifyStories"),
                   ("reactions", "Icon_SettingsNotifyReactions")]:
    settings_icon("icon.notify." + key, asset, "LoomUIInstall icon.notify." + key)
# settings.privacy.loom (PrivacySecurityLoomLibrary images): privacySettings_* = settingsIcon(...).
settings_icon("icon.privacy.twoStep", "Icon_PrivacySettings_TwoStep", "icons.privacySettings_twoStep")
settings_icon("icon.privacy.blocked", "Icon_PrivacySettings_Blocked", "icons.privacySettings_blocked")
settings_icon("icon.privacy.autoDelete", "Icon_PrivacySettings_AutoDelete", "icons.privacy_settings_autodelete")
settings_icon("icon.privacy.loginEmail", "Icon_PrivacySettings_Email", "generateSettingsIcon(iconPrivacySettingsEmail)")
# privacySettings_passcode: Icon_SettingsSecurity precomposed greenUI over the white square.
ICONS["icon.privacy.passcode"] = {"size": (24, 24), "source": "icons.privacySettings_passcode",
                                  "layers": [L(shape="box", rect=(3, 3, 18, 18), suffix="bg"), L("Icon_SettingsSecurity", "greenUI", rect=(0, 0, 24, 24))]}
# settings.data_storage.loom and stickers.installed.loom row icons: the coloured assets, untinted.
simple("icon.dataStorageUsage", "Icon_StorageUsage", None, "LoomUIInstall icon.dataStorageUsage")
simple("icon.dataNetworkUsage", "Icon_NetworkUsage", None, "LoomUIInstall icon.dataNetworkUsage")
for key, asset in [("Suggest", "Suggest"), ("Loop", "Loop"), ("Trending", "Trending"), ("Archive", "Archive"),
                   ("CustomEmoji", "CustomEmoji"), ("Reactions", "Reaction"), ("DynamicOrder", "DynamicOrder")]:
    simple("icon.installedStickers" + key, "Icon_InstalledStickers_" + asset, None, "icons.installed_stickers_" + key.lower())
simple("icon.proxyDeleteListItem", "Icon_MessageActionPanelDelete", "accentIcon", "icons.proxyDeleteListItem")
# prelude RowCheck's "check": generateCheckSelected(accent, underSelectedColor) = Icon_Check over a circle inset by 2.
ICONS["check"] = {"size": (20, 20), "source": "LoomUIInstall check (generateCheckSelected)",
                  "layers": [L(shape="ellipse", rect=(2, 2, 16, 16), tint="underSelectedColor", suffix="bg"), L("Icon_Check", "accent", rect=(0, 0, 20, 20))]}

# --- Message and chat context menus (AppMenu as prelude.loom's MenuRow draws it): ContextMenuItem itemImage =
# MenuAnimation.menu_* (drawn as Lottie "lottie:<name>:menu" tinted text@0.85, red when destructive; the imagesets
# are the same glyphs), the submenu chevron (AppMenu.Presentation.more = Icon_Menu_More tinted text) and the quick
# reaction strip's expand button (icons.reactions_show_more = Icon_Reactions_ShowMore, white).
for asset in ["menu_reply", "menu_copy", "menu_copy_link", "menu_edit", "menu_pin", "menu_unpin", "menu_forward",
              "menu_select_messages", "menu_report", "menu_edited", "menu_apps", "menu_show_info", "menu_mute",
              "menu_unmuted", "menu_clear_history"]:
    simple("icon.menu." + asset, asset, "text@0.85", "MenuAnimation." + asset + " (MenuRow lottie, text@0.85)")
# Quoting (mac8-select): the menu's item, and the mark on a reply to a quote (the reply's own colour).
simple("icon.menu.menu_quote", "menu_quote", "text@0.85", "MenuAnimation.menu_quote")
simple("icon.menuCocoon", "menu_cocoon", "white", "ChatLoomDrawnReply: the mark of a summary, in the reply's colour")
simple("icon.replyQuote", "Icon_Quote", "white", "ChatAccessoryPresentation.quoteIcon")
simple("icon.menu.menu_save_as", "menu_save_as", "text@0.85", "MenuAnimation.menu_save_as (Save As…)")
simple("icon.menu.menu_retract_vote","menu_retract_vote","text@0.85","MenuAnimation.menu_retract_vote")
simple("icon.menu.menu_stop_poll","menu_stop_poll","text@0.85","MenuAnimation.menu_stop_poll")
simple("icon.pollSolutionIn", "Icon_QuizExplanation", "grayIconBubble_incoming", "icons.chat_quiz_explanation_bubble_incoming")
for side in ("incoming", "outgoing"):
    simple("icon.callCard." + side, "Icon_callNavigationHeader", "textBubble_" + side, "ChatCompactCallCard.button")
    simple("icon.callCardVideo." + side, "Icon_VideoCall", "textBubble_" + side, "ChatCompactCallCard.button")
    simple("icon.chatIV." + side, "Icon_ChatIV", "webPreviewActivityBubble_" + side, "ChatLoomDrawnWebpage.ivIcon")
simple("icon.joinGroupCall", "Icon_JoinGroupCall", "underSelectedColor", "LoomUIInstall (iconJoinGroupCall)")
simple("icon.groupCallInviteLarge", "Icon_GroupCall_Invite_Large", "underSelectedColor", "LoomUIInstall (iconGroupCallInviteLarge)")
simple("icon.fastCopyLink", "Icon_FastCopyLink", "accent", "icons.fast_copy_link")
simple("icon.mediaSecret", "Icon_SecretAutoremoveMedia", "white", "icons.chatSecretThumb (white over the dark disc)")
simple("icon.callArrow", "Icon_MessageCallOutgoing", "greenBubble_outgoing", "ChatCompactCallCard.arrowStyle")
simple("icon.callArrowMissed", "Icon_MessageCallIncoming", "redBubble_incoming", "ChatCompactCallCard.arrowStyle")
simple("icon.callArrowCancelled", "Icon_MessageCallOutgoing", "redBubble_outgoing", "ChatCompactCallCard.arrowStyle")
simple("icon.pollSolutionOut", "Icon_QuizExplanation", "grayIconBubble_outgoing", "icons.chat_quiz_explanation_bubble_outgoing")
for asset in ["menu_delete", "menu_leave"]:
    simple("icon.menu." + asset, asset, "redUI", "MenuAnimation." + asset + " (destructive: red)")
# Topics (mac7-topics): the message menu's "View N Replies", the topic rows' and the forum sidebar's menus, the header's button.
# News's menus: "Reload Feed", "Add to Chats".
for asset in ["menu_reload", "menu_message"]:
    simple("icon.menu." + asset, asset, "text@0.85", "MenuAnimation." + asset + " (News, text@0.85)")
for asset in ["menu_view_replies", "menu_pause", "menu_play", "menu_add_member", "menu_tag_filter", "menu_tag_remove", "menu_tag_rename"]:
    simple("icon.menu." + asset, asset, "text@0.85", "MenuAnimation." + asset + " (topics, text@0.85)")
for n, asset in (("", "Icon_MonoforumToggle"), ("Open", "Icon_MonoforumToggleFilled")):
    ICONS["icon.forumToggle" + n] = {"size": None, "layers": [L(asset, "text", mirror=True)], "source": "ChatUIHooks.forumSidebarToggleImage (flipHorizontal)"}
simple("icon.avatarMyNotes", "Icon_MyNotes", "white", "icons.chat_my_notes")
simple("icon.avatarAuthorHidden", "Icon_AuthorHidden", "white", "icons.chat_hidden_author")
# Kinds of chats as peers (TelegramFilterCategory.icon).
for n, asset in (("contacts", "FilterPrivateChats"), ("nonContacts", "FilterNonContacts"), ("groups", "FilterLargeGroups"), ("channels", "FilterChannels"), ("bots", "FilterBots"),
                 ("newChats", "Filter_NewChats"), ("existingChats", "Filter_ExistingChats")):
    simple("icon.category." + n, "Icon_" + asset, "white", "TelegramFilterCategory.icon")
simple("icon.topicGeneral", "Icon_Topic_General", "badgeMuted", "ForumUI.makeIconFile(isGeneral: true)")
simple("icon.topicGeneralActive", "Icon_Topic_General", "listSelectionText", "ForumUI.makeIconFile(isGeneral: true), selected row")
# The composer's attach menu (ChatInputAttachMenu.make: Photo or Video, File, Picture, Poll, Music, Location).
for asset in ["menu_shared_media", "menu_file", "menu_camera", "menu_poll", "menu_music", "menu_location", "menu_view_sticker_set"]:
    simple("icon.menu." + asset, asset, "text@0.85", "MenuAnimation." + asset + " (attach menu, text@0.85)")
# The chat header's ⋯ menu (ChatController+Menus.buildChatActionsMenu; mute durations; auto-delete).
for asset in ["menu_video_chat", "menu_video_call", "menu_create_group", "menu_change_colors", "menu_lock",
              "menu_restrict", "menu_unblock", "menu_search", "menu_autodelete_never", "menu_autodelete_1d",
              "menu_autodelete_1w", "menu_autodelete_1m", "menu_autodelete_customize", "menu_mute_for_1_hour",
              "menu_mute_for_2_days"]:
    simple("icon.menu." + asset, asset, "text@0.85", "MenuAnimation." + asset + " (chat menu, text@0.85)")
# The compose button's menu (PeersListController: New Story, New Group, New Secret Chat, New Channel).
for asset in ["menu_stories", "menu_channel"]:
    simple("icon.menu." + asset, asset, "text@0.85", "MenuAnimation." + asset + " (compose menu, text@0.85)")
# The profile's header buttons (peer.info.header.loom ActionColumn: the action's MenuAnimation glyph in the
# header's ink inside a 54-point glass circle) and its shared-media and member rows.
for asset in ["menu_show_message", "menu_mute", "menu_unmuted", "menu_call", "menu_video_call", "menu_more",
              "menu_leave", "menu_report", "menu_lock", "menu_video_chat", "menu_add_member", "menu_share", "menu_channel",
              "menu_gift", "menu_plus", "menu_restrict", "menu_search"]:
    simple("icon.profile." + asset, asset, "text", "PeerInfoHeaderAction " + asset + " (header ink)")
simple("icon.profile.verifiedTelegram", "Icon_Verified_Telegram", "grayIcon", "ChannelInfoEntries.verifiedInfo")
for asset in ["menu_shared_media", "menu_file", "menu_link", "menu_voice", "menu_music", "menu_show_info"]:
    simple("icon.profileRow." + asset, asset, "accentIcon", "profile rows " + asset + " (accent)")
# --- The emoji / sticker / GIF panel (EmojiesLoomLibrary.renderImage, LoomUIInstall named["icon.stickerPanel…"/
# ["icon.gifPanel…"]): section tabs grayIcon@0.8, the active one in text (grayIcon.darker() for recent), the search
# categories' msg_emoji_* in grayIcon, the clear cross (wallpaper_color_close) in grayIcon. The dark-theme tints;
# light themes draw the sticker and GIF tabs in text.
EMOJI_SEGMENTS = ["Recent", "Smiles", "Nature", "Food", "Sports", "Car", "Objects", "Symbols", "Flag"]
for i, seg in enumerate(EMOJI_SEGMENTS):
    simple("icon.emojiSeg%d" % i, "Icon_EmojiTab" + seg, "grayIcon@0.8", "icons.emoji%sTab" % seg)
    simple("icon.emojiSeg%dActive" % i, "Icon_EmojiTab" + seg, "text", "icons.emoji%sTabActive precomposed(text)" % seg)
simple("icon.emojiRecentTab", "Icon_EmojiTabRecent", "grayIcon@0.8", "emojies:tab:recent:normal")
simple("icon.emojiRecentTabActive", "Icon_EmojiTabRecent", "grayIcon", "emojies:tab:recent:active (grayIcon.darker())")
for asset in ["msg_emoji_activities", "msg_emoji_angry", "msg_emoji_bath", "msg_emoji_busy", "msg_emoji_dislike",
              "msg_emoji_food", "msg_emoji_haha", "msg_emoji_heart", "msg_emoji_hi2", "msg_emoji_home", "msg_emoji_like",
              "msg_emoji_neutral", "msg_emoji_omg", "msg_emoji_party", "msg_emoji_premium", "msg_emoji_sad",
              "msg_emoji_sleep", "msg_emoji_tongue", "msg_emoji_vacation", "msg_emoji_what", "msg_emoji_work"]:
    simple("icon.emojiCat." + asset, asset, "grayIcon", "icons." + asset + " (EmojiSearchCategories.Group.categoryIcon)")
simple("icon.stickerPanelClear", "Icon_GradientClose", "grayIcon", "icons.wallpaper_color_close")
# EmojiesLoomLibrary "emojies:badge:…": a pack or an emoji for Premium only, a pack to add.
simple("icon.emojiBadgeLock", "Icon_Premium_Lock", "#ffffff", "icons.premium_lock (generateLockPremium: white)")
simple("icon.emojiBadgePlus", "Icon_Premium_Plus", "#ffffff", "icons.premium_plus precomposed(white)")
simple("icon.emojiBadgeHeaderLock", "Icon_EmojiLock", "grayIcon", "icons.premium_emoji_lock")
simple("icon.stickerPanelFavorite", "Icon_FaveStickers", "grayIcon@0.8", "icons.stickers_favorite")
simple("icon.stickerPanelFavoriteActive", "Icon_FaveStickers", "grayIcon", "icons.stickers_favorite_active (grayIcon.darker())")
simple("icon.stickerPanelRecent", "Icon_EmojiTabRecent", "grayIcon@0.8", "icons.emojiRecentTab")
simple("icon.stickerPanelRecentActive", "Icon_EmojiTabRecent", "grayIcon", "icons.emojiRecentTabActive")
simple("icon.stickerPanelFeatured", "Icon_AddFeaturedStickers", "grayIcon@0.8", "icons.stickers_add_featured")
simple("icon.stickerPanelFeaturedUnread", "Icon_AddFeaturedStickers", "grayIcon@0.8", "icons.stickers_add_featured_unread (no red dot)")
simple("icon.gifPanelRecent", "Icon_EmojiTabRecent", "grayIcon@0.8", "icons.gif_recent")
simple("icon.gifPanelRecentActive", "Icon_EmojiTabRecent", "grayIcon", "icons.gif_recent_active")
simple("icon.gifPanelTrending", "Icon_GifTrending", "grayIcon@0.8", "icons.gif_trending")
simple("icon.gifPanelTrendingActive", "Icon_GifTrending", "grayIcon", "icons.gif_trending_active")
# Sticker sets: the set window, the sticker and GIF menus, the settings pages. (mac6-stickers)
simple("icon.chatActionsActive", "Icon_ChatActionsActive", "accentIcon", "icons.chatActionsActive (generateChatAction, clear background)")
simple("icon.stickersAddFeatured", "Icon_GroupInfoAddMember", "accentIcon", "icons.stickersAddFeatured")
simple("icon.stickersAddedFeatured", "Icon_UsernameAvailability", "grayIcon", "icons.stickersAddedFeatured")
simple("icon.stickersRemove", "Icon_InlineResultCancel", "grayIcon", "icons.stickersRemove")
for asset in ["menu_view_sticker_set", "menu_add_to_favorites", "menu_remove_from_favorites", "menu_add_gif", "menu_remove_gif", "menu_bio",
              "menu_save_as", "menu_list", "menu_replace", "menu_reset"]:
    simple("icon.menu." + asset, asset, "text@0.85", "MenuAnimation." + asset + " (sticker and GIF menus, text@0.85)")
# The chat list's row menu (ChatListRowItem.menuItems), the folder menu (SidebarMenu.sidebarMenuItems) and the
# archive row's (collapse / expand).
for asset in ["menu_archive", "menu_unarchive", "menu_read", "menu_unread", "menu_add_to_folder", "menu_open_with",
              "menu_eye", "menu_expand", "menu_collapse", "menu_schedule_message", "menu_plus", "menu_folder_read",
              "menu_share", "menu_folder", "menu_hide", "menu_show", "menu_check"]:
    simple("icon.menu." + asset, asset, "text@0.85", "MenuAnimation." + asset + " (chat list menus, text@0.85)")
# The folder editor (settings.folders.folder.loom; LoomUIInstall named[...]).
simple("icon.chatFilterAdd", "Icon_FilterAdd", "accentIcon", "icons.chat_filter_add")
simple("icon.chatSearchUp", "Icon_SearchArrow", "accentIcon", "icons.chatSearchUp")
ICONS["icon.chatSearchDown"] = {"size": None, "layers": [L("Icon_SearchArrow", "accentIcon", flip=True)], "source": "icons.chatSearchDown (flipVertical)"}
simple("icon.pipCloseWhite", "Icon_Pip_Close", "white", "Icon_Pip_Close precomposed(.white)")
simple("icon.folderShareCreate", "Icon_InviteViaLink", "accentIcon", "icons.group_invite_via_link")
simple("icon.menuSelected", "Icon_Menu_Selected", "text", "LoomUIInstall named[icon.menuSelected]")
# The date picker's calendar (calendar.picker.loom).
for n, t in (("", "accentIcon"), ("Disabled", "grayIcon")):
    simple("icon.calendarBack" + n, "Icon_NavigationBack", t, "icons.calendarBack" + n)
    ICONS["icon.calendarNext" + n] = {"size": None, "layers": [L("Icon_NavigationBack", t, mirror=True)], "source": "icons.calendarNext" + n + " (flipHorizontal)"}
simple("icon.menuMore", "Icon_Menu_More", "text", "AppMenu.Presentation.more")
simple("icon.reactionsShowMore", "Icon_Reactions_ShowMore", "white", "icons.reactions_show_more")
# mac7-extras: the rest of the message menu, the translation bar and window, Instant View, fact checks.
for asset in ["menu_copy_media", "menu_reactions", "menu_seen", "menu_translate", "menu_more", "menu_note_download", "menu_note_slash",
              "menu_check_selected", "menu_tune_fork", "menu_smile", "menu_cocoon", "menu_gear"]:
    simple("icon.menu." + asset, asset, "text@0.85", "MenuAnimation." + asset + " (message menu, text@0.85)")
simple("icon.chatHeaderTranslate", "Icon_Chat_Translate", "text", "icons.chat_header_translate")
simple("icon.chatHeaderBotSettings", "Icon_BotManager_Settings", "text", "icons.chat_header_bot_settings")
simple("icon.chatHeaderTranslateActions", "Icon_ChatActionsActive", "text", "icons.chat_header_translate_actions")
simple("icon.translateCopy", "Icon_CopyLink", "accent", "LoomUIInstall named[icon.translateCopy]")
for name, asset in (("Share", "Icon_ShareStickerPack"), ("Actions", "Icon_ChatActions"), ("ActionsActive", "Icon_ChatActionsActive"),
                    ("Safari", "Icon_InstantViewSafari"), ("Back", "Icon_InstantViewBack")):
    simple("icon.instantView" + name, asset, "accentIcon", "icons.instantView" + name)
simple("icon.chatActionInfo", "Icon_ChatActionInfo", "accentIcon", "icons.chatActionInfo")
ICONS["icon.translateChevron"] = {"size": (16, 16), "source": "LoomUIInstall named[icon.translateChevron]",
                                 "layers": [L(None, "accent@0.2", (0, 0, 16, 16), "ellipse", suffix="bg"), L("Icon_Small_Chevron_Down", "accent", centered=True)]}
# --- The AI editor (branch alku4-textai): its button in the composer, the tabs, the styles and the switches.
simple("icon.chatInputAI", "Icon_Ai_Input", "text", "icons.chat_input_ai (ChatInputAttachModel)")
for name, asset in (("Translate", "Icon_InputTranslate_Translate"), ("Style", "Icon_InputTranslate_Style"), ("Fix", "Icon_InputTranslate_Fix")):
    simple("icon.translateTab" + name, asset, "text", "LoomUIInstall named[icon.translateTab" + name + "]")
    simple("icon.translateTab" + name + "Inactive", asset, "grayIcon", "LoomUIInstall named[icon.translateTab" + name + "Inactive]")
simple("icon.newStyleAi", "Icon_NewStyle_Ai", "grayIcon", "LoomUIInstall named[icon.newStyleAi]")
simple("icon.newStyleCreate", "Icon_NewStyle_Create", "grayText", "LoomUIInstall named[icon.newStyleCreate]")
simple("icon.aiEditorPromptActive", "Icon_AiEditor_Prompt", "accent", "LoomUIInstall named[icon.aiEditorPromptActive]")
simple("icon.aiEditorPromptInactive", "Icon_AiEditor_Prompt", "grayIcon", "LoomUIInstall named[icon.aiEditorPromptInactive]")
ICONS["icon.translateEmojifyOn"] = {"size": (17, 17), "source": "LoomUIInstall named[icon.translateEmojifyOn]",
                                    "layers": [L(shape="ellipse", rect=(0, 0, 17, 17), tint="accent", suffix="bg"), L(shape="check", rect=(0, 0, 17, 17), tint="underSelectedColor")]}
ICONS["icon.translateEmojifyOff"] = {"size": (17, 17), "source": "LoomUIInstall named[icon.translateEmojifyOff]",
                                     "layers": [L(shape="thin", rect=(0.75, 0.75, 15.5, 15.5), tint="grayIcon@0.6")]}
ICONS["icon.translateX50Badge"] = {"size": (34, 20), "source": "LoomUIInstall named[icon.translateX50Badge]",
                                   "layers": [L(shape="rounded", rect=(0, 0, 34, 20), tint="white", suffix="bg"), L(shape="text:X50", rect=(0, 0, 34, 20), tint="accent")]}
simple("icon.chatInlineDismiss", "Icon_InlineResultCancel", "darkGrayText", "icons.chatInlineDismiss")

# --- The chat's frame (branch cmp1-header): the header's video chat and Done buttons, a forum's topics (MonoforumVerticalView,
# ChatHeaderMonoforumLoom), the buttons beside a state bar (ChatPresentationInterfaceState.AdditionIcon) and the news bar.
simple("icon.chatHeaderVoiceCall", "Icon_VoiceChat_Title", "text", "icons.chat_header_voice_call")
simple("icon.chatHeaderDone", "Icon_Chat_Done_Checkbox", "underSelectedColor", "icons.chat_header_done")
simple("icon.topicsToggle", "Icon_MonoforumToggle", "text", "MonoforumVerticalView toggle")
simple("icon.topicsAll", "Icon_Sidebar_AllChats", "text", "MonoforumVerticalView, all topics")
simple("icon.topicPin", "Icon_Monoforum_Pin", "background", "ChatHeaderMonoforumLoom.pinnedBadge")
simple("icon.topicLock", "Icon_Monoforum_Lock", "background", "ChatScreenMonoforum, closed topic")
simple("icon.chatInputGift", "Icon_Channel_Gift", "darkGrayText", "icons.chat_input_send_gift")
simple("icon.stateGift", "Icon_Channel_Gift", "text", "icons.chat_action_gift")
simple("icon.stateSuggest", "Icon_ChatInput_MessageSuggestion", "text", "icons.chat_action_monoforum")
simple("icon.stateInfo", "Icon_GigagroupInfo", "text", "icons.chat_action_gigagroup_info")
simple("icon.newsMuted", "Icon_FilterMuted", "text", "icons.chat_filter_muted")
simple("icon.newsUnmuted", "Icon_FilterUnmuted", "text", "icons.chat_filter_unmuted")
simple("icon.newsChevron", "Icon_HorizontalChevron", "text", "ChatInputNewsLoom chevron")

# --- Message actions (branch mac3-actions): selection checks (generateChatGroupToggleSelected/Unselected: Icon_Check
# in accentIcon over an underSelectedColor circle 2 points larger; Icon_SelectionUncheck in grayIcon@0.6), the
# selection bar's buttons (icons.iconMessageActionPanelDelete/Forward precomposed in text), the share modal's close,
# back and send (LoomUIInstall: modalClose = Icon_ChatSearchCancel, chatNavigationBack, chatSendMessage in accentIcon).
ICONS["icon.chatToggleSelected"] = {"size": (22, 22), "source": "icons.chatToggleSelected (generateChatGroupToggleSelected)",
                                    "layers": [L(shape="ellipse", rect=(0, 0, 22, 22), tint="underSelectedColor", suffix="bg"),
                                               L("Icon_Check", "accentIcon", rect=(1, 1, 20, 20))]}
simple("icon.chatToggleUnselected", "Icon_SelectionUncheck", "grayIcon@0.6", "icons.chatToggleUnselected (generateChatGroupToggleUnselected)")
simple("icon.selectionDelete", "Icon_MessageActionPanelDelete", "text", "ChatInputSelectionLayoutCache.images(ink: text)")
simple("icon.selectionForward", "Icon_MessageActionPanelForward", "text", "ChatInputSelectionLayoutCache.images(ink: text)")
simple("icon.shareModalClose", "Icon_ChatSearchCancel", "accentIcon", "icons.modalClose")
simple("icon.chatNavigationBack", "Icon_ChatNavigationBack", "accentIcon", "icons.chatNavigationBack")
simple("icon.chatSendMessage", "Icon_SendMessage", "accentIcon", "icons.chatSendMessage")

# --- Search (branch mac6-search): the list search's marks (LoomUIInstall named[...]), the in-chat search's buttons
# (icons.chat_search_*, palette.text), the search calendar's chevrons (CalendarSearchLoomLibrary.chevron, drawn) and
# the quick switcher.
simple("icon.globalPostSearch", "Icon_GlobalSearch", "underSelectedColor", "LoomUIInstall named[icon.globalPostSearch]")
simple("icon.globalPostSearchChevron", "Icon_GlobalSearch_Chevron", "underSelectedColor", "LoomUIInstall named[icon.globalPostSearchChevron]")
simple("icon.smallChevronDown", "Icon_Small_Chevron_Down", "text", "LoomUIInstall named[icon.smallChevronDown]")
for way in ("Up", "Down"):
    simple("Icon_Small_Chevron_" + way, "Icon_Small_Chevron_" + way, "grayIcon", "chat.export.loom")
simple("icon.modalClose", "Icon_Pip_Close", "text", "LoomUIInstall named[icon.modalClose]")
for n, t in (("", "text"), ("Disabled", "text@0.3")):
    simple("icon.chatFindPrevious" + n, "Icon_SearchArrow", t, "icons.chat_search_prev" + n)
    ICONS["icon.chatFindNext" + n] = {"size": None, "layers": [L("Icon_SearchArrow", t, flip=True)], "source": "icons.chat_search_next" + n + " (flipVertical)"}
    ICONS["icon.calendarSearchNext" + ("Disabled" if n else "")] = {"size": (8, 14), "layers": [L(shape="chevron", rect=(0, 0, 8, 14), tint="grayText" if n else "accent")], "source": "CalendarSearchLoomLibrary.chevron"}
    ICONS["icon.calendarSearchPrevious" + ("Disabled" if n else "")] = {"size": (8, 14), "layers": [L(shape="chevron", rect=(0, 0, 8, 14), tint="grayText" if n else "accent", mirror=True)], "source": "CalendarSearchLoomLibrary.chevron (mirrored)"}
ICONS["icon.calendarSearchMonth"] = {"size": (6, 10), "layers": [L(shape="chevron", rect=(0, 0, 6, 10), tint="accent")], "source": "CalendarSearchLoomLibrary.chevron"}
simple("icon.chatFindFrom", "Icon_ChatSearchFrom", "text", "icons.chat_search_from")
simple("icon.chatFindCalendar", "Icon_Calendar", "text", "icons.chat_search_calendar")
simple("icon.chatFindCancel", "Icon_Pip_Close", "text", "icons.chat_search_cancel")
simple("icon.quickSwitcherAddAccount", "Icon_Account_Add_Account", "accent", "icons.account_add_account")
simple("icon.quickSwitcherAddAccountActive", "Icon_Account_Add_Account", "underSelectedColor", "icons.account_add_account (underSelectedColor)")

# --- stories.viewer(.chrome/.input).loom: StoryViewerLoomLibrary, StoryChromeImages, StoryInputIcon ------------------
for n, a, t in (("close", "StoryClose", "white@0.53"), ("closeHover", "StoryClose", "white"), ("next", "StoryChevron", "white"),
                ("more", "StoryMore", "white"), ("muted", "StoryMute", "white"), ("unmuted", "StoryUnmute", "white"),
                ("closeFriends", "StoryCloseFriends", None), ("selectedContacts", "Story_Selected_Contacts", None), ("contacts", "Story_Contacts", None),
                ("repostFrom", "StoryView_Repost", "white"), ("viewers", "Story_Viewers", "white"), ("share", "StoryShare", "white"),
                ("repost", "StoryInputRepost", "white"), ("like", "StoryLike", "white"), ("likeCount", "StoryLike_Count", None),
                ("delete", "StoryDelete", "white"), ("attach", "ChatAttach", "white"), ("voice", "RecordVoice", "white"), ("video", "RecordVideoMessage", "white"),
                ("send", "SendMessage", "white"), ("areaLight", "Story_InlineReaction", "white"), ("areaDark", "Story_InlineReaction", "black@0.5"),
                ("areaShadow", "Story_InlineReaction_Shadow", None), ("music", "Peer_Music_Waveform", "white")):
    simple("icon.story." + n, "Icon_" + a, t, "stories viewer " + n)
simple("icon.videoAdInfo", "Icon_Search_Ad", "white", "named[icon.videoAdInfo]")
simple("icon.videoAdClose", "Icon_StoryClose", "white", "named[icon.videoAdClose]")
ICONS["icon.story.lockArrow"] = {"size": None, "layers": [L("Icon_DropdownArrow", "accentIcon", flip=True)], "source": "icons.chatOverlayLockArrowRecording"}
simple("icon.story.sendRecording", "Icon_ChatOverlayRecordingSend", "white", "icons.chatOverlaySendRecording")
# --- business.*.loom and the empty chats of Telegram Business (branch mac8-biz) ------------------------------------------
simple("icon.businessLinksAdd", "Icon_Business_Links_Add", "accent", "LoomUIInstall named[icon.businessLinksAdd]")
ICONS["icon.businessLink"] = {"size": (30, 30), "source": "LoomUIInstall named[icon.businessLink]",
                              "layers": [L(shape="ellipse", rect=(0, 0, 30, 30), tint="accent", suffix="bg"), L("Icon_ExportedInvitation_Link", "underSelectedColor", centered=True)]}
simple("icon.create_new_message_general", "Icon_NewMessage", "accent", "icons.create_new_message_general")
simple("icon.chat_filter_add", "Icon_FilterAdd", "accentIcon", "icons.chat_filter_add")
ICONS["icon.pollSelected"] = {"size": (19, 19), "source": "icons.poll_selected (generatePollIcon)",
                              "layers": [L(shape="ellipse", rect=(0, 0, 19, 19), tint="#ffffff", suffix="edge"), L(shape="ellipse", rect=(1, 1, 17, 17), tint="webPreviewActivity", suffix="bg"), L("Icon_PollSelected", None, centered=True)]}
for n, a in (("greeting", "Icon_Business_Chat_Greetings"), ("away", "Icon_Business_Chat_Away"), ("quickReply", "Icon_Business_Chat_QuickReply"), ("link", "Icon_Chat_LinksToChat")):
    simple("icon.businessChat." + n, a, "text", "ChatEmptyPeerItem.standImage")
    simple("icon.businessChat." + n + "Accent", a, "accent", "ChatEmptyPeerItem.standImage in light themes")

# --- AlkuGram for Linux composer, preview before sending, polls, checklists, location (branch mac7-composer) ---------
for asset in ["menu_online", "menu_send_spoiler", "menu_check_selected", "menu_sort_up", "menu_sort_down", "menu_hd",
              "menu_paid", "menu_checklist", "menu_smile", "menu_calendar", "menu_send_now", "menu_list", "menu_open_profile", "menu_atsign", "menu_add"]:
    simple("icon.menu." + asset, asset, "text@0.85", "MenuAnimation." + asset + " (composer menus, text@0.85)")
simple("icon.emojiLock", "Icon_EmojiLock", "grayIcon", "icons.premium_emoji_lock (locked menu values)")
simple("icon.chatInputScheduled", "Icon_ChatInputScheduled", "darkGrayText", "icons.chatInputScheduled")
simple("icon.chatEditDone", "Icon_Chat_Done_Checkbox", "underSelectedColor", "icons.chat_header_done (ChatInputSendModel.sendIcon while editing)")
simple("icon.chatActions", "Icon_ChatActionsActive", "text", "icons.chatActions")
simple("icon.chatInlineDismiss", "Icon_InlineResultCancel", "darkGrayText", "icons.chatInlineDismiss")
simple("icon.sendMessageLarge", "Icon_SendMessage_Large", "underSelectedColor", "icons.send_message_large")
simple("icon.editorDelete", "Icon_Editor_Delete", "text", "icons.editor_delete (MediaPreviewEditControl)")
simple("icon.editorCrop", "Icon_Editor_Crop", "text", "icons.editor_crop (MediaPreviewEditControl)")
simple("icon.editorDraw", "Icon_Editor_Paint", "text", "icons.editor_draw (MediaPreviewEditControl)")
simple("icon.previewDeleteFile", "Icon_PreviewSenderDelete", "accentIcon", "icons.previewSenderDeleteFile")
simple("icon.recentDismiss", "Icon_Search_RemoveRecent", "grayIcon", "icons.recentDismiss")
simple("icon.resort", "Icon_Resort", "grayIcon@0.6", "icons.resort")
simple("icon.pollAttach", "Icon_ChatAttach", "grayIcon", "LoomUIInstall named[icon.pollAttach]")
for n, a in (("eye", "eye"), ("multiple", "multiple"), ("plus", "plus"), ("rotate", "rotate"), ("shuffle", "shuffle"),
             ("checkbox", "checkbox"), ("stopwatch", "stopwatch"), ("subscribers", "Subscribers"), ("country", "Country")):
    simple("icon.poll." + n, "Icon_Poll_" + a, None, "LoomUIInstall named[icon.poll." + n + "]")
simple("icon.locationMapLocate", "Icon_MapLocate", "grayIcon", "icons.locationMapLocate")
simple("icon.locationMapLocated", "Icon_MapLocate", "accentIcon", "icons.locationMapLocated")
ICONS["icon.locationPin"] = {"size": (40, 40), "source": "icons.locationPin (generateLocationPinIcon)",
                             "layers": [L(shape="ellipse", rect=(0, 0, 40, 40), tint="accentIcon", suffix="bg"),
                                        L("Icon_LocationPin", "underSelectedColor", centered=True)]}
ICONS["icon.locationMapPin"] = {"size": (40, 46), "source": "icons.locationMapPin (generateLocationMapPinIcon)",
                                "layers": [L(shape="ellipse", rect=(0, 0, 40, 40), tint="accentIcon", suffix="bg"),
                                           L(shape="triangle", rect=(14, 36, 12, 10), tint="accentIcon", suffix="tip"),
                                           L("Icon_LocationPin", "underSelectedColor", rect=(0, 0, 40, 40), centered=True)]}
ICONS["icon.pollAddOption"] = {"size": None, "source": "icons.pollAddOption (generatePollAddOption)",
                               "layers": [L("Icon_PollAddOption", "accentIcon")]}
ICONS["icon.pollQuizUnselected"] = {"size": (22, 22), "source": "icons.poll_quiz_unselected (generateUnslectedCap)",
                                    "layers": [L(shape="ring", rect=(1, 1, 20, 20), tint="grayText@0.7")]}

# --- buttons under bots' messages and the keyboard button (branch mac7-bots) ----------------------
# Tinted with chatServiceItemTextColor, which comes from the wallpaper: HistoryMarkup.swift tints them again.
simple("icon.markup.url", "Icon_InlineBotUrl", "white", "chat.chatActionUrl")
simple("icon.markup.share", "Icon_InlineBotShare", "white", "chat.chatActionShare")
simple("icon.markup.profile", "Icon_InlineBotProfile", "white", "chat.chatActionProfile")
simple("icon.markup.copy", "Icon_InlineBotCopy", "white", "chat.chatActionCopy")
simple("icon.markup.web", "Icon_InlineBotWeb", "white", "chat.chatActionWebUrl")
simple("icon.markup.invoice", "Icon_ChatInvoice", "white", "chat.chatInvoiceAction")
simple("icon.chatReplyMarkup", "Icon_ReplyMarkupButton", "darkGrayText", "icons.chatDisabledReplyMarkup")
simple("icon.chatReplyMarkupActive", "Icon_ReplyMarkupButton", "accentIcon", "icons.chatActiveReplyMarkup")
# --- Privacy and security, proxy and sessions (branch mac7-privacy): proxy.list.loom, sessions.session.loom,
# settings.privacy.*.loom, settings.blocked.loom, passcode.coldstart.loom; LoomUIInstall named[...] ------------------
simple("icon.proxyAddProxy", "Icon_GroupInfoAddMember", "accentIcon", "icons.proxyAddProxy (upright)")
simple("icon.proxyDeleteListItem", "Icon_MessageActionPanelDelete", "accentIcon", "icons.proxyDeleteListItem")
simple("icon.proxyInfoListItem", "Icon_DetailedInfo", "accentIcon", "icons.proxyInfoListItem")
simple("icon.proxyConnectedListItem", "Icon_UsernameAvailability", "accentIcon", "icons.proxyConnectedListItem")
simple("icon.proxyNextWaitingListItem", "Icon_UsernameAvailability", "grayIcon", "icons.proxyNextWaitingListItem")
for n in ("Enable", "Enabled", "State"):
    simple("icon.authProxy" + n, "Icon_Proxy" + n, "text", "icons.proxy" + n + " highlighted in text")
simple("icon.generalCheck", "Icon_Check", "accentIcon", "icons.generalCheck")
simple("icon.generalSelect", "Icon_UsernameAvailability", "accentIcon", "icons.generalSelect")
simple("icon.chatAttachLocation", "Icon_AttachLocation", "accentIcon", "icons.chatAttachLocation")
simple("icon.contactSetPhoto", "Icon_PhotoCameraPlus", "accent", "icons.contact_set_photo (upright)")
simple("icon.passcodeLogin", "Icon_PasscodeLogin", "underSelectedColor", "icons.passcodeLogin")
simple("icon.passcodeTouchId", "Icon_TouchId", "underSelectedColor", "icons.passcodeTouchId")
simple("icon.premiumLockGray", "Icon_Premium_Lock", "grayIcon", "icons.premium_lock_gray")
simple("icon.messagePriceStar", "Icon_Star_Currency", None, "iconStarCurrency (untinted; zoom 0.75)")
ICONS["icon.verifyDialog"] = {"size": (16, 16), "source": "generateDialogVerify(reversed: true)",
                              "layers": [L(None, "onFillColor(basicAccent)", (4, 4, 8, 8), "ellipse", suffix="check"),
                                         L("Icon_VerifyDialog", "basicAccent", (0, 0, 16, 16))]}
# --- buttons under bots' messages and the keyboard button (branch mac7-bots) ----------------------
# Tinted with chatServiceItemTextColor, which comes from the wallpaper: HistoryMarkup.swift tints them again.
simple("icon.markup.url", "Icon_InlineBotUrl", "white", "chat.chatActionUrl")
simple("icon.markup.share", "Icon_InlineBotShare", "white", "chat.chatActionShare")
simple("icon.markup.profile", "Icon_InlineBotProfile", "white", "chat.chatActionProfile")
simple("icon.markup.copy", "Icon_InlineBotCopy", "white", "chat.chatActionCopy")
simple("icon.markup.web", "Icon_InlineBotWeb", "white", "chat.chatActionWebUrl")
simple("icon.markup.invoice", "Icon_ChatInvoice", "white", "chat.chatInvoiceAction")
simple("icon.chatReplyMarkup", "Icon_ReplyMarkupButton", "darkGrayText", "icons.chatDisabledReplyMarkup")
simple("icon.chatReplyMarkupActive", "Icon_ReplyMarkupButton", "accentIcon", "icons.chatActiveReplyMarkup")
# --- Settings pages (branch mac7-settings): username, personal channel, notifications, data usage, power saving, themes, folders ---
simple("icon.invitePrivacyLink", "Icon_ExportedInvitation_Link", "underSelectedColor", "LoomUIInstall named")
simple("icon.usernameExpired", "Icon_ExportedInvitation_Expired", "white", "LoomUIInstall named")
simple("icon.resort", "Icon_Resort", "grayIcon@0.6", "icons.resort")
simple("icon.personalChannelOff", "Icon_PersonalChannel_Off", "accent", "LoomUIInstall named")
simple("icon.groupBlockBoost", "Icon_GroupBlock_Boost", "accent", "LoomUIInstall named")
simple("icon.messageSentFailed", "Icon_MessageSentFailed", None, "LoomUIInstall named")
simple("icon.premiumLock", "Icon_Premium_Lock", "accent", "icons.premium_lock (generateLockPremium)")
simple("icon.chatActions", "Icon_ChatActionsActive", "text", "icons.chatActions")
simple("icon.peerInfoAddMember", "Icon_NewContact", "accentIcon", "icons.peerInfoAddMember (upright)")
simple("icon.notificationSoundAdd", "Icon_Notification_Add", "accent", "icons.notification_sound_add (upright)")
for n, a in (("video", "Videos"), ("gif", "Gifs"), ("stickers", "Stickers"), ("emoji", "Emoji"), ("emoji_effects", "Emoji_Effects"),
             ("animations", "Effects"), ("blur", "Blur"), ("menu_animations", "Menu")):
    simple("icon.liteMode." + n, "Icon_LiteMode_" + a, None, "LoomUIInstall named icon.liteMode." + n)
simple("icon.editAccountCamera", "Icon_AttachCamera", "white", "LoomUIInstall named (chatAttachCamera in white)")
simple("icon.emojiLock", "Icon_EmojiLock", "text", "LoomUIInstall named")
simple("icon.searchClear", "Icon_SearchClear", "grayIcon", "LoomUIInstall named")
simple("icon.calendarYearChevron", "Icon_GeneralNext", "accent", "LoomUIInstall named")
simple("icon.wallpaperPlay", "Icon_ChatMusicPlay", "white", "icons.wallpaper_color_play")
simple("icon.wallpaperRotate", "Icon_GradientRotate", "white", "icons.wallpaper_color_rotate")
simple("icon.themePreviewShare", "Icon_ShareStickerPack", "text", "LoomUIInstall named")
ICONS["icon.folderShareLink"] = {"size": (35, 35), "source": "generateFolderLinkIcon(revoked: false)",
                                 "layers": [L(None, "accent", (0, 0, 35, 35), "ellipse", suffix="fill"), L("Icon_InviteViaLink", "underSelectedColor", (5, 5, 25, 25))]}
ICONS["icon.folderShareRevokedLink"] = {"size": (35, 35), "source": "generateFolderLinkIcon(revoked: true)",
                                        "layers": [L(None, "redUI", (0, 0, 35, 35), "ellipse", suffix="fill"), L("Icon_InviteViaLink", "underSelectedColor", (5, 5, 25, 25))]}
for n in ("Photos", "Videos", "Files", "Music", "Other"):
    simple("icon.particle." + n.lower(), "Icon_Svg_Particle_" + n, None, "StorageUsageResources.particle")
simple("icon.particle.stickers", "StorageParticleStickers", None, "StorageUsageResources.particle")
simple("icon.particle.avatars", "StorageParticleAvatars", None, "StorageUsageResources.particle")
for n in ("Messages", "Photos", "Videos", "Audio", "Files"):
    settings_icon("icon.networkUsage." + n.lower(), "Icon_DataUsage_" + n, "generateSettingsIcon(iconDataUsage" + n + ")")
for n, a in (("privateChats", "Private"), ("groups", "Group"), ("channels", "Channel")):
    settings_icon("icon.storageUsage." + n, "Icon_Colored_" + a, "generateSettingsIcon(iconColored" + a + ")")
simple("icon.networkUsage.sent", "Icon_Bytes_Sent", "text", "NetworkUsageLoomImages.bytes")
simple("icon.networkUsage.received", "Icon_Bytes_Received", "text", "NetworkUsageLoomImages.bytes")
ICONS["icon.networkUsage.chevronUp"] = {"size": None, "source": "icons.general_chevron_up", "layers": [L("Icon_HorizontalChevron", "grayIcon", flip=True)]}
simple("icon.networkUsage.chevronDown", "Icon_HorizontalChevron", "grayIcon", "icons.general_chevron_down")
simple("icon.networkUsage.clearedCheck", "Icon_StorageCleared_Check", "greenUI", "NetworkUsageLoomImages")
simple("icon.storageMusicPlay", "Icon_Pip_Play", "underSelectedColor", "icons.storage_music_play (zoom 0.8)")
simple("icon.storageMusicPause", "Icon_Pip_Pause", "underSelectedColor", "icons.storage_music_pause (zoom 0.8)")
simple("icon.storageMediaPlay", "Icon_Pip_Play", "underSelectedColor", "icons.storage_media_play (zoom 0.6)")
# The Mac's code draws these smaller than the asset and the badge's play narrow; the PNGs were cropped by hand to 24x24
# and 9x26 points (white in every theme): keep them when this script runs again.
ICONS["icon.chatGroupToggleSelected"] = {"size": (22, 22), "source": "generateChatGroupToggleSelected",
                                         "layers": [L(None, "underSelectedColor", (0, 0, 22, 22), "ellipse", suffix="fill"), L("Icon_Check", "accentIcon", (1, 1, 20, 20))]}
simple("icon.chatGroupToggleUnselected", "Icon_SelectionUncheck", "grayIcon@0.6", "generateChatGroupToggleUnselected")
simple("icon.chatSelectionUnselected", "Icon_SelectionUncheck", "grayIcon@0.6", "the checkout's terms (chatToggleUnselected)")
ICONS["icon.networkUsage.clearedCircle"] = {"size": (100, 100), "source": "NetworkUsageLoomImages.clearedCircle", "layers": [L(None, "greenUI", (5, 5, 90, 90), "outline")]}
simple("icon.menu.menu_add", "menu_add", "text@0.85", "MenuAnimation.menu_add (Keep Media menu, text@0.85)")
simple("icon.menu.menu_forever", "menu_forever", "text@0.85", "MenuAnimation.menu_forever (Keep Media menu, text@0.85)")
for n, c in (("photos", "#5ac8fa"), ("videos", "#3478f6"), ("files", "#34c759"), ("music", "#ff2d55"), ("other", "#c4c4c6"), ("stickers", "#5856d6"),
             ("avatars", "#af52de"), ("misc", "#ff9500"), ("stories", "#3478f6")):
    ICONS["icon.storageUsage.check." + n] = {"size": (22, 22), "source": "StorageUsageLoomImages " + n,
                                             "layers": [L(None, "#ffffff", (0, 0, 22, 22), "ellipse", suffix="fill"), L("Icon_Check", c, (1, 1, 20, 20))]}
ICONS["icon.storageUsage.stories"] = {"size": (24, 24), "source": "StorageUsageResources.storiesIcon",
                                      "layers": [L(None, "#5e5ce6", (0, 0, 24, 24), "rounded", suffix="bg"), L("StorageStories", "#ffffff", (0, 0, 24, 24))]}
# --- Calls (branch mac5-calls): the call window's glyphs (PrivateCallScreen's own assets, PeerCallImageResource; accept,
# decline and redial are whole coloured buttons), the rating's stars (LoomUIInstall: precomposed(colors.accent)).
for n in ("accept", "decline", "redial", "mute", "screen", "video"):
    simple("icon.call." + n, "ic_" + n, None, "PeerCallImageResource ic_" + n)
simple("icon.call.settings", "ic_settings", "white", "PeerCallChromeLoomLibrary.assets.settings")
simple("icon.call.invite", "ic_add_people", "white", "PeerCallChromeLoomLibrary.assets.invite")
simple("icon.call.micro", "ic_microphoneoff", "white", "PeerCallChromeLoomLibrary.assets.micro")
simple("icon.callStar", "Icon_CallStar", "accent", "TelegramThemeHooks iconCallStar")
simple("icon.callStarHighlighted", "Icon_CallStar_Highlighted", "accent", "TelegramThemeHooks iconCallStarHighlighted")

# --- Group calls (branch mac7-group): GroupCallTheme's pictures (GroupCallAppearance.swift), always in the dark palette ---
for n, a, t in (("videoBoxVideo", "Status_Video", "white@0.8"), ("videoBoxScreencast", "Status_Screencast", "white@0.8"), ("settings", "Settings", "white"),
                ("settingsSmall", "SettingsSmall", "white"), ("decline", "Decline", "white"), ("invite", "Invite", "white"),
                ("videoBoxMuted", "VideoBox_Muted", "white@0.8"), ("videoBoxUnmuted", "VideoBox_Unmuted", "white@0.8"),
                ("videoBoxMutedLocked", "VideoBox_Muted", "grayText"), ("pinWindow", "Pin", "white"), ("unpinWindow", "Unpin", "white"),
                ("message", "Message", "white"), ("invited", "Invited", "grayText"),
                ("videoStatusMutedRed", "VideoBox_Muted", "redUI"), ("videoStatusMutedGray", "VideoBox_Muted", "grayText"),
                ("videoStatusUnmutedGreen", "VideoBox_Unmuted", "greenUI"), ("videoStatusUnmutedGray", "VideoBox_Unmuted", "grayText"),
                ("videoStatusUnmutedAccent", "VideoBox_Unmuted", "accent"), ("statusMutedRed", "Status_Muted", "redUI")):
    simple("gc." + n, "Icon_GroupCall_" + a, t, "GroupCallTheme " + n)
for c, t in (("Red", "redUI"), ("Green", "greenUI"), ("Accent", "accent"), ("Gray", "grayText")):
    simple("gc.statusVideo" + c, "Icon_GroupCall_Status_Video", t, "GroupCallTheme.status_video")
    simple("gc.statusScreencast" + c, "Icon_GroupCall_Status_Screencast", t, "GroupCallTheme.status_screencast")
    if c != "Red": simple("gc.statusUnmuted" + c, "Icon_GroupCall_Status_Unmuted", t, "GroupCallTheme.status_unmuted")
for n, a, t in (("Speaking", "Small_Unmuted", "greenUI"), ("Unmuted", "Small_Unmuted", "grayText"), ("Muted", "Small_Muted", "grayText"),
                ("MutedLocked", "Small_Muted", "redUI"), ("RaisedHand", "RaiseHand_Small", "accent")):
    ICONS["gc.small" + n] = {"size": (28, 28), "layers": [L("Icon_GroupCall_" + a, t, centered=True)], "source": "generatePeerControl"}
for n, a, t in (("closeTooltip", "Icon_VoiceChat_Tooltip_Close", "white"), ("shareLink", "Icon_BotAffiliate_Link", "white"),
                ("videoBack", "Icon_ChatNavigationBack", "white"), ("videoPaused", "Icon_VoiceChat_PausedVideo", "white"),
                ("videoLimit", "Icon_VoiceChat_VideoLimit", "white"), ("pinVideo", "Icon_VoiceChat_PinVideo", "white"),
                ("unpinVideo", "Icon_VoiceChat_UnpinVideo", "white"), ("sendMessage", "Icon_SendMessage", "accent"),
                ("emoji", "Icon_Entertainments", "white@0.8"), ("premium", "Icon_Peer_Premium", "accent")):
    simple("gc." + n, a, t, "GroupCallTheme " + n)
simple("icon.eyeOn", "Icon_Eye_On", "accent", "LoomUIInstall icon.eyeOn")
simple("icon.eyeOff", "Icon_Eye_Off", "accent", "LoomUIInstall icon.eyeOff")
for asset in ["menu_sharescreen", "menu_sharescreen_slash", "menu_speaker", "menu_voice"]:
    simple("icon.menu." + asset, asset, "text@0.85", "MenuAnimation." + asset + " (a participant's menu)")
for n in "1234": simple("groupcall.recordAvatar" + n, "Icon_GroupCall_Record_Avatar" + n, None, "GroupCallSettingsLoomLibrary")
ICONS["gc.unhidePeers"] = {"size": None, "layers": [L("Icon_VoiceChat_HidePeers", "white", mirror=True)], "source": "GroupCallTheme.unhide_peers"}
ICONS["gc.hidePeers"] = {"size": None, "layers": [L("Icon_VoiceChat_HidePeers", "accent", mirror=True)], "source": "GroupCallTheme.hide_peers"}
# --- Group and channel administration (branch mac7-admin): the edit page's rows (GroupInfoEntries, ChannelInfoEntries:
# icons.profile_group_type and its neighbours, drawn upright), invite links, topics, the discussion group, the log -------
for n, a in (("groupType", "Icon_Profile_GroupType"), ("channelType", "Icon_Profile_ChannelType"), ("links", "Icon_Profile_Links"), ("reactions", "Icon_PeerInfo_Reactions"),
             ("welcome", "Icon_GroupInfo_Welcome"), ("discussion", "Icon_Profile_Discussion"), ("topics", "Icon_Profile_Topics"), ("members", "Icon_ChatMembers"),
             ("admins", "Icon_ChatAdmins"), ("permissions", "Icon_ChatPermissions"), ("removed", "Icon_ChatBanned"), ("log", "Icon_Profile_RecentLog"),
             ("stats", "Icon_Profile_Channel_Stats"), ("directMessages", "Icon_PeerInfo_PostSuggestion"), ("appearance", "Icon_PeerInfo_ChannelColor"), ("translate", "Icon_AutoTranslate")):
    simple("icon.admin." + n, a, None, "TelegramIconsTheme (GroupInfoEntries / ChannelInfoEntries) " + n)
simple("icon.admin.requests", "Icon_Profile_Requests", "accent", "icons.profile_requests")
# (The Mac reaches the boosts from the statistics; as a row they get its glyph on a square like the others'.)
ICONS["icon.admin.boosts"] = {"size": (24, 24), "source": "the boost badge's glyph on a square",
                              "layers": [L(shape="box", rect=(3, 3, 18, 18), tint="peerAvatarVioletBottom", suffix="bg"), L("Icon_Boost_Lighting", "white", rect=(2, 2, 20, 20))]}
simple("icon.profileEditPhoto", "Icon_Profile_EditPhoto", "white", "icons.profile_edit_photo")
simple("icon.chatSearch", "Icon_SearchChatMessages", "text", "icons.chatSearch")
simple("icon.navigationBack", "Icon_NavigationBack", "text", "LoomUIInstall named[icon.navigationBack]")
simple("icon.peerCheck", "Icon_UsernameAvailability", "accent", "LoomUIInstall named[icon.peerCheck]")
for n, bg in (("", "redUI"), ("Disabled", "grayText")):
    ICONS["icon.deleteItem" + n] = {"size": (24, 24), "layers": [L(shape="ellipse", rect=(0, 0, 24, 24), tint=bg, suffix="bg"), L(shape="box", rect=(6, 11, 12, 2), tint="white")], "source": "deleteItemIcon"}
for n in ("Sidebar", "Tabs", "List"): simple("icon.forum" + n, "Icon_Forum_" + n, "grayIcon@0.8", "LoomUIInstall named[icon.forum" + n + "]")
simple("icon.inviteLinkGlyph", "Icon_ExportedInvitation_Link", "white", "LoomUIInstall named[icon.inviteLinkGlyph]")
simple("icon.inviteLinkAccentGlyph", "Icon_ExportedInvitation_Link", "underSelectedColor", "LoomUIInstall named[icon.inviteLinkAccentGlyph]")
simple("icon.invitePrivacyLink", "Icon_ExportedInvitation_Link", "underSelectedColor", "LoomUIInstall named[icon.invitePrivacyLink]")
simple("icon.usernameExpired", "Icon_ExportedInvitation_Expired", "white", "LoomUIInstall named[icon.usernameExpired]")
for n, s, t in (("More", 20, "grayIcon"), ("MoreActive", 20, "accentIcon"), ("RowMore", 25, "grayIcon")):
    ICONS["icon.inviteLink" + n] = {"size": (s, s), "layers": [L(shape="ellipse", rect=(0, 0, s, s), tint=t, suffix="bg"), L("Icon_ChatActionsActive", "background", centered=True)], "source": "inviteLinkMoreIcon"}
simple("icon.inviteLinkSubscription", "Icon_InviteLink_Subscription", None, "LoomUIInstall named[icon.inviteLinkSubscription]")
simple("icon.premiumLimitLink", "Icon_Premium_Limit_Link", "white", "LoomUIInstall named[icon.premiumLimitLink]")
simple("icon.recentLogs", "Icon_RecentLogs", "grayIcon", "LoomUIInstall named[icon.recentLogs]")
simple("icon.channelPromoInfo", "Icon_ChannelPromoInfo", "text", "LoomUIInstall named[icon.channelPromoInfo]")
simple("icon.groupStickerNotFound", "Icon_GroupStickerNotFound", "grayIcon", "icons.groupStickerNotFound")
simple("icon.stickerPackDelete", "Icon_MessageActionPanelDelete", "accentIcon", "icons.stickerPackDelete")
for n, a in (("channelStatsLikes", "Likes"), ("channelStatsShares", "Shares"), ("statisticsReactions", "Likes"), ("statisticsShares", "Shares")):
    simple("icon." + n, "Icon_ChannelStats_" + a, "grayIcon", "icons.channel_stats_" + a.lower())
simple("icon.boostLightning", "Icon_Boost_Lighting", "white", "Icon_Boost_Lighting")
simple("icon.chatAdmins", "Icon_ChatAdmins", None, "Icon_ChatAdmins")
simple("icon.profile_removed", "Icon_Profile_Removed", None, "icons.profile_removed (upright)")
simple("icon.communityPendingRequests", "Icon_Community_PendingRequests", None, "Icon_Community_PendingRequests")
for n in ("menu_boost_plus", "menu_copy_media", "menu_gift", "menu_folder_bot", "menu_tag_rename"): simple("icon.menu." + n, n, "text@0.85", "MenuAnimation." + n)

# The boosts pages: what a level opens (LoomUIInstall named["icon.boostPerk.…"]), and ChannelBoostStatsImages' pictures.
for n, a in (("story", "ChannelFeature_Stories"), ("reaction", "ChannelFeature_Reaction"), ("nameColor", "ChannelFeature_NameColor"), ("profileColor", "ChannelFeature_CoverColor"),
             ("profileIcon", "ChannelFeature_CoverIcon"), ("linkColor", "ChannelFeature_LinkColor"), ("linkIcon", "ChannelFeature_LinkIcon"), ("emojiStatus", "ChannelFeature_Status"),
             ("wallpaper", "ChannelFeature_Background"), ("customWallpaper", "ChannelFeature_BackgroundPhoto"), ("audioTranscription", "ChannelFeature_VoiceToText"),
             ("emojiPack", "ChannelFeature_EmojiPack"), ("noAds", "Fragment_NoAds"), ("autoTranslation", "Boost_Translation")):
    simple("icon.boostPerk." + n, "Icon_" + a, "accent", "icons.channel_feature " + n)
for n, a in (("boost", "Icon_Boost_Boost"), ("giveaway", "Icon_Boost_Gift"), ("info", "Icon_Boost_Info"), ("more", "Icon_Profile_More")):
    ICONS["icon.boostStats." + n] = {"size": (40, 40), "layers": [L(shape="ellipse", rect=(2, 2, 36, 36), tint="text", suffix="bg"), L(a, "background", centered=True)], "source": "generateProfileIcon, highlighted with text"}
simple("icon.boostStats.multiplier", "Icon_Booster_Multiplier", "white", "iconBoosterMultiplier")
simple("icon.boostStats.gifts", "Icon_Boost_Giveaway", "accent", "iconBoostGiveaway")
simple("icon.boostStats.stars", "Icon_Giveaway_Stars", None, "iconGiveawayStars")
ICONS["icon.boostStats.gift"] = {"size": (35, 35), "layers": [L(shape="ellipse", rect=(0, 0, 35, 35), tint="accent", suffix="bg"), L("Icon_Boost_Gift", "white", centered=True)], "source": "generateGiveawayTypeImage"}

# --- Recording and the audio player (branch mac7-recording): ChatInputRecordingPanel's glyphs, InlineAudioPlayerView's
# controls (text, darkGrayText when off) and audio.playerlist.loom's (LoomUIInstall named["icon.playlist…"]).
simple("icon.rec.delete", "Icon_MessageActionPanelDelete", "redUI", "icons.chatDeleteMessagesActive")
simple("icon.rec.voice", "Icon_RecordingVoice", "underSelectedColor", "icons.chatOverlayVoiceRecording")
simple("icon.rec.video", "Icon_RecordVideoMessage", "underSelectedColor", "icons.chatOverlayVideoRecording")
simple("icon.rec.moreVoice", "Icon_RecordVoice", "text", "icons.chat_input_record_voice")
simple("icon.rec.moreVideo", "Icon_RecordVideoMessage", "text", "icons.chat_input_record_video")
simple("icon.rec.once", "Icon_OnceView", "text", "Icon_OnceView")
simple("icon.rec.onceOn", "Icon_OnceView_Filled", "text", "Icon_OnceView_Filled")
for n, a in (("close", "Icon_Pip_Close"), ("volume", "Icon_InlinePlayer_VolumeOn"), ("volumeOff", "Icon_InlinePlayer_VolumeOff"),
             ("repeat", "Icon_InlinePlayer_Repeat"), ("repeatOne", "Icon_InlinePlayer_RepeatOne"), ("next", "Icon_InlinePlayerNext")):
    simple("icon.player." + n, a, "text", "InlineAudioPlayerView " + a)
for n, a in (("repeatOff", "Icon_InlinePlayer_Repeat"), ("nextOff", "Icon_InlinePlayerNext"), ("list", "Icon_AudioPlayer_List")):
    simple("icon.player." + n, a, "darkGrayText", "InlineAudioPlayerView " + a)
simple("icon.player.volumeOff", "Icon_InlinePlayer_VolumeOff", "darkGrayText", "InlineAudioPlayerView Icon_InlinePlayer_VolumeOff")
for n, t in (("previous", "text"), ("previousOff", "darkGrayText")):
    ICONS["icon.player." + n] = {"size": None, "layers": [L("Icon_InlinePlayerNext", t, mirror=True)], "source": "InlineAudioPlayerView (flipHorizontal)"}
for n, t in (("", "text"), ("Locked", "text@0.6")):
    simple("icon.playlist.next" + n, "Icon_PlayList_Next", t, "icons.playlist_next" + n)
    ICONS["icon.playlist.previous" + n] = {"size": None, "layers": [L("Icon_PlayList_Next", t, mirror=True)], "source": "icons.playlist_prev" + n}
for n, a, t in (("order.normal", "Order", "text"), ("order.reversed", "Order", "accent"), ("order.random", "Random", "accent"),
                ("repeat.none", "Repeat", "text"), ("repeat.circle", "Repeat", "accent"), ("repeat.one", "RepeatOne", "accent")):
    simple("icon.playlist." + n, "Icon_PlayList_" + a, t, "icons.playlist_" + n.replace(".", "_"))
ICONS["icon.playlist.scrubber"] = {"size": (8, 8), "layers": [L(None, "accent", (0, 0, 8, 8), shape="ellipse")], "source": "LoomUIInstall icon.playlist.scrubber"}
ICONS["icon.audioPlaceholder"] = {"size": (40, 40), "layers": [L(None, "listBackground", (-10, -10, 60, 60), shape="ellipse", suffix="bg"), L("Icon_MusicPlayerSmallAlbumArtPlaceholder", "listGrayText", centered=True)], "source": "LoomUIInstall icon.audioPlaceholder (generatePlayerListAlbumPlaceholder)"}

CODE_ONLY = {  # referenced by the loom files, drawn in code from text / SF Symbols; not exported
    "icon.chatListLive": "generateLiveStreamBadge -- packages/TelegramTheme/Sources/TelegramTheme/Appearance.swift:55",
    "icon.chatListLiveActive": "generateLiveStreamBadge -- Appearance.swift:55",
    "icon.chatListAssistant": "chatListAssistantBadgeIcon (SF Symbol 'sparkles') -- packages/ChatListUI/Sources/ChatListUI/ChatListRowView.swift:130",
    "icon.chatListAssistantMuted": "chatListAssistantBadgeIcon -- ChatListRowView.swift:130",
    "icon.chatListAssistantActive": "chatListAssistantBadgeIcon -- ChatListRowView.swift:130",
    "icon.peerScam": "generateScamIconReversed (text 'SCAM' in rounded rect) -- Appearance.swift:392",
    "icon.peerScamActive": "generateScamIconReversed -- Appearance.swift:392",
    "icon.peerFake": "generateFakeIconReversed (text 'FAKE') -- Appearance.swift:396",
    "icon.peerFakeActive": "generateFakeIconReversed -- Appearance.swift:396",
}

# --- Stars, gifts and Premium (stars.*.loom, premium.boarding.loom; LoomUIInstall.swift named[...]) (mac7-stars) ---
for n, a in (("affiliateEarnStars", "Icon_Affiliate_EarnStars"), ("starCurrency", "Icon_Star_Currency"),
             ("starTxAnonymous", "Icon_StarTransaction_Anonymous"), ("starTxAppStore", "Icon_StarTransaction_Preview_AppStore"),
             ("starTxFragment", "Icon_StarTransaction_Preview_Fragment"), ("starTxAndroid", "Icon_StarTransaction_Preview_Android"),
             ("starTxPremiumBot", "Icon_StarTransaction_Preview_PremiumBot"), ("starTxUnknown", "Icon_StarTransaction_Preview_Unknown"),
             ("starTxPaidBroadcast", "Icon_StarTransaction_Row_PaidBroadcast"), ("starTxStars", "Icon_StarTransaction_Row_Stars"),
             ("starTxRowFragment", "Icon_StarTransaction_Row_Fragment"), ("starTxRowAndroid", "Icon_StarTransaction_Row_Android"),
             ("starTxRowPremiumBot", "Icon_StarTransaction_Row_PremiumBot")):
    simple("icon." + n, a, None, "LoomUIInstall named[icon." + n + "]")
for n, a, t in (("giftStars", "Icon_Gift_Stars", "accent"), ("starShowMore", "Icon_HorizontalChevron", "accent"),
                ("giftUnique", "Icon_NFT_Unique", "accent"), ("giftTransferable", "Icon_NFT_Transferable", "accent"),
                ("giftTradable", "Icon_NFT_Tradable", "accent"), ("chatActionsWhite", "Icon_ChatActions", "white"),
                ("chatActionsText", "Icon_ChatActions", "text"), ("pipCloseBlack", "Icon_Pip_Close", "black"),
                ("premiumGiftingPerkNext", "Premium_Boarding_Feature_Next", "grayIcon"), ("giftHidden", "menu_eye_slash", "white"),
                ("giftPinned", "Icon_ChatListPinned", "white"), ("giftTon", "Icon_Ton_Currency", "white"), ("giftLock", "Icon_StarGift_Lock", "redUI"),
                ("starBig", "Icon_Star_Currency_BigSize", None), ("starBigOutline", "Icon_Star_Outline_BigSize", "white"),
                ("giftRibbon", "GiftRibbon", "white")):
    simple("icon." + n, a, t, "LoomUIInstall named[icon." + n + "]")
for n, a in (("actions", "Icon_ChatActions"), ("transfer", "Icon_NFT_Transfer"), ("wear", "Icon_NFT_Wear"), ("sell", "Icon_Nft_Sell"),
             ("unlist", "Icon_Nft_Unlist"), ("share", "Icon_NFT_Share"), ("anvil", "Icon_Nft_Anvil")):
    simple("icon.nft." + n, a, "white", "StarGiftNftLoomLibrary icon " + n)  # tinted by GiftImages
for n, a in (("wearBadge", "Icon_NFT_Radiant_Badge"), ("wearDesign", "Icon_ChannelFeature_CoverIcon"), ("wearProof", "Icon_NFT_Verification")):
    simple("icon.nft." + n, a, "accent", "StarGiftNftLoomLibrary icon " + n)
# PremiumValue.image: masks, coloured by their place in the list (PremiumImages).
for n, a in (("double_limits", "Icon_Premium_Boarding_X2"), ("more_upload", "Icon_Premium_Boarding_Files"), ("faster_download", "Icon_Premium_Boarding_Speed"),
             ("voice_to_text", "Icon_Premium_Boarding_Voice"), ("no_ads", "Icon_Premium_Boarding_Ads"), ("infinite_reactions", "Icon_Premium_Boarding_Reactions"),
             ("emoji_status", "Icon_Premium_Boarding_Status"), ("premium_stickers", "Icon_Premium_Boarding_Stickers"), ("animated_emoji", "Icon_Premium_Boarding_Emoji"),
             ("advanced_chat_management", "Icon_Premium_Boarding_Chats"), ("profile_badge", "Icon_Premium_Boarding_Badge"), ("animated_userpics", "Icon_Premium_Boarding_Profile"),
             ("translations", "Icon_Premium_Boarding_Translations"), ("stories", "Icon_Premium_Stories"), ("wallpapers", "Icon_Premium_Wallpapers"),
             ("peer_colors", "Icon_Premium_Peer_Colors"), ("saved_tags", "Icon_Premium_Boarding_Tag"), ("last_seen", "Icon_Premium_Boarding_LastSeen"),
             ("message_privacy", "Icon_Premium_Boarding_MessagePrivacy"), ("pm_noforwards", "Icon_PremiumBoarding_Noforward"), ("business", "Icon_PremiumBoarding_Business"),
             ("business_location", "Icon_Premium_Business_Location"), ("business_hours", "Icon_Premium_Business_Hours"), ("quick_replies", "Icon_Premium_Business_QuickReply"),
             ("greeting_message", "Icon_Premium_Business_Greeting"), ("away_message", "Icon_Premium_Business_Away"), ("business_bots", "Icon_Premium_Business_Bot"),
             ("business_intro", "Icon_Premium_Business_Intro"), ("business_links", "Icon_Premium_Business_Links"), ("folder_tags", "Icon_Premium_Boarding_Tag"),
             ("todo", "Icon_Premium_Boarding_Todo"), ("ai_compose", "Icon_PremiumBoarding_AI"), ("rich_formatting", "Icon_Premium_Boarding_Article")):
    simple("icon.perk." + n, a, "white", "PremiumValue." + n)
simple("icon.perk.settingsPremium", "Icon_Premium_Settings", "white", "generatePremiumIcon (PremiumImages colours it)")
simple("icon.perk.settingsGift", "Icon_Settings_GiftPremium", "white", "settingsGiftIcon (PremiumImages colours it)")
# premium.features.loom: the rows of the stories and business pages, and the phone around the films.
for n, a, t in (("priority", "Icon_PremiumBoarding_PriorityOrder", None),
                ("stealth", "Icon_PremiumBoarding_StealthMode", None),
                ("permanentViews", "Icon_PremiumBoarding_PermanentViewsHistory", None),
                ("expiratationDuration", "Icon_PremiumBoarding_ExpirationDurations", None),
                ("saveToGallery", "Icon_PremiumBoarding_SaveStoriesToGallery", None),
                ("longerCaption", "Icon_PremiumBoarding_LongerCaptions", None),
                ("linksAndFormating", "Icon_PremiumBoarding_LinksAndFormatting", None),
                ("highQuality", "Icon_PremiumBoarding_HighQuality", "#9A64EE"),
                ("business_location", "Icon_Premium_Business_Feature_Location", None),
                ("business_hours", "Icon_Premium_Business_Feature_Hours", None),
                ("business_quick_replies", "Icon_Premium_Business_Feature_Reply", None),
                ("business_greeting_messages", "Icon_Premium_Business_Feature_Greeting", None),
                ("business_away_messages", "Icon_Premium_Business_Feature_Away", None),
                ("business_intro", "Icon_Premium_Business_Feature_Intro", "#676BFF"),
                ("business_links", "Icon_Premium_Business_Feature_Links", None)):
    simple("icon.extra." + n, a, t, "PremiumBoardingExtraFeatureItem." + n)
simple("icon.premiumPhone", "Icon_Premium_Iphone", None, "PremiumDemoPhone.image")
# sidebar.folders.loom: folder icons (images.put("icon:<id>")), FolderIcon(...).icon(for: .sidebar/.sidebarActive)
FOLDER_ASSETS = ["AllChats", "Group", "Read", "Unread", "Personal", "Unmuted", "Channel", "Bot", "Folder", "Animal",
                 "Book", "Coin", "Flash", "Game", "Home", "Lamp", "Like", "Lock", "Love", "Math", "Music", "Paint",
                 "Plane", "Sport", "Star", "Student", "Telegram", "Work", "Wine", "Mask"]
FOLDER_EMOJI = {"👤": "Personal", "👥": "Group", "📢": "Channel", "💬": "AllChats", "✅": "Read", "☑️": "Unread",
                "🔔": "Unmuted", "🗂": "Folder", "🤖": "Bot", "🐶": "Animal", "🐱": "Animal", "📕": "Book", "💰": "Coin",
                "📸": "Flash", "🎮": "Game", "🏡": "Home", "💡": "Lamp", "👍": "Like", "🔒": "Lock", "❤️": "Love",
                "➕": "Math", "🎵": "Music", "🎨": "Paint", "✈️": "Plane", "⚽️": "Sport", "⭐": "Star", "🎓": "Student",
                "🛫": "Telegram", "👨‍💼": "Work", "🍷": "Wine", "🎭": "Mask"}
for a in FOLDER_ASSETS:
    ICONS["folder.Icon_Sidebar_" + a] = {"size": None, "source": "FolderIcon.icon(for:)",
                                         "tints": {"sidebar": "text@0.75", "sidebarActive": "accent", "preview": "grayIcon"},
                                         "layers": [L("Icon_Sidebar_" + a, "text@0.75")]}

SWIFT = r'''
import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

struct Layer: Decodable { let src: String?; let mask: Bool; let rect: [Double]; let ellipse: Bool; let flip: Bool?; let mirror: Bool?; let box: Bool?; let ring: Bool?; let triangle: Bool?; let chevron: Bool?; let outline: Double?; let rounded: Bool?; let check: Bool?; let text: String? }
struct Job: Decodable { let out: String; let scale: Double; let w: Double; let h: Double; let layers: [Layer] }

func load(_ path: String) -> CGImage {
    guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(s, 0, nil) else { fatalError("cannot read \(path)") }
    return image
}
let jobs = try! JSONDecoder().decode([Job].self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
for job in jobs {
    let pw = Int((job.w * job.scale).rounded()), ph = Int((job.h * job.scale).rounded())
    let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    for l in job.layers {
        let s = job.scale
        // rect is top-left based in points; CG is bottom-left based in pixels
        let r = CGRect(x: l.rect[0] * s, y: Double(ph) - (l.rect[1] + l.rect[3]) * s, width: l.rect[2] * s, height: l.rect[3] * s)
        ctx.saveGState()
        if l.flip == true {
            ctx.translateBy(x: 0, y: r.minY * 2 + r.height)
            ctx.scaleBy(x: 1, y: -1)
        }
        if l.mirror == true {
            ctx.translateBy(x: r.minX * 2 + r.width, y: 0)
            ctx.scaleBy(x: -1, y: 1)
        }
        if l.rounded == true {
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 6.4 * s, cornerHeight: 6.4 * s, transform: nil))
            ctx.fillPath()
        } else if l.check == true {
            // icon.translateEmojifyOn's tick in a 17-point circle, from its top left.
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
            ctx.setLineWidth(1.5 * s); ctx.setLineCap(.round); ctx.setLineJoin(.round)
            ctx.addLines(between: [(5.0, 9.0), (7.5, 12.0), (13.0, 6.5)].map { CGPoint(x: r.minX + $0.0 * s, y: r.maxY - $0.1 * s) })
            ctx.strokePath()
        } else if let text = l.text {
            let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 11 * s, nil)!
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, [kCTFontAttributeName: font, kCTForegroundColorAttributeName: CGColor(gray: 1, alpha: 1)] as CFDictionary))
            let b = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
            ctx.textPosition = CGPoint(x: r.midX - b.width / 2 - b.minX, y: r.midY - b.height / 2 - b.minY)
            CTLineDraw(line, ctx)
        } else if let ring = l.outline {
            // A circle's outline inside the rect, `ring` points thick.
            ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
            ctx.setLineWidth(CGFloat(ring) * s)
            ctx.strokeEllipse(in: r)
        } else if l.chevron == true {
            // CalendarSearchLoomLibrary.chevron: 1.75-point round strokes.
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.setLineWidth(1.75 * s); ctx.setLineCap(.round); ctx.setLineJoin(.round)
            ctx.move(to: CGPoint(x: r.minX + s, y: r.minY + s))
            ctx.addLine(to: CGPoint(x: r.maxX - 1.5 * s, y: r.midY))
            ctx.addLine(to: CGPoint(x: r.minX + s, y: r.maxY - s))
            ctx.strokePath()
        } else if l.box == true {
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(r)
        } else if l.ring == true {
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.setLineWidth(s); ctx.strokeEllipse(in: r)
        } else if l.triangle == true { // pointing down
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.addLines(between: [CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.minY)])
            ctx.fillPath()
        } else if l.ellipse {
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fillEllipse(in: r)
        } else if l.mask {
            ctx.clip(to: r, mask: load(l.src!))
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1)); ctx.fill(r)
        } else {
            ctx.draw(load(l.src!), in: r)
        }
        ctx.restoreGState()
    }
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: job.out) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(dest))
}
print("rendered \(jobs.count) PNGs")
'''

PDF_SWIFT = '''
import CoreGraphics; import Foundation; import ImageIO; import UniformTypeIdentifiers
let a = CommandLine.arguments
let page = CGPDFDocument(URL(fileURLWithPath: a[1]) as CFURL)!.page(at: 1)!
let box = page.getBoxRect(.mediaBox)
for (i, out) in a[2...].enumerated() {
    let s = CGFloat(i + 1)
    let ctx = CGContext(data: nil, width: Int((box.width * s).rounded()), height: Int((box.height * s).rounded()), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: s, y: s)
    ctx.translateBy(x: -box.minX, y: -box.minY)
    ctx.drawPDFPage(page)
    let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(dest))
}
'''


SVG_SWIFT = '''
import AppKit
let a = CommandLine.arguments
let image = NSImage(contentsOfFile: a[1])!
for (i, out) in a[2...].enumerated() {
    let s = i + 1, size = image.size
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * s, pixelsHigh: Int(size.height) * s, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(origin: .zero, size: size))
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
}
'''

# --- settings.folders.loom: where the folders are (ChatListFiltersImages.thumb), the shared folder's mark -------------
for n, a in (("icon.folders.visTop", "tabsselect_top"), ("icon.folders.visLeft", "tabsselect_left")):
    ICONS[n] = {"size": None, "layers": [L(a + "_gray", "grayIcon@0.8", suffix="gray"), L(a + "_systemcol", "accent")], "source": "ChatListFiltersImages.thumb"}
# folder.sharelink.loom's menu (inviteLinkMoreIcon): a disc with the three dots cut out.
for n, t in (("icon.inviteLinkMore", "grayIcon"), ("icon.inviteLinkMoreActive", "accent")):
    ICONS[n] = {"size": (20, 20), "source": "inviteLinkMoreIcon", "layers": [L(shape="ellipse", rect=(0, 0, 20, 20), tint=t, suffix="bg"), L("Icon_ChatActionsActive", "background", rect=(0, 0, 20, 20))]}
# The Settings search (settings.root.loom thumbs; LoomUIInstall).
for n, a in (("Profile", "Icon_SettingsProfile"), ("Privacy", "Icon_SettingsSecurity"), ("Proxy", "Icon_SettingsProxy"), ("Stickers", "Icon_SettingsStickers"),
             ("Notifications", "Icon_SettingsNotifications"), ("Storage", "Icon_SettingsStorage"), ("Appearance", "Icon_AppearanceSettings"),
             ("Language", "Icon_SettingsLanguage"), ("AskQuestion", "Icon_SettingsAskQuestion"), ("Faq", "Icon_SettingsFaq")):
    settings_icon("icon.settings" + n, a, "icons.settings" + n)
simple("icon.folders.shared", "Icon_SharedFolder", "grayText@0.8", "ChatListFiltersImages.makeTag")

# The photo and video editors (EditImageCanvasLoomLibrary.build, EditImageLoomLibrary; packages/ImageCanvasUI). The tools' own
# pictures keep their colours; tips are masks tinted with the tool's colour at runtime (PhotoEditorImages.swift).
for n in ("Rotate", "Flip", "Draw", "Sizes"):
    simple("photoEditor." + n.lower(), "Icon_EditImage" + n, "white", "editImage:" + n.lower())
for n, a in (("undo", "Undo"), ("shapeFill", "ShapeFill"), ("shapeStroke", "ShapeStroke"), ("entityFlip", "EntityFlip"), ("zoomOut", "ZoomOut"), ("fontArrow", "FontArrow"),
             ("add", "Add"), ("shape.rectangle", "ShapeRectangle"), ("shape.ellipse", "ShapeEllipse"), ("shape.star", "ShapeStar"), ("shape.bubble", "ShapeBubble"),
             ("shape.arrow", "ShapeArrow"), ("eyedropper", "Eyedropper"), ("link", "StoryLink")):
    simple("photoEditor." + n, "Icon_EditImage" + a, "white", "canvas:" + n)
ICONS["photoEditor.redo"] = {"size": None, "layers": [L("Icon_EditImageUndo", "white", mirror=True)], "source": "canvas:redo"}
for n, a in (("text.regular", "TextDefault"), ("text.filled", "TextFilled"), ("text.semi", "TextSemi"), ("spectrum", "RoundSpectrum")):
    simple("photoEditor." + n, "Icon_EditImage" + a, None, "canvas:" + n)
for t in ("Pen", "Arrow", "Marker", "Neon", "Blur", "Eraser"):
    simple("photoEditor.tool." + t.lower(), "Icon_EditImageTool" + t, None, "canvas:toolBg")
    simple("photoEditor.shadow." + t.lower(), "Icon_EditImageTool" + t + "Shadow", None, "canvas:toolShadow")
    if t not in ("Blur", "Eraser"): simple("photoEditor.tip." + t.lower(), "Icon_EditImageTool" + t + "Tip", "white", "canvas:toolTip")
simple("photoEditor.tip.blur", "Icon_EditImageToolBlurTip", None, "canvas:toolTip:blur")

for n in ("Aspect", "Crop", "Flip", "Gif", "Paint", "Rotate", "Sound", "Tools", "Tint"):
    simple("photoEditor.video." + n.lower(), "Icon_EditVideo" + n, "white", "canvas:videoEditor")

# --- posting and managing stories (branch mac7-post): StoryCreationImageSource, StoryPrivacyLoomLibrary, LoomUIInstall ---
for n, a in (("play", "Play"), ("pause", "Pause"), ("mute", "MuteIcon"), ("save", "SaveIcon"), ("crop", "Crop"), ("pencil", "Pencil"), ("addText", "AddText"), ("addSticker", "AddSticker"),
             ("adjustments", "Adjustments"), ("next", "Next"), ("timeout", "Timeout")):
    simple("storyCreation." + n, "Icon_StoryEditor" + a, "white", "storyCreation:icon:" + n)
simple("storyCreation.audio", "Icon_Sidebar_Music", "white", "storyCreation:icon:audio:add (legacySymbolAssets)")
simple("photoEditor.location", "Icon_EditImageLocation", "white", "EditImageCanvasLocation.pinImage")
simple("storyCreation.back", "Icon_NavigationBack", "white", "storyCreation:icon:back (legacySymbolAssets)")
for n in ("Everyone", "Contacts", "CloseFriends", "SelectedUsers"):
    simple("storyPrivacy.icon." + n, "Icon_StoryEditorPrivacy" + n, None, "storyPrivacy.icon." + n)
simple("icon.storyViewersClose", "Icon_ChatAction_Close", "text", "named[icon.storyViewersClose]")
simple("icon.storyViewersSort", "Icon_StoryViewers_Filter", "text", "named[icon.storyViewersSort]")
simple("icon.storyViewers.view", "Icon_StoryViewRead", "grayIcon", "icons.story_view_read")
simple("icon.storyViewers.repost", "Icon_StoryRepostFrom", "greenUI", "named[icon.storyViewers.repost]")
simple("icon.storyViewers.forward", "Icon_Story_Forwarded", "greenUI", "named[icon.storyViewers.forward]")
simple("icon.storyViewers.like", "Icon_StoryLike_Holder", "redUI", "named[icon.storyViewers.like]")
simple("icon.storySearchViews", "Icon_ChannelViews", "white", "named[icon.storySearchViews]")
for n, a in (("storySearchCloseFriends", "CloseFriends"), ("storySearchContacts", "Contacts"), ("storySearchSelectedContacts", "SomeUsers"), ("storyMediaPinned", "Pinned")):
    simple("icon." + n, "Icon_PeerStory_" + a, "white", "named[icon." + n + "]")
simple("icon.menu.menu_save_to_profile", "menu_save_to_profile", "text@0.85", "MenuAnimation.menu_save_to_profile (story menus)")

# --- News (NewsUI): LoomUIInstall named["icon.news…"] ---
for n, a, t in (("FeedbackHidden", "menu_eye_slash", "grayIcon"), ("FeedbackDislike", "msg_emoji_dislike", "grayIcon"), ("Interesting", "NewsInteresting", "revealAction_accent_foreground"),
                ("NotInterested", "NewsNotInterested", "white"), ("Expanded", "NewsExpanded", "revealAction_accent_foreground"), ("Compact", "NewsCompact", "revealAction_accent_foreground"),
                ("MenuExpanded", "NewsExpanded", "text"), ("MenuCompact", "NewsCompact", "text"), ("MenuInteresting", "msg_emoji_like", "text"), ("MenuNotInterested", "msg_emoji_dislike", "text"),
                ("BarForward", "Icon_MessageActionPanelForward", "grayIcon"), ("BarInteresting", "msg_emoji_like", "grayIcon"), ("BarInterestingActive", "msg_emoji_like", "accent"),
                ("BarNotInterested", "msg_emoji_dislike", "grayIcon"), ("BarNotInterestedActive", "msg_emoji_dislike", "redUI"), ("BarViews", "Icon_ChannelViews", "grayIcon"),
                ("ActionComments", "Icon_ChannelComments_Bubble", "grayIcon"), ("ActionViews", "menu_statistics", "grayIcon")):
    simple("icon.news" + n, a, t, "LoomUIInstall news" + n)
simple("icon.newsThumbPlay", "Icon_ChatListThumbPlay", None, "icons.chat_list_thumb_play (untinted)")
simple("icon.newsReactionStar", "Icon_Star_Currency", None, "iconStarCurrency (untinted)")

# --- Messages: the boosts beside a sender's name, a Saved Messages tag's shape (ChatCompactChrome, ChatReactionsLayout) ---
simple("icon.boostSingle", "Icon_Boost_Indicator_Single", "text", "ChatCompactChrome.boostBadge")
simple("icon.boostMultiple", "Icon_Boost_Indicator_Multiple", "text", "ChatCompactChrome.boostBadge")
simple("icon.bubblePinIn", "Icon_ChatPinnedMessage", "grayIconBubble_incoming", "icons.chat_pinned_message_bubble_incoming")
simple("icon.bubblePinOut", "Icon_ChatPinnedMessage", "grayIconBubble_outgoing", "icons.chat_pinned_message_bubble_outgoing")
simple("icon.bubblePinOverlay", "Icon_ChatPinnedMessage", "white", "icons.chat_pinned_message_overlay_bubble")
simple("icon.reactionTag", "Icon_ReactionTagBackground", "text", "ChatReactionsLayout.tagBackground")
simple("icon.savedTag", "Icon_SavedMessages_Premium_Tag", "text", "ChatSearchTagsLoom.background")
simple("icon.searchTag", "Icon_SearchInputTag", "text", "ChatSearchRowLoomView.tagTokenBackground")

ALKUGRAM_ICON = """
import AppKit
let args = CommandLine.arguments
let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[args.count - 2]) as CFURL, nil)!
let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
for (side, tag) in [(30, ""), (60, "@2x")] {
    let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    let scale = CGFloat(side) / 110
    context.addEllipse(in: CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: 0.5, dy: 0.5))
    context.clip()
    context.draw(image, in: CGRect(x: -5 * scale, y: -5 * scale, width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale))
    let url = URL(fileURLWithPath: args[args.count - 1] + tag + ".png")
    let out = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(out, context.makeImage()!, nil)
    CGImageDestinationFinalize(out)
}
"""


# --- buttons and marks whose picture was missing, so they could not be seen (LoomUIInstall.swift 701-1543, Appearance.swift)
pair("icon.chatListSearchAddPeer", "Icon_SearchFilter_AddPeer", "grayIcon", "underSelectedColor", "LoomUIInstall chatListSearchAddPeer{a}")
simple("icon.chatListForumTopicTag", "Icon_SavedMessages_Premium_Tag", "grayBackground", "ChatListLoomLibrary.namedImages chatListForumTopicTag")
simple("icon.chatListForumTopicTagSelected", "Icon_SavedMessages_Premium_Tag", "accent", "ChatListLoomLibrary.namedImages chatListForumTopicTagSelected")
simple("icon.mediaSensitive", "Icon_Media_SensitiveContent", "white", "LoomUIInstall mediaSensitive")
simple("icon.menuLock", "Icon_EmojiLock", "grayText@0.75", "LoomUIInstall menuLock")
simple("icon.quote", "Icon_Quote", None, "LoomUIInstall quote")
simple("icon.copyCode", "Icon_CopyCode", None, "LoomUIInstall copyCode")
simple("icon.customEmojiSmall", "Icon_CustomEmoji_Small", "grayIcon", "LoomUIInstall customEmojiSmall")
simple("icon.wallpaperColorAdd", "Icon_GradientAdd", "grayIcon", "icons.wallpaper_color_add")
simple("icon.generalDelete", "Icon_MessageActionPanelDelete", "redUI", "icons.general_delete")
simple("icon.chatSearchUpDisabled", "Icon_SearchArrow", "grayIcon", "icons.chatSearchUpDisabled")
simple("icon.chatInputStar", "star_small", "underSelectedColor", "icons.chat_input_star")
simple("icon.storySearchLivePhoto", "Icon_LivePhotoBadge", "white", "icons.livePhotoBadge")
settings_icon("icon.privacy.passkey", "Icon_Passkey_Settings", "generateSettingsIcon(iconPasskeySettings)")


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    mac, out = os.path.expanduser(sys.argv[1]), sys.argv[2]
    assets = os.path.join(mac, "Telegram-Mac", "Assets.xcassets")
    os.makedirs(out, exist_ok=True)

    pdfs = tempfile.mkdtemp()

    def pdf_files(name, path, program=PDF_SWIFT):
        """A vector asset, drawn at 1x and 2x."""
        out = [os.path.join(pdfs, name + s + ".png") for s in ("", "@2x")]
        if not os.path.exists(out[1]):
            code = os.path.join(pdfs, "pdf.swift")
            open(code, "w").write(program)
            subprocess.run(["swift", code, path] + out, check=True)
        return out[0], out[1]

    def asset_files(name):
        d = os.path.join(assets, name + ".imageset")
        if not os.path.isdir(d):  # the call window's package has its own
            d = os.path.join(mac, "packages/PrivateCallScreen/Sources/Resources/Assets.xcassets", name + ".imageset")
        if not os.path.isdir(d):
            d = os.path.join(mac, "packages/DataUsageUI/Sources/DataUsageUI/Resources/StorageUsageAssets.xcassets", name + ".imageset")
        if not os.path.isdir(d):
            d = os.path.join(mac, "packages/ImageCanvasUI/Sources/ImageCanvasUI/Resources/Assets.xcassets", name + ".imageset")
        if name.startswith("Wallet") and not os.path.isdir(d):  # the wallet package's bare PDFs
            return pdf_files(name, os.path.join(mac, "packages/WalletUI/Sources/WalletUI/Resources", name + ".pdf"))
        meta = json.load(open(os.path.join(d, "Contents.json")))
        vector = [i["filename"] for i in meta["images"] if i.get("filename", "").endswith(".pdf")]
        if vector: return pdf_files(name, os.path.join(d, vector[0]))
        svg = [i["filename"] for i in meta["images"] if i.get("filename", "").endswith(".svg")]
        if svg: return pdf_files(name, os.path.join(d, svg[0]), SVG_SWIFT)
        files = {i.get("scale", "2x"): os.path.join(d, i["filename"]) for i in meta["images"] if i.get("filename")}
        files.setdefault("2x", next(iter(files.values())))  # one picture for every scale
        # An asset with only a 2x file (Icon_CallOutgoing) draws that file at 1x too.
        return files.get("1x", files["2x"]), files["2x"]

    def point_size(name):
        f1, f2 = asset_files(name)
        w, h = png_size(f1)
        return (w // 2, h // 2) if f1 == f2 else (w, h)

    def png_size(path):  # IHDR width/height (Xcode's CgBI PNGs put a CgBI chunk before IHDR)
        with open(path, "rb") as f:
            head = f.read(64)
        assert head[:8] == b"\x89PNG\r\n\x1a\n", path
        at = head.index(b"IHDR") + 4
        return int.from_bytes(head[at:at + 4], "big"), int.from_bytes(head[at + 4:at + 8], "big")

    jobs, manifest = [], {}
    for name, spec in ICONS.items():
        layers = spec["layers"]
        size = spec["size"] or point_size(layers[0]["asset"])
        # group layers into output files: flattened icons -> one file; otherwise one file per layer
        groups = [(None, layers)] if spec.get("flatten") else [(l["suffix"], [l]) for l in layers]
        entry_layers = []
        for suffix, group in groups:
            fname = name + ("." + suffix if suffix else "")
            for scale, tag in ((1, ""), (2, "@2x")):
                jl = []
                for l in group:
                    if l["shape"] == "ellipse":
                        jl.append({"src": None, "mask": True, "ellipse": True, "rect": list(l["rect"])})
                        continue
                    if l["shape"] == "rounded":
                        jl.append({"src": None, "mask": True, "ellipse": False, "rounded": True, "rect": list(l["rect"])})
                        continue
                    if l["shape"] == "check":
                        jl.append({"src": None, "mask": True, "ellipse": False, "check": True, "rect": list(l["rect"])})
                        continue
                    if l["shape"] == "thin":
                        jl.append({"src": None, "mask": True, "ellipse": False, "outline": 1.5, "rect": list(l["rect"])})
                        continue
                    if (l["shape"] or "").startswith("text:"):
                        jl.append({"src": None, "mask": True, "ellipse": False, "text": l["shape"][5:], "rect": list(l["rect"])})
                        continue
                    if l["shape"] == "outline":
                        jl.append({"src": None, "mask": True, "ellipse": False, "outline": 5, "rect": list(l["rect"])})
                        continue
                    if l["shape"] in ("ring", "triangle"):
                        jl.append({"src": None, "mask": False, "ellipse": False, l["shape"]: True, "rect": list(l["rect"])})
                        continue
                    if l["shape"] == "chevron":
                        jl.append({"src": None, "mask": False, "ellipse": False, "chevron": True, "mirror": l["mirror"], "rect": list(l["rect"])})
                        continue
                    if l["shape"] == "box":
                        jl.append({"src": None, "mask": False, "ellipse": False, "box": True, "rect": list(l["rect"])})
                        continue
                    f1, f2 = asset_files(l["asset"])
                    rect = l["rect"]
                    if rect is None:
                        w, h = point_size(l["asset"])
                        rect = ((size[0] - w) / 2, (size[1] - h) / 2, w, h) if l["centered"] else (0, 0, w, h)
                    jl.append({"src": f2 if scale == 2 else f1, "mask": l["tint"] is not None, "ellipse": False, "rect": list(rect),
                               "flip": l.get("flip", False), "mirror": l.get("mirror", False)})
                jobs.append({"out": os.path.abspath(os.path.join(out, fname + tag + ".png")), "scale": scale,
                             "w": size[0], "h": size[1], "layers": jl})
            entry_layers.append({"file": fname + ".png", "tint": group[0]["tint"],
                                 "asset": ",".join(l["asset"] or l["shape"] for l in group)})
        # top-level file/tint = the layer without a suffix (the main glyph)
        primary = next(e for e in entry_layers if e["file"] == name + ".png")
        entry = {"file": primary["file"], "tint": primary["tint"], "size": list(size), "source": spec["source"]}
        if len(entry_layers) > 1:
            entry["layers"] = [{k: v for k, v in e.items() if k != "asset"} for e in entry_layers]
        if "tints" in spec:
            entry["tints"] = spec["tints"]
        entry["asset"] = ",".join(e["asset"] for e in entry_layers)
        manifest[name] = entry

    with tempfile.TemporaryDirectory() as tmp:
        jp, sp = os.path.join(tmp, "jobs.json"), os.path.join(tmp, "render.swift")
        json.dump(jobs, open(jp, "w"))
        open(sp, "w").write(SWIFT)
        subprocess.run(["swift", sp, jp], check=True)

    # The app icon (Telegram-Mac AppIcon.appiconset), untinted: the logo on the sign-in screen.
    import shutil
    appicon = os.path.join(mac, "Telegram-Mac/Assets.xcassets/AppIcon.appiconset")
    shutil.copyfile(os.path.join(appicon, "Logo_128.png"), os.path.join(out, "icon.appLogo.png"))
    shutil.copyfile(os.path.join(appicon, "Logo_256.png"), os.path.join(out, "icon.appLogo@2x.png"))
    manifest["icon.appLogo"] = {"file": "icon.appLogo.png", "tint": None, "size": [128, 128], "source": "AppIcon.appiconset Logo_128/256", "asset": "AppIcon"}

    # AlkuGramAssets.alkuGramSettingsIcon: the round avatar out of a 120 px white square, its circle filling 30 points.
    source = os.path.join(mac, "packages/AlkuGram/Sources/AlkuGram/Resources/AlkuGramIcon.png")
    subprocess.run(["swift", "-e", ALKUGRAM_ICON, source, os.path.join(out, "icon.alkuGramSettings")], check=True)
    manifest["icon.alkuGramSettings"] = {"file": "icon.alkuGramSettings.png", "tint": None, "size": [30, 30], "source": "alkuGramSettingsIcon", "asset": "AlkuGramIcon"}

    doc = {"icons": manifest, "codeDrawn": CODE_ONLY, "derivedTints": DERIVED,
           "folderEmoji": {e: "folder.Icon_Sidebar_" + a for e, a in FOLDER_EMOJI.items()},
           "folderDefault": "folder.Icon_Sidebar_Folder",
           "note": "PNGs with a tint are white alpha masks; multiply by the palette colour. 'x@0.5' = colour with alpha 0.5. "
                   "layers are drawn bottom first. Sizes are points; @2x files are 2x pixels."}
    with open(os.path.join(out, "icons.json"), "w") as f:
        json.dump(doc, f, indent=1, ensure_ascii=False, sort_keys=True)
    print(len(manifest), "icons,", len(jobs), "PNG files ->", out)


if __name__ == "__main__":
    main()
