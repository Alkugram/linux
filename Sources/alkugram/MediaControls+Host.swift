import AlkuDesktop
import AlkuLoom
import Foundation
import LoomUI

/// The desktop's player controls and the keyboard's media keys for voice messages and music (MediaControls).
///   --media-controls   also in a shot, where the bus is otherwise left alone
func installMediaControls(_ app: AppContext, voice: VoicePlayback) {
    guard shot == nil || app.flag("--media-controls"), case let .success(bus) = DBusConnection.session() else { return }
    let controls = MediaControls(bus: bus)
    controls.position = { voice.position }
    controls.onCommand = { command in
        if app.demo != nil { print("alkugram: media key \(command)") }
        switch command {
        case .play, .playPause: voice.togglePause()
        case .pause: voice.pause()
        case .stop: voice.stop()
        case .next: voice.next()
        case .previous: voice.previous()
        case .raise: app.window.show()
        case let .seek(seconds): if voice.duration > 0 { voice.seek(seconds / voice.duration) }
        case let .rate(rate): voice.rate = rate
        case let .volume(volume): voice.volume = volume
        }
        LoomTransaction.flush()
    }
    func tell() {
        let track = voice.track.map { track in
            MediaControls.Track(id: track.id, title: track.title.isEmpty ? track.artist : track.title, artist: track.artist, duration: voice.duration, art: voice.cover(track))
        }
        controls.update(.init(track: track, isPlaying: voice.isPlaying, rate: voice.rate, volume: voice.volume, canNext: track != nil && voice.queue.nextEnabled,
                              canPrevious: track != nil && voice.queue.previousEnabled))
    }
    let change = voice.onChange
    voice.onChange = { change?(); tell() }
    mediaControls = controls
    tell()
}

private var mediaControls: MediaControls?
