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
        guard let choice = meetingMicChoice() else {
            meetingStartError = "Mikrofon bulunamadı."
            return
        }
        meetingStartError = nil
        // Set first: the wake listener lets go of the mic and Jarvis stops talking.
        meetingActive = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            if whisperSuspendedForIdle { await resumeIdleWhisperIfNeeded() }
            do {
                let session = try MeetingSession(
                    transcriber: transcriber, speakerModel: targetSpeakerModel, language: language,
                    micDeviceID: choice.id, micName: choice.name, ownProfile: choice.profile
                )
                session.onEnded = { [weak self] in self?.meetingActive = false }
                session.onMicDead = { [weak self, weak session] in
                    guard let session else { return }
                    self?.moveMeetingMic(away: session.micDeviceID)
                }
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

    /// The meeting's mic: the one the call app is capturing from (so it is the mic the user
    /// speaks into for the call), else the priority list, else the Mac mic. `excluding` is a
    /// mic that just died.
    func meetingMicChoice(excluding dead: AudioDeviceID? = nil) -> (id: AudioDeviceID, name: String, profile: [[Float]])? {
        let devices = AudioEngine.availableInputDevices().filter { $0.id != dead }
        let callIDs = MeetingDetector.callInputDeviceIDs(ownPID: ProcessInfo.processInfo.processIdentifier)
        let listed = resolvedInputDeviceUID
        let device = devices.first { callIDs.contains($0.id) }
            ?? devices.first { $0.uid == listed }
            ?? devices.first(where: \.isBuiltIn)
        if let device, callIDs.contains(device.id) {
            owLog("[Meeting] Mic: \(device.name), the call app's mic")
        }
        guard let id = device?.id ?? (dead == nil ? AudioEngine.defaultInputDeviceID() : nil) else { return nil }
        let profile = Self.sessionTargetSpeakerProfile(
            mic: TargetSpeakerMic(device: device), mac: targetSpeakerProfile,
            buds: budsTargetSpeakerProfile, external: externalTargetSpeakerProfile
        )
        return (id, device?.name ?? "Sistem mikrofonu", profile?.embeddings ?? [])
    }

    /// The meeting's mic was removed or went dead: move it to the next mic, or say it's gone.
    func moveMeetingMic(away dead: AudioDeviceID) {
        guard let meeting, meeting.isActive, meeting.micDeviceID == dead else { return }
        guard let next = meetingMicChoice(excluding: dead) else {
            meeting.micLost()
            return
        }
        Task { await meeting.switchMic(to: next.id, name: next.name, ownProfile: next.profile) }
    }

    func stopMeeting() {
        guard let meeting, meeting.isActive else { return }
        Task { await meeting.stop() }
    }
}
