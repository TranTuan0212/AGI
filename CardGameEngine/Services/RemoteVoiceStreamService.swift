import Foundation
import AVFoundation
import UIKit

/// Chế độ chống ồn cho luồng Mic iPhone -> Server1 Voice AI
/// - auto: Tự dùng Apple Hardware Voice Isolation nếu đang bật trên mic thân máy; ngược lại dùng Discord DPDFNet2 16kHz trên Server1 (tuyệt đối không lọc kép).
/// - discordServer: Thu sạch từ phần cứng iPhone (.measurement -> 16kHz PCM siêu nhẹ 32KB/s) để Server1 lọc chuẩn Discord (DPDFNet2 16kHz, nhanh gấp đôi CPU).
/// - appleHardware: Bật Hardware VPIO + iOS Voice Isolation ngay trên iPhone rồi gửi 16kHz sạch lên Server1 (bypass lọc ồn lần 2 trên Server).
public enum ServerVoiceDenoiseMode: String, CaseIterable, Identifiable {
    case auto = "auto"
    case discordServer = "discord_server"
    case appleHardware = "apple_hw"

    public var id: String { rawValue }

    public var shortTitle: String {
        switch self {
        case .auto: return "Tự động"
        case .discordServer: return "Discord 16k"
        case .appleHardware: return "Mic Apple"
        }
    }

    public var descriptionVN: String {
        switch self {
        case .auto:
            return "Tự nhận diện: có Tách giọng Apple thì dùng chip Apple; đặt bàn/tai nghe thì tự bật chống ồn Discord 16kHz siêu nhanh trên Server1 (0 lọc kép)."
        case .discordServer:
            return "Thu sạch nguyên bản từ mic iPhone rồi lọc bằng AI chuẩn Discord (DPDFNet2 16kHz) trên Server1. Nhanh gấp đôi, tối ưu đọc nhanh & phòng ồn."
        case .appleHardware:
            return "Tận dụng 100% chống ồn đa-mic & Tách giọng nói phần cứng của iPhone (VPIO), Server1 chỉ giải mã số không ghép chữ."
        }
    }
}

/// RemoteVoiceStreamService: Dùng iPhone làm Micro chuẩn phần cứng, đẩy audio PCM sạch qua WebSocket binary (/ws/voice)
/// lên Server1 để xử lý chống ồn chuẩn Discord + giải mã từng số đọc nhanh (0% ghép chữ Apple).
public class RemoteVoiceStreamService: NSObject, ObservableObject {
    public static let shared = RemoteVoiceStreamService()

    @Published public var isStreaming: Bool = false
    @Published public var isConnected: Bool = false
    @Published public var activeDenoiserTag: String = ""
    @Published public var statusSummary: String = "Chưa bật Mic Server"
    @Published public var currentInputDeviceName: String = "📱 Micro thân máy"
    @Published public var isBluetoothInput: Bool = false
    @Published public var isAppleVoiceIsolationActive: Bool = false
    @Published public var appleMicModeName: String = "Tiêu chuẩn"

    @Published public var denoiseMode: ServerVoiceDenoiseMode {
        didSet {
            guard oldValue != denoiseMode else { return }
            UserDefaults.standard.set(denoiseMode.rawValue, forKey: "server1_voice_denoise_mode")
            if isStreaming {
                restartStreamingPreservingCallbacks()
            }
        }
    }

    /// Chế độ "Chỉ Làm Mic" (khi dùng 2 máy iPhone: máy này chuyên làm Mic đẩy lên Server1, máy kia chạy App Nhập + Web)
    @Published public var isMicOnlyMode: Bool {
        didSet {
            UserDefaults.standard.set(isMicOnlyMode, forKey: "server1_voice_mic_only_mode")
        }
    }

