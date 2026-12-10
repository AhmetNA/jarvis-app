import AVFoundation

extension AppState {
    /// Starts a meeting and opens its window. Refused while a dictation is running.
    func startMeeting() {
        MeetingWindowController.shared.show()
        guard !meetingActive else { return }
        guard recordingState == .idle else {
            meetingStartError = "Önce süren kayıt bitsin."
            return
        }
        guard modelLoaded || whisperSuspendedForIdle, let transcriber = activeTranscriptionService else {
            meetingStartError = "Önce konuşma modeli yüklensin."
            return
        }
        if systemAudioEnabled { stopSystemAudioListening(tail: 0) }
        let deviceUID = resolvedInputDeviceUID
        guard let deviceID = deviceUID.flatMap(AudioEngine.audioDeviceID(forUID:)) ?? AudioEngine.defaultInputDeviceID() else {
            meetingStartError = "Mikrofon bulunamadı."
            return
        }
        let micKind = TargetSpeakerMic(device: AudioEngine.availableInputDevices().first { $0.uid == deviceUID })
        let profile = Self.sessionTargetSpeakerProfile(
            mic: micKind, mac: targetSpeakerProfile, buds: budsTargetSpeakerProfile, external: externalTargetSpeakerProfile
        )
        meetingStartError = nil
        // Set first: the wake listener lets go of the mic and Jarvis stops talking.
        meetingActive = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            if whisperSuspendedForIdle { await resumeIdleWhisperIfNeeded() }
            do {
                let session = try MeetingSession(
                    transcriber: transcriber, speakerModel: targetSpeakerModel, diarizer: targetSpeakerDiarization, language: language,
                    micDeviceID: deviceID, ownProfile: profile?.embeddings ?? []
                )
                session.onEnded = { [weak self] in self?.meetingActive = false }
                meeting = session
                try await session.start()
            } catch {
                owLog("[Meeting] Start failed: \(error)")
                meetingStartError = "Toplantı başlatılamadı: \(error.localizedDescription)"
                if let meeting, meeting.isActive { await meeting.stop() }
                meetingActive = false
            }
        }
    }

    func stopMeeting() {
        guard let meeting, meeting.isActive else { return }
        Task { await meeting.stop() }
    }
}
