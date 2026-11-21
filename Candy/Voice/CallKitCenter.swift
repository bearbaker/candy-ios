import AVFoundation
import CallKit
import Foundation

/// Makes Candy Call a system call (CallKit), like a WhatsApp call: it shows on Bluetooth watches and
/// headsets, keeps running when the phone is locked, appears in the Phone app's Recents, and can be
/// ended or muted from the lock screen, a watch or the call pill.
@MainActor
final class CallKitCenter: NSObject {
    static let shared = CallKitCenter()

    private let provider: CXProvider
    private let controller = CXCallController()
    /// The system call that's on now.
    private(set) var current: UUID?
    /// iOS has switched the call's audio on (after which the mic and speaker are ours).
    private(set) var audioActive = false
    private var onEnd: (() -> Void)?
    private var onMute: ((Bool) -> Void)?
    /// Why the last call couldn't be a system call, for the call screen.
    private(set) var lastError: String?

    override init() {
        let config = CXProviderConfiguration()
        config.supportsVideo = false
        // (No call-group limits: a limit of 1 made iOS refuse calls with "maximum call groups reached".)
        config.supportedHandleTypes = [.generic]
        config.includesCallsInRecents = true
        provider = CXProvider(configuration: config)
        super.init()
        provider.setDelegate(self, queue: nil)
    }

    /// Starts a system call named "Candy". `onEnd` runs when the call is ended outside the app
    /// (watch, lock screen, another call); `onMute` when it's muted there. False if iOS refused.
    func start(onEnd: @escaping () -> Void, onMute: @escaping (Bool) -> Void) async -> Bool {
        if let old = current { await end(old) }
        if await request(onEnd: onEnd, onMute: onMute) { return true }
        // A Candy call left over from before (say, the app was closed mid-call) blocks a new one:
        // end any that iOS still has, then try once more.
        await endLeftovers()
        return await request(onEnd: onEnd, onMute: onMute)
    }

    private func endLeftovers() async {
        for call in controller.callObserver.calls where !call.hasEnded {
            try? await controller.request(CXTransaction(action: CXEndCallAction(call: call.uuid)))
        }
    }

    private func request(onEnd: @escaping () -> Void, onMute: @escaping (Bool) -> Void) async -> Bool {
        let id = UUID()
        let action = CXStartCallAction(call: id, handle: CXHandle(type: .generic, value: "Candy"))
        action.isVideo = false
        current = id
        audioActive = false
        self.onEnd = onEnd
        self.onMute = onMute
        lastError = nil
        do {
            try await controller.request(CXTransaction(action: action))
            let update = CXCallUpdate()
            update.remoteHandle = CXHandle(type: .generic, value: "Candy")
            update.localizedCallerName = "Candy"
            update.hasVideo = false
            update.supportsHolding = false
            update.supportsGrouping = false
            update.supportsUngrouping = false
            update.supportsDTMF = false
            provider.reportCall(with: id, updated: update)
            return true
        } catch {
            current = nil
            self.onEnd = nil
            self.onMute = nil
            lastError = error.localizedDescription
            return false
        }
    }

    /// Waits (briefly) until iOS has switched the call's audio on.
    func waitForAudio(timeout: TimeInterval = 3) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !audioActive && current != nil && Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    /// Ends the call from inside the app.
    func end() async {
        guard let id = current else { return }
        await end(id)
    }

    private func end(_ id: UUID) async {
        if current == id {
            current = nil
            onEnd = nil
            onMute = nil
        }
        try? await controller.request(CXTransaction(action: CXEndCallAction(call: id)))
    }

    /// The system ended the call (not the app): hang up Candy too.
    fileprivate func endedBySystem(_ id: UUID?) {
        guard let current, id == nil || id == current else { return }
        self.current = nil
        let callback = onEnd
        onEnd = nil
        onMute = nil
        callback?()
    }

    fileprivate func muted(_ value: Bool) { onMute?(value) }
    fileprivate func setAudioActive(_ value: Bool) { audioActive = value }
}

extension CallKitCenter: CXProviderDelegate {
    nonisolated func providerDidReset(_ provider: CXProvider) {
        Task { @MainActor in self.endedBySystem(nil) }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        // Voice-chat audio (echo cancellation, Bluetooth calling profile) before iOS switches it on.
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth, .defaultToSpeaker])
        provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: Date())
        action.fulfill()
        provider.reportOutgoingCall(with: action.callUUID, connectedAt: Date())
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        action.fulfill()
        let id = action.callUUID
        Task { @MainActor in self.endedBySystem(id) }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        action.fulfill()
        let muted = action.isMuted
        Task { @MainActor in self.muted(muted) }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        // Holding (say, for a real phone call) ends Candy's call: it can't wait in the background.
        action.fulfill()
        if action.isOnHold {
            let id = action.callUUID
            Task { @MainActor in self.endedBySystem(id) }
        }
    }

    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        Task { @MainActor in self.setAudioActive(true) }
    }

    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        Task { @MainActor in self.setAudioActive(false) }
    }
}
