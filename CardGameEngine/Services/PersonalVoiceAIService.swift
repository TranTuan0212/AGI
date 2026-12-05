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
    
    // Hardware Audio Engine & Endpoint State
    private var audioEngine: AVAudioEngine?
    private var isTapInstalled: Bool = false
    private let audioLock = NSLock()
    private var isAcceptingAudio: Bool = false
    private var sessionID: UUID = UUID()
    private var lastRmsUpdateTime: CFTimeInterval = 0
    
    // Bộ cắt âm tiết thích ứng phòng có quạt + vòng đệm nền 400ms để đo phổ tiếng quạt trực tiếp
    private var resampleRemainder48k: [Float] = []
    private var pendingResampled16k: [Float] = []
    private var preRollSamples: [Float] = []
    private let preRollLimit: Int = 1120          // 70ms @ 16kHz giữ trọn phụ âm đầu
    private var recentNoiseSamples: [Float] = []
    private let recentNoiseLimit: Int = 6400      // 400ms @ 16kHz tiếng nền / tiếng quạt ngay trước khi nói
    private var noiseFloorRms: Float = 0.0018
    private var recentRmsWindow: [Float] = []      // cửa sổ trượt 600ms (60 khung) đo nền quạt ổn định (p15)
    private var floorUpdateTick: Int = 0
    private var startupFramesCount: Int = 0
    private var inSpeech: Bool = false
    private var waitingSilenceAfterLongSpeech: Bool = false
    private var longSilenceFramesCount: Int = 0
    private var consecutiveSpeechFrames: Int = 0
    private var quietFramesInSpeech: Int = 0
    private var utteranceSamples: [Float] = []
    private var utterancePeakRms: Float = 0.0
    private var activeSilenceFramesToEnd: Int = 8 // 80ms cho live, 130ms cho train
    private var isSpeakerTTSMuted: Bool = false
    private var speakerTTSMuteUntil: CFTimeInterval = 0
    
    // Processing queue tách biệt hoàn toàn khỏi CoreAudio tap (chỉ xử lý Silero VAD & DSP trên hàng đợi tuần tự này)
    private let processingQueue = DispatchQueue(label: "com.trantuan.personalVoiceAI.dsp", qos: .userInitiated)
    #if canImport(SherpaOnnx)
    private var sileroVad: SherpaOnnxVoiceActivityDetectorWrapper? = nil
    #endif
    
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
                let sileroConfig = sherpaOnnxSileroVadModelConfig(
                    model: vadPath,
                    threshold: 0.40,
                    minSilenceDuration: 0.12,
                    minSpeechDuration: 0.055,
                    windowSize: 512,
                    maxSpeechDuration: 5.0
                )
                var vadConfig = sherpaOnnxVadModelConfig(
                    sileroVad: sileroConfig,
                    sampleRate: 16000,
                    numThreads: 1,
                    provider: "cpu",
                    debug: 0
                )
                return SherpaOnnxVoiceActivityDetectorWrapper(config: &vadConfig, buffer_size_in_seconds: 10.0)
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
    
    /// Chạy mạng nơ-ron Silero VAD (luôn gọi trên processingQueue) để xác nhận đúng là TIẾNG NGƯỜI NÓI THẬT (~3ms)
    private func verifyHumanSpeechWithSileroVAD(_ samples: [Float]) -> Bool {
        #if canImport(SherpaOnnx)
        guard let vad = self.sileroVad else { return true }
        guard !samples.isEmpty else { return false }
        
        // Chuẩn hóa nhẹ bản sao về mức RMS chuẩn 0.08 (tối đa 25x) để Silero nhận cực nhạy cả giọng nhỏ hoặc nói xa mic
        var sumSq: Float = 0
        vDSP_svesq(samples, 1, &sumSq, vDSP_Length(samples.count))
        let rms = sqrt(sumSq / Float(samples.count))
        let gain: Float = rms > 1e-4 ? min(25.0, 0.08 / rms) : 1.0
        
        let prePad = 2048   // 128ms yên lặng đầu giúp RNN khởi tạo sạch
        let postPad = 4096  // 256ms yên lặng cuối giúp chốt segment sạch
        var padded = [Float](repeating: 0, count: prePad + samples.count + postPad)
        for i in 0..<samples.count {
            let v = samples[i] * gain
            padded[prePad + i] = max(-0.95, min(0.95, v))
        }
        
        vad.reset()
        vad.clear()
        let chunk = 512
        var idx = 0
        while idx + chunk <= padded.count {
            let slice = Array(padded[idx..<(idx + chunk)])
            vad.acceptWaveform(samples: slice)
            idx += chunk
        }
        vad.flush()
        let hasHumanSpeech = !vad.isEmpty()
        while !vad.isEmpty() {
            vad.pop()
        }
        vad.reset()
        vad.clear()
        return hasHumanSpeech
        #else
        return true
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
            return min(0.36, max(0.18, intra * 1.25))
        case .balanced:
            return min(0.42, max(0.22, intra * 1.42))
        case .sensitive:
            return min(0.52, max(0.28, intra * 1.68))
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
    
    /// Chặn tạm thời bộ phát hiện âm tiết khi TTS đang phát ra loa ngoài (không phải tai nghe) để tránh dội mic 100%
    public func setTTSPlaybackActive(_ active: Bool) {
        audioLock.lock()
        isSpeakerTTSMuted = active
        if active {
            pendingResampled16k.removeAll(keepingCapacity: true)
            preRollSamples.removeAll(keepingCapacity: true)
            utteranceSamples.removeAll(keepingCapacity: true)
            recentRmsWindow.removeAll(keepingCapacity: true)
            floorUpdateTick = 0
            inSpeech = false
            waitingSilenceAfterLongSpeech = false
            longSilenceFramesCount = 0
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
        recentNoiseSamples.removeAll(keepingCapacity: false)
        utteranceSamples.removeAll(keepingCapacity: false)
        recentRmsWindow.removeAll(keepingCapacity: false)
        floorUpdateTick = 0
        inSpeech = false
        waitingSilenceAfterLongSpeech = false
        longSilenceFramesCount = 0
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
            // Dùng mode: .default mở toàn bộ pre-amp micro iPhone (nhạy hơn 4x–8x so với .voiceChat khi đặt máy trên bàn),
            // kết hợp Silero VAD Neural (629 KB) gác cửa chặn tiếng gõ/tạp âm/quạt!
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
            pendingResampled16k.removeAll(keepingCapacity: true)
            preRollSamples.removeAll(keepingCapacity: true)
            recentNoiseSamples.removeAll(keepingCapacity: true)
            utteranceSamples.removeAll(keepingCapacity: true)
            recentRmsWindow.removeAll(keepingCapacity: true)
            floorUpdateTick = 0
            noiseFloorRms = 0.0020
            startupFramesCount = 0
            inSpeech = false
            waitingSilenceAfterLongSpeech = false
            longSilenceFramesCount = 0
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
                self.clarityStatus = "⚪ Đang đo nền & chờ tiếng..."
                self.clarityColor = "gray"
            }
            syncCb?(true, 0.0, "⚪ Đang đo nền & chờ tiếng...", "gray", devName)
            
        } catch {
            let msg = "Lỗi khởi động mic AI Tự Train: \(error.localizedDescription)"
            onErrorCallback?(msg)
            stopRecording()
        }
    }
    
    // MARK: - Real-Time Tap Resampling, Fan-Adaptive Noise Tracking & Long-Sentence Rejection
    private func handleAudioTapBuffer(_ buffer: AVAudioPCMBuffer, session: UUID) {
        guard let channelData = buffer.floatChannelData?[0] else { return }
        let frameLength = Int(buffer.frameLength)
        let inputRate = buffer.format.sampleRate
        guard frameLength > 0, inputRate > 0 else { return }
        
        var sumSq: Float = 0
        vDSP_svesq(channelData, 1, &sumSq, vDSP_Length(frameLength))
        let currentRms = sqrt(sumSq / Float(frameLength))
        
        let now = CACurrentMediaTime()
        if now - self.lastRmsUpdateTime > 0.08 {
            self.lastRmsUpdateTime = now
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
        
        let rawInput = Array(UnsafeBufferPointer(start: channelData, count: frameLength))
        var completedUtterances: [([Float], [Float], Float, Float)] = []
        var rejectedLongSentencePeak: Float? = nil
        
        audioLock.lock()
        guard isAcceptingAudio, self.sessionID == session else {
            audioLock.unlock()
            return
        }
        if isSpeakerTTSMuted || now < speakerTTSMuteUntil {
            audioLock.unlock()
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
        
        pendingResampled16k.append(contentsOf: samples16k)
        let isCurrentlyTraining = (self.currentTrainingLabel != nil)
        let isTrainingReject = (self.currentTrainingLabel?.isRejectClass == true)
        
        // Xử lý từng lát 10ms (160 mẫu @ 16kHz)
        while pendingResampled16k.count >= hopSize {
            let slice = Array(pendingResampled16k.prefix(hopSize))
            pendingResampled16k.removeFirst(hopSize)
            
            var sq: Float = 0
            for s in slice { sq += s * s }
            let rms = sqrt(sq / Float(hopSize))
            
            // Theo dõi cửa sổ trượt 600ms (p15/p85): tự khóa đúng nền phòng / nền quạt chạy đều (tối đa 0.035 cho mode .default)
            // nhưng KHÔNG bao giờ đẩy nền lên khi người dùng đọc nhắc lại nhiều lần (giọng người luôn có khe tụt p15 thấp & p85/p15 >= 2.2)
            recentRmsWindow.append(rms)
            if recentRmsWindow.count > 60 {
                recentRmsWindow.removeFirst()
            }
            floorUpdateTick += 1
            if floorUpdateTick >= 10 && recentRmsWindow.count >= 25 {
                floorUpdateTick = 0
                let sortedWin = recentRmsWindow.sorted()
                let p15 = sortedWin[Int(Float(sortedWin.count - 1) * 0.15)]
                let p85 = sortedWin[Int(Float(sortedWin.count - 1) * 0.85)]
                if p15 > noiseFloorRms && p15 <= 0.035 && (p85 / max(p15, 1e-5)) < 2.2 {
                    noiseFloorRms = min(0.035, noiseFloorRms * 0.45 + p15 * 0.55)
                } else if p15 < noiseFloorRms {
                    noiseFloorRms = max(0.0003, noiseFloorRms * 0.70 + p15 * 0.30)
                }
            }
            
            // 60ms đầu khi mở mic: đo nhanh nền phòng (<= 0.025); nếu bạn nói ngay (> 0.025) thì nhận luôn không nuốt từ đầu!
            if startupFramesCount < 6 {
                if rms < 0.0250 {
                    startupFramesCount += 1
                    if startupFramesCount == 1 {
                        noiseFloorRms = min(0.025, max(0.0003, rms))
                    } else {
                        noiseFloorRms = min(0.025, max(0.0003, noiseFloorRms * 0.75 + rms * 0.25))
                    }
                    recentNoiseSamples.append(contentsOf: slice)
                    if recentNoiseSamples.count > recentNoiseLimit {
                        recentNoiseSamples.removeFirst(recentNoiseSamples.count - recentNoiseLimit)
                    }
                    preRollSamples.append(contentsOf: slice)
                    if preRollSamples.count > preRollLimit {
                        preRollSamples.removeFirst(preRollSamples.count - preRollLimit)
                    }
                    continue
                } else {
                    startupFramesCount = 6
                }
            }
            
            let startThresh = max(Float(0.0018), noiseFloorRms * 1.75)
            
            // Khiên 1: Sau khi hủy 1 câu nói chuyện dài liên tục (>= 0.92s), chờ im lặng nhẹ 120ms rồi mở lại (tự mở khóa cả dưới quạt mạnh nhờ p15!)
            if waitingSilenceAfterLongSpeech {
                if rms < max(noiseFloorRms * 1.55, Float(0.0045)) {
                    longSilenceFramesCount += 1
                    if rms < max(Float(0.0040), noiseFloorRms * 1.40) {
                        recentNoiseSamples.append(contentsOf: slice)
                        if recentNoiseSamples.count > recentNoiseLimit {
                            recentNoiseSamples.removeFirst(recentNoiseSamples.count - recentNoiseLimit)
                        }
                    }
                    if longSilenceFramesCount >= 12 {
                        waitingSilenceAfterLongSpeech = false
                        longSilenceFramesCount = 0
                        preRollSamples.removeAll(keepingCapacity: true)
                    }
                } else {
                    longSilenceFramesCount = 0
                }
                continue
            }
            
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
                    // Cập nhật nền phòng an toàn, kẹp trần 0.035 phù hợp pre-amp cao của mode .default
                    if rms < noiseFloorRms {
                        noiseFloorRms = max(0.0003, noiseFloorRms * 0.88 + rms * 0.12)
                    } else if rms < max(Float(0.0040), noiseFloorRms * 1.40) {
                        noiseFloorRms = min(0.035, noiseFloorRms * 0.96 + rms * 0.04)
                    }
                    // Chỉ nạp khung thực sự yên tĩnh vào vòng đệm đo phổ quạt (tránh lọt tiếng thở / đuôi chữ)
                    if rms < max(Float(0.0040), noiseFloorRms * 1.40) {
                        recentNoiseSamples.append(contentsOf: slice)
                        if recentNoiseSamples.count > recentNoiseLimit {
                            recentNoiseSamples.removeFirst(recentNoiseSamples.count - recentNoiseLimit)
                        }
                    }
                }
            } else {
                utteranceSamples.append(contentsOf: slice)
                if rms > utterancePeakRms {
                    utterancePeakRms = rms
                }
                
                let endThresh = max(noiseFloorRms * 1.38, min(utterancePeakRms * 0.14, Float(0.010)))
                if rms < endThresh {
                    quietFramesInSpeech += 1
                } else {
                    quietFramesInSpeech = 0
                }
                
                // Trần độ dài rộng rãi 0.92s cho Live (đọc chậm/kéo hơi không bị cắt oan), chỉ hủy câu nói dài liên tục thật sự
                let maxSec: Double = isCurrentlyTraining ? 0.95 : 0.92
                let maxSamples = Int(targetSampleRate * maxSec)
                let hitMaxLength = utteranceSamples.count >= maxSamples
                
                if hitMaxLength && !isTrainingReject {
                    // Khiên 1: Câu nói chuyện dài liên tục (>= 0.92s) -> hủy bỏ không đoán số
                    rejectedLongSentencePeak = utterancePeakRms
                    utteranceSamples.removeAll(keepingCapacity: true)
                    inSpeech = false
                    consecutiveSpeechFrames = 0
                    quietFramesInSpeech = 0
                    utterancePeakRms = 0.0
                    waitingSilenceAfterLongSpeech = true
                    longSilenceFramesCount = 0
                } else if quietFramesInSpeech >= activeSilenceFramesToEnd || (hitMaxLength && isTrainingReject) {
                    let captured = utteranceSamples
                    let peak = utterancePeakRms
                    let floor = noiseFloorRms
                    let noiseSnap = recentNoiseSamples
                    
                    utteranceSamples.removeAll(keepingCapacity: true)
                    inSpeech = false
                    consecutiveSpeechFrames = 0
                    quietFramesInSpeech = 0
                    utterancePeakRms = 0.0
                    
                    let minStrongPeak = max(Float(0.0028), floor * 1.90)
                    if captured.count >= Int(targetSampleRate * 0.09) && peak >= minStrongPeak {
                        completedUtterances.append((captured, noiseSnap, peak, floor))
                    }
                }
            }
        }
        audioLock.unlock()
        
        if let longPeak = rejectedLongSentencePeak {
            DispatchQueue.main.async { [weak self] in
                guard let self = self, self.sessionID == session else { return }
                if self.currentTrainingLabel != nil {
                    self.onTrainingSampleCaptured?(false, "Đoạn nói quá dài — hãy chỉ đọc 1 từ ngắn cho lá bài.")
                } else {
                    self.onRejectedNoise?(1.0, longPeak, "Câu nói dài / gió liên tục")
                }
            }
        }
        
        for (pcm, noiseSnap, peak, floor) in completedUtterances {
            processingQueue.async { [weak self] in
                guard let self = self, self.sessionID == session else { return }
                self.processCompletedUtterance(pcm, recentNoise: noiseSnap, peakRms: peak, noiseFloor: floor, session: session)
            }
        }
    }
    
    // MARK: - Utterance Trimming, Silero VAD Neural Gate, Anti-Knock Physics & 29-Dim Cosine DTW
    private func processCompletedUtterance(
        _ rawSamples: [Float],
        recentNoise: [Float],
        peakRms: Float,
        noiseFloor: Float,
        session: UUID
    ) {
        let isRejectTrain = (currentTrainingLabel?.isRejectClass == true)
        guard let trimRes = trimSilence(rawSamples, peakRms: peakRms, noiseFloor: noiseFloor, allowRelaxed: isRejectTrain) else {
            if currentTrainingLabel != nil {
                DispatchQueue.main.async {
                    self.onTrainingSampleCaptured?(false, "Âm quá ngắn hoặc quá dài — hãy đọc gọn 1 âm tiết rõ ràng.")
                }
            }
            return
        }
        let trimmed = trimRes.samples
        
        // Khiên Vật Lý Chống Tiếng Gõ (1): tiếng gõ bàn/cạch/xào bài chỉ bùng < 50ms rồi tắt ngay, giọng người giữ thân âm >= 50ms
        if !isRejectTrain && trimRes.sustained25Frames < 5 {
            if currentTrainingLabel != nil {
                DispatchQueue.main.async {
                    self.onTrainingSampleCaptured?(false, "⚠️ Âm quá ngắn/giống tiếng gõ — hãy đọc rõ âm tiết hơn!")
                }
            } else {
                DispatchQueue.main.async {
                    guard self.sessionID == session else { return }
                    self.onRejectedNoise?(1.0, peakRms, "Tiếng gõ / xung ngắn (<50ms)")
                }
            }
            return
        }
        
        // Khiên Mạng Nơ-Ron Silero VAD (629 KB): xác nhận đúng là TIẾNG NGƯỜI NÓI THẬT (~3ms), chặn triệt để tiếng gõ bàn/xào bài/quạt
        if !isRejectTrain && !verifyHumanSpeechWithSileroVAD(trimmed) {
            if currentTrainingLabel != nil {
                DispatchQueue.main.async {
                    self.onTrainingSampleCaptured?(false, "🛡️ Silero AI chặn: giống tiếng gõ/tạp âm, không phải tiếng người — hãy đọc rõ lại!")
                }
            } else {
                DispatchQueue.main.async {
                    guard self.sessionID == session else { return }
                    self.onRejectedNoise?(1.0, peakRms, "Silero Neural chặn: không phải tiếng người")
                }
            }
            return
        }
        
        // Đo phổ tiếng quạt / tiếng nền theo bách phân vị 25% (tránh 1 nhịp thở làm sai lệch phổ nền)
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
            // Khi Silero VAD Neural đã chạy và xác nhận tiếng người -> tin tuyệt đối vào Silero, KHÔNG chặn ngược bằng ngưỡng thủ công!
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
    
    /// Cắt gọn phần im lặng thừa đầu/đuôi & đo độ rộng thân âm bền vững (>=25% đỉnh) để tách tiếng gõ xung ngắn khỏi giọng nói
    private func trimSilence(
        _ samples: [Float],
        peakRms: Float,
        noiseFloor: Float,
        allowRelaxed: Bool
    ) -> (samples: [Float], coreFrames: Int, sustained25Frames: Int)? {
        let win = hopSize // 10ms
        let numFrames = samples.count / win
        guard numFrames >= 6 else { return nil }
        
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
        let refPeak = max(peakRms, maxRms)
        let thresh = max(noiseFloor * 1.45, refPeak * 0.08)
        let bodyThresh = refPeak * 0.25
        
        var firstActive: Int? = nil
        var lastActive: Int? = nil
        var sustained25 = 0
        
        for f in 0..<numFrames {
            let r = frameRms[f]
            if r >= thresh {
                if firstActive == nil { firstActive = f }
                lastActive = f
            }
            if r >= bodyThresh {
                sustained25 += 1
            }
        }
        
        guard let first = firstActive, let last = lastActive else { return nil }
        let coreFrames = last - first + 1
        let minCore = allowRelaxed ? 4 : 7 // >= 70ms cho âm tiết thật (tiếng gõ thường 20–60ms)
        guard coreFrames >= minCore else { return nil }
        if !allowRelaxed && coreFrames > 78 {
            return nil // lõi > 780ms -> cụm nhiều từ nói chuyện ngoài lề
        }
        
        let startIdx = max(0, (first - 3) * win)
        let endIdx = min(samples.count, (last + 4) * win)
        return (Array(samples[startIdx..<endIdx]), coreFrames, sustained25)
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
                if ratio > 2.6 { continue }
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
        if best.score > maxDist {
            return (false, nil, 0, best.score, String(format: "Ngoài bộ train (d=%.2f > %.2f)", best.score, maxDist))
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
