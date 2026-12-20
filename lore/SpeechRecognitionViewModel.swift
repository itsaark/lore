//
//  SpeechRecognitionViewModel.swift
//  lore
//
//  Created by AI Assistant
//

import Foundation
import AVFoundation
import Combine
import SwiftUI
import SwiftData

enum TranscriptionJobRunnerError: Error, LocalizedError, Equatable {
    case jobNotFound
    case storyNotFound
    case audioAssetNotFound
    case audioFileMissing
    case audioFileUnreadable
    case jobNotReady
    case jobCancelled

    var errorDescription: String? {
        switch self {
        case .jobNotFound:
            return "Lore could not find the saved transcription job."
        case .storyNotFound:
            return "Lore could not find the saved recording for this transcription job."
        case .audioAssetNotFound, .audioFileMissing:
            return "Lore could not find the locally saved audio for this transcription job."
        case .audioFileUnreadable:
            return "Lore could not finish saving a readable recording. Please record the story again."
        case .jobNotReady:
            return "This transcription job is not ready to run yet."
        case .jobCancelled:
            return "This transcription job was cancelled."
        }
    }
}

/// On-device transcription failed and the remote fallback was not allowed
/// (offline, or no consent). Retryable; the audio is kept.
struct OnDeviceTranscriptionFailure: Error, LocalizedError {
    let underlying: Error

    var errorDescription: String? {
        "Lore couldn't transcribe this recording on your iPhone yet. It's saved and will be tried again."
    }
}

private enum RemoteWorkAvailability: Equatable {
    case permitted
    case waitingForConsent
    case waitingForNetwork
}

/// ViewModel for handling speech recognition functionality with word-by-word display
@MainActor
class SpeechRecognitionViewModel: ObservableObject {
    
    // MARK: - Published Properties
    @Published var isRecording = false {
        // Keep the screen awake for the whole recording so long conversations
        // don't dim and lock the phone; restore the system default on stop.
        didSet { UIApplication.shared.isIdleTimerDisabled = isRecording }
    }
    /// Diagnostic context for tests and logs. Background processing failures
    /// must never drive the focused recording surface directly.
    private(set) var errorMessage: String?
    @Published private(set) var captureFeedbackMessage: String?
    @Published var isAuthorized = false
    @Published var stories: [Story] = []
    @Published private(set) var dailyBiographyEntries: [DailyBiographyEntry] = []
    @Published private(set) var storyDayKeys: [UUID: String] = [:]
    /// The local day each note was told, whatever time it describes.
    @Published private(set) var recordedStoryDayKeys: [UUID: String] = [:]
    @Published var isProcessingAudio = false
    @Published private(set) var transcriptionRoute: SpeechTranscriptionRoute = .deferred(reason: .networkUnknown)
    @Published private(set) var isAwaitingRemoteTranscription = false
    /// True only from Stop until the audio is safely saved on this iPhone
    /// (well under a second). The capture overlay follows this, not the
    /// transcription, so the screen returns right away while the note is
    /// transcribed in the background.
    @Published private(set) var isSecuringRecording = false
    @Published private(set) var securedRecordingID: UUID?
    @Published private(set) var writingBiographyKey: String?
    @Published private(set) var generatingPaintingKeys: Set<String> = []
    let paintingReveals = PaintingRevealSession()
    
    // MARK: - Private Properties
    private let metadataService: any MetadataService
    private let transcriptionPolicy: SpeechTranscriptionPolicy
    private let remoteDailyEntryGenerator: any DailyEntryGenerationService
    private let memoryAnchorBackend: any LoreBackendProcessingClient
    private let remoteTranscriber: any RemoteSpeechTranscribing
    private let localTranscriber: (any LocalSpeechTranscribing)?
    private let onDeviceModelStore: OnDeviceSpeechModelStore?
    private var onDeviceModelStateObservation: AnyCancellable?
    private let networkConnectionProvider: any SpeechNetworkConnectionProviding
    private let localeIdentifier: String
    private var captureEngine: VoiceCaptureEngine?
    private var recordingStartTime: Date?
    private var currentRecordingAudioFileURL: URL?
    private var currentDailyQuestion: DailyQuestionPresentation?
    private var currentRememberedTime: RememberedTime?
    private var pendingSaveTask: Task<Void, Never>?
    /// The route chosen when the in-flight capture began transcribing.
    private var activeCaptureRoute: SpeechTranscriptionRoute?
    /// Set once an on-device attempt falls back to uploading audio.
    private var activeCaptureIsUploading = false
    private var recordingSaveBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var transcriptionRecoveryTask: Task<Void, Never>?
    private var dailyEntryRecoveryTask: Task<Void, Never>?
    private var dailyBiographyRecoveryTask: Task<Void, Never>?
    private var dailyBoundaryTask: Task<Void, Never>?
    private var isRecoveringTranscriptionJobs = false
    private var isRecoveringDailyEntryJobs = false
    private var isRecoveringDailyBiographyJobs = false
    private var nextDailyBiographyRecoveryDate: Date?
    private var isRefreshingDayIllustrations = false
    private var modelContext: ModelContext?
    private var userProfile: UserProfile?
    private var hasLoadedStories = false
    private var microphonePermissionGranted = false
    private static let audioRetentionInterval: TimeInterval = 7 * 24 * 60 * 60
    private static let placeholderAudioScheme = "lore-audio-placeholder"
    
    // MARK: - Initialization
    init(
        metadataService: any MetadataService = LocalMetadataService(),
        transcriptionPolicy: SpeechTranscriptionPolicy = .production,
        remoteDailyEntryGenerator: any DailyEntryGenerationService = RemoteDailyEntryGenerationService(
            backend: UnconfiguredLoreBackendProcessingClient()
        ),
        memoryAnchorBackend: any LoreBackendProcessingClient = UnconfiguredLoreBackendProcessingClient(),
        remoteTranscriber: any RemoteSpeechTranscribing = UnavailableRemoteSpeechTranscriber(),
        localTranscriber: (any LocalSpeechTranscribing)? = nil,
        onDeviceModelStore: OnDeviceSpeechModelStore? = nil,
        networkConnectionProvider: (any SpeechNetworkConnectionProviding)? = nil,
        localeIdentifier: String = Locale.current.identifier,
        requestsMicrophonePermissionOnInit: Bool = true
    ) {
        self.metadataService = metadataService
        self.transcriptionPolicy = transcriptionPolicy
        self.remoteDailyEntryGenerator = remoteDailyEntryGenerator
        self.memoryAnchorBackend = memoryAnchorBackend
        self.remoteTranscriber = remoteTranscriber
        self.localTranscriber = localTranscriber
        self.onDeviceModelStore = onDeviceModelStore
        self.networkConnectionProvider = networkConnectionProvider ?? SystemSpeechNetworkMonitor()
        self.localeIdentifier = localeIdentifier

        self.networkConnectionProvider.observeChanges { [weak self] _ in
            guard let self, self.userProfile != nil else { return }
            self.refreshRemoteProcessingPolicy()
        }

        // A model that finishes downloading drains recordings that were
        // waiting for the network; a deleted model releases its memory.
        onDeviceModelStateObservation = onDeviceModelStore?.$state
            .removeDuplicates()
            .dropFirst()
            // `@Published` emits before the property changes; read it after.
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                guard let self else { return }
                if !state.isReady, let localTranscriber = self.localTranscriber {
                    Task { await localTranscriber.unload() }
                }
                guard self.userProfile != nil else { return }
                self.refreshRemoteProcessingPolicy()
            }

