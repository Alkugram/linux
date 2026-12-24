import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI

/// What the Mac's stories.viewer.recording.loom shows while a voice or round message for a story's author is recorded
/// (StoryRecordingView): the bar with the time, the circle over the button and the lock above it. Geometry:
/// StoryRecorderOverlayWindowController.
public struct StoryRecording {
    let ui: RecordingUI
    let strings: Strings
    let palette: Palette

    public init(ui: RecordingUI, strings: Strings, palette: Palette) {
        self.ui = ui
        self.strings = strings
        self.palette = palette
        ui.plain = true
    }

    /// Puts the circle over the button of an input bar (a frame in the window).
    public func place(over bar: CGRect, window: CGSize) {
        ui.window = window
        ui.chat = CGRect(x: bar.minX, y: bar.minY, width: bar.width + 7, height: bar.height / 2 + 32)
    }

    /// 120 points around the button; it follows the pointer up.
    public var circle: CGRect { ui.circle.insetBy(dx: -10, dy: -10) }
    /// Its lower end is 100 points above the button.
    public var lock: CGRect { CGRect(x: ui.centre.x - 12.5, y: ui.centre.y - 150, width: 26, height: 50) }
    public var showsLock: Bool { !ui.controller.locked }

    private func color(_ name: String) -> Value { .string(palette[name].hex) }
    private func image(_ name: String, _ w: Double, _ h: Double, _ at: (Double, Double)? = nil) -> Value {
        var fields: [String: Value] = ["name": .string(name), "w": .double(w), "h": .double(h)]
        if let at { fields["x"] = .double(at.0); fields["y"] = .double(at.1) }
        return .record(LoomRecord(fields))
    }

    public func hud(_ size: CGSize) -> Value {
        let hint = strings(ui.controller.locked ? "AudioRecord.Help.Fixed" : "AudioRecord.Help.Plain"), width = Double(size.width)
        let wrap = max(1, width - 210), hintWidth = min(wrap, Double(ceil(ChatPaneLibrary.width(hint, RecordingUI.font))) + 1)
        // The status image's width, 20 and the button's 50.
        let box = width - 84
        return .record(["part": .string("hud"), "w": .double(width), "h": .double(Double(size.height)), "hud": .record([
            "accent": color("accent"), "text": color("text"), "timer": .string(RecordingUI.timer(ui.controller.duration)), "hint": .string(hint),
            "hintX": .double(max(112, 60 + floor((box - hintWidth) / 2))), "hintW": .double(hintWidth), "hintWrap": .double(wrap),
        ])])
    }

    public func overlay() -> Value {
        let voice = ui.controller.kind == .voice, locked = ui.controller.locked
        let label = strings(locked ? "VoiceOver.Chat.Send" : voice ? "VoiceOver.Chat.RecordModeVoiceMessage" : "VoiceOver.Chat.RecordModeVideoMessage")
        let icon = locked ? image("icon.story.sendRecording", 60, 60) : image(voice ? "icon.rec.voice" : "icon.rec.video", 30, 30)
        return .record(["part": .string("overlay"), "w": .double(120), "h": .double(120),
                        "overlay": .record(["circle": .string(ui.blobColor.hex), "label": .string(label), "icon": icon])])
    }

    public func lockRecord() -> Value {
        let percent = 1 - ui.lockness
        return .record(["part": .string("lock"), "w": .double(26), "h": .double(50), "lock": .record([
            "h": .double(max(30, min(50, 30 + percent * 30))), "percent": .double(percent), "bg": color("background"), "border": color("accent"),
            "head": image("storyRecording:head", 10, 20, (8, 4)), "body": image("storyRecording:body", 12.5, 12.5, (7, 11.5)), "arrow": image("icon.story.lockArrow", 9, 6, (9, 0)),
        ])])
    }

    /// The lock's two parts, which the Mac draws in code (generateLockerHead, generateLockerBody).
    public func picture(_ name: String) -> LoomCGImage? {
        let ink = palette["accentIcon"], back = palette["background"]
        switch name {
        case "storyRecording:head":
            // A ring of one point, 10 × 20, open at its lower end.
            return ui.draw(width: 10, height: 20) { x, y in
                guard y < 17 else { return nil }
                let dy = y < 5 ? 5 - y : y > 15 ? y - 15 : 0, r = ((x - 5) * (x - 5) + dy * dy).squareRoot()
                return r > 5 ? nil : r > 4 && y < 15 ? ink : back
            }
        case "storyRecording:body":
            return ui.draw(width: 12.5, height: 12.5) { x, y in
                let r = ((x - 6.25) * (x - 6.25) + (y - 6.25) * (y - 6.25)).squareRoot()
                return r > 6.25 ? nil : r < 1 || abs(r - 5.25) < 0.5 ? ink : back
            }
        default: return nil
        }
    }
}
