import Foundation
import AVFoundation
import Accelerate
import QuartzCore

/// 14 nhãn lá bài hỗ trợ cho AI Tự Train Giọng Nói Cá Nhân (A, 2..10, J, Q, K, Ẩn)
public enum PersonalVoiceCardLabel: String, CaseIterable, Codable, Identifiable {
    case ace = "A"
    case two = "2"
    case three = "3"
    case four = "4"
    case five = "5"
    case six = "6"
    case seven = "7"
    case eight = "8"
    case nine = "9"
    case ten = "10"
    case jack = "J"
    case queen = "Q"
    case king = "K"
    case hidden = "HIDDEN"
    
    public var id: String { rawValue }
    
    public var displaySymbol: String {
        switch self {
        case .hidden: return "Ẩn"
        default: return rawValue
        }
    }
    
    public var rank: Rank? {
        switch self {
        case .ace: return .ace
        case .two: return .two
        case .three: return .three
        case .four: return .four
        case .five: return .five
        case .six: return .six
        case .seven: return .seven
        case .eight: return .eight
        case .nine: return .nine
        case .ten: return .ten
        case .jack: return .jack
        case .queen: return .queen
        case .king: return .king
        case .hidden: return nil
        }
    }
    
    public var isHidden: Bool { self == .hidden }
    
    public var antiITNTip: String {
        switch self {
        case .ace: return "Xì / Át / Một"
        case .two: return "Heo / Hai"
        case .three: return "Ba"
        case .four: return "Tư / Bốn"
        case .five: return "Năm / Lăm"
        case .six: return "Sáu"
        case .seven: return "Bảy"
        case .eight: return "Tám"
        case .nine: return "Chín"
        case .ten: return "Chục / Mười"
        case .jack: return "Bồi / Ri"
        case .queen: return "Đầm / Quy"
        case .king: return "Già / Ca"
        case .hidden: return "Không / Bỏ"
        }
    }
}

public enum PersonalAISensitivity: Int, CaseIterable, Identifiable {
    case strict = 0
    case balanced = 1
    case sensitive = 2
    
    public var id: Int { rawValue }
    
    public var title: String {
        switch self {
        case .strict: return "Chặt (Chống ồn cao)"
        case .balanced: return "Cân bằng (Khuyên dùng)"
        case .sensitive: return "Nhạy (Phòng êm)"
        }
    }
    
    /// Ngưỡng khoảng cách Symmetric DTW chuẩn hóa tối đa được chấp nhận (nhỏ hơn = càng giống mẫu gốc)
    public var maxAcceptedDistance: Float {
        switch self {
        case .strict: return 0.48
        case .balanced: return 0.56
        case .sensitive: return 0.66
        }
    }
}

/// Một mẫu giọng nói đã trích xuất thành chuỗi vector đặc trưng 28 chiều (13 MFCC + 13 Delta-MFCC + Pitch + Energy)
private struct VoiceFeatureTemplate: Codable {
    let id: String
    let label: PersonalVoiceCardLabel
    let frameCount: Int
    let featureDim: Int
    let data: [Float] // phẳng hóa: frameCount * featureDim
    let createdAt: TimeInterval
}

private struct PersonalVoiceTemplateStore: Codable {
    let version: Int
    let templates: [VoiceFeatureTemplate]
}

/// Engine AI Tự Train Giọng Nói Cá Nhân 100% thuần Swift + Apple Accelerate (vDSP):
/// - Không cần mạng, 0MB thư viện ngoài, 0% ghép chữ/ghép số (mỗi âm tiết phân loại độc lập ~70–100ms).
/// - Trích xuất 28 đặc trưng chuyên cho tiếng Việt có thanh điệu (13 MFCC + 13 Δ-MFCC + Pitch F0 + Log-Energy + CMVN).
/// - So khớp Constrained DTW (Sakoe-Chiba) + bỏ phiếu Top-2 mẫu + ngưỡng từ chối tạp âm (OOV rejection).
public final class PersonalVoiceAIService: ObservableObject {
    @Published public var isRecording: Bool = false
    @Published public var isTrainingMode: Bool = false
    @Published public var audioLevel: Float = 0.0
    @Published public var clarityStatus: String = "⚪ Sẵn sàng"
    @Published public var clarityColor: String = "gray"
    @Published public var currentInputDeviceName: String = "📱 Micro thân máy"
    @Published public var sampleCounts: [PersonalVoiceCardLabel: Int] = [:]
    @Published public var totalSamplesCount: Int = 0
    @Published public var trainedLabelsCount: Int = 0
    @Published public var lastPredictedLabel: PersonalVoiceCardLabel? = nil
    @Published public var lastConfidence: Int = 0
    @Published public var lastDistance: Float = 0.0
    @Published public var lastStatusMessage: String = ""
    @Published public var sensitivity: PersonalAISensitivity {
        didSet {
            UserDefaults.standard.set(sensitivity.rawValue, forKey: "personal_voice_ai_sensitivity")
        }
    }
    
    // Constants cho DSP 16kHz
    private let targetSampleRate: Double = 16000.0
    private let frameSize: Int = 400       // 25ms @ 16kHz
    private let hopSize: Int = 160         // 10ms @ 16kHz
    private let fftSize: Int = 512         // 2^9
    private let fftLog2N: vDSP_Length = 9
    private let numMelBands: Int = 26
    private let numMFCC: Int = 13
    private let featureDim: Int = 28       // 13 MFCC + 13 Delta + 1 Pitch + 1 Energy
    private let maxTemplateFrames: Int = 44
    
    private var fftSetup: FFTSetup?
    private var hammingWindow: [Float] = []
    private var melFilters: [[(bin: Int, weight: Float)]] = []
    private var dctMatrix: [[Float]] = []
    private var featureWeights: [Float] = []
    private var totalFeatureWeight: Float = 1.0
    