        if requestsMicrophonePermissionOnInit {
            Task {
                await requestPermissions()
            }
        }
    }
    
    // MARK: - Public Methods
    
    #if DEBUG && targetEnvironment(simulator)
    private var isDemo = false

    /// Read a snapshot without attaching the recorder or scheduling any work.
    func loadDemoStories(in context: ModelContext, profile: UserProfile, recording: Bool) {
        isDemo = true
        userProfile = profile
        modelContext = context
        loadStories()
        modelContext = nil
        isAuthorized = true
        isRecording = recording
    }
    #endif

    /// Toggles recording state
    func toggleRecording(
        answering question: DailyQuestionPresentation? = nil,
        remembering time: @autoclosure () -> RememberedTime? = nil
    ) {
        #if DEBUG && targetEnvironment(simulator)
        if isDemo {
            isRecording.toggle()
            return
        }
        #endif
        if isRecording {
            stopRecording()
        } else {
            startRecording(answering: question, remembering: time())
        }
    }
    
    /// Clears transcribed text and any error messages
    func clearText() {
        isProcessingAudio = false
        isAwaitingRemoteTranscription = false
        isSecuringRecording = false
        errorMessage = nil
        captureFeedbackMessage = nil
    }

    /// Connects the view model to SwiftData once the view receives its environment context.
    func configure(
        modelContext: ModelContext,
        userProfile: UserProfile
    ) {
        self.modelContext = modelContext
        self.userProfile = userProfile
        refreshRemoteProcessingPolicy(resumeJobs: false)

        guard !hasLoadedStories else {
            return
        }

        cleanupExpiredAudioAssets()
        loadStories()
        hasLoadedStories = true
        scheduleNextDailyBoundary()

        Task { [weak self] in
            await self?.resumePendingTranscriptionJobs()
            await self?.resumePendingDailyEntryJobs()
            await self?.resumePendingDailyBiographyJobs()
        }
    }

    /// Rechecks durable work whenever the app becomes active. Completed-day
    /// consolidation remains asynchronous and never blocks the launch surface.
    func resumeBackgroundProcessing() {
        scheduleNextDailyBoundary()
        Task { [weak self] in
            await self?.resumePendingTranscriptionJobs()
            await self?.resumePendingDailyEntryJobs()
            await self?.resumePendingDailyBiographyJobs()
        }
    }

    /// Re-evaluates every remote boundary after the user changes privacy or
    /// cellular settings. Revocation cancels an in-flight upload and leaves its
    /// durable audio/job available for an explicit future retry.
    func refreshRemoteProcessingPolicy() {
        refreshRemoteProcessingPolicy(resumeJobs: true)
    }

    func retryTranscription(for story: Story) {
        guard let modelContext else { return }

        do {
            let jobs = try modelContext.fetch(FetchDescriptor<ProcessingJob>())
            let matchingJobs = jobs
                .filter { $0.kind == .transcription && $0.storyId == story.id }
                .sorted(by: { $0.createdAt > $1.createdAt })
            guard let job = matchingJobs.first,
                  job.state == .failed || job.state == .cancelled else {
                return
            }
            let hasRetainedAudio = try modelContext.fetch(FetchDescriptor<AudioAsset>())
                .contains { $0.id == story.id && !$0.isDeleted }
            guard hasRetainedAudio else { return }

            let date = Date()
            job.restartAfterUserRequest(at: date)
            story.processingStatus = "transcriptionPending"
            story.updatedAt = date
            try modelContext.save()
            loadStories()
            Task { [weak self] in
                await self?.resumePendingTranscriptionJobs()
            }
        } catch {
            setError("Lore could not retry this saved recording: \(error.localizedDescription)")
        }
    }

    private func refreshRemoteProcessingPolicy(resumeJobs: Bool) {
        transcriptionRoute = resolvedCaptureRoute()
        refreshAuthorizationState()

        // Revoking consent stops an upload in flight. On-device work that
        // has not fallen back to remote keeps running; nothing leaves the
        // iPhone, and the fallback re-checks consent before it uploads.
        let captureMayUpload = activeCaptureRoute != .onDevice || activeCaptureIsUploading
        if isAwaitingRemoteTranscription,
           captureMayUpload,
           remoteWorkAvailability(requiresAudioUpload: true) == .waitingForConsent {
            pendingSaveTask?.cancel()
        }

        guard resumeJobs else { return }
        Task { [weak self] in
            await self?.resumePendingTranscriptionJobs()
            await self?.resumePendingDailyEntryJobs()
            await self?.resumePendingDailyBiographyJobs()
        }
    }

    /// Relaunch recovery entry point for queued work and interrupted leases.
    /// It is safe to call repeatedly; completed transcript commits are idempotent.
    func resumePendingTranscriptionJobs(now: Date = Date()) async {
        guard let modelContext else { return }

        transcriptionRecoveryTask?.cancel()
        transcriptionRecoveryTask = nil
        guard !isRecoveringTranscriptionJobs else { return }
        isRecoveringTranscriptionJobs = true
        defer { isRecoveringTranscriptionJobs = false }

        do {
            let allJobs = try modelContext.fetch(FetchDescriptor<ProcessingJob>())
            let jobs = allJobs
                .filter { $0.kind == .transcription }
                .sorted { $0.createdAt < $1.createdAt }
            let storiesWithPendingAudioDeletion = Set(
                try modelContext.fetch(FetchDescriptor<AudioAsset>())
                    .filter { !$0.isDeleted }
                    .map(\.id)
            )

            // On device, waiting jobs run now: no network or consent needed.
            let transcribesOnDevice = resolvedCaptureRoute() == .onDevice
            var transcribedNote = false
            for job in jobs where job.modelContext != nil && !job.isDeleted {
                if job.state != .succeeded {
                    let availability: RemoteWorkAvailability = transcribesOnDevice
                        ? .permitted
                        : remoteWorkAvailability(requiresAudioUpload: true)
                    switch availability {
                    case .permitted:
                        if job.state == .waitingForConsent || job.state == .waitingForNetwork {
                            job.state = .queued
                            job.nextAttemptAt = now
                            try modelContext.save()
                        }
                    case .waitingForConsent:
                        if job.state != .cancelled && job.state != .failed {
                            job.state = .waitingForConsent
                            job.nextAttemptAt = nil
                            job.leaseExpiresAt = nil
                            try modelContext.save()
                        }
                        continue
                    case .waitingForNetwork:
                        if job.state != .cancelled && job.state != .failed {
                            job.state = .waitingForNetwork
                            job.nextAttemptAt = nil
                            job.leaseExpiresAt = nil
                            try modelContext.save()
                        }
                        continue
                    }
                }

                let shouldFinishDeletion = job.state == .succeeded
                    && job.storyId.map(storiesWithPendingAudioDeletion.contains) == true
                let shouldAttempt = job.state == .queued && job.isReadyForAttempt(at: now)
                let shouldRecoverLease = job.state == .running
                    && job.leaseExpiresAt.map { $0 <= now } == true
                guard shouldFinishDeletion
                        || shouldAttempt
                        || shouldRecoverLease else {
                    continue
                }

                let jobID = job.id
                do {
                    _ = try await Self.runTranscriptionJob(
                        jobID: jobID,
                        remoteTranscriber: remoteTranscriber,
                        localTranscriber: transcribesOnDevice ? localTranscriber : nil,
                        remoteFallbackPermitted: { [weak self] in
                            self?.remoteWorkAvailability(requiresAudioUpload: true) == .permitted
                        },
                        localeIdentifier: localeIdentifier,
                        modelContext: modelContext,
                        now: now
                    )
                    transcribedNote = transcribedNote || !shouldFinishDeletion
                } catch TranscriptionJobRunnerError.jobNotReady {
                    continue
                } catch {
                    // The runner has already persisted retry/failure state and retained audio.
                    print("Deferred transcription job \(jobID) did not complete: \(error)")
                }
            }
            loadStories()
            scheduleNextTranscriptionRecovery()
            if transcribedNote {
                Task { await resumePendingDailyBiographyJobs() }
            }
        } catch {
            print("Failed to recover transcription jobs: \(error)")
            scheduleNextTranscriptionRecovery()
        }
    }

    /// Arms the next durable retry while Lore stays open. Relaunch recovery remains the
    /// fallback if iOS suspends the process before this task wakes.
    private func scheduleNextTranscriptionRecovery(now: Date = Date()) {
        guard let modelContext else { return }

        do {
            let jobs = try modelContext.fetch(FetchDescriptor<ProcessingJob>())
                .filter { $0.kind == .transcription }
            let queuedRetryDates = jobs
                .filter {
                    $0.state == .queued
                        && $0.attemptCount < $0.maximumAttempts
                }
                .compactMap(\.nextAttemptAt)
            let interruptedLeaseDates = jobs
                .filter { $0.state == .running }
                .compactMap(\.leaseExpiresAt)
            guard let nextRetryAt = (queuedRetryDates + interruptedLeaseDates).min() else {
                return
            }

            let delay = max(0, nextRetryAt.timeIntervalSince(now))
            transcriptionRecoveryTask?.cancel()
            transcriptionRecoveryTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(delay))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                guard let self else { return }
                // Clear the handle before entering recovery. Otherwise recovery's
                // normal "cancel the old timer" step cancels this currently running
                // task and can propagate cancellation into the provider request.
                self.transcriptionRecoveryTask = nil
                await self.resumePendingTranscriptionJobs()
            }
        } catch {
            print("Failed to schedule the next transcription retry: \(error)")
        }
    }

    /// Recovers queued or interrupted Fireworks journal-writing jobs without
    /// allowing a stale job to bypass current consent or network policy.
    func resumePendingDailyEntryJobs(now: Date = Date()) async {
        guard let modelContext, let userProfile else { return }

        dailyEntryRecoveryTask?.cancel()
        dailyEntryRecoveryTask = nil
        guard !isRecoveringDailyEntryJobs else { return }
        isRecoveringDailyEntryJobs = true
        defer { isRecoveringDailyEntryJobs = false }

        do {
            let jobs = try modelContext.fetch(FetchDescriptor<ProcessingJob>())
                .filter { $0.kind == .dailyEntry }
                .sorted { $0.createdAt < $1.createdAt }

            // Builds before the strict-null encoding fix sent daily-entry
            // source segments without nullable keys. Recover those known 400s
            // from the durable transcript, while preserving the attempt cap.
            let repairedStoryIDs = Set(jobs.compactMap { job -> UUID? in
                job.requeueFailedRequest(matchingErrorCode: "invalid_request", at: now)
                    ? job.storyId
                    : nil
            })
            if !repairedStoryIDs.isEmpty {
                let stories = try modelContext.fetch(FetchDescriptor<Story>())
                for story in stories where repairedStoryIDs.contains(story.id) {
                    story.processingStatus = "awaitingModel"
                    story.updatedAt = now
                }
                try modelContext.save()
            }

            for job in jobs where job.modelContext != nil && !job.isDeleted {
                guard job.state != .succeeded, job.state != .cancelled, job.state != .failed else { continue }
                switch remoteWorkAvailability(requiresAudioUpload: false) {
                case .permitted:
                    if job.state == .waitingForConsent || job.state == .waitingForNetwork {
                        job.state = .queued
                        job.nextAttemptAt = now
                        try modelContext.save()
                    }
                case .waitingForConsent:
                    job.state = .waitingForConsent
                    job.nextAttemptAt = nil
                    job.leaseExpiresAt = nil
                    try modelContext.save()
                    continue
                case .waitingForNetwork:
                    job.state = .waitingForNetwork
                    job.nextAttemptAt = nil
                    job.leaseExpiresAt = nil
                    try modelContext.save()
                    continue
                }

                let shouldAttempt = job.state == .queued && job.isReadyForAttempt(at: now)
                let shouldRecoverLease = job.state == .running
                    && job.leaseExpiresAt.map { $0 <= now } == true
                guard shouldAttempt || shouldRecoverLease else { continue }

                let jobID = job.id
                do {
                    _ = try await DailyEntryJobRunner.run(
                        jobID: jobID,
                        userProfile: userProfile,
                        generator: remoteDailyEntryGenerator,
                        in: modelContext,
                        now: now
                    )
                } catch DailyEntryJobRunnerError.jobNotReady {
                    continue
                } catch {
                    // The runner already persisted a retryable or terminal state.
                    print("Deferred daily-entry job \(jobID) did not complete: \(error)")
                }
            }
            loadStories()
            scheduleNextDailyEntryRecovery()
        } catch {
            print("Failed to recover daily-entry jobs: \(error)")
            scheduleNextDailyEntryRecovery()
        }
    }

    private func scheduleNextDailyEntryRecovery(now: Date = Date()) {
        guard let modelContext else { return }
        do {
            let jobs = try modelContext.fetch(FetchDescriptor<ProcessingJob>())
                .filter { $0.kind == .dailyEntry }
            let wakeDates = jobs.compactMap { job -> Date? in
                switch job.state {
                case .queued:
                    return job.attemptCount < job.maximumAttempts ? job.nextAttemptAt : nil
                case .running:
                    return job.leaseExpiresAt
                default:
                    return nil
                }
            }
            guard let wakeDate = wakeDates.min() else { return }
            let delay = max(0, wakeDate.timeIntervalSince(now))
            dailyEntryRecoveryTask?.cancel()
            dailyEntryRecoveryTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(delay))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                guard let self else { return }
                // Do not let resumePendingDailyEntryJobs cancel the timer task that
                // just woke up; cancellation would otherwise poison the retry attempt.
                self.dailyEntryRecoveryTask = nil
                await self.resumePendingDailyEntryJobs()
            }
        } catch {
            print("Failed to schedule the next daily-entry retry: \(error)")
        }
    }

    /// Creates and resumes one replaceable biography entry for each day with
    /// transcribed notes, including the day in progress.
    func resumePendingDailyBiographyJobs(now: Date = Date()) async {
        nextDailyBiographyRecoveryDate = now
        guard !isRecoveringDailyBiographyJobs else { return }
        isRecoveringDailyBiographyJobs = true
        defer { isRecoveringDailyBiographyJobs = false }

        dailyBiographyRecoveryTask?.cancel()
        dailyBiographyRecoveryTask = nil
        var currentJobIds: Set<UUID> = []
        while let date = nextDailyBiographyRecoveryDate {
            nextDailyBiographyRecoveryDate = nil
            currentJobIds = await recoverDailyBiographyJobs(now: date)
        }
        scheduleNextDailyBiographyRecovery(jobIDs: currentJobIds)
    }

    private func recoverDailyBiographyJobs(now: Date) async -> Set<UUID> {
        guard let modelContext, let userProfile else { return [] }

        let availability = remoteWorkAvailability(requiresAudioUpload: false)
        let initialState: ProcessingJobState
        switch availability {
        case .permitted:
            initialState = .queued
        case .waitingForConsent:
            initialState = .waitingForConsent
        case .waitingForNetwork:
            initialState = .waitingForNetwork
        }

        var currentJobIds: Set<UUID> = []
        do {
            try await MemoryAnchorInference.finishPending(
                in: modelContext, profile: userProfile, backend: memoryAnchorBackend,
                isPermitted: { remoteWorkAvailability(requiresAudioUpload: false) == .permitted }
            )
            let preparedDays = try DailyBiographyJobRunner.prepareCompletedDays(
                initialState: initialState,
                in: modelContext,
                now: now
            )
            currentJobIds = Set(preparedDays.map(\.jobId))
            let jobs = try modelContext.fetch(FetchDescriptor<ProcessingJob>())
                .filter { $0.kind == .dailyBiography }
                .sorted { $0.createdAt < $1.createdAt }

            // A provider regression could previously mark a valid consolidation
            // response as terminal after one attempt. Requeue that known failure
            // while retaining the job's existing three-attempt ceiling.
            let repairedInvalidResponses = jobs.reduce(into: 0) { count, job in
                if job.requeueFailedRequest(
                    matchingErrorCode: "invalid_provider_response",
                    at: now
                ) {
                    count += 1
                }
            }
            if repairedInvalidResponses > 0 {
                try modelContext.save()
            }

            // Give day stories blocked by a passing writer, network, or
            // authentication failure another attempt after the cooldown.
            let transientCodes = DailyBiographyJobRunner.retryableAuthenticationCodes.union([
                "provider_unavailable", "network_unavailable", "invalid_provider_response",
                "invalid_remote_response", "remote_rate_limited", "provider_rate_limited",
                "processing_in_progress", "daily_biography_invalid_response"
            ])
            let cooldown: TimeInterval = 60 * 60
            let retried = jobs.filter { job in
                guard job.state == .failed,
                      currentJobIds.contains(job.id),
                      let code = job.lastErrorCode, transientCodes.contains(code),
                      job.updatedAt <= now.addingTimeInterval(-cooldown) else { return false }
                return job.grantOneMoreAttempt(afterFixing: code, at: now)
            }
            if !retried.isEmpty { try modelContext.save() }
            for day in preparedDays {
                guard let job = jobs.first(where: { $0.id == day.jobId }) else { continue }
                print("[DayStory] \(job.id): \(job.state) attempts=\(job.attemptCount) error=\(job.lastErrorCode ?? "none")\(retried.contains { $0 === job } ? " (retrying now)" : "")")
            }

            for job in jobs where job.modelContext != nil && !job.isDeleted {
                if nextDailyBiographyRecoveryDate != nil { break }
                guard currentJobIds.contains(job.id), job.state != .succeeded,
                      job.state != .cancelled, job.state != .failed else { continue }
                switch remoteWorkAvailability(requiresAudioUpload: false) {
                case .permitted:
                    if job.state == .waitingForConsent || job.state == .waitingForNetwork {
                        job.state = .queued
                        job.nextAttemptAt = now
                        try modelContext.save()
                    }
                case .waitingForConsent:
                    job.state = .waitingForConsent
                    job.nextAttemptAt = nil
                    job.leaseExpiresAt = nil
                    try modelContext.save()
                    continue
                case .waitingForNetwork:
                    job.state = .waitingForNetwork
                    job.nextAttemptAt = nil
                    job.leaseExpiresAt = nil
                    try modelContext.save()
                    continue
                }

                let shouldAttempt = job.state == .queued && job.isReadyForAttempt(at: now)
                let shouldRecoverLease = job.state == .running
                    && job.leaseExpiresAt.map { $0 <= now } == true
                guard shouldAttempt || shouldRecoverLease else { continue }

                let jobID = job.id
                do {
                    _ = try await DailyBiographyJobRunner.run(
                        jobID: jobID,
                        userProfile: userProfile,
                        generator: remoteDailyEntryGenerator,
                        in: modelContext,
                        now: now,
                        writingKeyChanged: { writingBiographyKey = $0 }
                    )
                } catch DailyBiographyJobRunnerError.jobNotReady {
                    continue
                } catch {
                    print("Deferred daily-biography job \(jobID) did not complete: \(error)")
                }
            }
            loadStories()
            if nextDailyBiographyRecoveryDate == nil {
                await refreshDayIllustrations(now: now)
            }
        } catch {
            let failure = error as NSError
            print("Failed to recover daily-biography jobs (\(failure.domain) \(failure.code)).")
        }
        return currentJobIds
    }

    private func scheduleNextDailyBiographyRecovery(jobIDs: Set<UUID>, now: Date = Date()) {
        guard let modelContext else { return }
        do {
            let jobs = try modelContext.fetch(FetchDescriptor<ProcessingJob>())
                .filter { jobIDs.contains($0.id) }
            let wakeDates = jobs.compactMap { job -> Date? in
                switch job.state {
                case .queued:
                    return job.attemptCount < job.maximumAttempts ? job.nextAttemptAt : nil
                case .running:
                    return job.leaseExpiresAt
                default:
                    return nil
                }
            }
            guard let wakeDate = wakeDates.min() else { return }
            let delay = max(0, wakeDate.timeIntervalSince(now))
            dailyBiographyRecoveryTask?.cancel()
            dailyBiographyRecoveryTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(delay))
                } catch {
                    return
                }
                guard !Task.isCancelled, let self else { return }
                self.dailyBiographyRecoveryTask = nil
                await self.resumePendingDailyBiographyJobs()
            }
        } catch {
            print("Failed to schedule the next daily-biography retry: \(error)")
        }
    }

    /// If Lore remains active across midnight, roll up the day without waiting
    /// for another foreground transition. Suspension is still recovered by the
    /// normal launch/activation path.
    private func scheduleNextDailyBoundary(now: Date = Date()) {
        dailyBoundaryTask?.cancel()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let start = calendar.startOfDay(for: now)
        guard let nextDay = calendar.date(byAdding: .day, value: 1, to: start) else { return }
        let delay = max(1, nextDay.timeIntervalSince(now))
        dailyBoundaryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.dailyBoundaryTask = nil
            await self.resumePendingDailyBiographyJobs()
            self.scheduleNextDailyBoundary()
        }
    }

    static func cancelTranscriptionJob(
        jobID: UUID,
        in modelContext: ModelContext,
        at date: Date = Date()
    ) throws {
        let jobs = try modelContext.fetch(FetchDescriptor<ProcessingJob>())
        guard let job = jobs.first(where: { $0.id == jobID && $0.kind == .transcription }) else {
            throw TranscriptionJobRunnerError.jobNotFound
        }
        guard job.state != .succeeded else { return }
        job.cancel(at: date)
        if let storyID = job.storyId {
            let stories = try modelContext.fetch(FetchDescriptor<Story>())
            if let story = stories.first(where: { $0.id == storyID }) {
                story.processingStatus = "transcriptionCancelled"
                story.updatedAt = date
            }
        }
        try modelContext.save()
    }
    
    /// Updates the text of an existing story.
    @discardableResult
    func updateStory(_ story: Story, withText newText: String) -> Bool {
        guard let savedStory = stories.first(where: { $0.id == story.id }) else {
            print("Story not found for update")
            return false
        }

        guard savedStory.text != newText else { return true }
        guard let modelContext else {
            setError("Lore could not save this correction because the local archive is unavailable.")
            return false
        }

        do {
            if newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                // A blank transcript is excluded from generation, so there may
                // be no replacement entry to overwrite the old one.
                try DailyBiographyJobRunner.deleteSupportData(containing: savedStory.id, in: modelContext)
            }
            // Month chapters are no longer refreshed, so one written earlier
            // must not keep the text that was just corrected.
            if let dayKey = dayKey(for: savedStory) {
                try Self.deleteChapter(forDayKey: dayKey, in: modelContext)
            }
            try Self.applyUserCorrection(newText, to: savedStory, in: modelContext)
        } catch {
            modelContext.rollback()
            setError("Lore could not save this transcript correction: \(error.localizedDescription)")
            return false
        }

        loadStories()
        Task { await resumePendingDailyBiographyJobs() }
        print("Story updated successfully")
        return true
    }

    /// Deletes stories and persists the updated list.
    func deleteStories(atOffsets offsets: IndexSet) {
        let newestFirstStories = Array(stories.reversed())
        for index in offsets where newestFirstStories.indices.contains(index) {
            deleteStory(newestFirstStories[index])
        }
    }

    @discardableResult
    func deleteStory(_ story: Story) -> Bool {
        guard let modelContext, let savedStory = stories.first(where: { $0.id == story.id }) else {
            return false
        }

        let dayKey = dayKey(for: savedStory)
        let isLastNote = isOnlyNoteOfItsDay(savedStory)
        do {
            try DailyBiographyJobRunner.deleteSupportData(
                containing: savedStory.id,
                emptyDayKey: isLastNote ? dayKey : nil,
                in: modelContext
            )
            try NoteSplit.forgetOriginal(of: savedStory, in: modelContext)
            try Self.deleteStoryMetadata(for: savedStory, in: modelContext)
            try Self.deleteTranscriptSupportData(for: savedStory, in: modelContext)
            if let capture = try DailyQuestionCapture.fetch(for: savedStory.id, in: modelContext) {
                modelContext.delete(capture)
            }

            // Drop the old chapter even if remote rewriting is currently gated.
            if let dayKey { try Self.deleteChapter(forDayKey: dayKey, in: modelContext) }
            try Self.deleteAudioAssets(for: savedStory, in: modelContext)
            modelContext.delete(savedStory)
            try modelContext.save()
        } catch {
            modelContext.rollback()
            setError("Failed to delete voice note: \(error.localizedDescription)")
            return false
        }

        loadStories()
        Task { await resumePendingDailyBiographyJobs() }
        return true
    }

    /// The recording a part was split from, while that note still exists.
    func recording(splitInto story: Story) -> Story? {
        story.splitFromStoryId.flatMap { id in stories.first { $0.id == id } }
    }

    /// Undoes an automatic split.
    @discardableResult
    func rejoinNote(splitInto story: Story) -> Bool {
        guard let modelContext, let recording = recording(splitInto: story) else { return false }
        do {
            try NoteSplit.rejoin(recording, in: modelContext)
            try modelContext.save()
        } catch {
            modelContext.rollback()
            setError("Lore could not put this note back together.")
            return false
        }
        loadStories()
        Task { await resumePendingDailyBiographyJobs() }
        return true
    }

    /// What deleting a note takes with it, for the confirmation to spell out.
    func deletionEffect(of story: Story) -> VoiceNoteDeletionEffect {
        if let modelContext, let parts = try? NoteSplit.parts(of: story, in: modelContext), !parts.isEmpty {
            return .leavesSplitMemories
        }
        guard let dayKey = dayKey(for: story) else { return .removesMemory }
        guard isOnlyNoteOfItsDay(story),
              let date = JournalCalendar().date(forDayKey: dayKey) else { return .rewritesDay }
        let photos = (try? modelContext?.fetchCount(FetchDescriptor<DayPhoto>(
            predicate: #Predicate { $0.dayKey == dayKey }
        ))) ?? 0
        if photos > 0 { return .leavesPhotos }
        // A day also stays for memories that were told on it.
        let hasRecollections = stories.contains { $0.id != story.id && recordedStoryDayKeys[$0.id] == dayKey }
        return hasRecollections ? .leavesRecollections : .removesDay(date)
    }

    private func isOnlyNoteOfItsDay(_ story: Story) -> Bool {
        guard let dayKey = dayKey(for: story) else { return false }
        return !stories.contains { $0.id != story.id && self.dayKey(for: $0) == dayKey }
    }

    private func dayKey(for story: Story) -> String? {
        story.effectiveDayKey(recordedDayKey: storyDayKeys[story.id] ?? JournalCalendar().dayKey(for: story.date))
    }

    func memoryTimeOptions(for story: Story) -> (periods: [LifeDial.Period], years: ClosedRange<Int>) {
        let recordedDay = recordedStoryDayKeys[story.id]
            ?? JournalCalendar.recordedDayKey(for: story.date, timezone: nil)
        let capturedYear = MemoryAnchorResolver.year(of: recordedDay) ?? 1
        let birthYear = userProfile?.birthYear ?? 0
        let firstYear = (1...capturedYear).contains(birthYear) ? birthYear : 1
        return (LifeDial.draftPeriods(birthYear: birthYear, through: capturedYear), firstYear...capturedYear)
    }

    @discardableResult
    func correctRememberedTime(of story: Story, to choice: MemoryTimeChoice) -> Bool {
        guard let modelContext, let savedStory = stories.first(where: { $0.id == story.id }) else { return false }
        do {
            try Self.applyRememberedTimeCorrection(choice, to: savedStory, in: modelContext)
        } catch {
            modelContext.rollback()
            setError("Lore could not save when this note happened.")
            return false
        }
        loadStories()
        Task { await resumePendingDailyBiographyJobs() }
        return true
    }

    static func applyRememberedTimeCorrection(
        _ choice: MemoryTimeChoice,
        to story: Story,
        in modelContext: ModelContext,
        at date: Date = Date()
    ) throws {
        let recordedDay = try recordedDay(for: story, in: modelContext)
        let time = choice.rememberedTime(recordedDay: recordedDay)
        guard choice == .today || time != nil else { return }
        if story.rememberedTime != time || story.rememberedTimeRequiresPrivacy != choice.isPrivate {
            try DailyBiographyJobRunner.deleteSupportData(containing: story.id, in: modelContext)
            if let oldDay = story.effectiveDayKey(recordedDayKey: recordedDay) {
                try deleteChapter(forDayKey: oldDay, in: modelContext)
            }
        }
        story.rememberedTime = time
        story.rememberedTimeSource = .user
        story.rememberedTimeIsPrivate = time == nil ? nil : choice.isPrivate
        story.rememberedTimeUpdatedAt = date
        story.memoryAnchorState = .done
        story.updatedAt = date
        try modelContext.save()
    }

    private static func recordedDay(for story: Story, in modelContext: ModelContext) throws -> String {
        guard let metadataID = story.metadataId else {
            return JournalCalendar.recordedDayKey(for: story.date, timezone: nil)
        }
        let metadata = try modelContext.fetch(FetchDescriptor<StoryMetadata>()).first { $0.id == metadataID }
        return JournalCalendar.recordedDayKey(for: story.date, timezone: metadata?.timezone)
    }

    private static func deleteChapter(forDayKey dayKey: String, in modelContext: ModelContext) throws {
        let monthKey = String(dayKey.prefix(7))
        let chapters = try modelContext.fetch(FetchDescriptor<StoryChapter>(
            predicate: #Predicate { $0.chapterKey == monthKey }
        ))
        chapters.forEach(modelContext.delete)
    }

    func refreshDayIllustrations(now: Date = Date()) async {
        guard !isRefreshingDayIllustrations else {
            print("[DayIllustration] skipped: a refresh is already running")
            return
        }
        isRefreshingDayIllustrations = true
        defer { isRefreshingDayIllustrations = false }
        await generateDayIllustrations(now: now)
    }

    func repaintPainting(for key: String) async {
        guard !generatingPaintingKeys.contains(key) else { return }
        await generateDayIllustrations(repainting: key, now: Date())
    }

    private func generateDayIllustrations(repainting key: String? = nil, now: Date) async {
        guard let modelContext, let userProfile else { return }
        let availability = remoteWorkAvailability(requiresAudioUpload: false)
        guard availability == .permitted else {
            print("[DayIllustration] skipped: remote work \(availability)")
            return
        }
        do {
            try await DayIllustrationRunner.refresh(
                userProfile: userProfile,
                generator: remoteDailyEntryGenerator,
                in: modelContext,
                repainting: key,
                now: now,
                canStartGeneration: { !generatingPaintingKeys.contains($0) },
                generationChanged: { key, isGenerating in
                    if isGenerating {
                        generatingPaintingKeys.insert(key)
                    } else {
                        generatingPaintingKeys.remove(key)
                    }
                },
                didSavePainting: { key, revision in
                    paintingReveals.register(revision, for: key)
                }
            )
        } catch is CancellationError {
            return
        } catch {
            print("Failed to refresh day illustrations: \(error)")
        }
    }
    
    /// Loads stories from SwiftData.
    private func loadStories() {
        guard let modelContext else { return }
        
        do {
            let descriptor = FetchDescriptor<Story>(
                sortBy: [SortDescriptor(\.date, order: .forward)]
            )
            stories = try modelContext.fetch(descriptor)
            let metadata = try modelContext.fetch(FetchDescriptor<StoryMetadata>())
            let metadataById = Dictionary(
                metadata.map { ($0.id, $0) },
                uniquingKeysWith: { current, _ in current }
            )
            let recordedDays = stories.map { story in
                let timezone = story.metadataId
                    .flatMap { metadataById[$0] }
                    .flatMap { TimeZone(identifier: $0.timezone) }
                    ?? .current
                let formatter = DateFormatter()
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = timezone
                formatter.dateFormat = "yyyy-MM-dd"
                return (story, formatter.string(from: story.date))
            }
            recordedStoryDayKeys = Dictionary(recordedDays.map { story, day in (story.id, day) }, uniquingKeysWith: { current, _ in current })
            storyDayKeys = Dictionary(recordedDays.compactMap { story, recordedDay in
                story.effectiveDayKey(recordedDayKey: recordedDay).map { (story.id, $0) }
            }, uniquingKeysWith: { current, _ in current })
            dailyBiographyEntries = try modelContext.fetch(FetchDescriptor<DailyBiographyEntry>(
                sortBy: [SortDescriptor(\.calendarDate, order: .forward)]
            ))
        } catch {
            print("Failed to load stories: \(error)")
            stories = []
            dailyBiographyEntries = []
            recordedStoryDayKeys = [:]
            storyDayKeys = [:]
        }
    }

    /// Marks expired audio metadata deleted and removes the backing file when one exists.
    func cleanupExpiredAudioAssets(now: Date = Date()) {
        guard let modelContext else { return }

        do {
            _ = try Self.cleanupExpiredAudioAssets(in: modelContext, now: now)
        } catch {
            print("Failed to clean up expired audio assets: \(error)")
        }
    }

    @discardableResult
    static func cleanupExpiredAudioAssets(
        in modelContext: ModelContext,
        now: Date = Date(),
        fileManager: FileManager = .default
    ) throws -> Int {
        let allAssets = try modelContext.fetch(FetchDescriptor<AudioAsset>())
        let artifacts = try modelContext.fetch(FetchDescriptor<TranscriptArtifact>())
        let versions = try modelContext.fetch(FetchDescriptor<TranscriptVersion>())
        let committedAudioAssetIds = Set(artifacts.compactMap { artifact -> UUID? in
            guard versions.contains(where: { $0.transcriptArtifactId == artifact.id }) else {
                return nil
            }
            return artifact.audioAssetId
        })
        let expiredAssets = allAssets.filter { asset in
            !asset.isDeleted
                && asset.expiresAt <= now
                && committedAudioAssetIds.contains(asset.id)
        }

        for asset in expiredAssets {
            try removeAudioFileIfPresent(at: asset.fileURL, fileManager: fileManager)
            asset.isDeleted = true
        }

        if !expiredAssets.isEmpty {
            try modelContext.save()
        }

        return expiredAssets.count
    }

    /// Deletes audio only after a non-empty transcript has already been committed to SwiftData.
    @discardableResult
    static func deleteAudioAfterSuccessfulTranscription(
        for story: Story,
        in modelContext: ModelContext,
        fileManager: FileManager = .default
    ) throws -> Int {
        guard !story.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return 0
        }

        let artifacts = try modelContext.fetch(FetchDescriptor<TranscriptArtifact>())
        guard let artifact = artifacts.first(where: { $0.storyId == story.id }) else {
            return 0
        }
        let versions = try modelContext.fetch(FetchDescriptor<TranscriptVersion>())
        guard versions.contains(where: { $0.transcriptArtifactId == artifact.id }) else {
            return 0
        }

        let allAssets = try modelContext.fetch(FetchDescriptor<AudioAsset>())
        let retainedAssets = allAssets.filter { $0.id == story.id && !$0.isDeleted }

        for asset in retainedAssets {
            try removeAudioFileIfPresent(at: asset.fileURL, fileManager: fileManager)
            modelContext.delete(asset)
        }

        if !retainedAssets.isEmpty {
            try modelContext.save()
        }

        return retainedAssets.count
    }

    // MARK: - Private Methods
    
    /// Requests the only system permission needed by remote-first capture.
    private func requestPermissions() async {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else {
                        continuation.resume()
                        return
                    }
                    self.microphonePermissionGranted = granted
                    if granted {
                        print("✅ Microphone access granted")
                    } else {
                        self.errorMessage = "Microphone access denied. Please enable in Settings > Privacy & Security > Microphone."
                        print("❌ Microphone access denied")
                    }
                    self.refreshAuthorizationState()
                    continuation.resume()
                }
            }
        }
    }

    private func refreshAuthorizationState() {
        isAuthorized = microphonePermissionGranted && transcriptionRoute.allowsCapture
    }

    private func resolvedCaptureRoute() -> SpeechTranscriptionRoute {
        guard let userProfile else {
            return .deferred(reason: .remoteProcessingConsentRequired)
        }

        return transcriptionPolicy.route(
            for: SpeechTranscriptionRoutingInput(
                preferences: RemoteProcessingPreferences(userProfile: userProfile),
                networkConnection: networkConnectionProvider.currentConnection,
                spokenLanguageCodes: SpokenLanguageSupport.effectiveLanguageCodes(
                    profileCodes: userProfile.spokenLanguageCodes
                ),
                isOnDeviceModelReady: localTranscriber != nil
                    && onDeviceModelStore?.state.isReady == true
            )
        )
    }

    private func remoteWorkAvailability(requiresAudioUpload _: Bool) -> RemoteWorkAvailability {
        guard let userProfile, userProfile.hasRemoteProcessingConsent else {
            return .waitingForConsent
        }

        switch networkConnectionProvider.currentConnection {
        case .wifi, .cellular:
            return .permitted
        case .unavailable, .unknown:
            return .waitingForNetwork
        }
    }

    private func message(for reason: SpeechTranscriptionDeferralReason) -> String {
        switch reason {
        case .remoteProcessingConsentRequired:
            return "Allow private processing before recording."
        case .networkUnavailable, .networkUnknown:
            return "Lore is offline. Connect to the internet to transcribe a new recording."
        }
    }
    
    /// Starts speech recognition
    private func startRecording(answering question: DailyQuestionPresentation?, remembering time: RememberedTime?) {
        print("🎤 Attempting to start recording...")

        guard pendingSaveTask == nil && !isAwaitingRemoteTranscription else {
            setCaptureError("Lore is still securing the previous recording. Please wait a moment.")
            return
        }
        
        stopRecording(shouldSave: false)
        clearText()
        
        guard AVAudioApplication.shared.recordPermission == .granted else {
            setCaptureError("Microphone access required. Please check Settings.")
            return
        }

        let resolvedRoute = resolvedCaptureRoute()
        if case let .deferred(reason) = resolvedRoute {
            transcriptionRoute = resolvedRoute
            setCaptureError(message(for: reason))
            return
        }

        transcriptionRoute = resolvedRoute
        refreshAuthorizationState()
        
        do {
            try setupAudioSession()
            try startAudioCapture()
            currentDailyQuestion = question
            currentRememberedTime = time
            print("✅ Recording started successfully")
            if resolvedRoute == .onDevice, let localTranscriber {
                // Hide the cold model load behind the recording.
                Task.detached(priority: .utility) { await localTranscriber.prepare() }
            }
        } catch {
            discardCurrentAudioFile()
            recordingStartTime = nil
            setCaptureError("Failed to start recording: \(error.localizedDescription)")
            print("❌ Recording failed to start: \(error)")
        }
    }
    
    /// Configures the audio session for recording
    private func setupAudioSession() throws {
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
        try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        print("✅ Audio session configured")
    }
    
    /// Starts capture directly into the backend's preferred M4A format. One
    /// audio engine feeds the file and the recording glow; Stop closes the
    /// file synchronously, so nothing races a half-written recording.
    private func startAudioCapture() throws {
        recordingStartTime = Date()
        let audioFileURL = try Self.makeAudioFileURL(forStoryID: UUID())
        let file = try Self.prepareManagedRecordingFile(at: audioFileURL)
        let engine = VoiceCaptureEngine(file: file)
        do {
            try engine.start()
        } catch {
            engine.stop()
            try? FileManager.default.removeItem(at: audioFileURL)
            throw error
        }
        captureEngine = engine
        currentRecordingAudioFileURL = audioFileURL

        isRecording = true
        isProcessingAudio = true
        print("🎤 Audio capture started, recording in progress")
    }

    /// The latest raw audio analysis for the recording glow, sampled every
    /// frame. Nil when not recording.
    func voiceGlowAudio() -> VoiceGlowAudio? {
        guard isRecording else { return nil }
        #if DEBUG && targetEnvironment(simulator)
        if isDemo { return DemoLife.audio() }
        #endif
        return captureEngine?.currentAudio()
    }

    /// Stops recording and cleans up resources
    private func stopRecording(shouldSave: Bool = true) {
        print("🛑 Stopping recording...")
        pendingSaveTask?.cancel()
        pendingSaveTask = nil

        // Closes and finalizes the M4A before any job can inspect or upload it.
        captureEngine?.stop()
        captureEngine = nil
        
        isProcessingAudio = false
        
        if shouldSave {
            // Flip straight from "recording" to "finishing" so the capture
            // overlay never sees a gap, fades out, and then reappears once
            // the async save starts.
            isAwaitingRemoteTranscription = true
            isSecuringRecording = true
            beginRecordingSaveBackgroundTask()
            pendingSaveTask = Task { [weak self] in
                guard !Task.isCancelled else {
                    self?.isAwaitingRemoteTranscription = false
                    self?.isSecuringRecording = false
                    self?.endRecordingSaveBackgroundTask()
                    return
                }
                await self?.saveCurrentRecording()
            }
        } else {
            discardCurrentAudioFile()
            recordingStartTime = nil
            currentDailyQuestion = nil
            currentRememberedTime = nil
        }

        isProcessingAudio = false
        
        isRecording = false
        
        print("✅ Recording stopped and cleaned up")
        
        // Clear any cancellation-related error messages
        if let errorMessage = errorMessage, 
           (errorMessage.lowercased().contains("cancelled") || 
            errorMessage.lowercased().contains("canceled")) {
            self.errorMessage = nil
        }
    }
    
    /// Saves the current recording session
    private func saveCurrentRecording() async {
        defer { endRecordingSaveBackgroundTask() }
        guard let startTime = recordingStartTime else {
            isAwaitingRemoteTranscription = false
            isSecuringRecording = false
            return
        }

        let endTime = Date()
        let audioFileURL = currentRecordingAudioFileURL
        guard let modelContext, let audioFileURL else {
            pendingSaveTask = nil
            isAwaitingRemoteTranscription = false
            isSecuringRecording = false
            setError("Lore could not secure this recording locally. The audio was kept on this iPhone.")
            return
        }

        let story: Story
        let job: ProcessingJob
        do {
            let inspection = try Self.inspectRecordedAudio(at: audioFileURL)
            print(
                "Secured recording \(audioFileURL.lastPathComponent): "
                    + "\(inspection.byteCount) bytes, \(inspection.frameCount) frames, "
                    + "\(inspection.durationSeconds) seconds"
            )
            (story, job) = try Self.persistRemoteCaptureForTranscription(
                startTime: startTime,
                endTime: endTime,
                audioFileURL: audioFileURL,
                modelContext: modelContext,
                question: currentDailyQuestion,
                rememberedTime: currentRememberedTime
            )
        } catch {
            pendingSaveTask = nil
            isAwaitingRemoteTranscription = false
            isSecuringRecording = false
            setError("Failed to save the recording before transcription. The audio was kept on this iPhone: \(error.localizedDescription)")
            return
        }

        // The audio is saved; let the screen return while it transcribes.
        securedRecordingID = story.id
        isSecuringRecording = false
        clearFinishedCaptureState(keepPendingTask: true)
        loadStories()
        Task { await enrichCaptureMetadata(for: story, captureDate: startTime) }

        // Re-resolve: the model or the network may have changed while recording.
        let route = resolvedCaptureRoute()
        transcriptionRoute = route
        refreshAuthorizationState()
        activeCaptureRoute = route
        activeCaptureIsUploading = false
        isAwaitingRemoteTranscription = true
        defer {
            activeCaptureRoute = nil
            activeCaptureIsUploading = false
        }
        do {
            try await Self.runTranscriptionJob(
                jobID: job.id,
                remoteTranscriber: remoteTranscriber,
                localTranscriber: route == .onDevice ? localTranscriber : nil,
                remoteFallbackPermitted: { [weak self] in
                    guard let self,
                          self.remoteWorkAvailability(requiresAudioUpload: true) == .permitted else {
                        return false
                    }
                    self.activeCaptureIsUploading = true
                    return true
                },
                localeIdentifier: localeIdentifier,
                modelContext: modelContext
            )
            isAwaitingRemoteTranscription = false
            pendingSaveTask = nil
            loadStories()
            Task { await resumePendingDailyBiographyJobs() }
        } catch {
            isAwaitingRemoteTranscription = false
            pendingSaveTask = nil
            setError(error.localizedDescription)
            loadStories()
            scheduleNextTranscriptionRecovery()
        }
    }

    private func clearFinishedCaptureState(keepPendingTask: Bool = false) {
        if !keepPendingTask {
            pendingSaveTask = nil
        }
        recordingStartTime = nil
        currentRecordingAudioFileURL = nil
        currentDailyQuestion = nil
        currentRememberedTime = nil
    }

    private func beginRecordingSaveBackgroundTask() {
        guard recordingSaveBackgroundTask == .invalid else { return }
        recordingSaveBackgroundTask = UIApplication.shared.beginBackgroundTask(
            withName: "Finish recording and transcription"
        ) { [weak self] in
            Task { @MainActor [weak self] in
                self?.endRecordingSaveBackgroundTask()
            }
        }
    }

    private func endRecordingSaveBackgroundTask() {
        guard recordingSaveBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(recordingSaveBackgroundTask)
        recordingSaveBackgroundTask = .invalid
    }

    static func applyUserCorrection(
        _ newText: String,
        to story: Story,
        in modelContext: ModelContext,
        at date: Date = Date()
    ) throws {
        let artifacts = try modelContext.fetch(FetchDescriptor<TranscriptArtifact>())
        let artifact: TranscriptArtifact

        if let existingArtifact = artifacts.first(where: { $0.storyId == story.id }) {
            artifact = existingArtifact
        } else {
            artifact = TranscriptArtifact(
                storyId: story.id,
                rawText: story.text,
                source: .legacyStory,
                capturedAt: story.date,
                transcribedAt: story.createdAt,
                audioDuration: story.duration,
                createdAt: story.createdAt
            )
            modelContext.insert(artifact)
        }

        let allVersions = try modelContext.fetch(FetchDescriptor<TranscriptVersion>())
        var artifactVersions = allVersions
            .filter { $0.transcriptArtifactId == artifact.id }
            .sorted { $0.revision < $1.revision }

        if artifactVersions.isEmpty {
            let sourceVersion = TranscriptVersion(
                transcriptArtifactId: artifact.id,
                storyId: story.id,
                revision: 1,
                text: artifact.rawText,
                kind: .sourceSnapshot,
                author: .source,
                createdAt: artifact.createdAt
            )
            modelContext.insert(sourceVersion)
            artifactVersions.append(sourceVersion)
        }

        let previousVersion = artifactVersions.last
        let correction = TranscriptVersion(
            transcriptArtifactId: artifact.id,
            storyId: story.id,
            supersedesVersionId: previousVersion?.id,
            revision: (previousVersion?.revision ?? 0) + 1,
            text: newText,
            kind: .userCorrection,
            author: .user,
            editSummary: "User corrected transcript",
            createdAt: date
        )
        modelContext.insert(correction)

        story.text = newText
        story.biographyProse = nil
        story.processingStatus = "awaitingModel"
        story.updatedAt = date
        try modelContext.save()
    }

    static func makePendingTranscriptionJob(
        for story: Story,
        route: SpeechTranscriptionRoute,
        failure: Error?
    ) -> ProcessingJob {
        let state: ProcessingJobState
        let errorCode: String

        switch failure as? RemoteSpeechTranscriptionError {
        case .notConfigured:
            state = .failed
            errorCode = "remote_not_configured"
        case .audioFileMissing:
            state = .failed
            errorCode = "audio_file_missing"
        case .audioFileUnreadable:
            state = .failed
            errorCode = "audio_file_unreadable"
        case .audioTranscodeFailed:
            state = .failed
            errorCode = "audio_transcode_failed"
        case .emptyTranscript:
            state = .failed
            errorCode = "empty_remote_transcript"
        case nil:
            state = .failed
            errorCode = "remote_transcription_failed"
        }

        return ProcessingJob(
            idempotencyKey: "transcription:\(story.id.uuidString)",
            storyId: story.id,
            kind: .transcription,
            state: state,
            route: .remote,
            lastErrorCode: errorCode
        )
    }

    /// Commits the capture envelope before any provider request is allowed to start.
    /// Story, real audio metadata, and queued work are one SwiftData transaction.
    static func persistRemoteCaptureForTranscription(
        startTime: Date,
        endTime: Date,
        audioFileURL: URL,
        modelContext: ModelContext,
        question: DailyQuestionPresentation? = nil,
        rememberedTime: RememberedTime? = nil
    ) throws -> (story: Story, job: ProcessingJob) {
        guard audioFileURL.isFileURL,
              FileManager.default.fileExists(atPath: audioFileURL.path) else {
            throw TranscriptionJobRunnerError.audioFileMissing
        }
        let metadata = makePendingCaptureMetadata(captureDate: startTime)
        let story = makeStory(
            transcript: "",
            startTime: startTime,
            endTime: endTime,
            metadataId: metadata.id,
            rememberedTime: rememberedTime
        )
        story.processingStatus = "transcriptionPending"
        if rememberedTime == nil {
            story.memoryAnchorState = .pending
        } else {
            story.rememberedTimeSource = .pinned
            story.memoryAnchorState = .done
        }
        let audioAsset = makeAudioAsset(
            storyID: story.id,
            fileURL: audioFileURL,
            createdAt: endTime,
            duration: story.duration
        )
        let job = ProcessingJob(
            idempotencyKey: "transcription:\(story.id.uuidString)",
            storyId: story.id,
            kind: .transcription,
            state: .queued,
            route: .remote
        )

        modelContext.insert(story)
        modelContext.insert(metadata)
        modelContext.insert(audioAsset)
        modelContext.insert(job)
        if let question {
            modelContext.insert(DailyQuestionCapture(storyID: story.id, presentation: question))
        }

        do {
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
        return (story, job)
    }

    /// Runs one durable transcription attempt. The `running` transition is saved before
    /// the network call, and the transcript artifact/version are saved before audio deletion.
    ///
    /// With a `localTranscriber`, the attempt runs on device first. If that fails or
    /// returns unusable text, the same attempt falls back to `remoteTranscriber` when
    /// `remoteFallbackPermitted` (checked at that moment, so it sees current consent
    /// and network); otherwise the attempt fails retryably and the audio is kept.
    @discardableResult
    static func runTranscriptionJob(
        jobID: UUID,
        remoteTranscriber: any RemoteSpeechTranscribing,
        localTranscriber: (any LocalSpeechTranscribing)? = nil,
        remoteFallbackPermitted: @MainActor () -> Bool = { true },
        localeIdentifier: String,
        modelContext: ModelContext,
        now: Date = Date(),
        leaseDuration: TimeInterval = 120
    ) async throws -> Story {
        let jobs = try modelContext.fetch(FetchDescriptor<ProcessingJob>())
        guard let job = jobs.first(where: { $0.id == jobID && $0.kind == .transcription }) else {
            throw TranscriptionJobRunnerError.jobNotFound
        }
        guard let storyID = job.storyId else {
            throw TranscriptionJobRunnerError.storyNotFound
        }
        let stories = try modelContext.fetch(FetchDescriptor<Story>())
        guard let story = stories.first(where: { $0.id == storyID }) else {
            throw TranscriptionJobRunnerError.storyNotFound
        }

        if job.state == .succeeded {
            // Relaunch may happen after the transcript commit but before file deletion.
            _ = try? deleteAudioAfterSuccessfulTranscription(for: story, in: modelContext)
            return story
        }
        guard job.state != .cancelled else {
            throw TranscriptionJobRunnerError.jobCancelled
        }

        _ = job.recoverExpiredLease(at: now)
        guard job.isReadyForAttempt(at: now) else {
            throw TranscriptionJobRunnerError.jobNotReady
        }

        let audioAssets = try modelContext.fetch(FetchDescriptor<AudioAsset>())
        guard let audioAsset = audioAssets.first(where: { $0.id == storyID && !$0.isDeleted }) else {
            job.markFailed(errorCode: "audio_asset_missing", at: now)
            try modelContext.save()
            throw TranscriptionJobRunnerError.audioAssetNotFound
        }
        let audioDirectory = try audioStorageDirectory()
        guard let audioFileURL = resolveAudioFileURL(
            storedReference: audioAsset.fileURL,
            audioDirectory: audioDirectory
        ) else {
            job.markFailed(errorCode: "audio_file_missing", at: now)
            try modelContext.save()
            throw TranscriptionJobRunnerError.audioFileMissing
        }

        // Absolute sandbox paths become stale when iOS moves the app container
        // during an install or update. Canonicalize recovered legacy rows so all
        // future attempts use a container-relative reference.
        let canonicalReference = persistedAudioFileReference(
            for: audioFileURL,
            audioDirectory: audioDirectory
        )
        if audioAsset.fileURL != canonicalReference {
            audioAsset.fileURL = canonicalReference
        }

        job.beginAttempt(at: now, leaseDuration: leaseDuration)
        story.processingStatus = "transcribing"
        story.updatedAt = now
        do {
            // This save is the ordering barrier: no provider receives bytes unless
            // the capture envelope and running attempt are already durable.
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }

        do {
            let output: TranscriptionOutput
            if let localTranscriber {
                do {
                    let local = try await localTranscriber.transcribe(audioFileURL: audioFileURL)
                    try Task.checkCancellation()
                    guard LocalTranscriptQuality.isUsable(local.transcript) else {
                        throw LocalSpeechTranscriptionError.unusableTranscript
                    }
                    output = TranscriptionOutput(local)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    print("On-device transcription failed for job \(jobID): \(error)")
                    guard job.modelContext != nil, !job.isDeleted, job.state == .running else {
                        throw TranscriptionJobRunnerError.jobCancelled
                    }
                    guard remoteFallbackPermitted() else {
                        throw OnDeviceTranscriptionFailure(underlying: error)
                    }
                    // Renew the lease durably before any bytes leave the iPhone.
                    job.leaseExpiresAt = Date().addingTimeInterval(max(1, leaseDuration))
                    try modelContext.save()
                    let response = try await remoteTranscriber.transcribe(
                        audioFileURL: audioFileURL,
                        localeIdentifier: localeIdentifier
                    )
                    output = TranscriptionOutput(response, localeIdentifier: localeIdentifier)
                }
            } else {
                let response = try await remoteTranscriber.transcribe(
                    audioFileURL: audioFileURL,
                    localeIdentifier: localeIdentifier
                )
                output = TranscriptionOutput(response, localeIdentifier: localeIdentifier)
            }
            try Task.checkCancellation()
            guard job.modelContext != nil, !job.isDeleted, job.state == .running else {
                throw TranscriptionJobRunnerError.jobCancelled
            }
            let committedStory = try commitTranscription(
                output,
                for: story,
                audioAsset: audioAsset,
                job: job,
                modelContext: modelContext,
                at: Date()
            )
            // Failure here cannot lose the source transcript: both immutable rows and
            // the succeeded job have already committed. Recovery will retry deletion.
            _ = try? deleteAudioAfterSuccessfulTranscription(
                for: committedStory,
                in: modelContext
            )
            return committedStory
        } catch is CancellationError {
            modelContext.rollback()
            guard job.modelContext != nil, !job.isDeleted else { throw CancellationError() }
            job.cancel(at: Date())
            story.processingStatus = "transcriptionCancelled"
            story.updatedAt = Date()
            try modelContext.save()
            throw CancellationError()
        } catch {
            modelContext.rollback()
            guard job.modelContext != nil, !job.isDeleted, job.state == .running else {
                throw error
            }

            let terminal = isTerminalTranscriptionError(error)
                || job.attemptCount >= job.maximumAttempts
            let failureDate = Date()
            let retryAt = terminal ? nil : failureDate.addingTimeInterval(
                transcriptionRetryDelay(afterAttempt: job.attemptCount)
            )
            job.markFailed(
                errorCode: transcriptionErrorCode(error),
                retryAt: retryAt,
                at: failureDate
            )
            story.processingStatus = terminal ? "transcriptionFailed" : "transcriptionPending"
            story.updatedAt = failureDate
            try modelContext.save()
            throw error
        }
    }

    /// Normalized result of one transcription pass, local or remote.
    struct TranscriptionOutput: Equatable {
        let transcript: String
        let source: TranscriptSource
        let providerId: String
        let modelId: String
        let requestID: String?
        let languageCode: String
        let segments: [TranscriptSourceSegment]
        let provenance: [RemoteProcessingProvenance]

        init(_ local: LocalSpeechTranscription) {
            transcript = local.transcript
            source = .onDevice
            providerId = local.providerId
            modelId = local.modelId
            requestID = nil
            languageCode = local.languageCode
            segments = local.segments
            provenance = []
        }

        init(_ remote: RemoteSpeechTranscription, localeIdentifier: String) {
            transcript = remote.transcript
            source = .remoteProvider
            providerId = remote.provider
            modelId = remote.model
            requestID = remote.requestID
            languageCode = localeIdentifier
            segments = remote.segments
            provenance = remote.provenance
        }
    }

    /// Idempotently installs the immutable provider output. Replaying the same job
    /// returns the already committed artifact and never appends duplicate versions.
    @discardableResult
    static func commitRemoteTranscription(
        _ response: RemoteSpeechTranscription,
        for story: Story,
        audioAsset: AudioAsset,
        job: ProcessingJob,
        localeIdentifier: String,
        modelContext: ModelContext,
        at date: Date = Date()
    ) throws -> Story {
        try commitTranscription(
            TranscriptionOutput(response, localeIdentifier: localeIdentifier),
            for: story,
            audioAsset: audioAsset,
            job: job,
            modelContext: modelContext,
            at: date
        )
    }

    /// Idempotently installs one transcription pass. The artifact keeps the model's
    /// verbatim output as the factual record (revision 1). When the person's
    /// vocabulary replacements change it, a system-authored `automaticCorrection`
    /// (revision 2) carries the corrected text that everything downstream reads,
    /// exactly like a user correction would. Replays never append versions.
    @discardableResult
    static func commitTranscription(
        _ output: TranscriptionOutput,
        for story: Story,
        audioAsset: AudioAsset,
        job: ProcessingJob,
        modelContext: ModelContext,
        at date: Date = Date()
    ) throws -> Story {
        let cleanedTranscript = output.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedTranscript.isEmpty else {
            if output.source == .onDevice {
                throw LocalSpeechTranscriptionError.unusableTranscript
            }
            throw RemoteSpeechTranscriptionError.emptyTranscript
        }
        guard job.state != .cancelled else {
            throw TranscriptionJobRunnerError.jobCancelled
        }

        let artifacts = try modelContext.fetch(FetchDescriptor<TranscriptArtifact>())
        let artifact: TranscriptArtifact
        if let committedArtifact = artifacts.first(where: { $0.storyId == story.id }) {
            artifact = committedArtifact
        } else {
            artifact = TranscriptArtifact(
                storyId: story.id,
                audioAssetId: audioAsset.id,
                rawText: output.transcript,
                source: output.source,
                languageCode: output.languageCode,
                providerId: output.providerId,
                providerModelId: output.modelId,
                providerRequestId: output.requestID,
                sourceSegmentsJSON: encodeRemoteAuditJSON(output.segments),
                providerProvenanceJSON: encodeRemoteAuditJSON(output.provenance),
                capturedAt: story.date,
                transcribedAt: date,
                audioDuration: story.duration,
                createdAt: date
            )
            modelContext.insert(artifact)
        }

        let versions = try modelContext.fetch(FetchDescriptor<TranscriptVersion>())
        var artifactVersions = versions
            .filter { $0.transcriptArtifactId == artifact.id }
            .sorted { $0.revision < $1.revision }
        if artifactVersions.isEmpty {
            let sourceVersion = TranscriptVersion(
                transcriptArtifactId: artifact.id,
                storyId: story.id,
                revision: 1,
                text: artifact.rawText,
                kind: .sourceSnapshot,
                author: .source,
                createdAt: date
            )
            modelContext.insert(sourceVersion)
            artifactVersions.append(sourceVersion)

            let corrector = TranscriptVocabularyCorrector(
                entries: try modelContext.fetch(FetchDescriptor<VocabularyEntry>())
            )
            let corrected = corrector.apply(to: artifact.rawText)
            if corrected != artifact.rawText {
                let correction = TranscriptVersion(
                    transcriptArtifactId: artifact.id,
                    storyId: story.id,
                    supersedesVersionId: sourceVersion.id,
                    revision: 2,
                    text: corrected,
                    kind: .automaticCorrection,
                    author: .system,
                    editSummary: "Applied vocabulary replacements",
                    createdAt: date
                )
                modelContext.insert(correction)
                artifactVersions.append(correction)
            }
        }

        story.text = artifactVersions.last?.text ?? artifact.rawText
        story.processingStatus = "awaitingModel"
        story.updatedAt = date
        job.providerId = artifact.providerId
        job.providerModelId = artifact.providerModelId
        job.markSucceeded(
            outputReferenceId: artifact.id,
            transcriptArtifactId: artifact.id,
            resultSchemaVersion: "1.0",
            at: date
        )

        do {
            try DailyQuestionStore.markAnswered(storyID: story.id, transcript: story.text, in: modelContext)
            try modelContext.save()
        } catch {
            modelContext.rollback()
            throw error
        }
        return story
    }

    private static func encodeRemoteAuditJSON<Value: Encodable>(_ value: Value) -> String? {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func isTerminalTranscriptionError(_ error: Error) -> Bool {
        if let runnerError = error as? TranscriptionJobRunnerError {
            return runnerError == .audioAssetNotFound
                || runnerError == .audioFileMissing
                || runnerError == .audioFileUnreadable
        }
        guard let remoteError = error as? RemoteSpeechTranscriptionError else {
            return false
        }
        return remoteError == .notConfigured
            || remoteError == .audioFileMissing
            || remoteError == .audioFileUnreadable
    }

    private static func transcriptionErrorCode(_ error: Error) -> String {
        switch error {
        case let failure as OnDeviceTranscriptionFailure:
            switch failure.underlying {
            case LocalSpeechTranscriptionError.unusableTranscript:
                return "on_device_transcript_unusable"
            case LocalSpeechTranscriptionError.modelNotInstalled:
                return "on_device_model_missing"
            default:
                return "on_device_transcription_failed"
            }
        case RemoteSpeechTranscriptionError.notConfigured:
            return "remote_not_configured"
        case RemoteSpeechTranscriptionError.audioFileMissing,
             TranscriptionJobRunnerError.audioFileMissing,
             TranscriptionJobRunnerError.audioAssetNotFound:
            return "audio_file_missing"
        case RemoteSpeechTranscriptionError.audioFileUnreadable,
             TranscriptionJobRunnerError.audioFileUnreadable:
            return "audio_file_unreadable"
        case RemoteSpeechTranscriptionError.audioTranscodeFailed:
            return "audio_transcode_failed"
        case RemoteSpeechTranscriptionError.emptyTranscript:
            return "empty_remote_transcript"
        case let LoreBackendProcessingError.rejected(code, _, _):
            return code
        case LoreBackendProcessingError.transportUnavailable:
            return "remote_transport_unavailable"
        case LoreBackendProcessingError.rateLimited:
            return "remote_rate_limited"
        default:
            return "remote_transcription_failed"
        }
    }

    private static func transcriptionRetryDelay(afterAttempt attempt: Int) -> TimeInterval {
        min(300, 15 * pow(2, Double(max(0, attempt - 1))))
    }

    @discardableResult
    static func persistCapturedStory(
        transcript: String,
        startTime: Date,
        endTime: Date,
        audioFileURL: URL? = nil,
        transcriptSource: TranscriptSource = .appleSpeech,
        languageCode: String? = nil,
        providerId: String? = nil,
        providerModelId: String? = nil,
        providerRequestId: String? = nil,
        metadataService: any MetadataService = LocalMetadataService(),
        modelContext: ModelContext
    ) async throws -> Story {
        let metadata = await metadataService.makeCaptureMetadata(captureDate: startTime)
        return try persistCapturedStory(
            transcript: transcript,
            startTime: startTime,
            endTime: endTime,
            audioFileURL: audioFileURL,
            transcriptSource: transcriptSource,
            languageCode: languageCode,
            providerId: providerId,
            providerModelId: providerModelId,
            providerRequestId: providerRequestId,
            metadata: metadata,
            modelContext: modelContext
        )
    }

    @discardableResult
    static func persistCapturedStoryImmediately(
        transcript: String,
        startTime: Date,
        endTime: Date,
        audioFileURL: URL? = nil,
        transcriptSource: TranscriptSource = .appleSpeech,
        languageCode: String? = nil,
        providerId: String? = nil,
        providerModelId: String? = nil,
        providerRequestId: String? = nil,
        modelContext: ModelContext
    ) throws -> Story {
        try persistCapturedStory(
            transcript: transcript,
            startTime: startTime,
            endTime: endTime,
            audioFileURL: audioFileURL,
            transcriptSource: transcriptSource,
            languageCode: languageCode,
            providerId: providerId,
            providerModelId: providerModelId,
            providerRequestId: providerRequestId,
            metadata: makePendingCaptureMetadata(captureDate: startTime),
            modelContext: modelContext
        )
    }

    private static func persistCapturedStory(
        transcript: String,
        startTime: Date,
        endTime: Date,
        audioFileURL: URL? = nil,
        transcriptSource: TranscriptSource,
        languageCode: String?,
        providerId: String?,
        providerModelId: String?,
        providerRequestId: String?,
        metadata: StoryMetadata,
        modelContext: ModelContext
    ) throws -> Story {
        let story = makeStory(
            transcript: transcript,
            startTime: startTime,
            endTime: endTime,
            metadataId: metadata.id
        )
        let audioAsset = audioFileURL.map {
            makeAudioAsset(storyID: story.id, fileURL: $0, createdAt: endTime, duration: story.duration)
        } ?? makePlaceholderAudioAsset(storyID: story.id, createdAt: endTime, duration: story.duration)

        modelContext.insert(story)
        modelContext.insert(metadata)
        modelContext.insert(audioAsset)

        if !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let artifact = TranscriptArtifact(
                storyId: story.id,
                audioAssetId: audioAsset.id,
                rawText: transcript,
                source: transcriptSource,
                languageCode: languageCode,
                providerId: providerId,
                providerModelId: providerModelId,
                providerRequestId: providerRequestId,
                capturedAt: startTime,
                transcribedAt: endTime,
                audioDuration: story.duration,
                createdAt: endTime
            )
            let sourceVersion = TranscriptVersion(
                transcriptArtifactId: artifact.id,
                storyId: story.id,
                revision: 1,
                text: transcript,
                kind: .sourceSnapshot,
                author: .source,
                createdAt: endTime
            )
            modelContext.insert(artifact)
            modelContext.insert(sourceVersion)
        }
        try modelContext.save()

        return story
    }

    private static func makePendingCaptureMetadata(captureDate: Date) -> StoryMetadata {
        let snapshot = MetadataPermissionSnapshot(
            locationAuthorizationStatus: "pending",
            locationCaptureStatus: MetadataLocationCaptureStatus.unavailable.rawValue,
            weatherStatus: "pending"
        )

        return StoryMetadata(
            captureDate: captureDate,
            timezone: TimeZone.current.identifier,
            permissionSnapshot: snapshot.encodedString
        )
    }

    static func makeAudioAsset(
        storyID: UUID,
        fileURL: URL,
        createdAt: Date,
        duration: TimeInterval,
        fileManager: FileManager = .default
    ) -> AudioAsset {
        let storedReference: String
        if let audioDirectory = try? audioStorageDirectory(fileManager: fileManager) {
            storedReference = persistedAudioFileReference(
                for: fileURL,
                audioDirectory: audioDirectory
            )
        } else {
            storedReference = fileURL.absoluteString
        }

        return AudioAsset(
            id: storyID,
            fileURL: storedReference,
            createdAt: createdAt,
            expiresAt: createdAt.addingTimeInterval(audioRetentionInterval),
            duration: duration,
            isDeleted: false
        )
    }

    static func makePlaceholderAudioAsset(
        storyID: UUID,
        createdAt: Date,
        duration: TimeInterval
    ) -> AudioAsset {
        AudioAsset(
            id: storyID,
            fileURL: placeholderAudioURL(forStoryID: storyID).absoluteString,
            createdAt: createdAt,
            expiresAt: createdAt.addingTimeInterval(audioRetentionInterval),
            duration: duration,
            isDeleted: false
        )
    }

    static func placeholderAudioURL(forStoryID storyID: UUID) -> URL {
        // Retain support for older metadata-only stories. New recordings always
        // receive a managed M4A URL instead.
        URL(string: "\(placeholderAudioScheme)://metadata-only/stories/\(storyID.uuidString)")!
    }

    static func isPlaceholderAudioURL(_ fileURL: String) -> Bool {
        URL(string: fileURL)?.scheme == placeholderAudioScheme
    }

    static func makeAudioFileURL(
        forStoryID storyID: UUID,
        fileManager: FileManager = .default
    ) throws -> URL {
        let directory = try audioStorageDirectory(fileManager: fileManager)
        return directory.appendingPathComponent("\(storyID.uuidString).m4a")
    }

    static var recordingFileSettings: [String: Any] { VoiceCaptureEngine.fileSettings }

    /// Opening the `AVAudioFile` creates the destination file. Protect it only
    /// after that succeeds and before audio capture begins.
    static func prepareManagedRecordingFile(at audioFileURL: URL) throws -> AVAudioFile {
        var file: AVAudioFile?
        var openError: Error?
        try prepareRecordingFile(
            prepare: {
                do {
                    file = try AVAudioFile(
                        forWriting: audioFileURL,
                        settings: recordingFileSettings,
                        commonFormat: .pcmFormatFloat32,
                        interleaved: false
                    )
                    return true
                } catch {
                    openError = error
                    return false
                }
            },
            applyProtection: {
                try FileManager.default.setAttributes(
                    [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                    ofItemAtPath: audioFileURL.path
                )
            },
            cleanup: {
                file?.close()
                try? FileManager.default.removeItem(at: audioFileURL)
            }
        )
        guard let file else { throw openError ?? TranscriptionJobRunnerError.audioFileUnreadable }
        return file
    }

    static func prepareRecordingFile(
        prepare: () -> Bool,
        applyProtection: () throws -> Void,
        cleanup: () -> Void
    ) throws {
        guard prepare() else {
            cleanup()
            throw TranscriptionJobRunnerError.audioFileUnreadable
        }
        do {
            try applyProtection()
        } catch {
            cleanup()
            throw error
        }
    }

    struct RecordedAudioInspection: Equatable {
        let byteCount: Int
        let frameCount: AVAudioFramePosition
        let durationSeconds: TimeInterval
    }

    static func inspectRecordedAudio(
        at audioFileURL: URL,
        fileManager: FileManager = .default
    ) throws -> RecordedAudioInspection {
        guard audioFileURL.isFileURL,
              fileManager.fileExists(atPath: audioFileURL.path),
              let byteCount = try fileManager.attributesOfItem(atPath: audioFileURL.path)[.size] as? NSNumber,
              byteCount.intValue > 0 else {
            throw TranscriptionJobRunnerError.audioFileMissing
        }

        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: audioFileURL)
        } catch {
            throw TranscriptionJobRunnerError.audioFileUnreadable
        }
        let frameCount = audioFile.length
        let sampleRate = audioFile.processingFormat.sampleRate
        let durationSeconds = sampleRate > 0 ? Double(frameCount) / sampleRate : 0
        guard frameCount > 0, durationSeconds.isFinite, durationSeconds > 0 else {
            throw TranscriptionJobRunnerError.audioFileUnreadable
        }
        return RecordedAudioInspection(
            byteCount: byteCount.intValue,
            frameCount: frameCount,
            durationSeconds: durationSeconds
        )
    }

    static func audioStorageDirectory(fileManager: FileManager = .default) throws -> URL {
        let applicationSupport = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = applicationSupport
            .appendingPathComponent("Lore", isDirectory: true)
            .appendingPathComponent("Audio", isDirectory: true)

        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try fileManager.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
            ofItemAtPath: directory.path
        )
        return directory
    }

    /// Returns a durable reference for an audio file. Files owned by Lore's audio
    /// directory are stored by filename because the app container's absolute path
    /// is not stable across installs and updates.
    static func persistedAudioFileReference(
        for fileURL: URL,
        audioDirectory: URL
    ) -> String {
        let standardizedFileURL = fileURL.standardizedFileURL
        let standardizedDirectory = audioDirectory.standardizedFileURL
        guard standardizedFileURL.deletingLastPathComponent() == standardizedDirectory else {
            // Keep compatibility for callers that provide a file outside Lore's
            // managed directory (including imports and test fixtures).
            return fileURL.absoluteString
        }
        return standardizedFileURL.lastPathComponent
    }

    /// Resolves both the current filename-only format and legacy absolute URLs.
    /// If iOS moved the app container, the legacy URL no longer exists, so recover
    /// the file from the current managed directory using only its last path item.
    static func resolveAudioFileURL(
        storedReference: String,
        audioDirectory: URL,
        fileManager: FileManager = .default
    ) -> URL? {
        guard !isPlaceholderAudioURL(storedReference) else {
            return nil
        }

        let legacyURL: URL?
        if let parsedURL = URL(string: storedReference), parsedURL.scheme != nil {
            legacyURL = parsedURL.isFileURL ? parsedURL : nil
        } else if storedReference.hasPrefix("/") {
            legacyURL = URL(fileURLWithPath: storedReference)
        } else {
            legacyURL = nil
        }

        if let legacyURL,
           fileManager.fileExists(atPath: legacyURL.path) {
            return legacyURL
        }

        let filename: String
        if let legacyURL {
            filename = legacyURL.lastPathComponent
        } else {
            filename = storedReference
        }
        guard !filename.isEmpty,
              filename != ".",
              filename != "..",
              filename == URL(fileURLWithPath: filename).lastPathComponent else {
            return nil
        }

        let currentURL = audioDirectory.appendingPathComponent(filename)
        guard fileManager.fileExists(atPath: currentURL.path) else {
            return nil
        }
        return currentURL
    }

    @discardableResult
    static func deleteAudioAssets(
        for story: Story,
        in modelContext: ModelContext,
        fileManager: FileManager = .default
    ) throws -> Int {
        let allAssets = try modelContext.fetch(FetchDescriptor<AudioAsset>())
        let linkedAssets = allAssets.filter { $0.id == story.id }

        for asset in linkedAssets {
            try removeAudioFileIfPresent(at: asset.fileURL, fileManager: fileManager)
            modelContext.delete(asset)
        }

        return linkedAssets.count
    }

    @discardableResult
    static func deleteStoryMetadata(
        for story: Story,
        in modelContext: ModelContext
    ) throws -> Int {
        guard let metadataId = story.metadataId else {
            return 0
        }

        let allMetadata = try modelContext.fetch(FetchDescriptor<StoryMetadata>())
        let linkedMetadata = allMetadata.filter { $0.id == metadataId }

        for metadata in linkedMetadata {
            modelContext.delete(metadata)
        }

        return linkedMetadata.count
    }

    @discardableResult
    static func deleteTranscriptSupportData(
        for story: Story,
        in modelContext: ModelContext
    ) throws -> Int {
        let artifacts = try modelContext.fetch(FetchDescriptor<TranscriptArtifact>())
            .filter { $0.storyId == story.id }
        let artifactIds = Set(artifacts.map(\.id))
        let versions = try modelContext.fetch(FetchDescriptor<TranscriptVersion>())
            .filter { $0.storyId == story.id || artifactIds.contains($0.transcriptArtifactId) }
        let jobs = try modelContext.fetch(FetchDescriptor<ProcessingJob>())
            .filter { $0.storyId == story.id }
        let dailyEntryResults = try modelContext.fetch(FetchDescriptor<DailyEntryResultArtifact>())
            .filter { $0.storyId == story.id }
        let fragments = try modelContext.fetch(FetchDescriptor<BiographyFragment>())
            .filter { $0.storyId == story.id }

        dailyEntryResults.forEach(modelContext.delete)
        versions.forEach(modelContext.delete)
        artifacts.forEach(modelContext.delete)
        jobs.forEach(modelContext.delete)
        fragments.forEach(modelContext.delete)

        return dailyEntryResults.count + versions.count + artifacts.count + jobs.count + fragments.count
    }

    private static func makeStory(
        transcript: String,
        startTime: Date,
        endTime: Date,
        metadataId: UUID? = nil,
        rememberedTime: RememberedTime? = nil
    ) -> Story {
        Story(
            text: transcript,
            date: startTime,
            duration: endTime.timeIntervalSince(startTime),
            rawTranscriptExpiresAt: nil,
            metadataId: metadataId,
            createdAt: endTime,
            updatedAt: endTime,
            rememberedTime: rememberedTime
        )
    }

    private static func removeAudioFileIfPresent(
        at fileURL: String,
        fileManager: FileManager
    ) throws {
        let audioDirectory = try audioStorageDirectory(fileManager: fileManager)
        if let candidateURL = resolveAudioFileURL(
            storedReference: fileURL,
            audioDirectory: audioDirectory,
            fileManager: fileManager
        ) {
            try fileManager.removeItem(at: candidateURL)
        }
    }

    private func discardCurrentAudioFile() {
        discardAudioFile(at: currentRecordingAudioFileURL)
        self.currentRecordingAudioFileURL = nil
    }

    private func discardAudioFile(at audioFileURL: URL?) {
        guard let audioFileURL else { return }

        try? Self.removeAudioFileIfPresent(
            at: audioFileURL.absoluteString,
            fileManager: .default
        )
    }

    private func enrichCaptureMetadata(for story: Story, captureDate: Date) async {
        guard let modelContext, let metadataId = story.metadataId else {
            return
        }

        let enrichedMetadata = await metadataService.makeCaptureMetadata(captureDate: captureDate)

        do {
            let allMetadata = try modelContext.fetch(FetchDescriptor<StoryMetadata>())
            guard let metadata = allMetadata.first(where: { $0.id == metadataId }) else {
                return
            }

            metadata.captureDate = enrichedMetadata.captureDate
            metadata.timezone = enrichedMetadata.timezone
            metadata.locationName = enrichedMetadata.locationName
            metadata.latitude = enrichedMetadata.latitude
            metadata.longitude = enrichedMetadata.longitude
            metadata.weatherSummary = enrichedMetadata.weatherSummary
            metadata.temperature = enrichedMetadata.temperature
            metadata.weatherSource = enrichedMetadata.weatherSource
            metadata.permissionSnapshot = enrichedMetadata.permissionSnapshot
            try modelContext.save()
        } catch {
            print("Failed to enrich story metadata: \(error)")
        }
    }

    /// Sets error message and logs it
    private func setError(_ message: String) {
        errorMessage = message
        print("❌ Error: \(message)")
    }

    private func setCaptureError(_ message: String) {
        captureFeedbackMessage = message
        setError(message)
    }

}

// MARK: - Supporting Types

/// Converts raw microphone power into a stable visual response. A logarithmic
/// curve preserves quiet speech, while separate attack and release times let the
/// visual react immediately without flickering between audio buffers.