    /// Khóa giọng chủ trên Server (CAM++ tương đương Discord BVC)
    @Published public var isServerOwnerLockEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isServerOwnerLockEnabled, forKey: "server1_voice_owner_lock")
            if isConnected {
                sendConfigUpdate()
            }
        }
    }

    /// Từ đồng âm riêng của từng lá bài đã lưu trên Server1 (key: "1".."13", "__hidden__" -> ["dạ", "da", "gia"...])
    @Published public var serverAliases: [String: [String]] = [:]
    @Published public var isSyncingAliases: Bool = false

    /// Tổng số từ đồng âm riêng đang kích hoạt trên Server1
    public var totalServerAliasWordsCount: Int {
        serverAliases.values.reduce(0) { $0 + $1.count }
    }

    public func aliasesForCard(_ cardValue: String) -> [String] {
        return serverAliases[cardValue] ?? []
    }

    private let serverAliasesCacheKey = "server1_voice_custom_aliases_v1"

    private let audioQueue = DispatchQueue(label: "com.trantuan.server1.remote_voice_stream", qos: .userInteractive)
    private var audioEngine: AVAudioEngine?
    private var isTapInstalled: Bool = false
    private var audioConverter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    private var targetSampleRate: Int = 16000
    private var activeAppleVpio: Bool = false
    private var pcmStaging = Data()
    private var chunkByteSize: Int = 640 // 20ms @ 16kHz Int16 mono (32 KB/s)

    private var urlSession: URLSession?
    private var webSocketTask: URLSessionWebSocketTask?
    private var pingTimer: Timer?
    private var connectTimeoutWorkItem: DispatchWorkItem?
    private var sessionID: UUID = UUID()
    private var activeServerURL: String = ""
    private var activeToken: String = ""
    private var activeRoomId: String = ""
    private var activeSensitivity: String = "balanced"
    private var activeProbeMode: Bool = false
    private var hasReceivedReady: Bool = false
    private var isStoppingIntentionally: Bool = false
    private let ttsMuteLock = NSLock()
    private var isSpeakerTTSMuted: Bool = false
    private var speakerTTSMuteUntil: CFTimeInterval = 0

    /// Tự động gửi khung im lặng lên Server1 khi loa ngoài iPhone đang đọc TTS (+240ms đuôi vang) để không bao giờ dội âm nhảy chữ thừa
    public func setTTSPlaybackActive(_ active: Bool) {
        ttsMuteLock.lock()
        if active {
            isSpeakerTTSMuted = true
        } else {
            isSpeakerTTSMuted = false
            speakerTTSMuteUntil = CFAbsoluteTimeGetCurrent() + 0.24
        }
        ttsMuteLock.unlock()
    }

    private func isSpeakerTTSMutedNow() -> Bool {
        ttsMuteLock.lock()
        let muted = isSpeakerTTSMuted || (CFAbsoluteTimeGetCurrent() < speakerTTSMuteUntil)
        ttsMuteLock.unlock()
        return muted
    }

    // Callbacks
    private var onCardRecognized: ((_ cardValue: String, _ display: String, _ rawWord: String, _ confidence: Int, _ sourceTag: String, _ latencyMs: Double, _ seq: Int, _ voiceSessionId: String) -> Void)?
    private var onProbeWordRecognized: ((_ word: String, _ matchedCard: String?, _ coreCard: String?, _ logProb: Double, _ rms: Float) -> Void)?
    private var onRejectedNoise: ((_ reason: String, _ rms: Float) -> Void)?
    private var onStatusChange: ((_ isRecording: Bool, _ level: Float, _ clarity: String, _ color: String, _ deviceName: String) -> Void)?
    private var onFallbackNeeded: ((_ reason: String) -> Void)?
    /// Callback khi Server1 thông báo đã hiện bảng kết quả -> dừng mic ngay (hỗ trợ cả chế độ 2 máy Chỉ Làm Mic)
    public var onServerStopMicRequested: ((_ message: String) -> Void)?

    /// Kiểm tra thực tế mic đang phát hoặc đang trong quá trình nối WebSocket (tránh bỏ sót stopStreaming do race condition)
    public var isStreamingOrConnecting: Bool {
        return isStreaming || isConnected || webSocketTask != nil || connectTimeoutWorkItem != nil
    }

    private override init() {
        let savedMode = UserDefaults.standard.string(forKey: "server1_voice_denoise_mode") ?? ServerVoiceDenoiseMode.auto.rawValue
        self.denoiseMode = ServerVoiceDenoiseMode(rawValue: savedMode) ?? .auto
        self.isMicOnlyMode = UserDefaults.standard.bool(forKey: "server1_voice_mic_only_mode")
        self.isServerOwnerLockEnabled = false
        super.init()

        loadCachedServerAliases()
        updateAudioInputDevice()
        refreshAppleMicModeStatus()

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateAudioInputDevice()
            self?.refreshAppleMicModeStatus()
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshAppleMicModeStatus()
        }

        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            self?.handleAudioSessionInterruption(note)
        }
    }

    public var activeDenoiserDisplayName: String {
        let tag = activeDenoiserTag.lowercased()
        if tag.contains("dpdfnet4_16k") { return "Discord DFNet4 16k" }
        if tag.contains("dpdfnet2_16k") { return "Discord DFNet 16k" }
        if tag.contains("dpdfnet8") { return "Discord DPDFNet8 48k" }
        if tag.contains("dpdfnet") { return "Discord DFNet 48k" }
        if tag.contains("apple_hw") { return "Mic Apple (VPIO)" }
        if tag.contains("gtcrn") { return "Server GTCRN 16k" }
        return denoiseMode.shortTitle
    }

    public func updateAudioInputDevice() {
        let audioSession = AVAudioSession.sharedInstance()
        let name: String
        var isBT = false
        if let primary = audioSession.currentRoute.inputs.first {
            isBT = (primary.portType == .bluetoothHFP || primary.portType == .bluetoothA2DP || primary.portType == .bluetoothLE)
            name = "\(isBT ? "🎧" : "📱") \(primary.portName)"
        } else if let avail = audioSession.availableInputs?.first {
            isBT = (avail.portType == .bluetoothHFP || avail.portType == .bluetoothA2DP || avail.portType == .bluetoothLE)
            name = "\(isBT ? "🎧" : "📱") \(avail.portName)"
        } else {
            name = "📱 Micro thân máy"
        }
        DispatchQueue.main.async {
            self.isBluetoothInput = isBT
            self.currentInputDeviceName = name
        }
    }

    public func refreshAppleMicModeStatus() {
        let activeMode = AVCaptureDevice.activeMicrophoneMode
        let preferredMode = AVCaptureDevice.preferredMicrophoneMode
        let effective: AVCaptureDevice.MicrophoneMode = (activeMode == .voiceIsolation || preferredMode == .voiceIsolation) ? .voiceIsolation : activeMode
        let isIso = (effective == .voiceIsolation)
        let label: String
        switch effective {
        case .voiceIsolation: label = "Tách giọng nói"
        case .wideSpectrum: label = "Phổ rộng"
        case .standard: label = "Tiêu chuẩn"
        @unknown default: label = "Tiêu chuẩn"
        }
        DispatchQueue.main.async {
            self.isAppleVoiceIsolationActive = isIso
            self.appleMicModeName = label
        }
    }

    public func presentAppleMicrophoneModesUI() {
        let runUI = {
            if self.denoiseMode == .discordServer {
                self.denoiseMode = .appleHardware
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.30) {
                    AVCaptureDevice.showSystemUserInterface(.microphoneModes)
                }
            } else {
                AVCaptureDevice.showSystemUserInterface(.microphoneModes)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.refreshAppleMicModeStatus()
                if self?.isConnected == true { self?.sendConfigUpdate() }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.refreshAppleMicModeStatus()
                if self?.isConnected == true { self?.sendConfigUpdate() }
            }
        }
        if Thread.isMainThread { runUI() } else { DispatchQueue.main.async(execute: runUI) }
    }

    public func startStreaming(
        serverURL: String,
        token: String,
        roomId: String,
        sensitivity: String = "balanced",
        onCardRecognized: @escaping (_ cardValue: String, _ display: String, _ rawWord: String, _ confidence: Int, _ sourceTag: String, _ latencyMs: Double, _ seq: Int, _ voiceSessionId: String) -> Void,
        onRejectedNoise: @escaping (_ reason: String, _ rms: Float) -> Void,
        onStatusChange: @escaping (_ isRecording: Bool, _ level: Float, _ clarity: String, _ color: String, _ deviceName: String) -> Void,
        onFallbackNeeded: @escaping (_ reason: String) -> Void
    ) {
        self.activeServerURL = serverURL
        self.activeToken = token
        self.activeRoomId = roomId
        self.activeSensitivity = sensitivity
        self.activeProbeMode = false
        self.onCardRecognized = onCardRecognized
        self.onProbeWordRecognized = nil
        self.onRejectedNoise = onRejectedNoise
        self.onStatusChange = onStatusChange
        self.onFallbackNeeded = onFallbackNeeded

        startInternal()
    }

    /// Chế độ Học Từ Đồng Âm (đọc 10 lần trên màn hình học từ): stream mic lên Server1 với probeMode=true
    /// để lấy đúng từng từ AI Zipformer-vi nghe ra (vd: "già" -> "già, dạ, da, gia") mà KHÔNG làm nhảy bài trên bàn chơi / Web!
    public func startProbeStreaming(
        serverURL: String,
        token: String,
        roomId: String,
        sensitivity: String = "balanced",
        onProbeWord: @escaping (_ word: String, _ matchedCard: String?, _ coreCard: String?, _ logProb: Double, _ rms: Float) -> Void,
        onStatusChange: @escaping (_ isRecording: Bool, _ level: Float, _ clarity: String, _ color: String, _ deviceName: String) -> Void,
        onError: @escaping (_ reason: String) -> Void
    ) {
        self.activeServerURL = serverURL
        self.activeToken = token
        self.activeRoomId = roomId
        self.activeSensitivity = sensitivity
        self.activeProbeMode = true
        self.onCardRecognized = nil
        self.onProbeWordRecognized = onProbeWord
        self.onRejectedNoise = nil
        self.onStatusChange = onStatusChange
        self.onFallbackNeeded = onError

        startInternal()
    }

    public func stopStreaming() {
        isStoppingIntentionally = true
        sessionID = UUID()
        connectTimeoutWorkItem?.cancel()
        connectTimeoutWorkItem = nil
        pingTimer?.invalidate()
        pingTimer = nil

        audioQueue.async { [weak self] in
            self?.teardownAudioEngineOnQueue()
        }

        teardownWebSocketOnly()
        DispatchQueue.main.async {
            self.isStreaming = false
            self.isConnected = false
            self.statusSummary = "Đã dừng Mic Server"
            self.onStatusChange?(false, 0.0, "⚪ Sẵn sàng", "gray", self.currentInputDeviceName)
        }
    }

    public func sendResetRound() {
        sendJSON(["type": "reset_round"])
    }

    private func restartStreamingPreservingCallbacks() {
        guard !activeServerURL.isEmpty, !activeToken.isEmpty else { return }
        startInternal()
    }

    private func startInternal() {
        isStoppingIntentionally = false
        let currentSession = UUID()
        self.sessionID = currentSession
        self.hasReceivedReady = false
        connectTimeoutWorkItem?.cancel()
        teardownWebSocketOnly()

        refreshAppleMicModeStatus()
        updateAudioInputDevice()

        // Quyết định bật Apple VPIO hay thu 48kHz thô sạch cho Discord DPDFNet2 trên Server1 (0% lọc kép)
        let wantAppleVpio: Bool
        switch denoiseMode {
        case .appleHardware:
            wantAppleVpio = true
        case .discordServer:
            wantAppleVpio = false
        case .auto:
            wantAppleVpio = (isAppleVoiceIsolationActive && !isBluetoothInput)
        }

        self.activeAppleVpio = wantAppleVpio
        // Stream 16kHz Int16 mono (640B/20ms = 32 KB/s) cho cả Apple VPIO lẫn Discord DPDFNet2 16kHz:
        // Nhẹ băng thông gấp 3 lần và CPU Server nhanh gấp đôi 48kHz -> giảm tối đa độ trễ đọc nhanh!
        self.targetSampleRate = 16000
        self.chunkByteSize = (self.targetSampleRate / 50) * 2 // 640 bytes / 20ms @ 16kHz Int16 mono

        openVoiceWebSocket(session: currentSession, wantAppleVpio: wantAppleVpio)

        audioQueue.async { [weak self] in
            self?.startAudioCaptureOnQueue(session: currentSession, enableAppleVpio: wantAppleVpio)
        }

        // Nếu sau 3.8 giây không kết nối được Server Voice Worker -> tự fallback mượt về AI offline trên iPhone!
        let timeoutWork = DispatchWorkItem { [weak self] in
            guard let self = self, self.sessionID == currentSession, !self.isStoppingIntentionally else { return }
            if !self.hasReceivedReady {
                let cb = self.onFallbackNeeded
                self.stopStreaming()
                cb?("Server Voice AI không phản hồi sau 3.8s — tự chuyển AI trên máy.")
            }
        }
        connectTimeoutWorkItem = timeoutWork
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.8, execute: timeoutWork)
    }

    private func openVoiceWebSocket(session: UUID, wantAppleVpio: Bool) {
        var wsBase = AppAuthManager.normalizeURL(activeServerURL)
        if wsBase.hasPrefix("https://") {
            wsBase = "wss://" + wsBase.dropFirst("https://".count)
        } else if wsBase.hasPrefix("http://") {
            wsBase = "ws://" + wsBase.dropFirst("http://".count)
        }

        var comps = URLComponents(string: "\(wsBase)/ws/voice")
        comps?.queryItems = [
            URLQueryItem(name: "token", value: activeToken),
            URLQueryItem(name: "roomId", value: activeRoomId),
            URLQueryItem(name: "sampleRate", value: "\(targetSampleRate)"),
            URLQueryItem(name: "denoiseMode", value: denoiseMode.rawValue),
            URLQueryItem(name: "appleVoiceIsolation", value: wantAppleVpio ? "true" : "false"),
            URLQueryItem(name: "isBluetooth", value: isBluetoothInput ? "true" : "false"),
            URLQueryItem(name: "sensitivity", value: activeSensitivity),
            URLQueryItem(name: "ownerLock", value: "false"),
            URLQueryItem(name: "probeMode", value: activeProbeMode ? "true" : "false"),
            URLQueryItem(name: "deviceName", value: currentInputDeviceName)
        ]

        guard let url = comps?.url else {
            let cb = onFallbackNeeded
            stopStreaming()
            cb?("URL /ws/voice không hợp lệ.")
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 8.0
        request.setValue("Bearer \(activeToken)", forHTTPHeaderField: "Authorization")

        let urlSess = URLSession(configuration: .default, delegate: nil, delegateQueue: OperationQueue.main)
        self.urlSession = urlSess
        let task = urlSess.webSocketTask(with: request)
        self.webSocketTask = task

        DispatchQueue.main.async {
            self.isStreaming = true
            self.isConnected = false
            self.statusSummary = "Đang kết nối Server1 Voice AI..."
        }

        task.resume()
        listenForServerEvents(task: task, session: session)

        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 12.0, repeats: true) { [weak self] _ in
            guard let self = self, self.sessionID == session else { return }
            self.sendJSON(["type": "ping", "t": Int(Date().timeIntervalSince1970 * 1000)])
        }
    }

    private func teardownWebSocketOnly() {
        pingTimer?.invalidate()
        pingTimer = nil
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
    }

    private func listenForServerEvents(task: URLSessionWebSocketTask, session: UUID) {
        task.receive { [weak self] result in
            guard let self = self, self.sessionID == session, !self.isStoppingIntentionally, self.webSocketTask === task else { return }

            switch result {
            case .failure(let error):
                let cb = self.onFallbackNeeded
                self.stopStreaming()
                cb?("Mất nối Server Voice AI (\(error.localizedDescription)) — tự chuyển AI offline.")
            case .success(let message):
                var textPayload: String? = nil
                switch message {
                case .string(let s): textPayload = s
                case .data(let d): textPayload = String(data: d, encoding: .utf8)
                @unknown default: break
                }
                if let text = textPayload {
                    self.handleServerJSON(text, session: session)
                }
                self.listenForServerEvents(task: task, session: session)
            }
        }
    }

    private func handleServerJSON(_ text: String, session: UUID) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }

        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.sessionID == session else { return }

            switch type {
            case "ready", "config_ack":
                self.hasReceivedReady = true
                self.connectTimeoutWorkItem?.cancel()
                self.connectTimeoutWorkItem = nil
                self.isConnected = true
                let denoiser = (json["activeDenoiser"] as? String) ?? self.denoiseMode.rawValue
                self.activeDenoiserTag = denoiser
                self.statusSummary = "🟢 Server1 • \(self.activeDenoiserDisplayName)"
                self.onStatusChange?(true, 0.05, "🟢 \(self.activeDenoiserDisplayName)", "green", self.currentInputDeviceName)

            case "telemetry":
                let rms = Float((json["rms"] as? Double) ?? 0.0)
                let level = min(1.0, max(0.0, rms * 10.0))
                let clarity = (json["clarity"] as? String) ?? "🟢 Đang nghe"
                let color = (json["clarityColor"] as? String) ?? "green"
                if let denoiser = json["activeDenoiser"] as? String, !denoiser.isEmpty {
                    self.activeDenoiserTag = denoiser
                }
                self.onStatusChange?(true, level, clarity, color, self.currentInputDeviceName)

            case "card":
                let cardVal: String
                if let s = json["cardValue"] as? String {
                    cardVal = s
                } else if let n = json["cardValue"] as? Int {
                    cardVal = "\(n)"
                } else {
                    cardVal = ""
                }
                let display = (json["display"] as? String) ?? cardVal
                let rawWord = (json["rawWord"] as? String) ?? display
                let conf = (json["confidence"] as? Int) ?? 95
                let sourceTag = (json["sourceTag"] as? String) ?? "server"
                let latMs = (json["latencyMs"] as? Double) ?? 0.0
                let seq = (json["seq"] as? Int) ?? 0
                let voiceSessionId = (json["voiceSessionId"] as? String) ?? ""
                if !cardVal.isEmpty {
                    self.onCardRecognized?(cardVal, display, rawWord, conf, sourceTag, latMs, seq, voiceSessionId)
                }

            case "probe_word":
                let word = (json["word"] as? String) ?? ""
                let matchedCard = json["matchedCard"] as? String
                let coreCard = json["coreCard"] as? String
                let lp = (json["logProb"] as? Double) ?? -1.0
                let rms = Float((json["rms"] as? Double) ?? 0.0)
                if !word.isEmpty {
                    self.onProbeWordRecognized?(word, matchedCard, coreCard, lp, rms)
                }

            case "rejected":
                let reason = (json["reason"] as? String) ?? "Đã chặn tạp âm"
                let rms = Float((json["rms"] as? Double) ?? 0.0)
                self.onRejectedNoise?(reason, rms)

            case "round_result_stop_mic":
                let msg = (json["message"] as? String) ?? "✅ Đã hiện bảng kết quả - Đã dừng mic"
                self.stopStreaming()
                self.onServerStopMicRequested?(msg)

            case "error":
                let msg = (json["message"] as? String) ?? "Server Voice AI lỗi"
                let cb = self.onFallbackNeeded
                self.stopStreaming()
                cb?(msg)

            default:
                break
            }
        }
    }

    private func sendJSON(_ dict: [String: Any]) {
        guard let task = webSocketTask,
              let data = try? JSONSerialization.data(withJSONObject: dict),
              let str = String(data: data, encoding: .utf8) else {
            return
        }
        task.send(.string(str)) { _ in }
    }

    private func sendConfigUpdate() {
        sendJSON([
            "type": "config",
            "sampleRate": targetSampleRate,
            "denoiseMode": denoiseMode.rawValue,
            "appleVoiceIsolation": activeAppleVpio,
            "isBluetooth": isBluetoothInput,
            "sensitivity": activeSensitivity,
            "ownerLock": isServerOwnerLockEnabled
        ])
    }

    private func sendBinaryPCM(_ chunk: Data, session: UUID) {
        guard !isStoppingIntentionally, sessionID == session, let task = webSocketTask else { return }
        task.send(.data(chunk)) { _ in }
    }

    // MARK: - CoreAudio / AVAudioEngine Hardware Capture
    private func startAudioCaptureOnQueue(session: UUID, enableAppleVpio: Bool) {
        teardownAudioEngineOnQueue()
        pcmStaging.removeAll(keepingCapacity: true)

        let audioSession = AVAudioSession.sharedInstance()
        do {
            // Chế độ Apple HW: .voiceChat + VPIO (kích hoạt đa-mic beamforming & Voice Isolation)
            // Chế độ Discord Server 48kHz: .measurement (âm thanh sạch nguyên bản từ phần cứng mic iPhone, không bị iOS bóp dải tần trước khi gửi cho DPDFNet2 48kHz)
            let mode: AVAudioSession.Mode = enableAppleVpio ? .voiceChat : .measurement
            try audioSession.setCategory(.playAndRecord, mode: mode, options: [.defaultToSpeaker, .allowBluetooth])
            try? audioSession.setPreferredSampleRate(48000.0)
            try? audioSession.setPreferredIOBufferDuration(0.01)
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

            let engine = AVAudioEngine()
            let inputNode = engine.inputNode

            // BẮT BUỘC gọi setVoiceProcessingEnabled TRƯỚC inputNode.outputFormat(forBus: 0) (xem DEBUG_LOG.md)
            var vpioActiveNow = false
            if enableAppleVpio {
                do {
                    try inputNode.setVoiceProcessingEnabled(true)
                    inputNode.isVoiceProcessingBypassed = false
                    inputNode.isVoiceProcessingAGCEnabled = true
                    if #available(iOS 17.0, *) {
                        var duckingConfig = AVAudioVoiceProcessingOtherAudioDuckingConfiguration()
                        duckingConfig.duckingLevel = .min
                        inputNode.voiceProcessingOtherAudioDuckingConfiguration = duckingConfig
                    }
                    vpioActiveNow = true
                } catch {
                    vpioActiveNow = false
                }
            }

            let hwFormat = inputNode.outputFormat(forBus: 0)
            guard hwFormat.sampleRate > 0 && hwFormat.channelCount > 0 else {
                throw NSError(domain: "RemoteVoiceStream", code: -1, userInfo: [NSLocalizedDescriptionKey: "Định dạng micro không hợp lệ"])
            }

            guard let dstFormat = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: Double(targetSampleRate),
                channels: 1,
                interleaved: true
            ), let converter = AVAudioConverter(from: hwFormat, to: dstFormat) else {
                throw NSError(domain: "RemoteVoiceStream", code: -2, userInfo: [NSLocalizedDescriptionKey: "Không khởi tạo được bộ chuyển đổi PCM"])
            }

            self.targetFormat = dstFormat
            self.audioConverter = converter
            self.audioEngine = engine
            self.activeAppleVpio = vpioActiveNow

            let tapBufferSize: AVAudioFrameCount = (hwFormat.sampleRate > 24000) ? 960 : 320
            inputNode.installTap(onBus: 0, bufferSize: tapBufferSize, format: hwFormat) { [weak self] buffer, _ in
                self?.handleTapBuffer(buffer, session: session)
            }
            self.isTapInstalled = true

            engine.prepare()
            try engine.start()

            DispatchQueue.main.async {
                self.updateAudioInputDevice()
                self.refreshAppleMicModeStatus()
            }
        } catch {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.sessionID == session else { return }
                let cb = self.onFallbackNeeded
                self.stopStreaming()
                cb?("Lỗi mở Micro iPhone: \(error.localizedDescription)")
            }
        }
    }

    private func teardownAudioEngineOnQueue() {
        if let engine = audioEngine {
            if isTapInstalled {
                engine.inputNode.removeTap(onBus: 0)
                isTapInstalled = false
            }
            if engine.isRunning {
                engine.stop()
            }
            engine.reset()
        }
        audioEngine = nil
        audioConverter = nil
        targetFormat = nil
        pcmStaging.removeAll(keepingCapacity: false)
    }

    private func handleTapBuffer(_ buffer: AVAudioPCMBuffer, session: UUID) {
        audioQueue.async { [weak self] in
            guard let self = self,
                  self.sessionID == session,
                  !self.isStoppingIntentionally,
                  let converter = self.audioConverter,
                  let dstFormat = self.targetFormat else {
                return
            }

            let ratio = dstFormat.sampleRate / max(1.0, buffer.format.sampleRate)
            let outCapacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 32
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: dstFormat, frameCapacity: outCapacity) else {
                return
            }

            var didSupply = false
            var convError: NSError? = nil
            let status = converter.convert(to: outBuf, error: &convError) { _, outStatus in
                if didSupply {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                didSupply = true
                outStatus.pointee = .haveData
                return buffer
            }

            guard status != .error, convError == nil, outBuf.frameLength > 0,
                  let int16Ptr = outBuf.int16ChannelData?[0] else {
                return
            }

            let byteCount = Int(outBuf.frameLength) * MemoryLayout<Int16>.size
            let chunkData = Data(bytes: int16Ptr, count: byteCount)
            self.pcmStaging.append(chunkData)

            while self.pcmStaging.count >= self.chunkByteSize {
                let packet = self.pcmStaging.prefix(self.chunkByteSize)
                self.pcmStaging.removeFirst(self.chunkByteSize)
                if self.isSpeakerTTSMutedNow() {
                    self.sendBinaryPCM(Data(count: self.chunkByteSize), session: session)
                } else {
                    self.sendBinaryPCM(Data(packet), session: session)
                }
            }
        }
    }

    private func handleAudioSessionInterruption(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let typeRaw = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
            return
        }
        if type == .ended {
            let optionsRaw = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
            if options.contains(.shouldResume) && isStreaming && !isStoppingIntentionally {
                restartStreamingPreservingCallbacks()
            }
        }
    }

    // MARK: - Server1 Custom Card Homophones Sync (/api/voice/aliases)
    private func loadCachedServerAliases() {
        guard let data = UserDefaults.standard.data(forKey: serverAliasesCacheKey),
              let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            return
        }
        self.serverAliases = decoded
    }

    public func applyServerAliasesPayload(_ map: [String: [String]]) {
        let saveWork = {
            self.serverAliases = map
            if let data = try? JSONEncoder().encode(map) {
                UserDefaults.standard.set(data, forKey: self.serverAliasesCacheKey)
            }
        }
        if Thread.isMainThread { saveWork() } else { DispatchQueue.main.async(execute: saveWork) }
    }

    public func fetchServerAliases(completion: ((Bool) -> Void)? = nil) {
        let auth = AppAuthManager.shared
        let base = AppAuthManager.normalizeURL(auth.serverURL)
        guard auth.isAuthenticated, let token = auth.authToken, !token.isEmpty,
              let url = URL(string: "\(base)/api/voice/aliases") else {
            completion?(false)
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 6.0
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            guard let self = self, error == nil,
                  let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ok = json["ok"] as? Bool, ok,
                  let rawAliases = json["aliases"] as? [String: [String]] else {
                DispatchQueue.main.async { completion?(false) }
                return
            }
            DispatchQueue.main.async {
                self.applyServerAliasesPayload(rawAliases)
                completion?(true)
            }
        }.resume()
    }

    public func saveServerAliases(cardValue: String, words: [String], completion: @escaping (Bool, String) -> Void) {
        let auth = AppAuthManager.shared
        let base = AppAuthManager.normalizeURL(auth.serverURL)
        guard auth.isAuthenticated, let token = auth.authToken, !token.isEmpty,
              let url = URL(string: "\(base)/api/voice/aliases") else {
            completion(false, "Chưa đăng nhập Server1.")
            return
        }
        let body: [String: Any] = [
            "cardValue": cardValue,
            "words": words,
            "merge": true
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else {
            completion(false, "Dữ liệu từ đồng âm không hợp lệ.")
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 8.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = bodyData

        DispatchQueue.main.async { self.isSyncingAliases = true }
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                self?.isSyncingAliases = false
                if let error = error {
                    completion(false, "Lỗi mạng: \(error.localizedDescription)")
                    return
                }
                guard let http = response as? HTTPURLResponse,
                      let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    completion(false, "Server1 không phản hồi hợp lệ.")
                    return
                }
                if http.statusCode == 200, let ok = json["ok"] as? Bool, ok,
                   let rawAliases = json["aliases"] as? [String: [String]] {
                    self?.applyServerAliasesPayload(rawAliases)
                    let cnt = (json["wordCount"] as? Int) ?? rawAliases.values.reduce(0) { $0 + $1.count }
                    completion(true, "✅ Đã lưu lên Server1 (\(cnt) từ đồng âm đang hoạt động)!")
                } else {
                    let msg = (json["error"] as? String) ?? "Lỗi HTTP \(http.statusCode)"
                    completion(false, "⚠️ \(msg)")
                }
            }
        }.resume()
    }

    public func deleteServerAliases(cardValue: String? = nil, completion: @escaping (Bool, String) -> Void) {
        let auth = AppAuthManager.shared
        let base = AppAuthManager.normalizeURL(auth.serverURL)
        var urlStr = "\(base)/api/voice/aliases"
        if let cv = cardValue, let enc = cv.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            urlStr += "?cardValue=\(enc)"
        }
        guard auth.isAuthenticated, let token = auth.authToken, !token.isEmpty,
              let url = URL(string: urlStr) else {
            completion(false, "Chưa đăng nhập Server1.")
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.timeoutInterval = 6.0
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        DispatchQueue.main.async { self.isSyncingAliases = true }
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                self?.isSyncingAliases = false
                if let error = error {
                    completion(false, "Lỗi mạng: \(error.localizedDescription)")
                    return
                }
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      let data = data,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let rawAliases = json["aliases"] as? [String: [String]] else {
                    completion(false, "Không xóa được từ đồng âm trên Server1.")
                    return
                }
                self?.applyServerAliasesPayload(rawAliases)
                completion(true, "Đã xóa từ đồng âm trên Server1.")
            }
        }.resume()
    }
}