    // Templates lưu trong RAM (bảo vệ bằng templateLock) và file JSON trong Documents
    private let templateLock = NSLock()
    private var templatesByLabel: [PersonalVoiceCardLabel: [VoiceFeatureTemplate]] = [:]
    private let storageFileName = "personal_voice_ai_templates_v1.json"
    
    // Hardware Audio Engine & Endpoint State
    private var audioEngine: AVAudioEngine?
    private var isTapInstalled: Bool = false
    private let audioLock = NSLock()
    private var isAcceptingAudio: Bool = false
    private var sessionID: UUID = UUID()
    private var lastRmsUpdateTime: CFTimeInterval = 0
    
    // Bộ cắt âm tiết (Endpoint Detector) trên luồng 16kHz
    private var resampleRemainder48k: [Float] = []
    private var pendingResampled16k: [Float] = []
    private var preRollSamples: [Float] = []
    private let preRollLimit: Int = 800    // 50ms @ 16kHz giữ trọn phụ âm đầu
    private var noiseFloorRms: Float = 0.0020
    private var inSpeech: Bool = false
    private var consecutiveSpeechFrames: Int = 0
    private var quietFramesInSpeech: Int = 0
    private var utteranceSamples: [Float] = []
    private var utterancePeakRms: Float = 0.0
    private var activeSilenceFramesToEnd: Int = 7 // 70ms cho live, 140ms cho train
    private var isSpeakerTTSMuted: Bool = false
    private var speakerTTSMuteUntil: CFTimeInterval = 0
    
    // Processing queue tách biệt hoàn toàn khỏi CoreAudio tap
    private let processingQueue = DispatchQueue(label: "com.trantuan.personalVoiceAI.dsp", qos: .userInitiated)
    
    // Callbacks hiện tại
    private var currentTrainingLabel: PersonalVoiceCardLabel? = nil
    private var onTrainingSampleCaptured: ((Bool, String) -> Void)? = nil
    private var onCardRecognized: ((PersonalVoiceCardLabel, Int, Float) -> Void)? = nil
    private var onRejectedNoise: ((Float, Float) -> Void)? = nil
    private var onExternalStatusSync: ((Bool, Float, String, String, String) -> Void)? = nil
    private var onErrorCallback: ((String) -> Void)? = nil
    
    private var routeChangeObserver: NSObjectProtocol?
    
