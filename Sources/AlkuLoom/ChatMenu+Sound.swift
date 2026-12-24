import AlkuCore
import Foundation
import TDClient

/// One of the account's notification sounds (TDLib's `notificationSound`).
public struct ChatSound: Equatable {
    public var id: Int64
    public var title: String
    var file: TDObject?

    /// Named as the Mac's localizedPeerNotificationSoundString names a cloud sound: the file's name without its
    /// extension, "Voice Message" for a voice note.
    init?(_ sound: TDObject, voice: String) {
        guard let id = sound.int("id") else { return nil }
        self.id = id
        file = sound.object("sound")
        let name = sound.string("title") ?? ""
        title = name.isEmpty ? (sound.string("data") == "voice" ? voice : "#") : (name as NSString).deletingPathExtension
    }

    public static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.title == b.title }
}

/// Mute ▸ in the ⋯ menu and the chat list's menu (ChatListRowItem.swift lines 1740–1885): the durations, Mute
/// Until... and Sound ▸, whose rows play when the pointer rests on them and set the chat's sound when picked. The
/// Mac's bundled tones (Note, Aurora, …) are left out: TDLib's `sound_id` can only name a sound saved on the server.
extension ChatMenuController {
    /// Reads the saved sounds for the next Sound submenu.
    public func loadSounds() {
        let voice = strings("NotificationSound.Tone.Voice", fallback: "Voice Message")
        guard loadsFromServer else {
            sounds = [TDObject(["id": 1, "title": "Harbor.mp3"]), TDObject(["id": 2, "title": "Paper Plane.mp3"])].compactMap { ChatSound($0, voice: voice) }
            return
        }
        Task { @MainActor [weak self] in
            guard let self, let result = try? await self.send(TDObject("getSavedNotificationSounds")) else { return }
            self.sounds = result.objects("notification_sounds").compactMap { ChatSound($0, voice: voice) }
        }
    }

    func muteSubmenu(_ items: [MenuItem], chatId: Int64) -> MenuSubmenu {
        MenuSubmenu(items: items, title: { [weak self] in self?.title($0) ?? $0.fallback },
                    submenu: { [weak self] in $0.id == "sound" ? self?.soundSubmenu(chatId: chatId) : nil }) { [weak self] picked in
            if picked == "muteUntil" {
                self?.onMuteUntil? { date in self?.setMute(chatId, seconds: max(1, Int(date.timeIntervalSinceNow.rounded()))) }
            } else if let seconds = ChatMenuModel.muteSeconds(picked) {
                self?.setMute(chatId, seconds: seconds)
            }
        }
    }

    /// A muted chat's Unmute: a click unmutes, the submenu has Sound alone.
    func unmuteSubmenu(chatId: Int64) -> MenuSubmenu {
        MenuSubmenu(items: [ChatMenuModel.soundItem], title: { [weak self] in self?.title($0) ?? $0.fallback },
                    submenu: { [weak self] in $0.id == "sound" ? self?.soundSubmenu(chatId: chatId) : nil }, parentPicks: true) { _ in }
    }

    /// The chat's sound now: "sound.default", "sound.none" or "sound.<id>".
    func currentSound(_ chatId: Int64) -> String {
        guard let settings = account.store.chats[chatId]?.raw.object("notification_settings"),
              settings.fields["use_default_sound"] != nil, !settings.bool("use_default_sound") else { return "sound.default" }
        let id = settings.int("sound_id") ?? 0
        return id == 0 ? "sound.none" : "sound.\(id)"
    }

    func soundSubmenu(chatId: Int64) -> MenuSubmenu {
        var items = [MenuItem("sound.default", "PeerInfo.NotificationsDefault", "Default"), MenuItem("sound.none", "NotificationsSound.None", "None")]
        if !sounds.isEmpty { items += [.separator] + sounds.map { MenuItem("sound.\($0.id)", "", $0.title) } }
        return MenuSubmenu(items: items, title: { [weak self] in self?.title($0) ?? $0.fallback }, hover: { [weak self] in self?.playSound($0) },
                           checked: [currentSound(chatId)]) { [weak self] picked in
            self?.playSound(picked)
            self?.setSound(chatId, picked)
        }
    }

    func setSound(_ chatId: Int64, _ picked: String) {
        let id = picked.hasPrefix("sound.") ? String(picked.dropFirst("sound.".count)) : ""
        guard id == "default" || id == "none" || Int64(id) != nil else { return }
        changeNotifications(chatId, "sound \(id) for") { settings in
            settings["use_default_sound"] = id == "default"
            settings["sound_id"] = id == "default" || id == "none" ? "0" : id
        }
    }

    /// Plays a saved sound (downloaded first); Default and None are silent and stop the last one.
    func playSound(_ picked: String) {
        soundPlayer?.pause()
        soundPlayer = nil
        soundWanted = nil
        guard let sound = sounds.first(where: { "sound.\($0.id)" == picked }) else { return }
        func start(_ path: String) {
            soundPlayer = SoundPlayer(path: path)
            soundPlayer?.play()
        }
        guard loadsFromServer else {
            if let path = ChatHistoryLibrary.demoClip("voice.ogg") { start(path) }
            log("chat menu: plays \(sound.title)")
            return
        }
        if let local = sound.file?.object("local"), local.bool("is_downloading_completed"), let path = local.string("path"), !path.isEmpty { start(path); return }
        guard let file = sound.file?.int("id") else { return }
        soundWanted = sound.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            let result = try? await self.send(TDObject("downloadFile", ["file_id": file, "priority": 32, "offset": 0, "limit": 0, "synchronous": true]))
            // Another row may be under the pointer by now.
            guard self.soundWanted == sound.id, let path = result?.object("local")?.string("path"), !path.isEmpty else { return }
            start(path)
        }
    }
}
