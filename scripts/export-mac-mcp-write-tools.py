#!/usr/bin/env python3
"""Writes Sources/AlkuMCP/Write/McpWriteDefinitions.swift: names, words and arguments of the changing tools, from the Mac's
catalogue (telegram-tools.json) with what differs on Linux. Run on the Mac after the catalogue changed."""
import json, os, sys

CATALOGUE = os.path.expanduser("~/AlkuGram-macOS/tools/agent-harness/Packages/LocalAgent/Sources/LocalAgent/Resources/telegram-tools.json")
OUT = os.path.join(os.path.dirname(__file__), "../Sources/AlkuMCP/Write/McpWriteDefinitions.swift")

# Tools that always change something.
WRITING = """
edit_message delete_messages manage_scheduled forward_messages send_poll send_checklist update_checklist send_location send_sticker
send_custom_emoji send_dice add_sticker_set remove_sticker_set vote_poll close_poll poll_option share_live_location qr_code send_file save_media
reorder_sticker_sets send_contact send_quick_reply start_bot press_button inline_query send_inline_result fact_check antispam_mistake
mark_read mark_unread mark_all_read mute_chat archive_chat pin_chat pin_message unpin_all clear_history auto_delete delete_chat
set_chat_theme set_chat_wallpaper dismiss_chat_bar report import_chat clear_recent_searches clear_call_history name_saved_tag
create_folder edit_folder delete_folder reorder_folders share_folder revoke_folder_link
create_topic edit_topic topic_action create_group create_channel add_members remove_member edit_chat invite_link edit_invite_link
revoke_invite_link delete_invite_link join_chat leave_chat set_admin member_tag restrict_member chat_permissions group_sticker_set
give_boost review_join_request delete_member_messages convert_to_supergroup
add_contact delete_contact block_user contact_note suggest_birthday contact_photo
set_emoji_status update_profile set_photo set_privacy set_username hide_ads
set_business_hours set_business_location set_business_intro set_greeting_message set_away_message create_quick_reply delete_quick_reply
create_business_link edit_business_link delete_business_link disconnect_business_bot
post_story react_story reply_story delete_story show_story_on_profile edit_story hide_stories
set_notifications set_reaction_notifications set_app_appearance set_app_language set_app_settings saved_messages_view
clear_cache set_keep_media set_auto_download player_control download_control
export_chat export_chat_html export_stars_history
news_feedback
""".split()

# Tools that only read when they are not told to change anything.
MIXED = """
send_as my_sticker_sets saved_stickers chat_settings chat_options channel_direct_messages set_forum communities chat_translation do_not_translate
usernames name_color main_profile_tab personal_channel profile_music quick_reaction my_profile_photos privacy_exceptions my_bots
chat_business_bot add_shared_folder folder_tags default_auto_delete notification_sounds archive_settings close_friends frequent_contacts
network_usage story_albums story_stealth news_interests
""".split()

DESTRUCTIVE = """
delete_messages delete_member_messages delete_chat clear_history clear_call_history leave_chat block_user report remove_member restrict_member
set_admin chat_permissions set_privacy privacy_exceptions edit_message delete_story delete_contact delete_folder revoke_invite_link
delete_invite_link revoke_folder_link delete_business_link delete_quick_reply archive_chat unpin_all auto_delete default_auto_delete
convert_to_supergroup set_username manage_scheduled topic_action story_albums notification_sounds my_sticker_sets my_profile_photos
remove_sticker_set disconnect_business_bot clear_cache
""".split()

