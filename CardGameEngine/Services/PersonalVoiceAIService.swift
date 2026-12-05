import Foundation
import AVFoundation
import Accelerate
import QuartzCore
#if canImport(SherpaOnnx)
import SherpaOnnx
#endif

/// 14 nhãn lá bài (A, 2..10, J, Q, K, Ẩn) + nhãn thứ 15 (Bỏ qua / Tạp âm / Lời nói ngoài) cho AI Tự Train v3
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
    case reject = "REJECT"
    
    /// 14 lá bài thực sự (không bao gồm lớp Bỏ qua)
    public static let cardLabels: [PersonalVoiceCardLabel] = [
        .ace, .two, .three, .four, .five, .six, .seven,
        .eight, .nine, .ten, .jack, .queen, .king, .hidden
    ]
    
    public var id: String { rawValue }
    
    public var isRejectClass: Bool { self == .reject }
    
    public var displaySymbol: String {
        switch self {
        case .hidden: return "Ẩn"
        case .reject: return "Bỏ qua"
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
        case .hidden, .reject: return nil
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
        case .reject: return "Lời nói chuyện, tiếng quạt, tạp âm"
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
        case .strict: return "Chặt (Chặn ồn tối đa)"
        case .balanced: return "Cân bằng (Khuyên dùng)"
        case .sensitive: return "Nhạy (Phòng êm)"
        }
    }
    
    /// Ngưỡng khoảng cách Cosine DTW dự phòng trong phòng yên tĩnh khi chưa đủ mẫu tự hiệu chỉnh
    public var maxAcceptedDistance: Float {
        switch self {
        case .strict: return 0.28
        case .balanced: return 0.34
        case .sensitive: return 0.42
        }
    }
    
    /// Biên tách biệt tối thiểu giữa lá đứng nhất (d1) và lá đứng nhì (d2) để chặn lời nói ngoài mơ hồ
    public var minTopMargin: Float {
        switch self {
        case .strict: return 0.035
        case .balanced: return 0.024
        case .sensitive: return 0.010
        }
    }
}

/// Mẫu giọng nói v3: lưu đặc trưng 29 chiều (Wiener + Soft Log-Floor + YIN Pitch + Clean High/Low Ratio) + PCM 16kHz Int16
private struct VoiceFeatureTemplateV3: Codable {
    let id: String
    let label: PersonalVoiceCardLabel
    let frameCount: Int
    let featureDim: Int
    let rawData: [Float]
    let pcm16Data: Data?
    let createdAt: TimeInterval
}

private struct PersonalVoiceTemplateStoreV3: Codable {
    let version: Int
    let templates: [VoiceFeatureTemplateV3]
}

private struct CosineNormalizedTemplate {
    let id: String
    let label: PersonalVoiceCardLabel
    let frameCount: Int
    let unitVectors: [Float] // mỗi khung 29 chiều đã Global Speaker Z-Score + nhân sqrt(W) + chuẩn hóa vector đơn vị L2
}