    public init() {
        let savedSens = UserDefaults.standard.object(forKey: "personal_voice_ai_sensitivity") as? Int ?? PersonalAISensitivity.balanced.rawValue
        self.sensitivity = PersonalAISensitivity(rawValue: savedSens) ?? .balanced
        
        self.fftSetup = vDSP_create_fftsetup(fftLog2N, FFTRadix(kFFTRadix2))
        buildDSPMatrices()
        loadTemplatesFromDisk()
        updateAudioInputDevice()
        
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateAudioInputDevice()
        }
    }
    
    deinit {
        if let observer = routeChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let setup = fftSetup {
            vDSP_destroy_fftsetup(setup)
        }
    }
    
    // MARK: - DSP Matrix Precomputation
    private func buildDSPMatrices() {
        // 1. Hamming window 400 mẫu
        hammingWindow = (0..<frameSize).map { i in
            let angle = 2.0 * Float.pi * Float(i) / Float(frameSize - 1)
            return 0.54 - 0.46 * cos(angle)
        }
        
        // 2. Mel Filterbank 26 băng từ 80Hz đến 7600Hz
        func hzToMel(_ hz: Float) -> Float { 2595.0 * log10(1.0 + hz / 700.0) }
        func melToHz(_ mel: Float) -> Float { 700.0 * (pow(10.0, mel / 2595.0) - 1.0) }
        
        let lowMel = hzToMel(80.0)
        let highMel = hzToMel(7600.0)
        let melPoints = (0..<(numMelBands + 2)).map { i in
            lowMel + (highMel - lowMel) * Float(i) / Float(numMelBands + 1)
        }
        let hzPoints = melPoints.map { melToHz($0) }
        let halfFFT = fftSize / 2
        let binPoints = hzPoints.map { hz -> Int in
            let bin = Int(floor(Double(fftSize + 1) * Double(hz) / targetSampleRate))
            return min(halfFFT - 1, max(0, bin))
        }
        
        melFilters = []
        for m in 1...numMelBands {
            let left = binPoints[m - 1]
            let center = binPoints[m]
            let right = binPoints[m + 1]
            var entries: [(bin: Int, weight: Float)] = []
            if center > left {
                for b in left..<center {
                    let w = Float(b - left) / Float(center - left)
                    if w > 0 { entries.append((b, w)) }
                }
            }
            if right > center {
                for b in center...right {
                    let w = Float(right - b) / Float(right - center)
                    if w > 0 { entries.append((b, w)) }
                }
            }
            if entries.isEmpty && center < halfFFT {
                entries.append((center, 1.0))
            }
            melFilters.append(entries)
        }
        
        // 3. DCT-II Matrix (13 hệ số c1..c13 x 26 băng Mel)
        let scale = sqrt(2.0 / Float(numMelBands))
        dctMatrix = (1...numMFCC).map { k in
            (0..<numMelBands).map { n in
                scale * cos(Float.pi * Float(k) * (Float(n) + 0.5) / Float(numMelBands))
            }
        }
        
        // 4. Trọng số 28 đặc trưng chuyên cho tiếng Việt đơn âm tiết:
        //    - MFCC c1..c6 (1.2): hình dáng nguyên âm & formant F1/F2
        //    - MFCC c7..c13 (0.8): chi tiết phụ âm đầu/cuối
        //    - Delta-MFCC (0.65): chuyển tiếp âm vị
        //    - Pitch F0 contour (4.5): phân biệt 6 thanh điệu tiếng Việt (ngang/sắc/huyền/hỏi/nặng)
        //    - Log-Energy contour (0.6): nhịp năng lượng đóng/mở âm tiết
        var w = [Float](repeating: 0.8, count: featureDim)
        for i in 0..<6 { w[i] = 1.2 }
        for i in 6..<numMFCC { w[i] = 0.8 }
        for i in numMFCC..<(numMFCC * 2) { w[i] = 0.65 }
        w[26] = 4.5
        w[27] = 0.6
        featureWeights = w
        totalFeatureWeight = w.reduce(0, +)
    }
    
    // MARK: - Device Info & Permissions
    public func updateAudioInputDevice() {
        let audioSession = AVAudioSession.sharedInstance()
        let name: String
        if let primary = audioSession.currentRoute.inputs.first {
            let isBT = (primary.portType == .bluetoothHFP || primary.portType == .bluetoothA2DP || primary.portType == .bluetoothLE)
            name = "\(isBT ? "🎧" : "📱") \(primary.portName)"
        } else if let available = audioSession.availableInputs?.first {
            let isBT = (available.portType == .bluetoothHFP || available.portType == .bluetoothA2DP || available.portType == .bluetoothLE)
            name = "\(isBT ? "🎧" : "📱") \(available.portName)"
        } else {
            name = "📱 Micro thân máy"
        }
        DispatchQueue.main.async {
            self.currentInputDeviceName = name
        }
    }
    
    public func requestMicrophonePermission(completion: @escaping (Bool) -> Void) {
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            DispatchQueue.main.async {
                completion(granted)
            }
        }
    }
    
    // MARK: - Template Storage & Management
    private func storageURL() -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent(storageFileName)
    }
    
    private func loadTemplatesFromDisk() {
        guard let url = storageURL(), let data = try? Data(contentsOf: url) else {
            refreshPublishedCounts()
            return
        }
        if let store = try? JSONDecoder().decode(PersonalVoiceTemplateStore.self, from: data) {
            templateLock.lock()
            templatesByLabel.removeAll()
            for t in store.templates where t.featureDim == featureDim && t.data.count == t.frameCount * t.featureDim {
                templatesByLabel[t.label, default: []].append(t)
            }
            templateLock.unlock()
        }
        refreshPublishedCounts()
    }
    
    private func saveTemplatesToDisk() {
        templateLock.lock()
        let allTemplates = templatesByLabel.values.flatMap { $0 }
        templateLock.unlock()
        
        guard let url = storageURL() else { return }
        let store = PersonalVoiceTemplateStore(version: 1, templates: allTemplates)
        if let encoded = try? JSONEncoder().encode(store) {
            try? encoded.write(to: url, options: .atomic)
        }
    }
    
    private func refreshPublishedCounts() {
        templateLock.lock()
        var counts: [PersonalVoiceCardLabel: Int] = [:]
        var total = 0
        var trainedLabels = 0
        for label in PersonalVoiceCardLabel.allCases {
            let c = templatesByLabel[label]?.count ?? 0
            counts[label] = c
            total += c
            if c > 0 { trainedLabels += 1 }
        }
        templateLock.unlock()
        
        let apply = {
            self.sampleCounts = counts
            self.totalSamplesCount = total
            self.trainedLabelsCount = trainedLabels
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }
    
    public func sampleCount(for label: PersonalVoiceCardLabel) -> Int {
        sampleCounts[label] ?? 0
    }
    
    public func clearTemplates(for label: PersonalVoiceCardLabel) {
        templateLock.lock()
        templatesByLabel[label] = []
        templateLock.unlock()
        saveTemplatesToDisk()
        refreshPublishedCounts()
    }
    
    public func removeLastTemplate(for label: PersonalVoiceCardLabel) {
        templateLock.lock()
        if var list = templatesByLabel[label], !list.isEmpty {
            list.removeLast()
            templatesByLabel[label] = list
        }
        templateLock.unlock()
        saveTemplatesToDisk()
        refreshPublishedCounts()
    }
    
    public func clearAllTemplates() {
        templateLock.lock()
        templatesByLabel.removeAll()
        templateLock.unlock()
        saveTemplatesToDisk()
        refreshPublishedCounts()
    }
    
    // MARK: - Start / Stop Recording (Training & Live)
    public func startTrainingCapture(
        for label: PersonalVoiceCardLabel,
        onSampleCaptured: @escaping (Bool, String) -> Void,
        onError: ((String) -> Void)? = nil
    ) {
        stopRecording()
        self.currentTrainingLabel = label
        self.onTrainingSampleCaptured = onSampleCaptured
        self.onCardRecognized = nil
        self.onRejectedNoise = nil
        self.onExternalStatusSync = nil
        self.onErrorCallback = onError
        self.activeSilenceFramesToEnd = 13 // 130ms để thu trọn đuôi mẫu chuẩn nhất
        DispatchQueue.main.async {
            self.isTrainingMode = true
            self.lastStatusMessage = "🎙️ Hãy đọc rõ \"\(label.displaySymbol)\" (nên thu 4–5 lần)..."
        }
        startAudioEngineInternal()
    }
    
    public func startLiveRecognition(
        onCardRecognized: @escaping (PersonalVoiceCardLabel, Int, Float) -> Void,
        onRejectedNoise: ((Float, Float) -> Void)? = nil,
        onStatusChange: ((Bool, Float, String, String, String) -> Void)? = nil,
        onError: ((String) -> Void)? = nil
    ) {
        stopRecording()
        guard totalSamplesCount > 0 else {
            let msg = "Chưa có mẫu giọng AI Tự Train. Hãy vào Cài đặt → Train AI Giọng Nói để thu mẫu trước."
            onError?(msg)
            return
        }
        self.currentTrainingLabel = nil
        self.onTrainingSampleCaptured = nil
        self.onCardRecognized = onCardRecognized
        self.onRejectedNoise = onRejectedNoise
        self.onExternalStatusSync = onStatusChange
        self.onErrorCallback = onError
        self.activeSilenceFramesToEnd = 7 // 70ms im lặng -> phản hồi siêu nhanh ~80–100ms!
        DispatchQueue.main.async {
            self.isTrainingMode = false
            self.lastStatusMessage = "🧠 AI Tự Train đang nghe..."
        }
        startAudioEngineInternal()
    }
    
    /// Chặn tạm thời bộ phát hiện âm tiết khi TTS đang phát ra loa ngoài (không phải tai nghe) để tránh dội mic 100%
    public func setTTSPlaybackActive(_ active: Bool) {
        audioLock.lock()
        isSpeakerTTSMuted = active
        if active {
            pendingResampled16k.removeAll(keepingCapacity: true)
            preRollSamples.removeAll(keepingCapacity: true)
            utteranceSamples.removeAll(keepingCapacity: true)
            inSpeech = false
            consecutiveSpeechFrames = 0
            quietFramesInSpeech = 0
            utterancePeakRms = 0.0
        } else {
            speakerTTSMuteUntil = CACurrentMediaTime() + 0.14
        }
        audioLock.unlock()
    }
    
    public func stopRecording() {
        audioLock.lock()
        isAcceptingAudio = false
        isSpeakerTTSMuted = false
        speakerTTSMuteUntil = 0
        resampleRemainder48k.removeAll(keepingCapacity: false)
        pendingResampled16k.removeAll(keepingCapacity: false)
        preRollSamples.removeAll(keepingCapacity: false)
        utteranceSamples.removeAll(keepingCapacity: false)
        inSpeech = false
        consecutiveSpeechFrames = 0
        quietFramesInSpeech = 0
        utterancePeakRms = 0.0
        audioLock.unlock()
        
        let deadSession = UUID()
        sessionID = deadSession
        
        let syncCb = self.onExternalStatusSync
        let devName = self.currentInputDeviceName
        self.currentTrainingLabel = nil
        self.onTrainingSampleCaptured = nil
        self.onCardRecognized = nil
        self.onRejectedNoise = nil
        self.onExternalStatusSync = nil
        self.onErrorCallback = nil
        
        DispatchQueue.main.async {
            self.isRecording = false
            self.isTrainingMode = false
            self.audioLevel = 0.0
            self.clarityStatus = "⚪ Sẵn sàng"
            self.clarityColor = "gray"
        }
        syncCb?(false, 0.0, "⚪ Sẵn sàng", "gray", devName)
        
        let engineToStop = self.audioEngine
        let wasTap = self.isTapInstalled
        self.audioEngine = nil
        self.isTapInstalled = false
        
        if let engine = engineToStop {
            if wasTap {
                _ = ObjcTryCatch({
                    engine.inputNode.removeTap(onBus: 0)
                }, nil)
            }
            if engine.isRunning {
                engine.stop()
            }
        }
    }
    
    private func startAudioEngineInternal() {
        let audioSession = AVAudioSession.sharedInstance()
        if audioSession.recordPermission == .denied {
            let msg = "Quyền micro bị từ chối. Vui lòng bật Micro trong Cài đặt iPhone."
            onErrorCallback?(msg)
            return
        }
        
        let activeSession = UUID()
        self.sessionID = activeSession
        
        do {
            // Dùng .voiceChat bật chống ồn phần cứng 3-mic + AGC giống Apple Speech để đồng đều giữa mọi iPhone
            try audioSession.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth])
            try? audioSession.setPreferredSampleRate(16000.0)
            try? audioSession.setPreferredIOBufferDuration(0.005)
            
            if let availableInputs = audioSession.availableInputs {
                if let bt = availableInputs.first(where: { $0.portType == .bluetoothHFP || $0.portType == .bluetoothLE }) {
                    try? audioSession.setPreferredInput(bt)
                }
            }
            
            do {
                try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
            } catch {
                usleep(50000)
                try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
            }
            self.updateAudioInputDevice()
            
            let engine = AVAudioEngine()
            self.audioEngine = engine
            let inputNode = engine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0 else {
                onErrorCallback?("Không tìm thấy thiết bị thu âm hợp lệ.")
                stopRecording()
                return
            }
            
            audioLock.lock()
            isSpeakerTTSMuted = false
            speakerTTSMuteUntil = 0
            resampleRemainder48k.removeAll(keepingCapacity: true)
            pendingResampled16k.removeAll(keepingCapacity: true)
            preRollSamples.removeAll(keepingCapacity: true)
            utteranceSamples.removeAll(keepingCapacity: true)
            noiseFloorRms = 0.0020
            inSpeech = false
            consecutiveSpeechFrames = 0
            quietFramesInSpeech = 0
            utterancePeakRms = 0.0
            isAcceptingAudio = true
            audioLock.unlock()
            
            inputNode.installTap(onBus: 0, bufferSize: 512, format: format) { [weak self] buffer, _ in
                guard let self = self else { return }
                self.handleAudioTapBuffer(buffer, session: activeSession)
            }
            self.isTapInstalled = true
            
            engine.prepare()
            try engine.start()
            
            let devName = self.currentInputDeviceName
            let syncCb = self.onExternalStatusSync
            DispatchQueue.main.async {
                self.isRecording = true
                self.clarityStatus = "⚪ Đang chờ tiếng..."
                self.clarityColor = "gray"
            }
            syncCb?(true, 0.0, "⚪ Đang chờ tiếng...", "gray", devName)
            
        } catch {
            let msg = "Lỗi khởi động mic AI Tự Train: \(error.localizedDescription)"
            onErrorCallback?(msg)
            stopRecording()
        }
    }
    
    // MARK: - Real-Time Tap Resampling & Adaptive Syllable Endpointing
    private func handleAudioTapBuffer(_ buffer: AVAudioPCMBuffer, session: UUID) {
        guard let channelData = buffer.floatChannelData?[0] else { return }
        let frameLength = Int(buffer.frameLength)
        let inputRate = buffer.format.sampleRate
        guard frameLength > 0, inputRate > 0 else { return }
        
        // Tính RMS tức thì cho UI
        var sumSq: Float = 0
        vDSP_svesq(channelData, 1, &sumSq, vDSP_Length(frameLength))
        let currentRms = sqrt(sumSq / Float(frameLength))
        
        let now = CACurrentMediaTime()
        if now - self.lastRmsUpdateTime > 0.08 {
            self.lastRmsUpdateTime = now
            let status: String
            let color: String
            if currentRms > 0.05 {
                status = "🟢 Nghe rất rõ ▂▃▅"
                color = "green"
            } else if currentRms > 0.012 {
                status = "🟡 Hơi nhỏ ▂_ _"
                color = "yellow"
            } else {
                status = "⚪ Đang chờ tiếng..."
                color = "gray"
            }
            let syncCb = self.onExternalStatusSync
            let devName = self.currentInputDeviceName
            DispatchQueue.main.async {
                guard self.isRecording, self.sessionID == session else { return }
                self.audioLevel = currentRms
                self.clarityStatus = status
                self.clarityColor = color
            }
            syncCb?(true, currentRms, status, color, devName)
        }
        
        // Resample liền mạch về 16kHz mono (48kHz giữ dư 0..2 mẫu giữa các buffer để không bị đứt pha; rate khác nội suy tuyến tính)
        let rawInput = Array(UnsafeBufferPointer(start: channelData, count: frameLength))
        var completedUtterances: [([Float], Float, Float)] = []
        
        audioLock.lock()
        guard isAcceptingAudio, self.sessionID == session else {
            audioLock.unlock()
            return
        }
        if isSpeakerTTSMuted || now < speakerTTSMuteUntil {
            audioLock.unlock()
            return
        }
        
        let samples16k: [Float]
        if abs(inputRate - targetSampleRate) < 1.0 {
            samples16k = rawInput
        } else if abs(inputRate - 48000.0) < 1.0 {
            let combined: [Float]
            if resampleRemainder48k.isEmpty {
                combined = rawInput
            } else {
                combined = resampleRemainder48k + rawInput
            }
            let outCount = combined.count / 3
            let used = outCount * 3
            var out = [Float](repeating: 0, count: outCount)
            for i in 0..<outCount {
                let b = i * 3
                out[i] = (combined[b] + combined[b + 1] + combined[b + 2]) * (1.0 / 3.0)
            }
            resampleRemainder48k = used < combined.count ? Array(combined[used...]) : []
            samples16k = out
        } else {
            let ratio = inputRate / targetSampleRate
            let outCount = max(1, Int(Double(frameLength) / ratio))
            var out = [Float](repeating: 0, count: outCount)
            for i in 0..<outCount {
                let pos = Double(i) * ratio
                let idx = Int(pos)
                let frac = Float(pos - Double(idx))
                let s0 = rawInput[min(idx, frameLength - 1)]
                let s1 = rawInput[min(idx + 1, frameLength - 1)]
                out[i] = s0 + (s1 - s0) * frac
            }
            samples16k = out
        }
        
        pendingResampled16k.append(contentsOf: samples16k)
        
        // Xử lý từng lát 10ms (160 mẫu @ 16kHz)
        while pendingResampled16k.count >= hopSize {
            let slice = Array(pendingResampled16k.prefix(hopSize))
            pendingResampled16k.removeFirst(hopSize)
            
            var sq: Float = 0
            for s in slice { sq += s * s }
            let rms = sqrt(sq / Float(hopSize))
            
            let startThresh = max(Float(0.0085), noiseFloorRms * 3.0)
            
            if !inSpeech {
                preRollSamples.append(contentsOf: slice)
                if preRollSamples.count > preRollLimit {
                    preRollSamples.removeFirst(preRollSamples.count - preRollLimit)
                }
                if rms >= startThresh {
                    consecutiveSpeechFrames += 1
                    if consecutiveSpeechFrames >= 2 {
                        inSpeech = true
                        quietFramesInSpeech = 0
                        utterancePeakRms = rms
                        utteranceSamples = preRollSamples
                        preRollSamples.removeAll(keepingCapacity: true)
                    }
                } else {
                    consecutiveSpeechFrames = 0
                    if rms < max(Float(0.012), noiseFloorRms * 2.0) {
                        noiseFloorRms = min(0.025, max(0.0005, noiseFloorRms * 0.95 + rms * 0.05))
                    }
                }
            } else {
                utteranceSamples.append(contentsOf: slice)
                if rms > utterancePeakRms {
                    utterancePeakRms = rms
                }
                
                let endThresh = max(noiseFloorRms * 2.0, min(utterancePeakRms * 0.14, Float(0.0075)))
                if rms < endThresh {
                    quietFramesInSpeech += 1
                } else {
                    quietFramesInSpeech = 0
                }
                
                let maxSamples = Int(targetSampleRate * 0.78) // tối đa 0.78s cho 1 âm tiết đơn
                if quietFramesInSpeech >= activeSilenceFramesToEnd || utteranceSamples.count >= maxSamples {
                    let captured = utteranceSamples
                    let peak = utterancePeakRms
                    let floor = noiseFloorRms
                    
                    utteranceSamples.removeAll(keepingCapacity: true)
                    inSpeech = false
                    consecutiveSpeechFrames = 0
                    quietFramesInSpeech = 0
                    utterancePeakRms = 0.0
                    
                    // Kiểm tra độ dài lõi tối thiểu (>= 90ms) và độ to đủ vượt nền ồn
                    let minStrongPeak = max(Float(0.012), floor * 3.5)
                    if captured.count >= Int(targetSampleRate * 0.12) && peak >= minStrongPeak {
                        completedUtterances.append((captured, peak, floor))
                    }
                }
            }
        }
        audioLock.unlock()
        
        for (pcm, peak, floor) in completedUtterances {
            processingQueue.async { [weak self] in
                guard let self = self, self.sessionID == session else { return }
                self.processCompletedUtterance(pcm, peakRms: peak, noiseFloor: floor, session: session)
            }
        }
    }
    
    // MARK: - Utterance Trimming, 28-Dim Feature Extraction, Training & DTW Classification
    private func processCompletedUtterance(_ rawSamples: [Float], peakRms: Float, noiseFloor: Float, session: UUID) {
        guard let trimmed = trimSilence(rawSamples, peakRms: peakRms, noiseFloor: noiseFloor) else {
            if let _ = currentTrainingLabel {
                DispatchQueue.main.async {
                    self.onTrainingSampleCaptured?(false, "Âm quá ngắn hoặc quá nhỏ — hãy đọc rõ hơn một chút.")
                }
            }
            return
        }
        
        guard let features = extractFeatures(from: trimmed) else {
            if let _ = currentTrainingLabel {
                DispatchQueue.main.async {
                    self.onTrainingSampleCaptured?(false, "Không đủ khung âm thanh — hãy đọc rõ âm tiết hơn.")
                }
            }
            return
        }
        
        // Nhánh 1: Đang ở chế độ Train mẫu
        if let label = currentTrainingLabel {
            let template = VoiceFeatureTemplate(
                id: UUID().uuidString,
                label: label,
                frameCount: features.frameCount,
                featureDim: featureDim,
                data: features.flatData,
                createdAt: Date().timeIntervalSince1970
            )
            templateLock.lock()
            templatesByLabel[label, default: []].append(template)
            let newCount = templatesByLabel[label]?.count ?? 0
            templateLock.unlock()
            
            saveTemplatesToDisk()
            refreshPublishedCounts()
            
            let msg = "✅ Đã lưu mẫu #\(newCount) cho lá \(label.displaySymbol) (\(features.frameCount * 10)ms)"
            DispatchQueue.main.async {
                guard self.sessionID == session else { return }
                self.lastStatusMessage = msg
                self.onTrainingSampleCaptured?(true, msg)
            }
            return
        }
        
        // Nhánh 2: Đang ở chế độ Nhận Diện Trực Tiếp (Live Recognition)
        guard let result = classify(features: features.flatData, frameCount: features.frameCount) else {
            return
        }
        
        let maxDist = sensitivity.maxAcceptedDistance
        if result.distance <= maxDist {
            DispatchQueue.main.async {
                guard self.sessionID == session else { return }
                self.lastPredictedLabel = result.label
                self.lastConfidence = result.confidence
                self.lastDistance = result.distance
                self.lastStatusMessage = "🧠 Nhận: \(result.label.displaySymbol) (\(result.confidence)%, d=\(String(format: "%.2f", result.distance)))"
                self.onCardRecognized?(result.label, result.confidence, result.distance)
            }
        } else {
            DispatchQueue.main.async {
                guard self.sessionID == session else { return }
                self.lastDistance = result.distance
                self.onRejectedNoise?(result.distance, peakRms)
            }
        }
    }
    
    /// Cắt gọn phần im lặng thừa ở đầu và đuôi âm tiết, giữ lại biên 20ms cho phụ âm bật
    private func trimSilence(_ samples: [Float], peakRms: Float, noiseFloor: Float) -> [Float]? {
        let win = hopSize // 10ms
        let numFrames = samples.count / win
        guard numFrames >= 8 else { return nil }
        
        let thresh = max(noiseFloor * 1.8, peakRms * 0.08)
        var firstActive: Int? = nil
        var lastActive: Int? = nil
        
        for f in 0..<numFrames {
            let start = f * win
            var sq: Float = 0
            for i in start..<(start + win) {
                let s = samples[i]
                sq += s * s
            }
            let r = sqrt(sq / Float(win))
            if r >= thresh {
                if firstActive == nil { firstActive = f }
                lastActive = f
            }
        }
        
        guard let first = firstActive, let last = lastActive, (last - first + 1) >= 7 else {
            return nil // lõi âm tiết < 70ms -> tạp âm ngắn
        }
        
        let startIdx = max(0, (first - 2) * win)
        let endIdx = min(samples.count, (last + 3) * win)
        return Array(samples[startIdx..<endIdx])
    }
    
    /// Trích xuất chuỗi đặc trưng 28 chiều/khung (13 MFCC + 13 Δ-MFCC + Pitch F0 + Log-Energy, chuẩn hóa CMVN)
    private func extractFeatures(from samples: [Float]) -> (flatData: [Float], frameCount: Int)? {
        guard samples.count >= frameSize, let setup = fftSetup else { return nil }
        
        // 1. Pre-emphasis y[n] = x[n] - 0.97 * x[n-1]
        var pre = [Float](repeating: 0, count: samples.count)
        pre[0] = samples[0]
        for i in 1..<samples.count {
            pre[i] = samples[i] - 0.97 * samples[i - 1]
        }
        
        let rawFrames = 1 + (samples.count - frameSize) / hopSize
        guard rawFrames >= 6 else { return nil }
        
        var mfccs = [[Float]]()
        mfccs.reserveCapacity(rawFrames)
        var pitches = [Float](repeating: 0, count: rawFrames)
        var energies = [Float](repeating: 0, count: rawFrames)
        
        let halfFFT = fftSize / 2
        var realBuf = [Float](repeating: 0, count: halfFFT)
        var imagBuf = [Float](repeating: 0, count: halfFFT)
        var powerSpec = [Float](repeating: 0, count: halfFFT)
        var windowed = [Float](repeating: 0, count: fftSize)
        
        for f in 0..<rawFrames {
            let offset = f * hopSize
            
            // Năng lượng khung & ước lượng Pitch F0 trên tín hiệu gốc (trước pre-emphasis để giữ rõ sóng cơ bản!)
            var rawEnergy: Float = 0
            for i in 0..<frameSize {
                let s = samples[offset + i]
                rawEnergy += s * s
            }
            energies[f] = log(max(rawEnergy / Float(frameSize), 1e-9))
            pitches[f] = estimatePitchLogHz(samples, offset: offset, length: frameSize)
            
            // Áp dụng cửa sổ Hamming + zero-pad tới 512 mẫu
            for i in 0..<frameSize {
                windowed[i] = pre[offset + i] * hammingWindow[i]
            }
            for i in frameSize..<fftSize {
                windowed[i] = 0
            }
            
            // Real-to-complex FFT bằng Accelerate vDSP
            for i in 0..<halfFFT {
                realBuf[i] = windowed[2 * i]
                imagBuf[i] = windowed[2 * i + 1]
            }
            realBuf.withUnsafeMutableBufferPointer { rPtr in
                imagBuf.withUnsafeMutableBufferPointer { iPtr in
                    var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                    vDSP_fft_zrip(setup, &split, 1, fftLog2N, FFTDirection(kFFTDirection_Forward))
                    vDSP_zvmags(&split, 1, &powerSpec, 1, vDSP_Length(halfFFT))
                    powerSpec[0] = rPtr[0] * rPtr[0]
                }
            }
            
            // 26 băng Mel -> log energy
            var logMel = [Float](repeating: 0, count: numMelBands)
            for m in 0..<numMelBands {
                var acc: Float = 0
                for entry in melFilters[m] {
                    acc += powerSpec[entry.bin] * entry.weight
                }
                logMel[m] = log(max(acc, 1e-9))
            }
            
            // DCT-II -> 13 MFCC (c1..c13)
            var frameMFCC = [Float](repeating: 0, count: numMFCC)
            for k in 0..<numMFCC {
                var sum: Float = 0
                let row = dctMatrix[k]
                for m in 0..<numMelBands {
                    sum += row[m] * logMel[m]
                }
                frameMFCC[k] = sum
            }
            mfccs.append(frameMFCC)
        }
        
        // 2. Tính Delta-MFCC (Δc[t] = (c[t+1] - c[t-1]) / 2)
        var deltas = Array(repeating: [Float](repeating: 0, count: numMFCC), count: rawFrames)
        for f in 0..<rawFrames {
            let prev = max(0, f - 1)
            let next = min(rawFrames - 1, f + 1)
            for k in 0..<numMFCC {
                deltas[f][k] = 0.5 * (mfccs[next][k] - mfccs[prev][k])
            }
        }
        
        // 3. Chuẩn hóa đường thanh điệu Pitch F0 quanh trung bình các khung hữu thanh (bất biến giọng trầm/bổng)
        let voicedPitches = pitches.filter { $0 > 0 }
        let meanPitch: Float = voicedPitches.isEmpty ? 0 : (voicedPitches.reduce(0, +) / Float(voicedPitches.count))
        var normPitch = [Float](repeating: 0, count: rawFrames)
        for f in 0..<rawFrames {
            if pitches[f] > 0 && meanPitch > 0 {
                // Khuếch đại biên độ thanh điệu (sắc/huyền/hỏi/nặng) lên [-3.0 .. +3.0]
                normPitch[f] = min(3.0, max(-3.0, (pitches[f] - meanPitch) * 5.0))
            }
        }
        
        // 4. Chuẩn hóa Log-Energy (zero-mean unit-variance)
        let meanE = energies.reduce(0, +) / Float(rawFrames)
        let varE = energies.reduce(Float(0)) { $0 + ($1 - meanE) * ($1 - meanE) } / Float(rawFrames)
        let stdE = max(sqrt(varE), 0.15)
        let normEnergy = energies.map { min(2.5, max(-2.5, ($0 - meanE) / stdE)) }
        
        // 5. Chuẩn hóa biên độ tĩnh cho 13 MFCC (c1..c13 đã bất biến 100% với độ to mic vì bỏ c0!)
        //    KHÔNG trừ trung bình mỗi từ (per-utterance CMVN) vì sẽ làm mất bản sắc nguyên âm đơn âm tiết ("Ba" vs "Heo" vs "Tư")!
        for f in 0..<rawFrames {
            for k in 0..<numMFCC {
                mfccs[f][k] = min(4.0, max(-4.0, mfccs[f][k] / 3.0))
                deltas[f][k] = min(3.5, max(-3.5, deltas[f][k] / 1.5))
            }
        }
        
        // 6. Ghép 28 chiều và giới hạn tối đa maxTemplateFrames khung để DTW luôn < 5ms
        let targetFrames = min(rawFrames, maxTemplateFrames)
        var flat = [Float](repeating: 0, count: targetFrames * featureDim)
        for t in 0..<targetFrames {
            let srcF = (targetFrames == rawFrames) ? t : min(rawFrames - 1, Int(round(Float(t) * Float(rawFrames - 1) / Float(max(1, targetFrames - 1)))))
            let base = t * featureDim
            for k in 0..<numMFCC {
                flat[base + k] = mfccs[srcF][k]
                flat[base + numMFCC + k] = deltas[srcF][k]
            }
            flat[base + 26] = normPitch[srcF]
            flat[base + 27] = normEnergy[srcF]
        }
        
        return (flat, targetFrames)
    }
    
    /// Ước lượng tần số cơ bản F0 (80Hz – 420Hz) bằng tương quan chuẩn hóa (Normalized Autocorrelation) để phân biệt thanh điệu tiếng Việt
    private func estimatePitchLogHz(_ samples: [Float], offset: Int, length: Int) -> Float {
        let minLag = 38   // ~421 Hz @ 16kHz
        let maxLag = 200  // ~80 Hz @ 16kHz
        guard length > maxLag + 20 else { return 0 }
        
        var bestLag = 0
        var bestCorr: Float = 0.35 // ngưỡng hữu thanh
        
        // Bước nhảy lag = 2 để chạy siêu nhanh (< 0.05ms/khung)
        var lag = minLag
        while lag <= maxLag {
            let count = length - lag
            var num: Float = 0
            var denA: Float = 0
            var denB: Float = 0
            for i in 0..<count {
                let a = samples[offset + i]
                let b = samples[offset + i + lag]
                num += a * b
                denA += a * a
                denB += b * b
            }
            let denom = sqrt(denA * denB)
            if denom > 1e-6 {
                let corr = num / denom
                if corr > bestCorr {
                    bestCorr = corr
                    bestLag = lag
                }
            }
            lag += 2
        }
        
        guard bestLag > 0 else { return 0 }
        let hz = Float(targetSampleRate) / Float(bestLag)
        return log2(hz)
    }
    
    /// So khớp Sakoe-Chiba Constrained DTW giữa chuỗi đầu vào và toàn bộ mẫu đã train -> trả về lá khớp nhất + độ tự tin %
    private func classify(features: [Float], frameCount: Int) -> (label: PersonalVoiceCardLabel, confidence: Int, distance: Float)? {
        templateLock.lock()
        let snapshot = templatesByLabel
        templateLock.unlock()
        
        var classScores: [(label: PersonalVoiceCardLabel, score: Float)] = []
        
        for (label, list) in snapshot where !list.isEmpty {
            var dists: [Float] = []
            dists.reserveCapacity(list.count)
            for tpl in list {
                // Loại ngay nếu độ dài chênh quá 2.5 lần
                let ratio = Float(max(frameCount, tpl.frameCount)) / Float(max(1, min(frameCount, tpl.frameCount)))
                if ratio > 2.5 { continue }
                let d = computeDTWDistance(
                    a: features, countA: frameCount,
                    b: tpl.data, countB: tpl.frameCount
                )
                dists.append(d)
            }
            guard !dists.isEmpty else { continue }
            dists.sort()
            // Kết hợp 60% mẫu gần nhất + 40% trung bình 2 mẫu gần nhất để chống nhiễu 1 mẫu ngoại lai
            let score: Float
            if dists.count >= 2 {
                score = 0.60 * dists[0] + 0.40 * (0.5 * (dists[0] + dists[1]))
            } else {
                score = dists[0]
            }
            classScores.append((label, score))
        }
        
        guard !classScores.isEmpty else { return nil }
        classScores.sort { $0.score < $1.score }
        
        let best = classScores[0]
        let secondScore: Float = classScores.count > 1 ? classScores[1].score : (best.score + 0.25)
        
        // Tính % độ tự tin trực quan dựa trên khoảng cách Symmetric DTW (0.15..0.72) và biên tách biệt với lá đứng nhì
        let distQuality = max(0.0, min(1.0, (0.72 - best.score) / 0.55))
        let marginQuality = max(0.0, min(1.0, (secondScore - best.score) / 0.16))
        let conf = Int(round((0.65 * distQuality + 0.35 * marginQuality) * 100.0))
        
        return (best.label, max(1, min(99, conf)), best.score)
    }
    
    /// Symmetric Sakoe-Chiba Constrained DTW căn theo đường chéo chuẩn hóa theo (countA + countB) (chạy ~0.05ms mỗi mẫu)
    private func computeDTWDistance(a: [Float], countA: Int, b: [Float], countB: Int) -> Float {
        let band = max(6, Int(ceil(Float(max(countA, countB)) * 0.30)))
        let inf = Float.greatestFiniteMagnitude
        var prevRow = [Float](repeating: inf, count: countB + 1)
        var currRow = [Float](repeating: inf, count: countB + 1)
        prevRow[0] = 0
        
        let dim = featureDim
        let w = featureWeights
        let invTotalW = 1.0 / totalFeatureWeight
        
        for i in 1...countA {
            for j in 0...countB { currRow[j] = inf }
            let center = Int(round(Float(i) * Float(countB) / Float(countA)))
            let jStart = max(1, center - band)
            let jEnd = min(countB, center + band)
            let baseA = (i - 1) * dim
            
            for j in jStart...jEnd {
                let baseB = (j - 1) * dim
                var sqSum: Float = 0
                for d in 0..<dim {
                    let diff = a[baseA + d] - b[baseB + d]
                    sqSum += w[d] * diff * diff
                }
                let cost = sqrt(sqSum * invTotalW)
                let fromUp = prevRow[j] < inf ? (prevRow[j] + cost) : inf
                let fromLeft = currRow[j - 1] < inf ? (currRow[j - 1] + cost) : inf
                let fromDiag = prevRow[j - 1] < inf ? (prevRow[j - 1] + 2.0 * cost) : inf
                currRow[j] = min(fromDiag, min(fromUp, fromLeft))
            }
            swap(&prevRow, &currRow)
        }
        
        let total = prevRow[countB]
        guard total < inf else { return 9.99 }
        // Tổng trọng số đường đi Symmetric DTW luôn đúng bằng (countA + countB) -> bất biến độ dài phát âm
        return total / Float(countA + countB)
    }
}