WORDS = [
    ("Telegram for macOS's", "AlkuGram's"), ("Telegram for macOS", "AlkuGram"), ("the Telegram app", "AlkuGram"), ("on this Mac", "on this computer"), ("The timezone defaults to the Mac's", "The timezone defaults to this computer's"),
    ("from this Mac", "from this computer"), ("to this Mac", "to this computer"), ("from your VM", "from this computer"), ("in the VM", "on this computer"), ("in your VM", "on this computer"), ("from the VM", "from this computer"),
    ("/home/hermes/work/", "/home/user/Pictures/"), ("Secret and blocked chats are left out", "Closed chats are left out"), (" It asks the user first.", ""), ("follows macOS", "follows the system"),
    ("in Telegram's player on this computer", "in AlkuGram's player"),
]
ABOUT = {
    "export_chat_html": "Start Telegram's own HTML export of a chat into the Downloads folder, with photos, videos, voice messages and files up to size_limit_mb each (media false for text only). Without last_messages, from_date and until_date it exports the whole chat. When the user asks for a number of messages (\"the last 100\"), always pass last_messages: the export then holds only the newest N messages, oldest first; with from_date or until_date it is the newest N inside that range. AlkuGram shows the progress and opens the folder. For text you must read yourself, use export_chat (Markdown or JSON, up to 5000 messages).",
    "inline_query": "Ask an inline bot (e.g. @gif, @wiki, @youtube, @pic) for results to a query; each result has an id for send_inline_result. The bot sees who asks, so the user is asked first.",
    "send_file": "Send a file from this computer to a chat: a document, a photo, a video or a voice message (.ogg). The user sees the file's full path and size first. At most 40 MB. Files of AlkuGram itself, hidden files and folders (keys, keyrings, settings), system files and paths through links are refused.",
    "send_location": "Send a location, optionally as a named venue: latitude and longitude.",
    "share_live_location": "Share the user's live location in a chat from coordinates the user or a tool gives. action start with latitude, longitude and minutes (15, 60, 480 or until_off); update moves it to new latitude and longitude; stop ends it. send_location sends a fixed point instead.",
    "qr_code": "Make a QR code and send it as a photo: for a link (https, t.me, tg://, mailto or an @username), or with of for a chat or channel that has a username. It goes to chat, Saved Messages by default. For private groups make an invite link first with invite_link.",
    "channel_direct_messages": "Read or change whether people can message your channel directly and suggest posts. Without enabled it only reads the setting. The price per message is left to the user. Channel admins only.",
    "set_privacy": "Change who can see the user's phone number, last seen, profile photo, bio or birthday, link their account on forwards, call them, send voice messages or add them to groups. Exceptions the user added stay as they are. setting messages chooses who can start chats with the user: audience everybody or premium (contacts and Premium users only). setting gifts chooses which gifts the user accepts (accept: unlimited, limited, unique, channel, premium) and whether the gift button shows in chats (gift_button); both need Premium.",
    "press_button": "Press an inline button under a message (from read_messages, which lists buttons): a callback button returns the bot's answer, a URL button returns its link. Buttons that pay, ask for the password, sign in on a website or open a mini app are left to the user.",
    "download_control": "Pauses, resumes or cancels a file that is still downloading, listed in in_progress by downloads, like the buttons on AlkuGram's Downloads tab.",
    "give_boost": "Give your free boosts (they come with Telegram Premium) to a channel or group. Only slots that are free now are used; moving boosts from other channels is left to the user.",
    "set_app_appearance": "Change how AlkuGram looks on this computer; pass only what should change. theme: an id from app_appearance's themes; picking a theme turns off automatic night mode. accent: an index of the theme's accent colors, 0 is its own, or accent_color: any hex color, with bubble_colors (one to four hex colors) for the user's own message bubbles. mode: day, night or system (follows the system); night_from and night_to: hours (0 to 23) between which the night theme turns on by itself; night_theme: the theme used at night. font_size: 11 to 18; bubbles: true for message bubbles, false for a flat list.",
    "set_app_settings": "Change AlkuGram's settings on this computer listed by app_settings: key and value for one, or settings: {key: value} for several at once. Switches take true or false; choices take one of their options. The passcode, plugins, proxies and what AI tools may do are never changed from here.",
    "set_app_language": "Switch AlkuGram's interface to another official language by its code from app_language, e.g. en, ru, es, de. It applies at once; switch back the same way.",
    "saved_messages_view": "Show Saved Messages grouped by the chat each message came from (chats) or as one list (messages), in AlkuGram's window.",
    "notification_sounds": "The user's custom notification sounds. action list (default) shows them with ids; save turns the audio of a message (chat, message_id) into a sound; upload adds an MP3 or OGG from this computer (path); delete removes one (sound: id or title); use sets one for a chat (chat, sound). chat_settings notify_sound sets a chat back to default or none.",
    "my_sticker_sets": "Sticker and emoji sets the user made. action list (default) shows them with links; create makes a public set from one image (title, optional short_name, kind stickers or emoji, path, emoji for the sticker); add puts another image in a set (set, path, emoji); rename (set, title); delete (set). Images are PNG or WEBP: 512 px on the longer side for stickers, 100×100 for emoji.",
    "mark_all_read": "Mark every chat as read, or every chat in a folder. Chats closed to AI tools stay as they are.",
    "clear_call_history": "Delete the user's call history, for the user only or also for the people they called (for_everyone). Calls in chats closed to AI tools stay. Use only when the user clearly asks.",
}
# What Linux does not have, or what would spend money.
DROP = {
    "send_location": ["here"], "share_live_location": ["here", "follow"], "channel_direct_messages": ["price_stars"], "set_privacy": ["stars"], "notification_sounds": ["title"],
    "set_app_appearance": ["wallpaper", "wallpaper_colors", "wallpaper_intensity", "wallpaper_blur", "path"],
}
CHOICES = {("set_privacy", "audience"): ["everybody", "contacts", "nobody", "premium"]}
KINDS = {("manage_scheduled", "message_ids"): '.integers(100), "Ids from scheduled_messages."'}
PLAIN = {("set_app_appearance", "night_theme"): "Id of a dark theme from app_appearance, or system."}
RANGES = {("export_chat_html", "size_limit_mb"): (1, 4000), ("send_poll", "correct"): (0, 9), ("poll_option", "remove"): (1, 30), ("set_emoji_status", "hours"): (1, 8760), ("suggest_birthday", "day"): (1, 31), ("suggest_birthday", "month"): (1, 12), ("suggest_birthday", "year"): (1900, 2100),
          ("give_boost", "count"): (1, 10), ("invite_link", "expire_hours"): (1, 8760), ("invite_link", "usage_limit"): (1, 99999), ("edit_invite_link", "expire_hours"): (0, 8760), ("edit_invite_link", "usage_limit"): (0, 99999),
          ("mute_chat", "minutes"): (1, 527040), ("restrict_member", "hours"): (0, 8784), ("my_profile_photos", "number"): (1, 100), ("saved_stickers", "index"): (1, 200), ("saved_stickers", "limit"): (1, 200), ("set_app_appearance", "accent"): (0, 30)}
