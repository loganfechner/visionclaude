import Foundation
import Combine
import UIKit
import MWDATCore
import MWDATCamera

@MainActor
class RayBanManager: NSObject, ObservableObject, FrameSource {

    // MARK: - FrameSource Protocol

    @Published var latestFrame: Data?
    @Published var latestImage: UIImage?
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var connectionStatus: FrameSourceStatus = .disconnected
    @Published var frameCount: Int = 0

    let sourceType: FrameSourceType = .rayBan

    // MARK: - State

    @Published var glassesName: String = "Not Connected"
    @Published var hasActiveDevice: Bool = false
    @Published var registrationState: String = "unregistered"
    @Published var isRegistered: Bool = false

    // DAT SDK (1.x: DeviceSession -> Camera -> Stream)
    private var deviceSession: DeviceSession?
    private var camera: Camera?
    private var startTask: Task<Void, Never>?
    private var stateToken: AnyListenerToken?
    private var frameToken: AnyListenerToken?
    private var errorToken: AnyListenerToken?
    private var deviceMonitorTask: Task<Void, Never>?
    private var registrationTask: Task<Void, Never>?

    private var frameInterval: TimeInterval = 1.0
    private var jpegQuality: CGFloat = 0.5
    private var lastCaptureTime: Date = .distantPast

    // MARK: - Configuration

    func configure(frameInterval: TimeInterval = 1.0, jpegQuality: CGFloat = 0.5) {
        self.frameInterval = frameInterval
        self.jpegQuality = jpegQuality
    }

    // MARK: - Registration (MUST complete before streaming)

    func startMonitoringRegistration() {
        let wearables = Wearables.shared
        registrationTask = Task { @MainActor in
            for await state in wearables.registrationStateStream() {
                switch state {
                case .registered:
                    self.registrationState = "registered"
                    self.isRegistered = true
                    print("[RayBan] Registration complete")
                case .registering:
                    self.registrationState = "registering"
                    print("[RayBan] Registration in progress...")
                case .available, .unavailable:
                    self.registrationState = "unregistered"
                    self.isRegistered = false
                    print("[RayBan] Not registered")
                @unknown default:
                    break
                }
            }
        }

        // Check current state
        let currentState = wearables.registrationState
        switch currentState {
        case .registered:
            isRegistered = true
            registrationState = "registered"
        case .registering:
            registrationState = "registering"
        case .available, .unavailable:
            registrationState = "unregistered"
        @unknown default:
            break
        }
    }

    func register() async {
        guard !isRegistered else {
            print("[RayBan] Already registered")
            return
        }

        do {
            print("[RayBan] Starting registration with Meta AI...")
            connectionStatus = .connecting
            try await Wearables.shared.startRegistration()
        } catch {
            print("[RayBan] Registration error: \(error)")
            connectionStatus = .error("Registration failed: \(error.localizedDescription)")
        }
    }

    // MARK: - FrameSource Implementation

    func start() throws {
        guard !isRunning else { return }

        // Re-check registration state directly from SDK
        let currentState = Wearables.shared.registrationState
        if currentState == .registered {
            isRegistered = true
            registrationState = "registered"
        }

        guard isRegistered else {
            print("[RayBan] Not registered (state: \(currentState)) — starting registration first")
            connectionStatus = .error("Tap 'Connect Glasses' in Settings to register with Meta AI first")
            Task { await register() }
            return
        }

        teardown()
        connectionStatus = .connecting
        print("[RayBan] Starting device session...")

        let wearables = Wearables.shared
        let selector = AutoDeviceSelector(wearables: wearables)

        // Monitor device availability
        deviceMonitorTask = Task { @MainActor in
            for await device in selector.activeDeviceStream() {
                self.hasActiveDevice = device != nil
                self.glassesName = device != nil ? "Ray-Ban Meta" : "No Device"
                print("[RayBan] Device active: \(device != nil)")
            }
        }

        startTask = Task { @MainActor in
            do {
                let session = try wearables.createSession(deviceSelector: selector)
                self.deviceSession = session
                let states = session.stateStream()
                try session.start()

                // A camera can only be added once the session is started
                var started = false
                for await state in states {
                    print("[RayBan] Session state: \(state)")
                    if state == .started { started = true; break }
                    if state == .stopped { break }
                }
                guard started, !Task.isCancelled else {
                    if !Task.isCancelled { self.connectionStatus = .disconnected }
                    return
                }

                // requestPermission switches to the Meta AI app
                if try await wearables.checkPermissionStatus(.camera) != .granted {
                    guard try await wearables.requestPermission(.camera) == .granted else {
                        self.connectionStatus = .error("Camera permission denied. Grant in Meta AI app.")
                        return
                    }
                }

                // 30fps, high resolution (720x1280); the SDK lowers both if bandwidth is short
                let config = StreamConfiguration(videoCodec: .raw, resolution: .high, frameRate: 30)
                guard let camera = try session.addCamera(config: config) else {
                    self.connectionStatus = .error("Glasses session not ready. Try again.")
                    return
                }
                self.camera = camera
                self.observe(camera.stream)
                camera.stream.start()
            } catch {
                print("[RayBan] Start error: \(error)")
                self.connectionStatus = .error(error.localizedDescription)
            }
        }
    }

    private func observe(_ stream: MWDATCamera.Stream) {
        stateToken = stream.statePublisher.listen { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                print("[RayBan] Stream state: \(state)")
                switch state {
                case .streaming:
                    self.isRunning = true
                    self.connectionStatus = .connected
                case .stopped:
                    self.isRunning = false
                    self.connectionStatus = .disconnected
                default: // waitingForDevice, starting, stopping, paused (tap the temple to resume)
                    self.connectionStatus = .connecting
                }
            }
        }

        frameToken = stream.videoFramePublisher.listen { [weak self] videoFrame in
            Task { @MainActor [weak self] in
                guard let self, let uiImage = videoFrame.makeUIImage() else { return }

                // Always update preview
                self.latestImage = uiImage
                self.frameCount += 1

                // Throttle JPEG for Claude
                let now = Date()
                if now.timeIntervalSince(self.lastCaptureTime) >= self.frameInterval {
                    self.lastCaptureTime = now
                    self.latestFrame = uiImage.jpegData(compressionQuality: self.jpegQuality)
                }
            }
        }

        errorToken = stream.errorPublisher.listen { [weak self] error in
            Task { @MainActor [weak self] in
                print("[RayBan] Stream error: \(error)")
                self?.connectionStatus = .error(error.localizedDescription)
            }
        }
    }

    // Stopping the session cascades to its camera and stream
    private func teardown() {
        startTask?.cancel()
        startTask = nil
        stateToken = nil
        frameToken = nil
        errorToken = nil
        deviceMonitorTask?.cancel()
        deviceMonitorTask = nil
        camera?.stop()
        camera = nil
        deviceSession?.stop()
        deviceSession = nil
    }

    func stop() {
        teardown()
        isRunning = false
        connectionStatus = .disconnected
        latestFrame = nil
        latestImage = nil
        glassesName = "Not Connected"
        hasActiveDevice = false
    }

    func consumeFrame() -> Data? {
        return latestFrame
    }

    func cleanup() {
        stop()
        registrationTask?.cancel()
        registrationTask = nil
    }
}