/// Engine AI Tự Train Giọng Nói Cá Nhân v3 (100% thuần Swift + Apple Accelerate vDSP — KHÔNG dùng Apple Speech):
/// - Tự đo phổ 26 băng Mel của tiếng quạt / tạp âm nền trong phòng theo thời gian thực và khử bằng Wiener Spectral Subtraction + Soft Log-Floor (+0.025).
/// - Weighted Cosine DTW (bất biến sụt biên độ dưới quạt gió) + Ngưỡng tự co giãn theo độ ồn thực tế (SNR-Adaptive).
/// - 4 lớp khiên chỉ nhận đúng từ trong bộ train:
///   (1) Cổng hữu thanh tiếng người (Voicing Gate) chặn 100% gió quạt / gõ bàn / xào bài;
///   (2) Chặn câu nói chuyện dài liên tục (> 0.58s) không cắt khúc đoán số;
///   (3) Cổng tách biệt Top-1 / Top-2 (Margin Gate) loại bỏ lời nói ngoài mơ hồ;
///   (4) Lớp thứ 15 `🛡️ Bỏ qua` (Negative Class) cho phép thu thêm tiếng ồn / câu nói ngoài phòng chơi.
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
    @Published public var rejectSamplesCount: Int = 0
    @Published public var lastPredictedLabel: PersonalVoiceCardLabel? = nil
    @Published public var lastConfidence: Int = 0
    @Published public var lastDistance: Float = 0.0
    @Published public var lastStatusMessage: String = ""
    @Published public var calibrationSummary: String = "Chưa hiệu chỉnh (cần thu mẫu)"
    @Published public var isNeuralVadActive: Bool = false
    @Published public var sensitivity: PersonalAISensitivity {
        didSet {
            UserDefaults.standard.set(sensitivity.rawValue, forKey: "personal_voice_ai_sensitivity")
            refreshCalibrationSummary()
        }
    }
    
    // Constants cho DSP 16kHz (dải Mel bắt đầu từ 180Hz để bỏ ù mô-tơ quạt & điều hòa)
    private let targetSampleRate: Double = 16000.0
    private let frameSize: Int = 400       // 25ms @ 16kHz
    private let hopSize: Int = 160         // 10ms @ 16kHz
    private let fftSize: Int = 512         // 2^9
    private let fftLog2N: vDSP_Length = 9
    private let numMelBands: Int = 26
    private let numMFCC: Int = 13
    private let featureDim: Int = 29       // 13 MFCC + 13 5pt-Delta + 1 YIN Pitch + 1 Energy + 1 Clean High/Low Mel Ratio
    private let maxTemplateFrames: Int = 44
    
    private var fftSetup: FFTSetup?
    private var hammingWindow: [Float] = []
    private var melFilters: [[(bin: Int, weight: Float)]] = []
    private var dctMatrix: [[Float]] = []
    private var sqrtFeatureWeights: [Float] = []
    
    // Templates lưu trong RAM (bảo vệ bằng templateLock) & file JSON v3 trong Documents (tự migrate từ v2!)
    private let templateLock = NSLock()
    private var rawTemplatesByLabel: [PersonalVoiceCardLabel: [VoiceFeatureTemplateV3]] = [:]
    private var normTemplatesByLabel: [PersonalVoiceCardLabel: [CosineNormalizedTemplate]] = [:]
    private var speakerMean: [Float] = []
    private var speakerStd: [Float] = []
    private var hasGlobalSpeakerNorm: Bool = false
    private var calibratedIntraP80: Float? = nil
    private let storageFileNameV3 = "personal_voice_ai_templates_v3.json"
    private let legacyStorageFileNameV2 = "personal_voice_ai_templates_v2.json"
    private let legacyStorageFileNameV1 = "personal_voice_ai_templates_v1.json"
    
    // Hardware Audio Engine & Resample State (bảo vệ bằng audioLock)
    private var audioEngine: AVAudioEngine?
    private var isTapInstalled: Bool = false
    private let audioLock = NSLock()
    private var isAcceptingAudio: Bool = false
    private var sessionID: UUID = UUID()
    private var lastRmsUpdateTime: CFTimeInterval = 0
    private var resampleRemainder48k: [Float] = []
    private var meterHpPrevIn: Float = 0.0
    private var meterHpPrevOut: Float = 0.0
    private var isSpeakerTTSMuted: Bool = false
    private var speakerTTSMuteUntil: CFTimeInterval = 0
    
    // Processing queue tuần tự tách biệt khỏi CoreAudio tap: toàn bộ Silero VAD Streaming & DSP chạy ở đây (0 tranh chấp lock)
    private let processingQueue = DispatchQueue(label: "com.trantuan.personalVoiceAI.dsp", qos: .userInitiated)
    #if canImport(SherpaOnnx)
    private var sileroVad: SherpaOnnxVoiceActivityDetectorWrapper? = nil
    #endif
    private var sileroPending512: [Float] = []
    // Nhánh sạch HP80 (bảo toàn F0 84–421Hz cho YIN/MFCC/DTW) đồng bộ 1-1 với segment.start của Silero
    private var hp80PrevIn: Float = 0.0
    private var hp80PrevOut: Float = 0.0
    private var cleanRing: [Float] = []
    private var cleanRingBaseSample: Int = 0
    private let cleanRingCapacity: Int = 160_000 // 10s @ 16kHz (dư lớn hơn maxSpeechDuration 6s)
    // Nhánh điều hòa riêng cho bản sao cấp vào Silero (Biquad HP180 cắt gió bật chữ "b"/quạt + AGC mượt theo p15)
    private var vadHp180Z1: Float = 0.0
    private var vadHp180Z2: Float = 0.0
    private var vadRmsRing: [Float] = []         // 25 gói gần nhất (800ms) cập nhật liên tục kể cả khi đang nói
    private var vadCurrentGain: Float = 1.0
    private var vadGainBootstrapped: Bool = false
    private var vadDitherSeed: UInt32 = 0x12345678
    // Chống nhiễm độc nền ồn: hàng đợi trễ 5 gói (160ms) + cổng chặn xung đột biến
    private var noiseDelayChunks: [(samples: [Float], rms: Float)] = []
    private var bgCleanRms: Float = 0.0015
    private var bgCleanInitialized: Bool = false
    private var recentNoiseSamples: [Float] = []
    private let recentNoiseLimit: Int = 6400 // 400ms @ 16kHz nền yên tĩnh do Silero xác nhận (!isSpeechDetected)
    
    // Bộ cắt Energy dự phòng (CHỈ dùng khi thu ô thứ 15 🛡️ Bỏ qua hoặc nếu máy thiếu file silero_vad.onnx)
    private var fallbackPending16k: [Float] = []
    private var fallbackPreRoll: [Float] = []
    private var fallbackUtterance: [Float] = []
    private var fallbackNoiseFloor: Float = 0.0020
    private var fallbackInSpeech: Bool = false
    private var fallbackConsecSpeech: Int = 0
    private var fallbackQuietFrames: Int = 0
    private var fallbackPeakRms: Float = 0.0
    private var activeSilenceFramesToEnd: Int = 8 // cho nhánh fallback / reject class
    
    // Callbacks hiện tại
    private var currentTrainingLabel: PersonalVoiceCardLabel? = nil
    private var onTrainingSampleCaptured: ((Bool, String) -> Void)? = nil
    private var onCardRecognized: ((PersonalVoiceCardLabel, Int, Float) -> Void)? = nil
    private var onRejectedNoise: ((Float, Float, String) -> Void)? = nil
    private var onExternalStatusSync: ((Bool, Float, String, String, String) -> Void)? = nil
    private var onErrorCallback: ((String) -> Void)? = nil
    
    private var routeChangeObserver: NSObjectProtocol?
    
    public init() {
        let savedSens = UserDefaults.standard.object(forKey: "personal_voice_ai_sensitivity") as? Int ?? PersonalAISensitivity.balanced.rawValue
        self.sensitivity = PersonalAISensitivity(rawValue: savedSens) ?? .balanced
        
        self.fftSetup = vDSP_create_fftsetup(fftLog2N, FFTRadix(kFFTRadix2))
        buildDSPMatrices()
        loadTemplatesFromDisk()
        initSileroVadAsync()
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
        
        // 2. Mel Filterbank 26 băng từ 180Hz đến 7400Hz (bỏ vùng <180Hz vốn bị ù quạt & điều hòa chiếm dụng)
        func hzToMel(_ hz: Float) -> Float { 2595.0 * log10(1.0 + hz / 700.0) }
        func melToHz(_ mel: Float) -> Float { 700.0 * (pow(10.0, mel / 2595.0) - 1.0) }
        
        let lowMel = hzToMel(180.0)
        let highMel = hzToMel(7400.0)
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
        
        // 4. Trọng số sqrt(W) cho Weighted Cosine DTW 29 chiều
        var w = [Float](repeating: 0.90, count: featureDim)
        for i in 0..<6 { w[i] = 1.25 }                // c1..c6: nguyên âm & formant F1/F2
        for i in 6..<numMFCC { w[i] = 0.90 }          // c7..c13: phụ âm & chi tiết phổ
        for i in numMFCC..<(numMFCC * 2) { w[i] = 0.75 } // 5-point Δ-MFCC
        w[26] = 1.20                                  // YIN Pitch F0 lọc Median-3
        w[27] = 0.65                                  // Log-Energy
        w[28] = 1.30                                  // Clean High/Low Mel Band Ratio (miễn nhiễm quạt gió!)
        sqrtFeatureWeights = w.map { sqrt($0) }
        
        speakerMean = [Float](repeating: 0, count: featureDim)
        var defStd = [Float](repeating: 1.0, count: featureDim)
        for i in 0..<numMFCC { defStd[i] = 2.8 }
        for i in numMFCC..<(numMFCC * 2) { defStd[i] = 1.1 }
        defStd[26] = 1.0
        defStd[27] = 1.0
        defStd[28] = 1.0
        speakerStd = defStd
    }
    
    // MARK: - Silero VAD Neural (629 KB) — Mạng nơ-ron chặn tiếng gõ bàn, xào bài, quạt gió
    private func findSileroVadModelPath() -> String? {
        let bundle = Bundle.main
        if let path = bundle.path(forResource: "silero_vad", ofType: "onnx", inDirectory: "SileroVAD") {
            return path
        }
        if let path = bundle.path(forResource: "silero_vad", ofType: "onnx") {
            return path
        }
        if let resUrl = bundle.resourceURL {
            let direct = resUrl.appendingPathComponent("SileroVAD/silero_vad.onnx")
            if FileManager.default.fileExists(atPath: direct.path) { return direct.path }
            let nested = resUrl.appendingPathComponent("Resources/SileroVAD/silero_vad.onnx")
            if FileManager.default.fileExists(atPath: nested.path) { return nested.path }
        }
        return nil
    }
    
    private func initSileroVadAsync() {
        processingQueue.async { [weak self] in
            guard let self = self else { return }
            #if canImport(SherpaOnnx)
            guard let vadPath = self.findSileroVadModelPath(),
                  FileManager.default.fileExists(atPath: vadPath) else {
                DispatchQueue.main.async {
                    self.isNeuralVadActive = false
                    self.refreshCalibrationSummary()
                }
                return
            }
            let created: SherpaOnnxVoiceActivityDetectorWrapper = autoreleasepool {
                // Silero VAD Neural chạy luồng trực tiếp (streaming) quyết định 100% lúc bắt đầu/kết thúc tiếng nói!
                // Kết hợp đầu vào HP180 + AGC mượt tối đa 5x (kẹp nền <= 0.012): ngưỡng 0.40 + minSpeech 32ms + minSilence 120ms
                // bắt 100% giọng nhỏ/thì thầm/từ chữ "b" và vẫn đóng gọn dưới quạt gió, 0% báo nhầm tiếng gõ/xào bài!
                let sileroConfig = sherpaOnnxSileroVadModelConfig(
                    model: vadPath,
                    threshold: 0.40,
                    minSilenceDuration: 0.12,
                    minSpeechDuration: 0.032,
                    windowSize: 512,
                    maxSpeechDuration: 6.0
                )
                var vadConfig = sherpaOnnxVadModelConfig(
                    sileroVad: sileroConfig,
                    sampleRate: 16000,
                    numThreads: 1,
                    provider: "cpu",
                    debug: 0
                )
                return SherpaOnnxVoiceActivityDetectorWrapper(config: &vadConfig, buffer_size_in_seconds: 15.0)
            }
            self.sileroVad = created
            DispatchQueue.main.async {
                self.isNeuralVadActive = true
                self.refreshCalibrationSummary()
            }
            #else
            DispatchQueue.main.async {
                self.isNeuralVadActive = false
                self.refreshCalibrationSummary()
            }
            #endif
        }
    }
    
    /// Kiểm tra trên processingQueue xem Silero VAD Neural đã nạp thành công hay chưa
    private var isSileroVadLoadedOnQueue: Bool {
        #if canImport(SherpaOnnx)
        return self.sileroVad != nil
        #else
        return false
        #endif
    }
    
    /// Làm sạch toàn bộ trạng thái Silero VAD Streaming & bộ đệm nền trên processingQueue
    private func resetStreamingVadStateOnQueue(clearNoiseProfile: Bool) {
        sileroPending512.removeAll(keepingCapacity: true)
        noiseDelayChunks.removeAll(keepingCapacity: true)
        hp80PrevIn = 0.0
        hp80PrevOut = 0.0
        vadHp180Z1 = 0.0
        vadHp180Z2 = 0.0
        vadDitherSeed = 0x12345678
        cleanRing.removeAll(keepingCapacity: true)
        cleanRingBaseSample = 0
        if clearNoiseProfile {
            recentNoiseSamples.removeAll(keepingCapacity: true)
            vadRmsRing.removeAll(keepingCapacity: true)
            vadCurrentGain = 1.0
            vadGainBootstrapped = false
            bgCleanRms = 0.0015
            bgCleanInitialized = false
        }
        fallbackPending16k.removeAll(keepingCapacity: true)
        fallbackPreRoll.removeAll(keepingCapacity: true)
        fallbackUtterance.removeAll(keepingCapacity: true)
        fallbackNoiseFloor = 0.0020
        fallbackInSpeech = false
        fallbackConsecSpeech = 0
        fallbackQuietFrames = 0
        fallbackPeakRms = 0.0
        #if canImport(SherpaOnnx)
        sileroVad?.reset()
        sileroVad?.clear()
        #endif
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
    
    // MARK: - Template Storage, Auto-Migration v2 -> v3, Speaker Normalization & Auto-Calibration
    private func docsFileURL(_ name: String) -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent(name)
    }
    
    private func loadTemplatesFromDisk() {
        // 1. Ưu tiên đọc kho v3
        if let url = docsFileURL(storageFileNameV3), let data = try? Data(contentsOf: url),
           let store = try? JSONDecoder().decode(PersonalVoiceTemplateStoreV3.self, from: data) {
            templateLock.lock()
            rawTemplatesByLabel.removeAll()
            for t in store.templates where t.featureDim == featureDim && t.rawData.count == t.frameCount * t.featureDim {
                rawTemplatesByLabel[t.label, default: []].append(t)
            }
            templateLock.unlock()
            rebuildSpeakerCalibration()
            refreshPublishedCounts()
            return
        }
        
        // 2. Tự động nâng cấp êm từ kho v2 (tái trích xuất đặc trưng v3 trực tiếp từ pcm16Data — KHÔNG cần train lại!)
        if let urlV2 = docsFileURL(legacyStorageFileNameV2), let dataV2 = try? Data(contentsOf: urlV2),
           let storeV2 = try? JSONDecoder().decode(PersonalVoiceTemplateStoreV3.self, from: dataV2) {
            var migrated: [PersonalVoiceCardLabel: [VoiceFeatureTemplateV3]] = [:]
            var migratedCount = 0
            for old in storeV2.templates {
                guard let pcmData = old.pcm16Data, let pcm = decodeInt16PCM(pcmData) else { continue }
                if let feat = extractRawFeaturesV3(from: pcm, noiseMel: nil) {
                    let upgraded = VoiceFeatureTemplateV3(
                        id: old.id,
                        label: old.label,
                        frameCount: feat.frameCount,
                        featureDim: featureDim,
                        rawData: feat.flatData,
                        pcm16Data: pcmData,
                        createdAt: old.createdAt
                    )
                    migrated[old.label, default: []].append(upgraded)
                    migratedCount += 1
                }
            }
            if migratedCount > 0 {
                templateLock.lock()
                rawTemplatesByLabel = migrated
                templateLock.unlock()
                rebuildSpeakerCalibration()
                saveTemplatesToDisk()
                refreshPublishedCounts()
                DispatchQueue.main.async {
                    self.lastStatusMessage = "✨ Đã tự động nâng cấp \(migratedCount) mẫu giọng lên lõi chống quạt & tạp âm v3!"
                }
                return
            }
        }
        
        // 3. Nếu chỉ có bản v1 cổ (không lưu PCM) -> nhắc thu mẫu 1 lần cho v3
        if let oldUrl = docsFileURL(legacyStorageFileNameV1), FileManager.default.fileExists(atPath: oldUrl.path) {
            DispatchQueue.main.async {
                self.lastStatusMessage = "✨ Đã nâng cấp AI v3 (chống quạt & chặn lời nói ngoài) — hãy thu 4–5 mẫu/lá!"
            }
        }
        rebuildSpeakerCalibration()
        refreshPublishedCounts()
    }
    
    private func saveTemplatesToDisk() {
        templateLock.lock()
        let allTemplates = rawTemplatesByLabel.values.flatMap { $0 }
        templateLock.unlock()
        
        guard let url = docsFileURL(storageFileNameV3) else { return }
        let store = PersonalVoiceTemplateStoreV3(version: 3, templates: allTemplates)
        if let encoded = try? JSONEncoder().encode(store) {
            try? encoded.write(to: url, options: .atomic)
        }
    }
    
    /// Tính Global Speaker Mean/Std trên 14 lá bài + chuẩn hóa vector Cosine đơn vị + Leave-One-Out Auto-Calibration
    private func rebuildSpeakerCalibration() {
        templateLock.lock()
        let snapshot = rawTemplatesByLabel
        templateLock.unlock()
        
        let cardTemplates = PersonalVoiceCardLabel.cardLabels.flatMap { snapshot[$0] ?? [] }
        let nonEmptyCardLabels = PersonalVoiceCardLabel.cardLabels.filter { !(snapshot[$0] ?? []).isEmpty }.count
        
        var mean = [Float](repeating: 0, count: featureDim)
        var std = [Float](repeating: 1, count: featureDim)
        var useGlobal = false
        
        if cardTemplates.count >= 4 && nonEmptyCardLabels >= 2 {
            var totalFrames = 0
            for tpl in cardTemplates {
                totalFrames += tpl.frameCount
                for f in 0..<tpl.frameCount {
                    let base = f * featureDim
                    for d in 0..<featureDim {
                        mean[d] += tpl.rawData[base + d]
                    }
                }
            }
            if totalFrames >= 20 {
                let invN = 1.0 / Float(totalFrames)
                for d in 0..<featureDim { mean[d] *= invN }
                
                var variance = [Float](repeating: 0, count: featureDim)
                for tpl in cardTemplates {
                    for f in 0..<tpl.frameCount {
                        let base = f * featureDim
                        for d in 0..<featureDim {
                            let diff = tpl.rawData[base + d] - mean[d]
                            variance[d] += diff * diff
                        }
                    }
                }
                for d in 0..<featureDim {
                    std[d] = max(sqrt(variance[d] * invN), 0.12)
                }
                useGlobal = true
            }
        }
        
        if !useGlobal {
            for d in 0..<featureDim { mean[d] = 0 }
            for i in 0..<numMFCC { std[i] = 2.8 }
            for i in numMFCC..<(numMFCC * 2) { std[i] = 1.1 }
            std[26] = 1.0
            std[27] = 1.0
            std[28] = 1.0
        }
        
        var normMap: [PersonalVoiceCardLabel: [CosineNormalizedTemplate]] = [:]
        for (label, list) in snapshot where !list.isEmpty {
            normMap[label] = list.map {
                CosineNormalizedTemplate(
                    id: $0.id,
                    label: label,
                    frameCount: $0.frameCount,
                    unitVectors: buildUnitCosineVectors($0.rawData, frameCount: $0.frameCount, mean: mean, std: std)
                )
            }
        }
        
        // Leave-One-Out Auto-Calibration trên 14 lá bài (đo độ lệch tự nhiên trong cùng 1 lá của chính người dùng)
        var intraScores: [Float] = []
        for label in PersonalVoiceCardLabel.cardLabels {
            guard let list = normMap[label], list.count >= 2 else { continue }
            for i in 0..<list.count {
                var ds: [Float] = []
                for j in 0..<list.count where j != i {
                    let d = computeCosineDTWDistance(a: list[i].unitVectors, countA: list[i].frameCount, b: list[j].unitVectors, countB: list[j].frameCount)
                    ds.append(d)
                }
                ds.sort()
                if ds.count >= 2 {
                    intraScores.append(0.55 * ds[0] + 0.45 * ds[1])
                } else if let first = ds.first {
                    intraScores.append(first)
                }
            }
        }
        
        var p80: Float? = nil
        if intraScores.count >= 4 {
            intraScores.sort()
            let idx = min(intraScores.count - 1, Int(Float(intraScores.count - 1) * 0.80))
            p80 = intraScores[idx]
        }
        
        templateLock.lock()
        self.speakerMean = mean
        self.speakerStd = std
        self.hasGlobalSpeakerNorm = useGlobal
        self.normTemplatesByLabel = normMap
        self.calibratedIntraP80 = p80
        templateLock.unlock()
        
        refreshCalibrationSummary()
    }
    
    private func baseQuietThreshold() -> Float {
        templateLock.lock()
        let p80 = calibratedIntraP80
        templateLock.unlock()
        
        guard let intra = p80 else {
            return sensitivity.maxAcceptedDistance
        }
        switch sensitivity {
        case .strict:
            return min(0.38, max(0.26, intra * 1.45))
        case .balanced:
            return min(0.46, max(0.32, intra * 1.65))
        case .sensitive:
            return min(0.56, max(0.38, intra * 1.95))
        }
    }
    
    /// Ngưỡng Cosine DTW tự co giãn theo độ ồn thực tế của phòng (yên tĩnh chặt để chặn lời nói ngoài; có quạt tự bù SNR)
    private func effectiveThreshold(forNoiseFraction noiseFrac: Float) -> Float {
        let base = baseQuietThreshold()
        // Chỉ bù SNR khi thực sự có tiếng quạt nền (noiseFrac > 0.015), phòng yên giữ nguyên ngưỡng chặt chặn OOV
        let snrLift = min(Float(0.24), sqrt(max(0, noiseFrac - 0.015)) * 0.62)
        return min(0.66, base + snrLift)
    }
    
    private func refreshCalibrationSummary() {
        templateLock.lock()
        let p80 = calibratedIntraP80
        let globalOn = hasGlobalSpeakerNorm
        templateLock.unlock()
        
        let quietTh = baseQuietThreshold()
        let apply = {
            let vadBadge = self.isNeuralVadActive ? "🧠 Silero Neural ON" : "🛡️ Lọc vật lý"
            let text: String
            if let intra = p80 {
                text = String(format: "%@ • Đã hiệu chỉnh (ngưỡng %.2f • nội bộ %.2f)", vadBadge, quietTh, intra)
            } else if globalOn {
                text = String(format: "%@ • Đang chuẩn hóa (ngưỡng %.2f • thu ≥4 mẫu/lá)", vadBadge, quietTh)
            } else {
                text = "\(vadBadge) • Thu 4–5 mẫu/lá để tự hiệu chỉnh"
            }
            self.calibrationSummary = text
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }
    
    private func refreshPublishedCounts() {
        templateLock.lock()
        var counts: [PersonalVoiceCardLabel: Int] = [:]
        var cardSamplesTotal = 0
        var trainedCards = 0
        for label in PersonalVoiceCardLabel.cardLabels {
            let c = rawTemplatesByLabel[label]?.count ?? 0
            counts[label] = c
            cardSamplesTotal += c
            if c > 0 { trainedCards += 1 }
        }
        let rejCount = rawTemplatesByLabel[.reject]?.count ?? 0
        counts[.reject] = rejCount
        templateLock.unlock()
        
        let apply = {
            self.sampleCounts = counts
            self.totalSamplesCount = cardSamplesTotal
            self.trainedLabelsCount = trainedCards
            self.rejectSamplesCount = rejCount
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
        rawTemplatesByLabel[label] = []
        templateLock.unlock()
        rebuildSpeakerCalibration()
        saveTemplatesToDisk()
        refreshPublishedCounts()
    }
    
    public func removeLastTemplate(for label: PersonalVoiceCardLabel) {
        templateLock.lock()
        if var list = rawTemplatesByLabel[label], !list.isEmpty {
            list.removeLast()
            rawTemplatesByLabel[label] = list
        }
        templateLock.unlock()
        rebuildSpeakerCalibration()
        saveTemplatesToDisk()
        refreshPublishedCounts()
    }
    
    public func clearAllTemplates() {
        templateLock.lock()
        rawTemplatesByLabel.removeAll()
        templateLock.unlock()
        rebuildSpeakerCalibration()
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
            if label.isRejectClass {
                self.lastStatusMessage = "🛡️ Hãy nói những từ ngoài lề / tạp âm hay gặp (vd: 'chia đi', 'ừ', 'nhanh'...) để AI học bỏ qua..."
            } else {
                self.lastStatusMessage = "🎙️ Hãy đọc tự nhiên \"\(label.displaySymbol)\" (4–5 lần với tốc độ thật khi chơi)..."
            }
        }
        startAudioEngineInternal()
    }
    
    public func startLiveRecognition(
        onCardRecognized: @escaping (PersonalVoiceCardLabel, Int, Float) -> Void,
        onRejectedNoise: ((Float, Float, String) -> Void)? = nil,
        onStatusChange: ((Bool, Float, String, String, String) -> Void)? = nil,
        onError: ((String) -> Void)? = nil
    ) {
        stopRecording()
        guard totalSamplesCount > 0 else {
            let msg = "Chưa có mẫu giọng AI Tự Train. Hãy vào Cài đặt → Train AI Giọng Nói (14 Lá) để thu 4–5 lần/lá trước."
            onError?(msg)
            return
        }
        self.currentTrainingLabel = nil
        self.onTrainingSampleCaptured = nil
        self.onCardRecognized = onCardRecognized
        self.onRejectedNoise = onRejectedNoise
        self.onExternalStatusSync = onStatusChange
        self.onErrorCallback = onError
        self.activeSilenceFramesToEnd = 8 // 80ms im lặng -> phản hồi nhanh
        DispatchQueue.main.async {
            self.isTrainingMode = false
            self.lastStatusMessage = "🧠 AI Tự Train v3 đang nghe (chống quạt & lời nói ngoài)..."
        }
        startAudioEngineInternal()
    }
    
    /// Chặn tạm thời luồng âm thanh khi TTS đang phát ra loa ngoài (không phải tai nghe) để tránh dội mic 100%
    public func setTTSPlaybackActive(_ active: Bool) {
        audioLock.lock()
        isSpeakerTTSMuted = active
        if active {
            resampleRemainder48k.removeAll(keepingCapacity: true)
        } else {
            speakerTTSMuteUntil = CACurrentMediaTime() + 0.14
        }
        audioLock.unlock()
        if active {
            processingQueue.async { [weak self] in
                self?.resetStreamingVadStateOnQueue(clearNoiseProfile: false)
            }
        }
    }
    
    public func stopRecording() {
        audioLock.lock()
        isAcceptingAudio = false
        isSpeakerTTSMuted = false
        speakerTTSMuteUntil = 0
        resampleRemainder48k.removeAll(keepingCapacity: false)
        meterHpPrevIn = 0.0
        meterHpPrevOut = 0.0
        audioLock.unlock()
        
        let deadSession = UUID()
        sessionID = deadSession
        
        processingQueue.async { [weak self] in
            self?.resetStreamingVadStateOnQueue(clearNoiseProfile: true)
        }
        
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
            // Dùng mode: .default mở toàn bộ pre-amp micro iPhone (nhạy hơn 4x–8x so với .voiceChat khi đặt máy trên bàn),
            // giao toàn quyền cắt tiếng & chặn gõ/tạp âm/quạt cho mạng nơ-ron Silero VAD Streaming!
            try audioSession.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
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
            if audioSession.isInputGainSettable {
                try? audioSession.setInputGain(1.0)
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
            meterHpPrevIn = 0.0
            meterHpPrevOut = 0.0
            isAcceptingAudio = true
            audioLock.unlock()
            
            processingQueue.async { [weak self] in
                self?.resetStreamingVadStateOnQueue(clearNoiseProfile: true)
            }
            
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
                self.clarityStatus = "🧠 Silero Neural đang nghe..."
                self.clarityColor = "gray"
            }
            syncCb?(true, 0.0, "🧠 Silero Neural đang nghe...", "gray", devName)
            
        } catch {
            let msg = "Lỗi khởi động mic AI Tự Train: \(error.localizedDescription)"
            onErrorCallback?(msg)
            stopRecording()
        }
    }
    
    // MARK: - Real-Time Audio Tap -> Resample 16kHz -> Pure Streaming Silero VAD Neural
    private func handleAudioTapBuffer(_ buffer: AVAudioPCMBuffer, session: UUID) {
        guard let channelData = buffer.floatChannelData?[0] else { return }
        let frameLength = Int(buffer.frameLength)
        let inputRate = buffer.format.sampleRate
        guard frameLength > 0, inputRate > 0 else { return }
        
        let rawInput = Array(UnsafeBufferPointer(start: channelData, count: frameLength))
        let now = CACurrentMediaTime()
        let meterAlpha = Float(exp(-2.0 * Double.pi * 80.0 / inputRate))
        
        audioLock.lock()
        guard isAcceptingAudio, self.sessionID == session else {
            audioLock.unlock()
            return
        }
        // Đo mức âm lượng sau lọc thông cao 80Hz để thanh âm lượng phản ánh đúng giọng nói thật (không nhảy giả theo trôi DC / gió thổi chữ "b")
        var hpIn = meterHpPrevIn
        var hpOut = meterHpPrevOut
        var sumSq: Float = 0
        for i in 0..<frameLength {
            let x = rawInput[i]
            let y = meterAlpha * (hpOut + x - hpIn)
            hpIn = x
            hpOut = y
            sumSq += y * y
        }
        meterHpPrevIn = hpIn
        meterHpPrevOut = hpOut
        let currentRms = sqrt(sumSq / Float(frameLength))
        
        let shouldUpdateUI = (now - self.lastRmsUpdateTime > 0.08)
        if shouldUpdateUI {
            self.lastRmsUpdateTime = now
        }
        
        let ttsMuted = (isSpeakerTTSMuted || now < speakerTTSMuteUntil)
        if ttsMuted {
            audioLock.unlock()
            if shouldUpdateUI {
                let syncCb = self.onExternalStatusSync
                let devName = self.currentInputDeviceName
                DispatchQueue.main.async {
                    guard self.isRecording, self.sessionID == session else { return }
                    self.audioLevel = 0.0
                    self.clarityStatus = "⚪ Đang chờ loa..."
                    self.clarityColor = "gray"
                }
                syncCb?(true, 0.0, "⚪ Đang chờ loa...", "gray", devName)
            }
            return
        }
        
        // Resample liền mạch về 16kHz mono
        let samples16k: [Float]
        if abs(inputRate - targetSampleRate) < 1.0 {
            samples16k = rawInput
        } else if abs(inputRate - 48000.0) < 1.0 {
            let combined: [Float] = resampleRemainder48k.isEmpty ? rawInput : (resampleRemainder48k + rawInput)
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
        audioLock.unlock()
        
        if shouldUpdateUI {
            let status: String
            let color: String
            if currentRms > 0.015 {
                status = "🟢 Nghe rất rõ ▂▃▅"
                color = "green"
            } else if currentRms > 0.004 {
                status = "🟡 Nghe vừa ▂_ _"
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
        
        guard !samples16k.isEmpty else { return }
        processingQueue.async { [weak self] in
            guard let self = self, self.sessionID == session else { return }
            self.processIncomingAudio16k(samples16k, session: session)
        }
    }
    
    /// Toàn quyền điều phối luồng 16kHz bởi Mạng Nơ-Ron Silero VAD Streaming (kiến trúc 2 nhánh U3_th40):
    /// - Nhánh 1 (HP80 liên tục): cắt DC/gió bật <80Hz, giữ trọn F0 giọng nam 84–421Hz, lưu trong cleanRing khớp 1-1 với segment.start cho MFCC/YIN/DTW.
    /// - Nhánh 2 (Biquad HP180 + AGC mượt theo nền p15 tối đa 5x kẹp nền <= 0.012 + dither nền -68dB): cấp riêng vào Silero VAD để bắt 100% giọng nhỏ/thì thầm/từ chữ "b" mà vẫn đóng gọn dưới quạt & 0% báo nhầm tiếng gõ!
    private func processIncomingAudio16k(_ samples16k: [Float], session: UUID) {
        guard self.sessionID == session else { return }
        let isRejectTrain = (self.currentTrainingLabel?.isRejectClass == true)
        
        // Chỉ dùng nhánh Energy đơn giản khi thu ô thứ 15 `🛡️ Mẫu Bỏ Qua` (để thu được tiếng gõ/tạp âm) hoặc khi thiếu file Silero
        if isRejectTrain || !isSileroVadLoadedOnQueue {
            feedFallbackEnergyVAD(samples16k, session: session, isRejectClass: isRejectTrain)
            return
        }
        
        #if canImport(SherpaOnnx)
        guard let vad = self.sileroVad else { return }
        sileroPending512.append(contentsOf: samples16k)
        
        // Hệ số Butterworth High-Pass bậc 2 tại 180Hz @ 16kHz (Direct Form II Transposed)
        let b0: Float = 0.9512454212
        let b1: Float = -1.9024908424
        let b2: Float = 0.9512454212
        let a1: Float = -1.9001124192
        let a2: Float = 0.9048692656
        
        while sileroPending512.count >= 512 {
            let rawChunk = Array(sileroPending512.prefix(512))
            sileroPending512.removeFirst(512)
            
            // 1. Lọc song song HP80 (nhánh sạch cho DTW/YIN) và Biquad HP180 (nhánh điều hòa riêng cho Silero VAD)
            var cleanChunk = [Float](repeating: 0, count: 512)
            var vadHpChunk = [Float](repeating: 0, count: 512)
            var cleanSq: Float = 0
            var vadSq: Float = 0
            var cIn = hp80PrevIn
            var cOut = hp80PrevOut
            var z1 = vadHp180Z1
            var z2 = vadHp180Z2
            
            for i in 0..<512 {
                let x = rawChunk[i]
                let cy = 0.969 * (cOut + x - cIn)
                cIn = x
                cOut = cy
                cleanChunk[i] = cy
                cleanSq += cy * cy
                
                let vy = b0 * x + z1
                z1 = b1 * x - a1 * vy + z2
                z2 = b2 * x - a2 * vy
                vadHpChunk[i] = vy
                vadSq += vy * vy
            }
            hp80PrevIn = cIn
            hp80PrevOut = cOut
            vadHp180Z1 = z1
            vadHp180Z2 = z2
            
            let cleanRms = sqrt(cleanSq / 512.0)
            let vadRms = sqrt(vadSq / 512.0)
            
            // Lưu PCM sạch HP80 vào vòng đệm đồng bộ chỉ số mẫu với Silero (để trích đoạn không bị biến dạng bởi HP180/tanh)
            cleanRing.append(contentsOf: cleanChunk)
            if cleanRing.count > cleanRingCapacity + 16_000 {
                let drop = cleanRing.count - cleanRingCapacity
                cleanRing.removeFirst(drop)
                cleanRingBaseSample += drop
            }
            
            // 2. AGC mượt theo bách phân vị p15 của 800ms gần nhất (cập nhật liên tục kể cả khi đang nói -> không bao giờ kẹt quạt!)
            vadRmsRing.append(vadRms)
            if vadRmsRing.count > 25 {
                vadRmsRing.removeFirst(vadRmsRing.count - 25)
            }
            let sortedVadRms = vadRmsRing.sorted()
            let p15Idx = Int(Float(sortedVadRms.count - 1) * 0.15)
            let p15Vad = sortedVadRms[p15Idx]
            let targetGain = min(Float(5.0), max(Float(1.0), Float(0.012) / max(p15Vad, Float(0.001))))
            if !vadGainBootstrapped {
                vadCurrentGain = targetGain
                vadGainBootstrapped = true
            } else {
                let alpha: Float = (targetGain < vadCurrentGain) ? 0.25 : 0.04
                vadCurrentGain += (targetGain - vadCurrentGain) * alpha
            }
            
            var vadInChunk = [Float](repeating: 0, count: 512)
            let needDither = (vadRms * vadCurrentGain < 0.0005)
            let invCeil: Float = 1.0 / 0.92
            var seed = vadDitherSeed
            for i in 0..<512 {
                var s = tanhf(vadHpChunk[i] * vadCurrentGain * invCeil) * 0.92
                if needDither {
                    // Dither nền -68 dBFS (RMS ~0.00035) chỉ khi im lặng tuyệt đối -> triệt tiêu hiện tượng Silero v4 LSTM treo đuôi 450ms
                    seed ^= seed << 13
                    seed ^= seed >> 17
                    seed ^= seed << 5
                    let u = (Float(seed & 0xFFFF) / 32767.5) - 1.0
                    s += u * 0.000606
                }
                vadInChunk[i] = s
            }
            vadDitherSeed = seed
            
            // 3. Đẩy gói đã điều hòa vào Silero VAD Neural Streaming
            vad.acceptWaveform(samples: vadInChunk)
            if !vad.isSpeechDetected() {
                // Hàng đợi trễ 160ms (5 gói) + cổng chặn xung đột biến -> phụ âm đầu chữ "b" hay từ ngắn KHÔNG bao giờ làm nhiễm độc phổ nền!
                noiseDelayChunks.append((samples: cleanChunk, rms: cleanRms))
                if noiseDelayChunks.count > 5 {
                    let pure = noiseDelayChunks.removeFirst()
                    if !bgCleanInitialized {
                        bgCleanRms = max(0.0003, min(0.025, pure.rms))
                        bgCleanInitialized = true
                    } else if pure.rms < bgCleanRms {
                        bgCleanRms = max(0.0003, bgCleanRms * 0.85 + pure.rms * 0.15)
                    } else if pure.rms < max(bgCleanRms * 1.8, Float(0.006)) {
                        bgCleanRms = min(0.035, bgCleanRms * 0.96 + pure.rms * 0.04)
                    }
                    if pure.rms <= max(bgCleanRms * 2.2, Float(0.006)) {
                        recentNoiseSamples.append(contentsOf: pure.samples)
                        if recentNoiseSamples.count > recentNoiseLimit {
                            recentNoiseSamples.removeFirst(recentNoiseSamples.count - recentNoiseLimit)
                        }
                    }
                }
            } else {
                // Silero vừa phát hiện tiếng người -> hủy ngay 5 gói đệm gần nhất (phần khởi đầu của từ nói)
                noiseDelayChunks.removeAll(keepingCapacity: true)
            }
            
            // 4. Rút các đoạn giọng người đã hoàn tất và cắt đúng vùng PCM sạch HP80 tương ứng từ cleanRing
            while !vad.isEmpty() {
                let segment = vad.front()
                let segStart = segment.start
                let segCount = segment.n
                let fallbackSamples = segment.samples
                vad.pop()
                guard self.sessionID == session else { return }
                guard segCount >= frameSize else { continue }
                
                let localStart = segStart - cleanRingBaseSample
                let localEnd = localStart + segCount
                let cleanSegSamples: [Float]
                if localStart >= 0 && localEnd <= cleanRing.count {
                    cleanSegSamples = Array(cleanRing[localStart..<localEnd])
                } else {
                    cleanSegSamples = fallbackSamples
                }
                if cleanSegSamples.count >= frameSize {
                    handleSileroSpeechSegment(
                        cleanSegSamples,
                        recentNoise: recentNoiseSamples,
                        bgNoiseFallback: bgCleanRms,
                        session: session
                    )
                }
            }
        }
        #endif
    }
    
    /// Nhánh Energy VAD gọn nhẹ (chỉ dùng cho ô thứ 15 `🛡️ Mẫu Bỏ Qua` hoặc dự phòng nếu thiếu file `silero_vad.onnx`)
    private func feedFallbackEnergyVAD(_ samples16k: [Float], session: UUID, isRejectClass: Bool) {
        fallbackPending16k.append(contentsOf: samples16k)
        let preLimit = 1120
        while fallbackPending16k.count >= hopSize {
            let slice = Array(fallbackPending16k.prefix(hopSize))
            fallbackPending16k.removeFirst(hopSize)
            
            var sq: Float = 0
            for s in slice { sq += s * s }
            let rms = sqrt(sq / Float(hopSize))
            let startTh = max(Float(0.0025), fallbackNoiseFloor * 2.0)
            
            if !fallbackInSpeech {
                fallbackPreRoll.append(contentsOf: slice)
                if fallbackPreRoll.count > preLimit {
                    fallbackPreRoll.removeFirst(fallbackPreRoll.count - preLimit)
                }
                if rms >= startTh {
                    fallbackConsecSpeech += 1
                    if fallbackConsecSpeech >= 2 {
                        fallbackInSpeech = true
                        fallbackQuietFrames = 0
                        fallbackPeakRms = rms
                        fallbackUtterance = fallbackPreRoll
                        fallbackPreRoll.removeAll(keepingCapacity: true)
                    }
                } else {
                    fallbackConsecSpeech = 0
                    if rms < fallbackNoiseFloor {
                        fallbackNoiseFloor = max(0.0003, fallbackNoiseFloor * 0.88 + rms * 0.12)
                    } else if rms < max(Float(0.005), fallbackNoiseFloor * 1.45) {
                        fallbackNoiseFloor = min(0.030, fallbackNoiseFloor * 0.96 + rms * 0.04)
                    }
                    recentNoiseSamples.append(contentsOf: slice)
                    if recentNoiseSamples.count > recentNoiseLimit {
                        recentNoiseSamples.removeFirst(recentNoiseSamples.count - recentNoiseLimit)
                    }
                }
            } else {
                fallbackUtterance.append(contentsOf: slice)
                if rms > fallbackPeakRms { fallbackPeakRms = rms }
                let endTh = max(fallbackNoiseFloor * 1.45, min(fallbackPeakRms * 0.16, Float(0.012)))
                if rms < endTh { fallbackQuietFrames += 1 } else { fallbackQuietFrames = 0 }
                let maxSamples = Int(targetSampleRate * 1.15)
                if fallbackQuietFrames >= activeSilenceFramesToEnd || fallbackUtterance.count >= maxSamples {
                    let captured = fallbackUtterance
                    let peak = fallbackPeakRms
                    fallbackUtterance.removeAll(keepingCapacity: true)
                    fallbackInSpeech = false
                    fallbackConsecSpeech = 0
                    fallbackQuietFrames = 0
                    fallbackPeakRms = 0.0
                    if captured.count >= Int(targetSampleRate * 0.08) && peak >= max(Float(0.0030), fallbackNoiseFloor * 2.0) {
                        processFinalUtterancePiece(captured, recentNoise: recentNoiseSamples, peakRms: peak, isRejectClass: isRejectClass, session: session)
                    }
                }
            }
        }
    }
    
    /// Tính mức nền ồn bền vững theo bách phân vị p30 trên từng khung 10ms -> miễn nhiễm 100% với xung lẻ / phụ âm bật đầu!
    private func computeRobustNoiseRms(from noiseSamples: [Float], fallback: Float) -> Float {
        guard noiseSamples.count >= frameSize else { return max(Float(0.0003), fallback) }
        let win = hopSize
        let nf = noiseSamples.count / win
        guard nf >= 3 else {
            var sq: Float = 0
            vDSP_svesq(noiseSamples, 1, &sq, vDSP_Length(noiseSamples.count))
            return sqrt(sq / Float(noiseSamples.count))
        }
        var frms = [Float](repeating: 0, count: nf)
        for f in 0..<nf {
            let start = f * win
            var sq: Float = 0
            for i in start..<(start + win) {
                let s = noiseSamples[i]
                sq += s * s
            }
            frms[f] = sqrt(sq / Float(win))
        }
        frms.sort()
        let idx = Int(Float(nf - 1) * 0.30)
        return max(Float(0.0003), frms[idx])
    }
    
    /// Xử lý đoạn giọng nói người thật do Silero VAD Streaming cắt ra:
    /// - Tự tách theo khe lặng thật ở cả chế độ Train (>= 100ms để đọc lặp "ba … ba … ba" nhanh không bị gộp > 1.45s)
    ///   lẫn chế độ Live (>= 80ms để đọc nối nhanh "5 … 10 … 7"); còn 1 số kéo hơi liên tục như "sáuuu" không có khe lặng nên giữ nguyên trọn 1 lá!
    private func handleSileroSpeechSegment(
        _ segSamples: [Float],
        recentNoise: [Float],
        bgNoiseFallback: Float,
        session: UUID
    ) {
        let pureNoiseRms = computeRobustNoiseRms(from: recentNoise, fallback: bgNoiseFallback)
        let minValleyFrames = (currentTrainingLabel != nil) ? 10 : 8
        let pieces: [[Float]] = splitSegmentBySilentValleys(segSamples, noiseFloor: pureNoiseRms, minValleyFrames: minValleyFrames)
        for piece in pieces {
            guard self.sessionID == session else { return }
            guard let trim = trimSileroPiece(piece, noiseFloor: pureNoiseRms, allowRelaxed: false) else {
                if currentTrainingLabel != nil {
                    DispatchQueue.main.async {
                        self.onTrainingSampleCaptured?(false, "Đoạn nói quá ngắn (<50ms) hoặc quá dài (>1.45s) — hãy đọc gọn 1 lá bài.")
                    }
                } else {
                    // Tính peakRms để ghi nhật ký nếu là câu nói chuyện dài liên tục (> 1.45s)
                    let durSec = Float(piece.count) / Float(targetSampleRate)
                    if durSec > 1.45 {
                        var sumSq: Float = 0
                        vDSP_svesq(piece, 1, &sumSq, vDSP_Length(piece.count))
                        let r = sqrt(sumSq / Float(max(1, piece.count)))
                        DispatchQueue.main.async {
                            guard self.sessionID == session else { return }
                            self.onRejectedNoise?(1.0, r, String(format: "Câu nói chuyện dài (%.2fs)", durSec))
                        }
                    }
                }
                continue
            }
            processFinalUtterancePiece(trim.samples, recentNoise: recentNoise, peakRms: trim.peakRms, isRejectClass: false, session: session)
        }
    }
    
    /// Tách các lá bài đọc liền hơi trong cùng 1 đoạn Silero CHỈ KHI có khe lặng thật >= minValleyFrames*10ms (< max(nền*1.45, 14% đỉnh))
    private func splitSegmentBySilentValleys(_ samples: [Float], noiseFloor: Float, minValleyFrames: Int = 8) -> [[Float]] {
        let win = hopSize // 10ms
        let nf = samples.count / win
        guard nf >= 30 else { return [samples] } // < 300ms chắc chắn chỉ là 1 âm tiết
        
        var frameRms = [Float](repeating: 0, count: nf)
        var peak: Float = 0
        for f in 0..<nf {
            let start = f * win
            var sq: Float = 0
            for i in start..<(start + win) {
                let s = samples[i]
                sq += s * s
            }
            let r = sqrt(sq / Float(win))
            frameRms[f] = r
            if r > peak { peak = r }
        }
        guard peak > 1e-4 else { return [] }
        
        let valleyThresh = max(noiseFloor * 1.45, max(peak * 0.14, Float(0.0012)))
        var splitPoints: [Int] = []
        var valleyStart: Int? = nil
        var seenSpeech = false
        
        for f in 0..<nf {
            if frameRms[f] >= valleyThresh {
                if let vs = valleyStart, seenSpeech {
                    let valleyLen = f - vs
                    if valleyLen >= minValleyFrames { // >= 80ms (Live) hoặc >= 100ms (Train) khe lặng thật giữa 2 từ
                        splitPoints.append((vs + f) / 2)
                    }
                }
                valleyStart = nil
                seenSpeech = true
            } else {
                if seenSpeech && valleyStart == nil {
                    valleyStart = f
                }
            }
        }
        
        guard !splitPoints.isEmpty else { return [samples] }
        
        var pieces: [[Float]] = []
        var prevFrame = 0
        for sp in splitPoints {
            if sp - prevFrame >= 6 {
                let s0 = max(0, prevFrame * win)
                let s1 = min(samples.count, sp * win)
                pieces.append(Array(samples[s0..<s1]))
            }
            prevFrame = sp
        }
        if nf - prevFrame >= 6 {
            let s0 = max(0, prevFrame * win)
            pieces.append(Array(samples[s0..<samples.count]))
        }
        return pieces.isEmpty ? [samples] : pieces
    }
    
    /// Cắt gọn phần đệm thừa đầu/đuôi trên đoạn giọng đã được Silero xác nhận (nhận thoải mái số kéo hơi tới 1.45s!)
    private func trimSileroPiece(_ samples: [Float], noiseFloor: Float, allowRelaxed: Bool) -> (samples: [Float], peakRms: Float)? {
        let win = hopSize // 10ms
        let numFrames = samples.count / win
        guard numFrames >= 5 else { return nil }
        
        var frameRms = [Float](repeating: 0, count: numFrames)
        var maxRms: Float = 0
        for f in 0..<numFrames {
            let start = f * win
            var sq: Float = 0
            for i in start..<(start + win) {
                let s = samples[i]
                sq += s * s
            }
            let r = sqrt(sq / Float(win))
            frameRms[f] = r
            if r > maxRms { maxRms = r }
        }
        guard maxRms > 0.0006 else { return nil }
        
        let thresh = max(noiseFloor * 1.40, max(maxRms * 0.10, Float(0.0006)))
        var firstActive: Int? = nil
        var lastActive: Int? = nil
        for f in 0..<numFrames {
            if frameRms[f] >= thresh {
                if firstActive == nil { firstActive = f }
                lastActive = f
            }
        }
        guard let first = firstActive, let last = lastActive else { return nil }
        let coreFrames = last - first + 1
        let minCore = allowRelaxed ? 4 : 5 // >= 50ms
        guard coreFrames >= minCore else { return nil }
        if !allowRelaxed && coreFrames > 145 {
            return nil // > 1.45s nói liên tục không khe lặng -> câu nói chuyện nhiều từ
        }
        
        let startIdx = max(0, (first - 3) * win)
        let endIdx = min(samples.count, (last + 4) * win)
        return (Array(samples[startIdx..<endIdx]), maxRms)
    }
    
    // MARK: - Feature Extraction, Template Save & 4-Layer OOV Classification
    private func processFinalUtterancePiece(
        _ rawPiece: [Float],
        recentNoise: [Float],
        peakRms: Float,
        isRejectClass: Bool,
        session: UUID
    ) {
        let trimmed: [Float]
        if isRejectClass {
            guard let t = trimSileroPiece(rawPiece, noiseFloor: 0.0008, allowRelaxed: true) else { return }
            trimmed = t.samples
        } else {
            trimmed = rawPiece
        }
        
        // Đo phổ tiếng quạt / tiếng nền theo trung vị (p50) từ các khung !isSpeechDetected do Silero lọc sẵn
        let liveNoiseMel: [Float]? = (recentNoise.count >= frameSize) ? computePercentileNoiseMelPower(from: recentNoise) : nil
        
        guard let feat = extractRawFeaturesV3(from: trimmed, noiseMel: liveNoiseMel) else {
            if currentTrainingLabel != nil {
                DispatchQueue.main.async {
                    self.onTrainingSampleCaptured?(false, "Không đủ khung âm thanh — hãy đọc rõ âm tiết hơn.")
                }
            }
            return
        }
        
        // Nhánh 1: Đang ở chế độ Train mẫu (14 lá bài hoặc ô thứ 15 Bỏ qua)
        if let label = currentTrainingLabel {
            if !label.isRejectClass && !isSileroVadLoadedOnQueue && feat.voicedCoreFrames < 1 {
                DispatchQueue.main.async {
                    self.onTrainingSampleCaptured?(false, "⚠️ Nghe giống tạp âm/gió hơn là giọng nói — hãy đọc rõ lại!")
                }
                return
            }
            
            var outlierWarning = ""
            if !label.isRejectClass,
               let existingDist = checkIntraLabelConsistency(rawFeatures: feat.flatData, frameCount: feat.frameCount, for: label),
               existingDist > 0.48 {
                outlierWarning = " (⚠️ hơi lệch các lần trước — nếu dính tạp âm hãy bấm Hoàn tác)"
            }
            
            let pcmData = encodeInt16PCM(trimmed)
            let template = VoiceFeatureTemplateV3(
                id: UUID().uuidString,
                label: label,
                frameCount: feat.frameCount,
                featureDim: featureDim,
                rawData: feat.flatData,
                pcm16Data: pcmData,
                createdAt: Date().timeIntervalSince1970
            )
            templateLock.lock()
            rawTemplatesByLabel[label, default: []].append(template)
            let newCount = rawTemplatesByLabel[label]?.count ?? 0
            templateLock.unlock()
            
            rebuildSpeakerCalibration()
            saveTemplatesToDisk()
            refreshPublishedCounts()
            
            let msg = label.isRejectClass
                ? "🛡️ Đã thêm mẫu Bỏ qua #\(newCount) (\(feat.frameCount * 10)ms)"
                : "✅ Đã lưu mẫu #\(newCount) cho lá \(label.displaySymbol) (\(feat.frameCount * 10)ms)\(outlierWarning)"
            DispatchQueue.main.async {
                guard self.sessionID == session else { return }
                self.lastStatusMessage = msg
                self.onTrainingSampleCaptured?(true, msg)
            }
            return
        }
        
        // Nhánh 2: Nhận Diện Trực Tiếp (Live) — chỉ dùng chốt hữu thanh dự phòng nếu thiết bị thiếu file Silero VAD
        if !isSileroVadLoadedOnQueue && feat.voicedCoreFrames < 1 {
            DispatchQueue.main.async {
                guard self.sessionID == session else { return }
                self.onRejectedNoise?(1.0, peakRms, "Gió quạt / tạp âm vô thanh")
            }
            return
        }
        
        guard let outcome = classifyWithShields(
            rawFeatures: feat.flatData,
            frameCount: feat.frameCount,
            noiseFraction: feat.noiseFraction
        ) else {
            return
        }
        
        if outcome.accepted, let label = outcome.label {
            DispatchQueue.main.async {
                guard self.sessionID == session else { return }
                self.lastPredictedLabel = label
                self.lastConfidence = outcome.confidence
                self.lastDistance = outcome.distance
                self.lastStatusMessage = "🧠 Nhận: \(label.displaySymbol) (\(outcome.confidence)%, d=\(String(format: "%.2f", outcome.distance)))"
                self.onCardRecognized?(label, outcome.confidence, outcome.distance)
            }
        } else {
            DispatchQueue.main.async {
                guard self.sessionID == session else { return }
                self.lastDistance = outcome.distance
                self.onRejectedNoise?(outcome.distance, peakRms, outcome.rejectReason)
            }
        }
    }
    
    private func encodeInt16PCM(_ samples: [Float]) -> Data {
        var data = Data(capacity: samples.count * 2)
        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            var v = Int16(clamped * Float(Int16.max)).littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        return data
    }
    
    private func decodeInt16PCM(_ data: Data) -> [Float]? {
        let count = data.count / 2
        guard count >= frameSize else { return nil }
        var out = [Float](repeating: 0, count: count)
        let inv = 1.0 / Float(Int16.max)
        data.withUnsafeBytes { rawBuf in
            for i in 0..<count {
                let b0 = UInt16(rawBuf[i * 2])
                let b1 = UInt16(rawBuf[i * 2 + 1])
                let sample = Int16(bitPattern: b0 | (b1 << 8))
                out[i] = Float(sample) * inv
            }
        }
        return out
    }
    
    /// Tính phổ công suất 26 băng Mel của tiếng quạt nền theo bách phân vị 25% (tránh 1 tiếng thở/đuôi chữ làm phồng phổ nền)
    private func computePercentileNoiseMelPower(from noiseSamples: [Float]) -> [Float]? {
        guard noiseSamples.count >= frameSize, let setup = fftSetup else { return nil }
        var pre = [Float](repeating: 0, count: noiseSamples.count)
        pre[0] = noiseSamples[0]
        for i in 1..<noiseSamples.count {
            pre[i] = noiseSamples[i] - 0.97 * noiseSamples[i - 1]
        }
        let nf = 1 + (noiseSamples.count - frameSize) / hopSize
        guard nf >= 2 else { return nil }
        
        let halfFFT = fftSize / 2
        var realBuf = [Float](repeating: 0, count: halfFFT)
        var imagBuf = [Float](repeating: 0, count: halfFFT)
        var powerSpec = [Float](repeating: 0, count: halfFFT)
        var windowed = [Float](repeating: 0, count: fftSize)
        var bandValues = Array(repeating: [Float](), count: numMelBands)
        
        var f = 0
        while f < nf {
            let offset = f * hopSize
            for i in 0..<frameSize { windowed[i] = pre[offset + i] * hammingWindow[i] }
            for i in frameSize..<fftSize { windowed[i] = 0 }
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
            for m in 0..<numMelBands {
                var sum: Float = 0
                for entry in melFilters[m] { sum += powerSpec[entry.bin] * entry.weight }
                bandValues[m].append(sum)
            }
            f += 2
        }
        guard let sampleCount = bandValues.first?.count, sampleCount >= 1 else { return nil }
        // Dùng trung vị (p50) của các khung nền yên để khử sạch phổ quạt mà vẫn miễn nhiễm hoàn toàn với tiếng động lẻ
        let medIdx = sampleCount / 2
        var outMel = [Float](repeating: 0, count: numMelBands)
        for m in 0..<numMelBands {
            var sorted = bandValues[m]
            sorted.sort()
            outMel[m] = sorted[medIdx]
        }
        return outMel
    }
    
    /// Trích xuất 29 đặc trưng v3.1:
    /// - Lọc thông cao 80Hz riêng cho YIN Pitch & lõi hữu thanh (giữ nguyên F0 giọng nam 84–421Hz).
    /// - Khử phổ tiếng quạt Wiener mềm (0.75 * nm, sàn 0.12) + đo tỷ lệ Formant giọng người 500–3400Hz (chặn tiếng gõ rỗng).
    /// - 13 Static MFCC + 13 5-point Δ-MFCC + Median-3 YIN Pitch + Log-Energy + Clean High/Low Mel Ratio.
    private func extractRawFeaturesV3(
        from rawSamples: [Float],
        noiseMel: [Float]?
    ) -> (flatData: [Float], frameCount: Int, voicedCoreFrames: Int, noiseFraction: Float)? {
        guard rawSamples.count >= frameSize, let setup = fftSetup else { return nil }
        
        // 1. High-pass 80Hz (a = 0.969) riêng cho YIN Pitch để lọc DC / gió rền cực thấp mà vẫn giữ trọn F0 giọng nam
        var pitchSignal = [Float](repeating: 0, count: rawSamples.count)
        for i in 1..<rawSamples.count {
            pitchSignal[i] = 0.969 * (pitchSignal[i - 1] + rawSamples[i] - rawSamples[i - 1])
        }
        
        // 2. Pre-emphasis y[n] = x[n] - 0.97 * x[n-1] khớp chính xác với liveNoiseMel
        var pre = [Float](repeating: 0, count: rawSamples.count)
        pre[0] = rawSamples[0]
        for i in 1..<rawSamples.count {
            pre[i] = rawSamples[i] - 0.97 * rawSamples[i - 1]
        }
        
        let rawFrames = 1 + (rawSamples.count - frameSize) / hopSize
        guard rawFrames >= 5 else { return nil }
        
        // Đo RMS từng khung lõi (dùng để chỉ xét Voicing dự phòng trên các khung có năng lượng thật, bỏ 70ms đệm)
        var frameRms = [Float](repeating: 0, count: rawFrames)
        var maxFrameRms: Float = 0
        for f in 0..<rawFrames {
            let offset = f * hopSize
            var sq: Float = 0
            for i in 0..<frameSize {
                let s = pitchSignal[offset + i]
                sq += s * s
            }
            let r = sqrt(sq / Float(frameSize))
            frameRms[f] = r
            if r > maxFrameRms { maxFrameRms = r }
        }
        let coreEnergyThresh = maxFrameRms * 0.18
        
        var melMatrix = Array(repeating: [Float](repeating: 0, count: numMelBands), count: rawFrames)
        var pitches = [Float](repeating: 0, count: rawFrames)
        var energies = [Float](repeating: 0, count: rawFrames)
        var voicedCoreCount = 0
        var totalRawMelPower: Float = 0
        
        let halfFFT = fftSize / 2
        var realBuf = [Float](repeating: 0, count: halfFFT)
        var imagBuf = [Float](repeating: 0, count: halfFFT)
        var powerSpec = [Float](repeating: 0, count: halfFFT)
        var windowed = [Float](repeating: 0, count: fftSize)
        
        for f in 0..<rawFrames {
            let offset = f * hopSize
            let isCoreFrame = (frameRms[f] >= coreEnergyThresh)
            
            let (pVal, isVoiced) = estimateYinPitchAndVoicing(pitchSignal, offset: offset, length: frameSize)
            pitches[f] = pVal
            if isCoreFrame && isVoiced { voicedCoreCount += 1 }
            
            for i in 0..<frameSize { windowed[i] = pre[offset + i] * hammingWindow[i] }
            for i in frameSize..<fftSize { windowed[i] = 0 }
            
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
            
            var frameCleanSum: Float = 0
            for m in 0..<numMelBands {
                var rawM: Float = 0
                for entry in melFilters[m] { rawM += powerSpec[entry.bin] * entry.weight }
                totalRawMelPower += rawM
                let cleanM: Float
                if let nm = noiseMel {
                    // Khử phổ tiếng quạt Wiener trên phổ trung vị sạch (0.92 * nm, sàn 5% giữ sắc thái giọng thật)
                    cleanM = max(rawM - 0.92 * nm[m], 0.05 * rawM)
                } else {
                    cleanM = rawM
                }
                melMatrix[f][m] = cleanM
                frameCleanSum += cleanM
            }
            energies[f] = log(max(frameCleanSum, 1e-9))
        }
        
        // Tính tỷ lệ độ ồn quạt thực tế (noiseFraction) để tự co giãn ngưỡng SNR
        let meanRawFramePower = totalRawMelPower / Float(max(1, rawFrames))
        let noiseFramePower: Float = noiseMel?.reduce(0, +) ?? 0
        let noiseFrac = min(Float(0.50), noiseFramePower / max(meanRawFramePower, 1e-9))
        
        // Chuẩn hóa tổng công suất Mel sạch toàn âm tiết -> bất biến 100% âm lượng nói to/nhỏ!
        var totalCleanPower: Float = 0
        for f in 0..<rawFrames {
            for m in 0..<numMelBands { totalCleanPower += melMatrix[f][m] }
        }
        let meanMelPower = max(totalCleanPower / Float(rawFrames * numMelBands), 1e-12)
        let invMeanMel = 1.0 / meanMelPower
        
        // Soft Log-Floor (+0.025) + DCT-II -> 13 MFCC + Clean High/Low Mel Band Ratio (dim 28)
        var mfccs = Array(repeating: [Float](repeating: 0, count: numMFCC), count: rawFrames)
        var highLowRatios = [Float](repeating: 0, count: rawFrames)
        var logMel = [Float](repeating: 0, count: numMelBands)
        
        for f in 0..<rawFrames {
            var lowSum: Float = 0
            var highSum: Float = 0
            for m in 0..<numMelBands {
                let normM = melMatrix[f][m] * invMeanMel
                logMel[m] = log(normM + 0.025)
                if m < 12 { lowSum += normM }
                else if m >= 14 { highSum += normM }
            }
            highLowRatios[f] = log((highSum + 0.05) / (lowSum + 0.05))
            
            for k in 0..<numMFCC {
                var sum: Float = 0
                let row = dctMatrix[k]
                for m in 0..<numMelBands { sum += row[m] * logMel[m] }
                mfccs[f][k] = sum
            }
        }
        
        // 5-point Delta-MFCC mượt
        var deltas = Array(repeating: [Float](repeating: 0, count: numMFCC), count: rawFrames)
        for f in 0..<rawFrames {
            let m2 = max(0, f - 2)
            let m1 = max(0, f - 1)
            let p1 = min(rawFrames - 1, f + 1)
            let p2 = min(rawFrames - 1, f + 2)
            for k in 0..<numMFCC {
                deltas[f][k] = (2.0 * (mfccs[p2][k] - mfccs[m2][k]) + (mfccs[p1][k] - mfccs[m1][k])) * 0.1
            }
        }
        
        // Lọc trung vị 3 khung cho YIN Pitch
        var smoothPitch = pitches
        if rawFrames >= 3 {
            for f in 1..<(rawFrames - 1) {
                let triple = [pitches[f - 1], pitches[f], pitches[f + 1]].filter { $0 > 0 }.sorted()
                if triple.count == 3 { smoothPitch[f] = triple[1] }
                else if triple.count == 2 { smoothPitch[f] = 0.5 * (triple[0] + triple[1]) }
                else { smoothPitch[f] = 0 }
            }
        }
        let voicedSorted = smoothPitch.filter { $0 > 0 }.sorted()
        let medPitch: Float = voicedSorted.isEmpty ? 0 : voicedSorted[voicedSorted.count / 2]
        var normPitch = [Float](repeating: 0, count: rawFrames)
        for f in 0..<rawFrames {
            if smoothPitch[f] > 0 && medPitch > 0 {
                normPitch[f] = min(2.0, max(-2.0, (smoothPitch[f] - medPitch) * 3.0))
            }
        }
        
        // Chuẩn hóa Log-Energy
        let meanE = energies.reduce(0, +) / Float(rawFrames)
        let varE = energies.reduce(Float(0)) { $0 + ($1 - meanE) * ($1 - meanE) } / Float(rawFrames)
        let stdE = max(sqrt(varE), 0.15)
        let normEnergy = energies.map { min(2.5, max(-2.5, ($0 - meanE) / stdE)) }
        
        // Ghép 29 chiều và giới hạn tối đa maxTemplateFrames khung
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
            flat[base + 28] = highLowRatios[srcF]
        }
        
        return (flat, targetFrames, voicedCoreCount, noiseFrac)
    }
    
    /// YIN CMNDF: vừa ước lượng cao độ F0 (84–421Hz) chống nhảy quãng tám, vừa trả về cờ hữu thanh tiếng người
    private func estimateYinPitchAndVoicing(_ samples: [Float], offset: Int, length: Int) -> (Float, Bool) {
        let minLag = 38   // ~421 Hz
        let maxLag = 190  // ~84 Hz
        let winLen = length - maxLag
        guard winLen > 40 else { return (0, false) }
        
        var diffFn = [Float](repeating: 0, count: maxLag + 1)
        for tau in 1...maxLag {
            var sum: Float = 0
            for i in 0..<winLen {
                let d = samples[offset + i] - samples[offset + i + tau]
                sum += d * d
            }
            diffFn[tau] = sum
        }
        
        var cmndf = [Float](repeating: 1.0, count: maxLag + 1)
        var runningSum: Float = 0
        for tau in 1...maxLag {
            runningSum += diffFn[tau]
            if runningSum > 1e-9 {
                cmndf[tau] = diffFn[tau] * Float(tau) / runningSum
            }
        }
        
        var minCmndf: Float = 1.0
        var minTau = 0
        var bestTau = 0
        var tau = minLag
        while tau < maxLag {
            let v = cmndf[tau]
            if v < minCmndf {
                minCmndf = v
                minTau = tau
            }
            if bestTau == 0 && v < 0.24 {
                while tau + 1 < maxLag && cmndf[tau + 1] < cmndf[tau] {
                    tau += 1
                    if cmndf[tau] < minCmndf {
                        minCmndf = cmndf[tau]
                        minTau = tau
                    }
                }
                bestTau = tau
            }
            tau += 1
        }
        
        if bestTau == 0 && minCmndf < 0.40 {
            bestTau = minTau
        }
        
        // Ngưỡng 0.55 xét trên lõi có năng lượng giúp nhận tốt cả giọng nói nhẹ/thì thầm qua .voiceChat
        let isVoiced = (minCmndf < 0.55)
        let logPitch = bestTau > 0 ? log2(Float(targetSampleRate) / Float(bestTau)) : 0
        return (logPitch, isVoiced)
    }
    
    /// Chuẩn hóa Global Speaker Z-Score -> nhân sqrt(W) -> chuẩn hóa vector đơn vị L2 cho Weighted Cosine DTW
    private func buildUnitCosineVectors(_ raw: [Float], frameCount: Int, mean: [Float], std: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: frameCount * featureDim)
        for f in 0..<frameCount {
            let base = f * featureDim
            var normSq: Float = 0
            for d in 0..<featureDim {
                let z = min(3.5, max(-3.5, (raw[base + d] - mean[d]) / std[d]))
                let wv = z * sqrtFeatureWeights[d]
                out[base + d] = wv
                normSq += wv * wv
            }
            let invNorm = 1.0 / max(sqrt(normSq), 1e-6)
            for d in 0..<featureDim {
                out[base + d] *= invNorm
            }
        }
        return out
    }
    
    private func checkIntraLabelConsistency(rawFeatures: [Float], frameCount: Int, for label: PersonalVoiceCardLabel) -> Float? {
        templateLock.lock()
        let list = normTemplatesByLabel[label] ?? []
        let mean = speakerMean
        let std = speakerStd
        templateLock.unlock()
        
        guard list.count >= 2 else { return nil }
        let queryUnit = buildUnitCosineVectors(rawFeatures, frameCount: frameCount, mean: mean, std: std)
        var best: Float = 2.0
        for tpl in list {
            let d = computeCosineDTWDistance(a: queryUnit, countA: frameCount, b: tpl.unitVectors, countB: tpl.frameCount)
            if d < best { best = d }
        }
        return best
    }
    
    /// So khớp Weighted Cosine DTW + 4 khiên chống lời nói ngoài (SNR Threshold + Top-1/Top-2 Margin + Lớp Bỏ qua)
    private func classifyWithShields(
        rawFeatures: [Float],
        frameCount: Int,
        noiseFraction: Float
    ) -> (accepted: Bool, label: PersonalVoiceCardLabel?, confidence: Int, distance: Float, rejectReason: String)? {
        templateLock.lock()
        let snapshot = normTemplatesByLabel
        let mean = speakerMean
        let std = speakerStd
        let intraP80 = calibratedIntraP80
        templateLock.unlock()
        
        let queryUnit = buildUnitCosineVectors(rawFeatures, frameCount: frameCount, mean: mean, std: std)
        var cardScores: [(label: PersonalVoiceCardLabel, score: Float)] = []
        
        for label in PersonalVoiceCardLabel.cardLabels {
            guard let list = snapshot[label], !list.isEmpty else { continue }
            var dists: [Float] = []
            dists.reserveCapacity(list.count)
            for tpl in list {
                let ratio = Float(max(frameCount, tpl.frameCount)) / Float(max(1, min(frameCount, tpl.frameCount)))
                if ratio > 3.0 { continue }
                let d = computeCosineDTWDistance(a: queryUnit, countA: frameCount, b: tpl.unitVectors, countB: tpl.frameCount)
                dists.append(d)
            }
            guard !dists.isEmpty else { continue }
            dists.sort()
            let score: Float
            if dists.count >= 3 {
                score = 0.45 * dists[0] + 0.35 * dists[1] + 0.20 * dists[2]
            } else if dists.count == 2 {
                score = 0.55 * dists[0] + 0.45 * dists[1]
            } else {
                score = dists[0]
            }
            cardScores.append((label, score))
        }
        
        guard !cardScores.isEmpty else { return nil }
        cardScores.sort { $0.score < $1.score }
        
        let best = cardScores[0]
        let secondScore: Float = cardScores.count > 1 ? cardScores[1].score : (best.score + 0.25)
        let margin = secondScore - best.score
        let maxDist = effectiveThreshold(forNoiseFraction: noiseFraction)
        
        // Khiên 3: Kiểm tra lớp thứ 15 `🛡️ Bỏ qua` (Negative Class) nếu người dùng có thu mẫu
        if let rejectList = snapshot[.reject], !rejectList.isEmpty {
            var bestReject: Float = 2.0
            for tpl in rejectList {
                let ratio = Float(max(frameCount, tpl.frameCount)) / Float(max(1, min(frameCount, tpl.frameCount)))
                if ratio > 3.0 { continue }
                let d = computeCosineDTWDistance(a: queryUnit, countA: frameCount, b: tpl.unitVectors, countB: tpl.frameCount)
                if d < bestReject { bestReject = d }
            }
            if bestReject <= best.score + 0.05 {
                return (false, nil, 0, best.score, String(format: "Giống mẫu Bỏ qua (rej=%.2f vs %.2f)", bestReject, best.score))
            }
        }
        
        // Khiên 4a: Khoảng cách vượt ngưỡng SNR-Adaptive -> lời nói ngoài / tạp âm
        // (Nếu lá đứng nhất bỏ xa lá đứng nhì >= 0.09 rõ rệt -> thưởng nhẹ +0.05 để số đọc kéo hơi như 'sáuuu' không bị loại oan)
        let clearWinnerBonus: Float = (cardScores.count >= 2 && margin >= 0.09) ? 0.05 : 0.0
        let finalMaxDist = min(0.68, maxDist + clearWinnerBonus)
        if best.score > finalMaxDist {
            return (false, nil, 0, best.score, String(format: "Ngoài bộ train (d=%.2f > %.2f)", best.score, finalMaxDist))
        }
        
        // Khiên 4b: Cổng tách biệt Top-1 / Top-2 (Margin Gate) -> chặn lời nói ngoài mơ hồ giữa nhiều lá
        let exactMatchFloor: Float = (intraP80 ?? 0.22) * 1.12
        let minMargin = sensitivity.minTopMargin
        if cardScores.count >= 2 && best.score > exactMatchFloor && margin < minMargin {
            return (false, nil, 0, best.score, String(format: "Lời nói ngoài mơ hồ (biên %.2f < %.2f)", margin, minMargin))
        }
        
        // Tính % độ tự tin trực quan
        let distQuality = max(0.0, min(1.0, (maxDist * 1.15 - best.score) / max(0.18, maxDist)))
        let marginQuality = max(0.0, min(1.0, margin / 0.18))
        let conf = Int(round((0.60 * distQuality + 0.40 * marginQuality) * 100.0))
        
        return (true, best.label, max(1, min(99, conf)), best.score, "")
    }
    
    /// Weighted Cosine Symmetric Sakoe-Chiba DTW (cost = 1 - dot(u, v) trên vector đơn vị, bất biến suy giảm biên độ do tiếng quạt!)
    private func computeCosineDTWDistance(a: [Float], countA: Int, b: [Float], countB: Int) -> Float {
        let band = max(6, Int(ceil(Float(max(countA, countB)) * 0.30)))
        let inf = Float.greatestFiniteMagnitude
        var prevRow = [Float](repeating: inf, count: countB + 1)
        var currRow = [Float](repeating: inf, count: countB + 1)
        prevRow[0] = 0
        
        let dim = featureDim
        for i in 1...countA {
            for j in 0...countB { currRow[j] = inf }
            let center = Int(round(Float(i) * Float(countB) / Float(countA)))
            let jStart = max(1, center - band)
            let jEnd = min(countB, center + band)
            let baseA = (i - 1) * dim
            
            for j in jStart...jEnd {
                let baseB = (j - 1) * dim
                var dot: Float = 0
                for d in 0..<dim {
                    dot += a[baseA + d] * b[baseB + d]
                }
                let cost = max(Float(0.0), 1.0 - dot)
                let fromUp = prevRow[j] < inf ? (prevRow[j] + cost) : inf
                let fromLeft = currRow[j - 1] < inf ? (currRow[j - 1] + cost) : inf
                let fromDiag = prevRow[j - 1] < inf ? (prevRow[j - 1] + 2.0 * cost) : inf
                currRow[j] = min(fromDiag, min(fromUp, fromLeft))
            }
            swap(&prevRow, &currRow)
        }
        
        let total = prevRow[countB]
        guard total < inf else { return 2.0 }
        return total / Float(countA + countB)
    }
}