SHARED = {"@chat": "McpTool.chat", "@message_id": "McpTool.messageId", "@topic": "McpTool.topic", "@message_ids": "McpTool.messageIds"}
MESSAGE_IDS = {"message_id"}

quoted = lambda text: json.dumps(text, ensure_ascii=False)

def words(text):
    for old, new in WORDS: text = text.replace(old, new)
    return text

def swift(value):
    if isinstance(value, dict): return "[" + ", ".join("%s: %s" % (quoted(k), swift(v)) for k, v in value.items()) + "]" if value else "[:]"
    if isinstance(value, list): return "[" + ", ".join(map(swift, value)) + "]"
    return quoted(value)

def value(tool, name, schema):
    kind = schema.get("type")
    if (tool, name) in PLAIN: return ".text"
    if "enum" in schema:
        options = CHOICES.get((tool, name), schema["enum"])
        if kind == "string": return ".choice(%s)" % swift(options)
        if kind == "integer": return ".numberChoice([%s])" % ", ".join(map(str, options))
        return ".decimal(%s...%s)" % (min(options), max(options))
    if kind == "string": return ".text"
    if kind == "boolean": return ".flag"
    if kind == "number": return ".decimal(nil)"
    if kind == "integer":
        limits = RANGES.get((tool, name)) or (schema.get("minimum"), schema.get("maximum"))
        if None not in limits: return ".number(%d...%d)" % limits
        return ".number(nil)" if name in MESSAGE_IDS or name == "topic" else ".id"
    if kind == "array":
        inner = schema["items"]
        if inner["type"] == "integer": return ".indexes(100)"
        return ".list(%s, %d)" % (swift(inner["enum"]) if "enum" in inner else "nil", schema.get("maxItems", 100))
    if kind == "object":
        rule = {"type": "object"}
        if "properties" in schema: rule["properties"] = {k: {"type": v["type"]} for k, v in schema["properties"].items()}
        return ".object(%s)" % swift(rule)
    if kind is None: return ".any"
    sys.exit("no kind for %s.%s: %s" % (tool, name, schema))

def main():
    catalogue = json.load(open(CATALOGUE))
    shared, tools = catalogue["shared"], {t["name"]: t for t in catalogue["tools"]}
    lines = ["// Made by scripts/export-mac-mcp-write-tools.py from the Mac's telegram-tools.json. Not to be edited by hand.", "", "enum McpWriteDefinitions {", "    static let all: [McpTool] = ["]
    for name in WRITING + MIXED:
        tool, parameters = tools[name], []
        for key, schema in (tool.get("parameters") or {}).items():
            if key in DROP.get(name, []): continue
            if (name, key) in KINDS: parameters.append("McpTool.Parameter(%s, %s)" % (quoted(key), KINDS[name, key])); continue
            if isinstance(schema, str) and SHARED.get(schema) and schema == "@" + key: parameters.append(SHARED[schema]); continue
            if isinstance(schema, str): schema = shared[schema[1:]]
            about = PLAIN.get((name, key)) or schema.get("description")
            if name == "set_privacy" and key == "audience": about = "Who: everybody, contacts or nobody; for messages everybody or premium."
            parameters.append("McpTool.Parameter(%s, %s%s)" % (quoted(key), value(name, key, schema), ", " + quoted(words(about)) if about else ""))
        required = tool.get("required") or []
        lines.append("        McpTool(%s, .%s, %s, [%s], required: [%s]%s)," % (quoted(name), "mixed" if name in MIXED else "writing", quoted(ABOUT.get(name) or words(tool["description"])), ", ".join(parameters),
                                                                           ", ".join(map(quoted, required)), ", isDestructive: true" if name in DESTRUCTIVE else ""))
    lines += ["    ]", "}", ""]
    open(OUT, "w").write("\n".join(lines))
    print(len(WRITING), "+", len(MIXED), "tools")

main()
