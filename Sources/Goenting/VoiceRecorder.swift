import AVFoundation
import Observation

/// Records the microphone onto the timeline, from the playhead.
@MainActor @Observable
final class VoiceRecorder: NSObject, AVAudioRecorderDelegate {
    static let shared = VoiceRecorder()
    /// When the running recording began. nil when there is none.
    private(set) var since: Date?
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var frame = 0
    @ObservationIgnored private var asking = false
    @ObservationIgnored private weak var editor: Editor?
    static var folder: URL { ProjectStore.root.appending(path: "recordings") }

    func toggle(_ editor: Editor) {
        guard since == nil else { return stop(editor) }
        guard !asking else { return }
        // Asking without this text in the app ends the process.
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else { return editor.alert = "This copy of the app cannot use the microphone. Build it with run.sh." }
        asking = true
        Task {
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            asking = false
            guard allowed else { return editor.alert = "Goenting may not use the microphone. Allow it in System Settings, Privacy & Security, Microphone." }
            guard editor.file != nil, since == nil else { return }
            do { try start(editor) } catch { editor.alert = "The recording could not start. \(error.localizedDescription)" }
        }
    }

    private func start(_ editor: Editor) throws {
        try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
        let name = "Voice " + Date.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: .current))
        let new = try AVAudioRecorder(url: Self.folder.appending(path: name + ".m4a"),
                                      settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 192_000])
        new.delegate = self
        guard new.prepareToRecord(), new.record() else { throw EngineError("macOS did not open the microphone.") }
        if editor.preview.isPlaying { editor.preview.togglePlay() }
        (recorder, since, frame, self.editor) = (new, .now, editor.preview.frame, editor)
        // Silent, or the microphone hears the video too.
        editor.preview.player.isMuted = true
        if frame < editor.project.duration { editor.preview.togglePlay() }
    }

    /// Ends the recording and puts it on the timeline. Also called before a project closes, so a take is never lost.
    func stop(_ editor: Editor) {
        guard let recorder else { return }
        recorder.stop()
        (self.recorder, since) = (nil, nil)
        editor.preview.player.isMuted = false
        if editor.preview.isPlaying { editor.preview.togglePlay() }
        // From the file: the recorder itself forgets the time when macOS ended it.
        guard let file = try? AVAudioFile(forReading: recorder.url), case let seconds = Double(file.length) / file.fileFormat.sampleRate, seconds > 0 else {
            return editor.alert = "The recording could not be used. Its file is \(recorder.url.path)."
        }
        editor.addVoice(Media(url: recorder.url, kind: .audio, seconds: seconds, hasAudio: true), at: frame)
    }

    /// Also comes when the microphone is unplugged. After a normal stop the recorder is already let go.
    nonisolated func audioRecorderDidFinishRecording(_ ended: AVAudioRecorder, successfully flag: Bool) {
        let url = ended.url
        DispatchQueue.main.async { MainActor.assumeIsolated { if let editor = self.editor, self.recorder?.url == url { self.stop(editor) } } }
    }
}

extension Editor {
    /// On a track with other recordings, or a new one right under the pictures: never between the music.
    func addVoice(_ media: Media, at frame: Int) {
        var clip = Clip(mediaID: media.id, start: frame)
        edit { p in
            p.media.append(media)
            clip.duration = max(1, p.frames(media))
            let voices = Set(p.media.filter { $0.url.deletingLastPathComponent().path == media.url.deletingLastPathComponent().path }.map(\.id))
            let home = p.tracks.first { t in t.kind == .audio && !t.locked && t.clips.allSatisfy { $0.mediaID.map(voices.contains) == true && (clip.end <= $0.start || $0.end <= clip.start) } }
            p.place(clip, on: home?.id, newTrackAt: home == nil ? p.mainIndex + 1 : nil)
        }
        selection = [clip.id]
    }
}
