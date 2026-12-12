import Foundation
import AVFoundation
import Accelerate
import QuartzCore
import UIKit
#if canImport(SherpaOnnx)
import SherpaOnnx
#endif

/// 14 nhãn lá bài (A, 2..10, J, Q, K, Ẩn) + nhãn thứ 15 (Bỏ qua / Tạp âm / Lời nói ngoài) cho Fast Hybrid AI v4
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
        case .ace: return "Một / Xì / Át"
        case .two: return "Hai / Heo"
        case .three: return "Ba"
        case .four: return "Bốn / Tư"
        case .five: return "Năm / Lăm"
        case .six: return "Sáu"
        case .seven: return "Bảy"
        case .eight: return "Tám"
        case .nine: return "Chín"
        case .ten: return "Mười / Chục"
        case .jack: return "Bồi / Ri"
        case .queen: return "Đầm / Quy"
        case .king: return "Già / Ca"
        case .hidden: return "Không / Ẩn / Bỏ"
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
        case .strict: return 0.038
        case .balanced: return 0.028
        case .sensitive: return 0.015
        }
    }
    
    /// Ngưỡng điểm tin cậy token (`ys_log_probs`) của Zipformer-vi 6000h cho nhóm từ chuẩn 14 lá bài
    public var zipCoreMinLogProb: Float {
        switch self {
        case .strict: return -1.15
        case .balanced: return -1.45
        case .sensitive: return -1.75
        }
    }
    
    /// Ngưỡng điểm tin cậy riêng cho 4 từ lõi lá A bị tách 2 mảnh BPE trong `bpe.vocab` ("xì", "sì", "át", "ách")
    /// (vì không có token nguyên từ nên `avgLogProb` tự nhiên thấp hơn ~0.45 so với từ 1 mảnh dù đọc rất chuẩn)
    public var zipAceSubwordMinLogProb: Float {
        switch self {
        case .strict: return -1.65
        case .balanced: return -1.90
        case .sensitive: return -2.15
        }
    }
    
    /// Ngưỡng điểm tin cậy chặt hơn cho nhóm từ đồng âm dễ trùng tạp âm / lời nói chuyện ("sao", "hay", "nam", "bay", "da", "gia"...)
    public var zipLooseMinLogProb: Float {
        switch self {
        case .strict: return -0.35
        case .balanced: return -0.45
        case .sensitive: return -0.70
        }
    }
    
    /// Giới hạn khoảng cách siêu chặt cho nhánh dự phòng DTW v4 khi Zipformer 6000h đã bật (0 = tắt hoàn toàn ở chế độ Chặt)
    public var branchDMaxDistanceWhenZipReady: Float {
        switch self {
        case .strict: return 0.0
        case .balanced: return 0.22
        case .sensitive: return 0.26
        }
    }
    
    /// Biên tách biệt tối thiểu cho nhánh dự phòng DTW v4 khi Zipformer 6000h đã bật
    public var branchDMinMarginWhenZipReady: Float {
        switch self {
        case .strict: return 1.0
        case .balanced: return 0.08
        case .sensitive: return 0.06
        }
    }
    
    /// Ngưỡng điểm tin cậy mở rộng khi CẢ HAI nhánh GTCRN và HP80 thô đều độc lập giải mã cùng 1 lá bài
    public var zipDualAgreeMinLogProb: Float {
        switch self {
        case .strict: return -1.95
        case .balanced: return -2.35
        case .sensitive: return -2.65
        }
    }
    
    /// Ngưỡng tương đồng trượt nguyên âm đôi /a->i/ (khử EQ 2 chiều) cho nhánh cứu lá 2 ("hai") khi Zipformer nghe mờ
    public var haiGlideMinSim: Float {
        switch self {
        case .strict: return 0.84
        case .balanced: return 0.81
        case .sensitive: return 0.78
        }
    }
    
    /// Năng lượng đỉnh tối thiểu khi nhận diện trực tiếp (chặn triệt để tiếng phòng trống / thở / TV xa khi im lặng)
    public var liveMinPeakRms: Float {
        switch self {
        case .strict: return 0.015
        case .balanced: return 0.010
        case .sensitive: return 0.005
        }
    }
    
    /// Ngưỡng phân định tín hiệu nhỏ/xa bàn (dưới mức này buộc vượt nền phòng thật `liveMinRawRoomSnr` & điểm sắc nét >= -0.70)
    public var liveFaintPeakRms: Float {
        switch self {
        case .strict: return 0.026
        case .balanced: return 0.020
        case .sensitive: return 0.012
        }
    }
    
    /// Tỷ số đỉnh thô / nền phòng thật trước GTCRN tối thiểu đối với âm nhỏ (triệt lỗi GTCRN fake-SNR bg=0.0003)
    public var liveMinRawRoomSnr: Float {
        switch self {
        case .strict: return 4.2
        case .balanced: return 3.5
        case .sensitive: return 2.6
        }
    }
    
    /// Trần khuếch đại tối đa trong `decodeWithZipformer` (tránh thổi tạp âm phòng -55 dBFS lên 24x thành chữ ảo)
    public var zipMaxDecodeGain: Float {
        switch self {
        case .strict: return 14.0
        case .balanced: return 18.0
        case .sensitive: return 24.0
        }
    }
    
    /// Ngưỡng tương đồng vân giọng chủ (CAM++ 192-chiều) cho 1 lá ngắn (< 0.70s)
    public var ownerMinSimShort: Float {
        switch self {
        case .strict: return 0.32
        case .balanced: return 0.27
        case .sensitive: return 0.22
        }
    }
    
    /// Ngưỡng tương đồng vân giọng chủ (CAM++ 192-chiều) cho chuỗi đọc nối nhanh (>= 0.70s)
    public var ownerMinSimBurst: Float {
        switch self {
        case .strict: return 0.36
        case .balanced: return 0.31
        case .sensitive: return 0.26
        }
    }
    
    /// Ngưỡng điểm tin cậy trung bình tối thiểu khi giải mã chuỗi đọc nối nhanh 2–8 lá bài liền hơi
    public var zipBurstMinLogProb: Float {
        switch self {
        case .strict: return -1.15
        case .balanced: return -1.40
        case .sensitive: return -1.65
        }
    }
}

/// Mẫu giọng nói v4: lưu đặc trưng 30 chiều (Area-Norm Mel 100-3800Hz + Global F0 + Delta-F0 + Energy/Onset Weights) + PCM 16kHz + nhãn phát âm Zipformer
private struct VoiceFeatureTemplateV4: Codable {
    let id: String
    let label: PersonalVoiceCardLabel
    let frameCount: Int
    let featureDim: Int
    let rawData: [Float]
    let frameWeights: [Float]
    let pcm16Data: Data?
    let zipformerWord: String?
    let createdAt: TimeInterval
}

private struct PersonalVoiceTemplateStoreV4: Codable {
    let version: Int
    let templates: [VoiceFeatureTemplateV4]
}

/// Cấu trúc cũ v2/v3 phục vụ tự động nâng cấp (migration) từ pcm16Data không cần thu lại
private struct LegacyVoiceFeatureTemplateV3: Codable {
    let id: String
    let label: PersonalVoiceCardLabel
    let frameCount: Int
    let featureDim: Int
    let rawData: [Float]
    let pcm16Data: Data?
    let createdAt: TimeInterval
}

private struct LegacyPersonalVoiceTemplateStoreV3: Codable {
    let version: Int
    let templates: [LegacyVoiceFeatureTemplateV3]
}

private struct CosineNormalizedTemplateV4 {
    let id: String
    let label: PersonalVoiceCardLabel
    let frameCount: Int
    let unitVectors: [Float] // mỗi khung 30 chiều đã Global Speaker Z-Score + Global F0 + nhân sqrt(W) + L2 unit norm
    let frameWeights: [Float] // trọng số năng lượng + nhấn mạnh phụ âm đầu (khung lặng ~0.15, phụ âm đầu 1.8x)
}

/// Hồ sơ Vân Giọng Chủ v1 (CAM++ 192 chiều, lưu tối đa 8 lượt đọc mẫu + tâm vân giọng chuẩn hóa L2)
private struct OwnerVoiceprintStoreV1: Codable {
    let version: Int
    let dim: Int
    let clips: [[Float]]
    let centroid: [Float]
}

/// Engine Fast Hybrid AI Giọng Nói Tiếng Việt v4 (100% OFFLINE — KHÔNG dùng Apple Speech):
/// 1) Fast Clean-Reset Silero VAD Neural (629 KB, kiến trúc 2 nhánh HP80 sạch / Biquad HP180 + AGC mượt p15):
///    - Silero quyết định 100% lúc bắt đầu tiếng người thật (0% báo nhầm tiếng gõ/xào bài/quạt).
///    - Tự chốt gọn ngay khi năng lượng rơi về nền 128ms + reset sạch LSTM -> độ trễ tổng chỉ ~174ms/lá (nhanh gấp 3.1x)!
/// 2) 6000h Zipformer-vi INT8 (`sherpa-onnx`, giải mã 1 từ chỉ ~21ms):
///    - Hiểu âm vị & thanh điệu cả 3 miền Bắc/Trung/Nam (kể cả "bảy/bậy", "già/dạ") -> nhận chuẩn ngay 14 lá KHÔNG CẦN TRAIN, chặn 100% câu nói ngoài lề OOV!
/// 3) Personal Voice AI v4 (Area-Normalized Mel 100–3800Hz + Global Speaker F0 + Delta-F0 + Energy/Onset-Weighted Cosine DTW + Tự học biệt danh phát âm):
///    - Thu thêm 1–5 mẫu để khóa 100% các từ giọng vùng miền đặc thù ("ẩn", "heo", "tư", "chục") và hỗ trợ khi quạt mạnh / đổi khoảng cách mic.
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
    @Published public var calibrationSummary: String = "Đang nạp AI tiếng Việt 6000h + Silero..."
    @Published public var isNeuralVadActive: Bool = false
    @Published public var isNeuralDenoiserActive: Bool = false
    @Published public var isZipformerReady: Bool = false
    @Published public var isSpeakerModelReady: Bool = false
    @Published public var isInstantModelReady: Bool = false
    /// Chế độ AI Tức Thời 0s (InstantVoiceCNN train riêng theo giọng chuẩn, hop 20ms, độ trễ ~10ms, chống nói chuyện & tạp âm)
    @Published public var isInstantZeroLatencyEnabled: Bool {
        didSet {
            guard oldValue != isInstantZeroLatencyEnabled else { return }
            templateLock.lock()
            syncedInstantZeroLatencyEnabled = isInstantZeroLatencyEnabled
            templateLock.unlock()
            UserDefaults.standard.set(isInstantZeroLatencyEnabled, forKey: "personal_voice_ai_instant_0s_enabled")
            processingQueue.async { [weak self] in
                self?.resetStreamingVadStateOnQueue(clearNoiseProfile: false)
            }
            refreshCalibrationSummary()
        }
    }
    /// Khóa đúng vân giọng CAM++ (tắt mặc định để không chặn oan khi đổi phòng/mic; tự hòa trộn vân giọng mic live nếu đã thu 5s)
    @Published public var isInstantOwnerLockEnabled: Bool {
        didSet {
            guard oldValue != isInstantOwnerLockEnabled else { return }
            templateLock.lock()
            syncedInstantOwnerLockEnabled = isInstantOwnerLockEnabled
            templateLock.unlock()
            UserDefaults.standard.set(isInstantOwnerLockEnabled, forKey: "personal_voice_ai_instant_owner_lock_v2")
            refreshCalibrationSummary()
        }
    }
    @Published public var ownerVoiceClipsCount: Int = 0
    @Published public var isEnrollingOwnerVoice: Bool = false
    @Published public var lastOwnerSimilarity: Float = 0.0
    /// Khóa Vân Giọng Chủ (CAM++ 192-chiều offline): bật khi đã thu giọng chủ để chỉ nhận giọng chủ & chặn người xung quanh / TV / tạp âm
    @Published public var isOwnerVoiceLockEnabled: Bool {
        didSet {
            guard oldValue != isOwnerVoiceLockEnabled else { return }
            templateLock.lock()
            syncedOwnerVoiceLockEnabled = isOwnerVoiceLockEnabled
            templateLock.unlock()
            UserDefaults.standard.set(isOwnerVoiceLockEnabled, forKey: "personal_voice_ai_owner_lock_enabled")
            refreshCalibrationSummary()
        }
    }
    public var hasOwnerVoiceprint: Bool {
        return ownerVoiceClipsCount > 0
    }
    /// Bật lọc chống ồn phần cứng đa-mic của Apple (VPIO + mở chế độ Tách giọng nói / Voice Isolation của iOS; vẫn dùng 100% AI 6000h chống ghép chữ)
    @Published public var useAppleVoiceProcessing: Bool {
        didSet {
            guard oldValue != useAppleVoiceProcessing else { return }
            templateLock.lock()
            syncedUseAppleVoiceProcessing = useAppleVoiceProcessing
            templateLock.unlock()
            UserDefaults.standard.set(useAppleVoiceProcessing, forKey: "personal_voice_ai_apple_vp_enabled")
            refreshAppleMicModeStatus()
            refreshCalibrationSummary()
            if isRecording {
                restartAudioEnginePreservingCallbacks()
            }
        }
    }
    @Published public var isAppleVpioRunning: Bool = false
    @Published public var isAppleVoiceIsolationActive: Bool = false
    @Published public var appleMicModeName: String = "Tiêu chuẩn"
    @Published public var sensitivity: PersonalAISensitivity {
        didSet {
            templateLock.lock()
            syncedSensitivity = sensitivity
            templateLock.unlock()
            UserDefaults.standard.set(sensitivity.rawValue, forKey: "personal_voice_ai_sensitivity")
            refreshCalibrationSummary()
        }
    }
    private var syncedSensitivity: PersonalAISensitivity = .balanced
    private var syncedUseAppleVoiceProcessing: Bool = false
    private var syncedOwnerVoiceLockEnabled: Bool = false
    private var syncedInstantZeroLatencyEnabled: Bool = true
    private var syncedInstantOwnerLockEnabled: Bool = false
    
    private func currentInstantModeSnapshot() -> (enabled: Bool, ownerLock: Bool) {
        templateLock.lock()
        let e = syncedInstantZeroLatencyEnabled
        let l = syncedInstantOwnerLockEnabled
        templateLock.unlock()
        return (e, l)
    }
    
    private func currentSensitivitySnapshot() -> PersonalAISensitivity {
        templateLock.lock()
        let s = syncedSensitivity
        templateLock.unlock()
        return s
    }
    
    private func currentUseAppleVoiceProcessingSnapshot() -> Bool {
        templateLock.lock()
        let v = syncedUseAppleVoiceProcessing
        templateLock.unlock()
        return v
    }
    
    private func currentOwnerVoiceLockSnapshot() -> (enabled: Bool, clips: [[Float]], centroid: [Float]) {
        templateLock.lock()
        let enabled = syncedOwnerVoiceLockEnabled
        let clips = ownerVoiceClips
        let centroid = ownerVoiceCentroid
        templateLock.unlock()
        return (enabled, clips, centroid)
    }
    
    /// Cho phép mở mic đọc bài ngay khi AI Tức Thời 0s hoặc Zipformer 6000h đã sẵn sàng hoặc đã có mẫu tự train
    public var isReadyForLiveRecognition: Bool {
        return isInstantModelReady || isZipformerReady || totalSamplesCount > 0 || isNeuralVadActive
    }
    
    // Constants cho DSP v4 @ 16kHz (dải giọng người chuẩn 100–3800Hz, chuẩn hóa diện tích băng Mel)
    private let targetSampleRate: Double = 16000.0
    private let frameSize: Int = 400       // 25ms @ 16kHz
    private let hopSize: Int = 160         // 10ms @ 16kHz
    private let fftSize: Int = 512         // 2^9
    private let fftLog2N: vDSP_Length = 9
    private let numMelBands: Int = 24
    private let numMFCC: Int = 13
    private let featureDim: Int = 30       // 13 MFCC + 13 5pt-Delta + 1 Global Log-F0 + 1 Delta-F0 + 1 VoicedFlag + 1 Vocal H/L Ratio
    private let maxTemplateFrames: Int = 40
    
    private var fftSetup: FFTSetup?
    private var hammingWindow: [Float] = []
    private var melFilters: [[(bin: Int, weight: Float)]] = []
    private var dctMatrix: [[Float]] = []
    private var sqrtFeatureWeights: [Float] = []
    
    // Templates v4 + Biệt danh phát âm tự học (bảo vệ bằng templateLock)
    private let templateLock = NSLock()
    private var rawTemplatesByLabel: [PersonalVoiceCardLabel: [VoiceFeatureTemplateV4]] = [:]
    private var normTemplatesByLabel: [PersonalVoiceCardLabel: [CosineNormalizedTemplateV4]] = [:]
    private var learnedAliases: [String: PersonalVoiceCardLabel] = [:]
    private var syncedServerAliases: [String: PersonalVoiceCardLabel] = [:]
    private var speakerMean: [Float] = []
    private var speakerStd: [Float] = []
    private var speakerPitchMedian: Float = 6.78 // ~110Hz mặc định (log2(110))
    private var speakerPitchStd: Float = 0.22
    private var hasGlobalSpeakerNorm: Bool = false
    private var calibratedIntraP80: Float? = nil
    private let storageFileNameV4 = "personal_voice_ai_templates_v4.json"
    private let legacyStorageFileNameV3 = "personal_voice_ai_templates_v3.json"
    private let legacyStorageFileNameV2 = "personal_voice_ai_templates_v2.json"
    private let legacyStorageFileNameV1 = "personal_voice_ai_templates_v1.json"
    // Hồ sơ Vân Giọng Chủ (CAM++ 192-chiều, bảo vệ bằng templateLock)
    private var ownerVoiceClips: [[Float]] = []
    private var ownerVoiceCentroid: [Float] = []
    private let ownerVoiceFileName = "owner_voiceprint_v1.json"
    private let maxOwnerVoiceClips: Int = 8
    
    // Bảng ánh xạ CHUẨN "Đúng chữ đúng số": xóa sạch bảng đồng âm nói chuyện (sao/sau/hay/nam/nằm/bay/da/gia/chính/mốt/tắm...)
    // CHỈ giữ đúng tên 14 lá bài (gồm ka/k cho K, ri/ji/zi/gi/di/j cho J) + đúng 3 âm giọng thật của người dùng (bậy, chinh, dà/dạ)!
    private let coreCardWordMap: [String: PersonalVoiceCardLabel] = [
        // A (Át / Xì / Một — "c" là phiên âm chuẩn của 6000h Zipformer-vi cho âm "xì" vì bpe.vocab không có token ▁XÌ; đã kiểm chứng 0 FP)
        "một": .ace, "xì": .ace, "sì": .ace, "c": .ace, "át": .ace, "ách": .ace,
        // 2 (Hai / Heo)
        "hai": .two, "heo": .two,
        // 3 (Ba)
        "ba": .three,
        // 4 (Bốn / Tư)
        "bốn": .four, "tư": .four,
        // 5 (Năm / Lăm)
        "năm": .five, "lăm": .five,
        // 6 (Sáu)
        "sáu": .six, "xáu": .six,
        // 7 (Bảy — giữ "bậy" theo giọng đọc thực tế)
        "bảy": .seven, "bẩy": .seven, "bậy": .seven,
        // 8 (Tám)
        "tám": .eight,
        // 9 (Chín — giữ "chinh" cho giọng đọc nhẹ qua GTCRN)
        "chín": .nine, "chinh": .nine,
        // 10 (Mười / Chục)
        "mười": .ten, "chục": .ten,
        // J (Bồi / Ri / Ji / Zi — hỗ trợ đầy đủ cách đọc J của người dùng)
        "bồi": .jack, "ri": .jack, "ji": .jack, "zi": .jack, "gi": .jack, "di": .jack, "j": .jack,
        // Q (Đầm / Quy)
        "đầm": .queen, "quy": .queen, "qui": .queen,
        // K (Già / Ca / Ka / K — giữ "dà/dạ" theo đúng phiên âm giọng miền Nam)
        "già": .king, "dà": .king, "dạ": .king, "ca": .king, "ka": .king, "k": .king,
        // Ẩn (Không / Ẩn / Bỏ / Úp)
        "ẩn": .hidden, "không": .hidden, "bỏ": .hidden, "úp": .hidden
    ]
    
    // Đã xóa sạch từ đồng âm hội thoại (không đoán chữ từ hay/sao/sau/nam/nằm/bay/da/gia/giả/xí/ác/chí/pa)
    private let looseCardWordMap: [String: PersonalVoiceCardLabel] = [:]
    
    /// 4 từ lõi lá A bị tách thành 2 mảnh BPE trong `bpe.vocab` (không có token đơn như `▁MỘT` hay `▁C`)
    private let aceMultiSubwordWords: Set<String> = ["xì", "sì", "át", "ách"]
    
    private func builtInCardLabel(for word: String) -> (label: PersonalVoiceCardLabel, isLoose: Bool)? {
        if let core = coreCardWordMap[word] {
            return (core, false)
        }
        templateLock.lock()
        let customAlias = syncedServerAliases[word]
        templateLock.unlock()
        if let custom = customAlias {
            return (custom, false)
        }
        if let loose = looseCardWordMap[word] {
            return (loose, true)
        }
        return nil
    }

    /// Đồng bộ bảng từ đồng âm đã lưu trên Server1 vào cả AI Offline trên iPhone
    public func applySyncedServerAliases(_ map: [String: [String]]) {
        var rebuilt: [String: PersonalVoiceCardLabel] = [:]
        for (cardVal, words) in map {
            let label: PersonalVoiceCardLabel?
            switch cardVal {
            case "1", "A": label = .ace
            case "2": label = .two
            case "3": label = .three
            case "4": label = .four
            case "5": label = .five
            case "6": label = .six
            case "7": label = .seven
            case "8": label = .eight
            case "9": label = .nine
            case "10": label = .ten
            case "11", "J": label = .jack
            case "12", "Q": label = .queen
            case "13", "K": label = .king
            case "__hidden__", "0": label = .hidden
            default: label = nil
            }
            guard let target = label else { continue }
            for raw in words {
                let w = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !w.isEmpty else { continue }
                if let core = coreCardWordMap[w], core != target { continue }
                rebuilt[w] = target
            }
        }
        templateLock.lock()
        self.syncedServerAliases = rebuilt
        templateLock.unlock()
    }
    
    // Danh sách từ đệm trò chuyện phổ biến tuyệt đối không tự học thành biệt danh lá bài
    private let blockedAliasWords: Set<String> = [
        "ừ", "ờ", "thôi", "chia", "đi", "nhanh", "lên", "đánh", "bài", "đẹp", "quá",
        "rồi", "chờ", "chút", "nhé", "hết", "ơi", "nào", "xem", "mấy", "gì", "sao",
        "thế", "vậy", "được", "chưa", "tiền", "nhà", "cái", "con", "này", "kia", "đó"
    ]
    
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
    
    // Processing queue tuần tự tách biệt khỏi CoreAudio tap: toàn bộ Silero VAD Streaming, Zipformer-vi & DSP v4 chạy ở đây
    private let processingQueue = DispatchQueue(label: "com.trantuan.personalVoiceAI.dsp", qos: .userInteractive)
    #if canImport(SherpaOnnx)
    private var sileroVad: SherpaOnnxVoiceActivityDetectorWrapper? = nil
    private var onlineDenoiser: SherpaOnnxOnlineSpeechDenoiserWrapper? = nil
    private var zipformerRecognizer: SherpaOnnxOfflineRecognizer? = nil
    private var speakerExtractor: SherpaOnnxSpeakerEmbeddingExtractorWrapper? = nil
    #endif
    private var instantVoiceEngine: InstantVoiceZeroLatencyEngine? = nil
    // Đồng bộ song song AI 0s + AI 6000h cứu dự phòng (chống nhảy đúp chính xác tới từng mẫu 16kHz)
    private var streamSampleCursor: Int64 = 0
    private var lastInstantFireSamplePos: Int64 = -100_000
    private var recentInstantEmissions: [(label: PersonalVoiceCardLabel, samplePos: Int64)] = []
    private var activeSegmentStartSample: Int64 = 0
    private var activeSegmentEndSample: Int64 = 0
    private var activeSegmentIsBurst: Bool = false
    private var sileroPending512: [Float] = []
    private var isAppleVpioActiveOnQueue: Bool = false
    // Nhánh sạch HP80 (bảo toàn F0 76–421Hz cho YIN/MFCC/Zipformer) đồng bộ 1:1 với Silero + nhánh HP80 thô trước GTCRN (bảo toàn âm bật /k/ của "ca"!)
    private var hp80PrevIn: Float = 0.0
    private var hp80PrevOut: Float = 0.0
    private var rawHp80PrevIn: Float = 0.0
    private var rawHp80PrevOut: Float = 0.0
    private var rawPreDenoiserQueue: [Float] = []
    private var rawPending512: [Float] = []
    private var cleanRing: [Float] = []
    private var rawRing: [Float] = []
    private var cleanRingBaseSample: Int = 0
    private let cleanRingCapacity: Int = 160_000 // 10s @ 16kHz
    // Nhánh điều hòa riêng cho bản sao cấp vào Silero (Biquad HP180 + AGC mượt p15 + warmup 160ms)
    private var vadHp180Z1: Float = 0.0
    private var vadHp180Z2: Float = 0.0
    private var vadRmsRing: [Float] = []         // 25 gói gần nhất (800ms) cập nhật liên tục kể cả khi đang nói
    private var vadCurrentGain: Float = 1.0
    private var vadGainBootstrapped: Bool = false
    private var vadChunkCounter: Int = 0         // đếm gói từ đầu phiên -> kẹp gain <= 1.5x trong 160ms đầu chống rác phòng trống
    private var vadDitherSeed: UInt32 = 0x12345678
    // Trạng thái Fast Clean-Reset Endpointer (giảm độ trễ chốt chữ từ 538ms xuống ~174ms!)
    private var inActiveSpeech: Bool = false
    private var activeSpeechStartIndex: Int = 0
    private var speechPeakRms: Float = 0.0
    private var speechActiveChunks: Int = 0
    private var quietAfterSpeechChunks: Int = 0
    // Chống nhiễm độc nền ồn: hàng đợi trễ 5 gói (160ms) theo dõi song song nền sạch GTCRN + nền phòng THẬT trước GTCRN
    private var noiseDelayChunks: [(samples: [Float], rms: Float, rawRms: Float)] = []
    private var bgCleanRms: Float = 0.0015
    private var bgRawRms: Float = 0.0015
    private var bgCleanInitialized: Bool = false
    private var recentNoiseSamples: [Float] = []
    private let recentNoiseLimit: Int = 6400 // 400ms @ 16kHz nền yên tĩnh do Silero xác nhận (!isSpeechDetected)
    /// Khóa chống nhảy số lạc nhịp (1.2s) ngay sau khi phát hiện câu nói chuyện nhiều từ ngoài lề lọt vào mic
    private var recentOovChatterUntil: CFTimeInterval = 0
    
    // Bộ cắt Energy dự phòng (CHỈ dùng khi thu ô thứ 15 🛡️ Bỏ qua hoặc nếu máy thiếu file silero_vad.onnx)
    private var fallbackPending16k: [Float] = []
    private var fallbackPreRoll: [Float] = []
    private var fallbackUtterance: [Float] = []
    private var fallbackNoiseFloor: Float = 0.0020
    private var fallbackInSpeech: Bool = false
    private var fallbackConsecSpeech: Int = 0
    private var fallbackQuietFrames: Int = 0
    private var fallbackPeakRms: Float = 0.0
    private var activeSilenceFramesToEnd: Int = 8
    
    // Callbacks hiện tại
    private var currentTrainingLabel: PersonalVoiceCardLabel? = nil
    private var onTrainingSampleCaptured: ((Bool, String) -> Void)? = nil
    private var isEnrollingOwnerOnQueue: Bool = false
    private var onOwnerEnrollCaptured: ((Bool, Int, String) -> Void)? = nil
    private var onCardRecognized: ((PersonalVoiceCardLabel, Int, Float) -> Void)? = nil
    private var onRejectedNoise: ((Float, Float, String) -> Void)? = nil
    private var onExternalStatusSync: ((Bool, Float, String, String, String) -> Void)? = nil
    private var onErrorCallback: ((String) -> Void)? = nil
    
    private var routeChangeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var didBecomeActiveObserver: NSObjectProtocol?
    
    public init() {
        let savedSens = UserDefaults.standard.object(forKey: "personal_voice_ai_sensitivity") as? Int ?? PersonalAISensitivity.balanced.rawValue
        let resolvedSens = PersonalAISensitivity(rawValue: savedSens) ?? .balanced
        self.sensitivity = resolvedSens
        self.syncedSensitivity = resolvedSens
        let savedAppleVP = UserDefaults.standard.bool(forKey: "personal_voice_ai_apple_vp_enabled")
        self.useAppleVoiceProcessing = savedAppleVP
        self.syncedUseAppleVoiceProcessing = savedAppleVP
        let savedOwnerLock = UserDefaults.standard.bool(forKey: "personal_voice_ai_owner_lock_enabled")
        self.isOwnerVoiceLockEnabled = savedOwnerLock
        self.syncedOwnerVoiceLockEnabled = savedOwnerLock
        let savedInstant0s = (UserDefaults.standard.object(forKey: "personal_voice_ai_instant_0s_enabled") as? Bool) ?? true
        self.isInstantZeroLatencyEnabled = savedInstant0s
        self.syncedInstantZeroLatencyEnabled = savedInstant0s
        // Cố ý dùng key v2 với mặc định FALSE (KHÔNG bật khóa cứng 0.41 mặc định vì dễ chặn giọng chủ khi đổi phòng/mic live — xem DEBUG_LOG.md)
        let savedInstantLock = (UserDefaults.standard.object(forKey: "personal_voice_ai_instant_owner_lock_v2") as? Bool) ?? false
        self.isInstantOwnerLockEnabled = savedInstantLock
        self.syncedInstantOwnerLockEnabled = savedInstantLock
        
        self.fftSetup = vDSP_create_fftsetup(fftLog2N, FFTRadix(kFFTRadix2))
        buildDSPMatrices()
        loadTemplatesFromDisk()
        loadOwnerVoiceprintFromDisk()
        initNeuralEnginesAsync()
        updateAudioInputDevice()
        refreshAppleMicModeStatus()
        
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateAudioInputDevice()
            self?.refreshAppleMicModeStatus()
        }
        
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            self?.handleAudioSessionInterruption(notification)
        }
        
        didBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshAppleMicModeStatus()
        }
    }
    
    deinit {
        if let observer = routeChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = interruptionObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = didBecomeActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let setup = fftSetup {
            vDSP_destroy_fftsetup(setup)
        }
    }
    
    // MARK: - DSP Matrix Precomputation (v4: Area-Normalized Mel 100–3800Hz)
    private func buildDSPMatrices() {
        // 1. Hamming window 400 mẫu
        hammingWindow = (0..<frameSize).map { i in
            let angle = 2.0 * Float.pi * Float(i) / Float(frameSize - 1)
            return 0.54 - 0.46 * cos(angle)
        }
        
        // 2. Mel Filterbank 24 băng chuẩn hóa diện tích (Slaney-style) tập trung dải giọng người 100Hz–3800Hz
        //    -> Loại bỏ hoàn toàn đỉnh giả >3.8kHz khi đổi khoảng cách micro!
        func hzToMel(_ hz: Float) -> Float { 2595.0 * log10(1.0 + hz / 700.0) }
        func melToHz(_ mel: Float) -> Float { 700.0 * (pow(10.0, mel / 2595.0) - 1.0) }
        
        let lowMel = hzToMel(100.0)
        let highMel = hzToMel(3800.0)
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
            let sumW = entries.reduce(Float(0)) { $0 + $1.weight }
            if sumW > 1e-6 {
                let inv = 1.0 / sumW
                entries = entries.map { ($0.bin, $0.weight * inv) }
            }
            melFilters.append(entries)
        }
        
        // 3. DCT-II Matrix (13 hệ số c1..c13 x 24 băng Mel)
        let scale = sqrt(2.0 / Float(numMelBands))
        dctMatrix = (1...numMFCC).map { k in
            (0..<numMelBands).map { n in
                scale * cos(Float.pi * Float(k) * (Float(n) + 0.5) / Float(numMelBands))
            }
        }
        
        // 4. Trọng số sqrt(W) cho Weighted Cosine DTW 30 chiều (nhấn mạnh thanh điệu tiếng Việt: Global F0 & Delta-F0!)
        var w = [Float](repeating: 0.90, count: featureDim)
        for i in 0..<6 { w[i] = 1.30 }                   // c1..c6: nguyên âm & formant F1/F2
        for i in 6..<numMFCC { w[i] = 1.00 }             // c7..c13: phụ âm & chi tiết phổ
        for i in numMFCC..<(numMFCC * 2) { w[i] = 0.85 } // 5-point Δ-MFCC
        w[26] = 2.20                                     // Global Speaker-Normalized Log-F0 (phân biệt sắc/ngang/huyền!)
        w[27] = 1.80                                     // Delta-F0 (phân biệt hướng lên/xuống thanh điệu!)
        w[28] = 0.80                                     // Cờ hữu thanh (Voiced flag)
        w[29] = 0.85                                     // Tỷ lệ phổ dải giọng 1400–3800Hz / 100–1400Hz
        sqrtFeatureWeights = w.map { sqrt($0) }
        
        speakerMean = [Float](repeating: 0, count: featureDim)
        var defStd = [Float](repeating: 1.0, count: featureDim)
        for i in 0..<numMFCC { defStd[i] = 2.6 }
        for i in numMFCC..<(numMFCC * 2) { defStd[i] = 1.0 }
        defStd[26] = 1.0
        defStd[27] = 1.0
        defStd[28] = 1.0
        defStd[29] = 1.0
        speakerStd = defStd
    }
    
    // MARK: - Neural Engines: Silero VAD (629 KB) + 6000h Zipformer-vi INT8 (33.6 MB)
    private func findBundleResource(name: String, ext: String, dirs: [String]) -> String? {
        let bundle = Bundle.main
        for dir in dirs {
            if let path = bundle.path(forResource: name, ofType: ext, inDirectory: dir) {
                return path
            }
        }
        if let path = bundle.path(forResource: name, ofType: ext) {
            return path
        }
        if let resUrl = bundle.resourceURL {
            for dir in dirs {
                let p1 = resUrl.appendingPathComponent("\(dir)/\(name).\(ext)")
                if FileManager.default.fileExists(atPath: p1.path) { return p1.path }
                let p2 = resUrl.appendingPathComponent("Resources/\(dir)/\(name).\(ext)")
                if FileManager.default.fileExists(atPath: p2.path) { return p2.path }
            }
        }
        return nil
    }
    
    /// Tạo file hotwords IN HOA (khớp 100% bpe.vocab) để Zipformer-vi ưu tiên 14 tên lá bài
    private func prepareZipformerHotwordsFile() -> String? {
        let hotwordsList = [
            "MỘT", "XÌ", "SÌ", "ÁT", "ÁCH",
            "HAI", "HEO",
            "BA",
            "BỐN", "TƯ",
            "NĂM", "LĂM",
            "SÁU",
            "BẢY", "BẨY",
            "TÁM",
            "CHÍN",
            "MƯỜI", "CHỤC",
            "BỒI", "RI", "GI", "DI", "ZI", "JI",
            "ĐẦM", "QUY",
            "GIÀ", "DÀ", "DẠ", "CA", "KA", "K",
            "ẨN", "KHÔNG", "BỎ", "ÚP"
        ].joined(separator: "\n") + "\n"
        
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("fast_hybrid_card_hotwords.txt")
        do {
            try hotwordsList.write(to: fileURL, atomically: true, encoding: .utf8)
            return FileManager.default.fileExists(atPath: fileURL.path) ? fileURL.path : nil
        } catch {
            return nil
        }
    }
    
    private func initNeuralEnginesAsync() {
        processingQueue.async { [weak self] in
            guard let self = self else { return }
            #if canImport(SherpaOnnx)
            // 1. Nạp Silero VAD Neural (629 KB)
            var vadLoaded = false
            if let vadPath = self.findBundleResource(name: "silero_vad", ext: "onnx", dirs: ["SileroVAD", "SherpaModel"]),
               FileManager.default.fileExists(atPath: vadPath) {
                let createdVad: SherpaOnnxVoiceActivityDetectorWrapper = autoreleasepool {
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
                self.sileroVad = createdVad
                vadLoaded = true
            }
            
            // 2. Nạp bộ khử ồn nơ-ron thời gian thực GTCRN (535 KB, ~3ms/gói 32ms -> không tăng độ trễ, lọc sạch quạt/phố/đập bài)
            var denoiserLoaded = false
            if let gtcrnPath = self.findBundleResource(name: "gtcrn_simple", ext: "onnx", dirs: ["SileroVAD", "SherpaModel"]),
               FileManager.default.fileExists(atPath: gtcrnPath) {
                let createdDenoiser: SherpaOnnxOnlineSpeechDenoiserWrapper = autoreleasepool {
                    let gtcrnCfg = sherpaOnnxOfflineSpeechDenoiserGtcrnModelConfig(model: gtcrnPath)
                    let modelCfg = sherpaOnnxOfflineSpeechDenoiserModelConfig(
                        gtcrn: gtcrnCfg,
                        numThreads: 1,
                        provider: "cpu",
                        debug: 0
                    )
                    var sdConfig = sherpaOnnxOnlineSpeechDenoiserConfig(model: modelCfg)
                    return SherpaOnnxOnlineSpeechDenoiserWrapper(config: &sdConfig)
                }
                if createdDenoiser.impl != nil {
                    self.onlineDenoiser = createdDenoiser
                    denoiserLoaded = true
                }
            }
            
            // 3. Nạp 6000h Zipformer-vi INT8 (SherpaModel, hotwordsScore = 1.0 cân bằng nhạy mà không ép đoán nhầm dưới ồn)
            var zipLoaded = false
            if let encoder = self.findBundleResource(name: "encoder.int8", ext: "onnx", dirs: ["SherpaModel"]),
               let decoder = self.findBundleResource(name: "decoder", ext: "onnx", dirs: ["SherpaModel"]),
               let joiner = self.findBundleResource(name: "joiner.int8", ext: "onnx", dirs: ["SherpaModel"]),
               let tokens = self.findBundleResource(name: "tokens", ext: "txt", dirs: ["SherpaModel"]) {
                let bpeVocab = self.findBundleResource(name: "bpe", ext: "vocab", dirs: ["SherpaModel"]) ?? ""
                let hasBpe = !bpeVocab.isEmpty && FileManager.default.fileExists(atPath: bpeVocab)
                let hwPath = hasBpe ? (self.prepareZipformerHotwordsFile() ?? "") : ""
                let useHotwords = hasBpe && !hwPath.isEmpty
                
                let createdRec: SherpaOnnxOfflineRecognizer = autoreleasepool {
                    let transducerConfig = sherpaOnnxOfflineTransducerModelConfig(
                        encoder: encoder,
                        decoder: decoder,
                        joiner: joiner
                    )
                    let modelConfig = sherpaOnnxOfflineModelConfig(
                        tokens: tokens,
                        transducer: transducerConfig,
                        numThreads: 2,
                        provider: "cpu",
                        modelType: "transducer",
                        modelingUnit: useHotwords ? "bpe" : "cjkchar",
                        bpeVocab: useHotwords ? bpeVocab : ""
                    )
                    let featConfig = sherpaOnnxFeatureConfig(sampleRate: 16000, featureDim: 80)
                    var recConfig = sherpaOnnxOfflineRecognizerConfig(
                        featConfig: featConfig,
                        modelConfig: modelConfig,
                        decodingMethod: useHotwords ? "modified_beam_search" : "greedy_search",
                        maxActivePaths: 4,
                        hotwordsFile: hwPath,
                        hotwordsScore: useHotwords ? 1.0 : 0.0
                    )
                    return SherpaOnnxOfflineRecognizer(config: &recConfig)
                }
                self.zipformerRecognizer = createdRec
                zipLoaded = true
            }
            
            // 4. Nạp bộ nhận diện Vân Giọng Chủ CAM++ INT8 (8.2 MB, 192 chiều, ~20ms -> Khóa Giọng Chủ chống người khác & tạp âm)
            var spkLoaded = false
            if let spkPath = self.findBundleResource(name: "campplus_sv_zh_en_int8", ext: "onnx", dirs: ["SpeakerModel", "SherpaModel", "SileroVAD"]),
               FileManager.default.fileExists(atPath: spkPath) {
                let createdSpk: SherpaOnnxSpeakerEmbeddingExtractorWrapper = autoreleasepool {
                    var spkCfg = sherpaOnnxSpeakerEmbeddingExtractorConfig(
                        model: spkPath,
                        numThreads: 2,
                        debug: 0,
                        provider: "cpu"
                    )
                    return SherpaOnnxSpeakerEmbeddingExtractorWrapper(config: &spkCfg)
                }
                if createdSpk.impl != nil && createdSpk.dim > 0 {
                    self.speakerExtractor = createdSpk
                    spkLoaded = true
                }
            }
            
            // 5. Nạp AI Streaming Tức Thời 0s (InstantVoiceCNN IVC2, 396KB, <0.4ms/hop bằng Apple Accelerate)
            var instantLoaded = false
            if let instantPath = self.findBundleResource(name: "instant_voice_v1", ext: "bin", dirs: ["InstantVoiceModel", "SpeakerModel", "SherpaModel", "SileroVAD"]),
               let engine = InstantVoiceZeroLatencyEngine(modelPath: instantPath) {
                self.instantVoiceEngine = engine
                instantLoaded = true
            }
            
            DispatchQueue.main.async {
                self.isNeuralVadActive = vadLoaded
                self.isNeuralDenoiserActive = denoiserLoaded
                self.isZipformerReady = zipLoaded
                self.isSpeakerModelReady = spkLoaded
                self.isInstantModelReady = instantLoaded
                self.refreshCalibrationSummary()
            }
            #else
            var instantLoaded = false
            if let instantPath = self.findBundleResource(name: "instant_voice_v1", ext: "bin", dirs: ["InstantVoiceModel", "SpeakerModel", "SherpaModel", "SileroVAD"]),
               let engine = InstantVoiceZeroLatencyEngine(modelPath: instantPath) {
                self.instantVoiceEngine = engine
                instantLoaded = true
            }
            DispatchQueue.main.async {
                self.isNeuralVadActive = false
                self.isNeuralDenoiserActive = false
                self.isZipformerReady = false
                self.isSpeakerModelReady = false
                self.isInstantModelReady = instantLoaded
                self.refreshCalibrationSummary()
            }
            #endif
        }
    }
    
    private var isSileroVadLoadedOnQueue: Bool {
        #if canImport(SherpaOnnx)
        return self.sileroVad != nil
        #else
        return false
        #endif
    }
    
    private var isZipformerLoadedOnQueue: Bool {
        #if canImport(SherpaOnnx)
        return self.zipformerRecognizer != nil
        #else
        return false
        #endif
    }
    
    private var isSpeakerModelLoadedOnQueue: Bool {
        #if canImport(SherpaOnnx)
        return self.speakerExtractor != nil
        #else
        return false
        #endif
    }
    
    /// Làm sạch toàn bộ trạng thái Fast Silero VAD Streaming & bộ đệm nền trên processingQueue
    private func resetStreamingVadStateOnQueue(clearNoiseProfile: Bool) {
        instantVoiceEngine?.reset(clearNoiseFloor: clearNoiseProfile)
        streamSampleCursor = 0
        lastInstantFireSamplePos = -100_000
        recentInstantEmissions.removeAll(keepingCapacity: true)
        activeSegmentStartSample = 0
        activeSegmentEndSample = 0
        activeSegmentIsBurst = false
        sileroPending512.removeAll(keepingCapacity: true)
        rawPreDenoiserQueue.removeAll(keepingCapacity: true)
        rawPending512.removeAll(keepingCapacity: true)
        noiseDelayChunks.removeAll(keepingCapacity: true)
        hp80PrevIn = 0.0
        hp80PrevOut = 0.0
        rawHp80PrevIn = 0.0
        rawHp80PrevOut = 0.0
        vadHp180Z1 = 0.0
        vadHp180Z2 = 0.0
        vadDitherSeed = 0x12345678
        cleanRing.removeAll(keepingCapacity: true)
        rawRing.removeAll(keepingCapacity: true)
        cleanRingBaseSample = 0
        inActiveSpeech = false
        activeSpeechStartIndex = 0
        speechPeakRms = 0.0
        speechActiveChunks = 0
        quietAfterSpeechChunks = 0
        if clearNoiseProfile {
            recentNoiseSamples.removeAll(keepingCapacity: true)
            vadRmsRing.removeAll(keepingCapacity: true)
            vadCurrentGain = 1.0
            vadGainBootstrapped = false
            vadChunkCounter = 0
            bgCleanRms = 0.0015
            bgRawRms = 0.0015
            bgCleanInitialized = false
            recentOovChatterUntil = 0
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
        onlineDenoiser?.reset()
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
    
    /// Đọc chế độ Micro hệ thống của Apple (Tiêu chuẩn / Tách giọng nói / Phổ rộng)
    public func refreshAppleMicModeStatus() {
        let activeMode = AVCaptureDevice.activeMicrophoneMode
        let preferredMode = AVCaptureDevice.preferredMicrophoneMode
        let effectiveMode: AVCaptureDevice.MicrophoneMode = (activeMode == .voiceIsolation || preferredMode == .voiceIsolation) ? .voiceIsolation : activeMode
        let label: String
        let isIsolation: Bool
        switch effectiveMode {
        case .voiceIsolation:
            label = "Tách giọng nói"
            isIsolation = true
        case .wideSpectrum:
            label = "Phổ rộng"
            isIsolation = false
        case .standard:
            label = "Tiêu chuẩn"
            isIsolation = false
        @unknown default:
            label = "Tiêu chuẩn"
            isIsolation = false
        }
        let apply = {
            let changed = (self.isAppleVoiceIsolationActive != isIsolation || self.appleMicModeName != label)
            self.isAppleVoiceIsolationActive = isIsolation
            self.appleMicModeName = label
            if changed {
                self.refreshCalibrationSummary()
            }
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }
    
    /// Mở bảng hệ thống iOS cho phép chọn thẳng "Tách giọng nói (Voice Isolation)" của Apple
    public func presentAppleMicrophoneModesUI() {
        let openUI = {
            if !self.useAppleVoiceProcessing {
                self.useAppleVoiceProcessing = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    AVCaptureDevice.showSystemUserInterface(.microphoneModes)
                }
            } else {
                AVCaptureDevice.showSystemUserInterface(.microphoneModes)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.refreshAppleMicModeStatus()
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                self?.refreshAppleMicModeStatus()
            }
        }
        if Thread.isMainThread { openUI() } else { DispatchQueue.main.async(execute: openUI) }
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
            // Khởi động lại sạch AVAudioEngine sau cuộc gọi/Siri để tránh lỗi treo tap VPIO trên iOS 18+
            if options.contains(.shouldResume),
               self.isRecording,
               (self.onCardRecognized != nil || self.currentTrainingLabel != nil || self.onOwnerEnrollCaptured != nil) {
                self.restartAudioEnginePreservingCallbacks()
            }
        }
    }
    
    public func requestMicrophonePermission(completion: @escaping (Bool) -> Void) {
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            DispatchQueue.main.async {
                completion(granted)
            }
        }
    }
    
    // MARK: - Template Storage, Auto-Migration v2/v3 -> v4, Speaker Normalization & Auto-Calibration
    private func docsFileURL(_ name: String) -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent(name)
    }
    
    private func loadTemplatesFromDisk() {
        // 1. Ưu tiên đọc kho v4
        if let url = docsFileURL(storageFileNameV4), let data = try? Data(contentsOf: url),
           let store = try? JSONDecoder().decode(PersonalVoiceTemplateStoreV4.self, from: data) {
            templateLock.lock()
            rawTemplatesByLabel.removeAll()
            for t in store.templates where t.featureDim == featureDim && t.rawData.count == t.frameCount * t.featureDim && t.frameWeights.count == t.frameCount {
                rawTemplatesByLabel[t.label, default: []].append(t)
            }
            templateLock.unlock()
            rebuildSpeakerCalibration()
            refreshPublishedCounts()
            return
        }
        
        // 2. Tự động nâng cấp êm từ kho v3 hoặc v2 qua pcm16Data (tái trích xuất đặc trưng v4 100–3800Hz + Global F0)
        for legacyName in [legacyStorageFileNameV3, legacyStorageFileNameV2] {
            if let urlOld = docsFileURL(legacyName), let dataOld = try? Data(contentsOf: urlOld),
               let storeOld = try? JSONDecoder().decode(LegacyPersonalVoiceTemplateStoreV3.self, from: dataOld) {
                var migrated: [PersonalVoiceCardLabel: [VoiceFeatureTemplateV4]] = [:]
                var migratedCount = 0
                for old in storeOld.templates {
                    guard let pcmData = old.pcm16Data, let pcm = decodeInt16PCM(pcmData) else { continue }
                    let trimmed = tightTrimForV4(pcm, noiseFloor: 0.0008, allowRelaxed: old.label.isRejectClass) ?? pcm
                    if let feat = extractRawFeaturesV4(from: trimmed, noiseMel: nil) {
                        let upgraded = VoiceFeatureTemplateV4(
                            id: old.id,
                            label: old.label,
                            frameCount: feat.frameCount,
                            featureDim: featureDim,
                            rawData: feat.flatData,
                            frameWeights: feat.frameWeights,
                            pcm16Data: pcmData,
                            zipformerWord: nil,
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
                        self.lastStatusMessage = "✨ Đã tự nâng cấp \(migratedCount) mẫu giọng lên lõi Fast Hybrid v4!"
                    }
                    return
                }
            }
        }
        
        if let oldUrl = docsFileURL(legacyStorageFileNameV1), FileManager.default.fileExists(atPath: oldUrl.path) {
            DispatchQueue.main.async {
                self.lastStatusMessage = "🚀 Đã kích hoạt AI Tiếng Việt 6000h + Silero (đọc ngay không cần train, hoặc thu thêm từ giọng riêng!)"
            }
        }
        rebuildSpeakerCalibration()
        refreshPublishedCounts()
    }
    
    private func saveTemplatesToDisk() {
        templateLock.lock()
        let allTemplates = rawTemplatesByLabel.values.flatMap { $0 }
        templateLock.unlock()
        
        guard let url = docsFileURL(storageFileNameV4) else { return }
        let store = PersonalVoiceTemplateStoreV4(version: 4, templates: allTemplates)
        if let encoded = try? JSONEncoder().encode(store) {
            try? encoded.write(to: url, options: .atomic)
        }
    }
    
    /// Tính Global Speaker Mean/Std + Global Pitch Median/Std + Biệt danh phát âm Zipformer + LOO Auto-Calibration
    private func rebuildSpeakerCalibration() {
        templateLock.lock()
        let snapshot = rawTemplatesByLabel
        templateLock.unlock()
        
        let cardTemplates = PersonalVoiceCardLabel.cardLabels.flatMap { snapshot[$0] ?? [] }
        let nonEmptyCardLabels = PersonalVoiceCardLabel.cardLabels.filter { !(snapshot[$0] ?? []).isEmpty }.count
        
        var mean = [Float](repeating: 0, count: featureDim)
        var std = [Float](repeating: 1, count: featureDim)
        var voicedPitches: [Float] = []
        var useGlobal = false
        
        if cardTemplates.count >= 2 {
            for tpl in cardTemplates {
                for f in 0..<tpl.frameCount {
                    let p = tpl.rawData[f * featureDim + 26]
                    if p > 0 { voicedPitches.append(p) }
                }
            }
        }
        
        var pitchMed: Float = 6.78
        var pitchStd: Float = 0.22
        if voicedPitches.count >= 6 {
            voicedPitches.sort()
            pitchMed = voicedPitches[voicedPitches.count / 2]
            let pMean = voicedPitches.reduce(0, +) / Float(voicedPitches.count)
            let pVar = voicedPitches.reduce(Float(0)) { $0 + ($1 - pMean) * ($1 - pMean) } / Float(voicedPitches.count)
            pitchStd = max(0.06, sqrt(pVar))
        }
        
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
            for i in 0..<numMFCC { std[i] = 2.6 }
            for i in numMFCC..<(numMFCC * 2) { std[i] = 1.0 }
            std[26] = 1.0
            std[27] = 1.0
            std[28] = 1.0
            std[29] = 1.0
        }
        
        var normMap: [PersonalVoiceCardLabel: [CosineNormalizedTemplateV4]] = [:]
        for (label, list) in snapshot where !list.isEmpty {
            normMap[label] = list.map {
                CosineNormalizedTemplateV4(
                    id: $0.id,
                    label: label,
                    frameCount: $0.frameCount,
                    unitVectors: buildUnitCosineVectorsV4(
                        $0.rawData,
                        frameCount: $0.frameCount,
                        mean: mean,
                        std: std,
                        pitchMedian: pitchMed,
                        pitchStd: pitchStd
                    ),
                    frameWeights: $0.frameWeights
                )
            }
        }
        
        // Tự xây bảng biệt danh phát âm riêng từ các mẫu người dùng đã train (vd: đọc "ẩn" -> Zipformer nghe "à")
        var aliasVotes: [String: [PersonalVoiceCardLabel: Int]] = [:]
        for label in PersonalVoiceCardLabel.cardLabels {
            guard let list = snapshot[label] else { continue }
            for tpl in list {
                guard let rawWord = tpl.zipformerWord?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                      !rawWord.isEmpty,
                      !rawWord.contains(" "),
                      !blockedAliasWords.contains(rawWord) else { continue }
                // Không ghi đè từ mặc định của lá bài khác
                if let builtIn = builtInCardLabel(for: rawWord), builtIn.label != label {
                    continue
                }
                if builtInCardLabel(for: rawWord) == nil {
                    aliasVotes[rawWord, default: [:]][label, default: 0] += 1
                }
            }
        }
        var rebuiltAliases: [String: PersonalVoiceCardLabel] = [:]
        for (word, votes) in aliasVotes {
            let sorted = votes.sorted { $0.value > $1.value }
            if let top = sorted.first {
                // Chỉ gán khi 1 lá chiếm đa số rõ ràng (không tranh chấp giữa 2 lá khác nhau)
                if sorted.count == 1 || top.value > sorted[1].value {
                    rebuiltAliases[word] = top.key
                }
            }
        }
        
        // Leave-One-Out Auto-Calibration trên 14 lá bài
        var intraScores: [Float] = []
        for label in PersonalVoiceCardLabel.cardLabels {
            guard let list = normMap[label], list.count >= 2 else { continue }
            for i in 0..<list.count {
                var ds: [Float] = []
                for j in 0..<list.count where j != i {
                    let d = computeWeightedCosineDTW(
                        a: list[i].unitVectors, weightsA: list[i].frameWeights, countA: list[i].frameCount,
                        b: list[j].unitVectors, weightsB: list[j].frameWeights, countB: list[j].frameCount
                    )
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
        self.speakerPitchMedian = pitchMed
        self.speakerPitchStd = pitchStd
        self.hasGlobalSpeakerNorm = useGlobal
        self.normTemplatesByLabel = normMap
        self.learnedAliases = rebuiltAliases
        self.calibratedIntraP80 = p80
        templateLock.unlock()
        
        refreshCalibrationSummary()
    }
    
    private func baseQuietThreshold() -> Float {
        templateLock.lock()
        let p80 = calibratedIntraP80
        let sens = syncedSensitivity
        templateLock.unlock()
        
        guard let intra = p80 else {
            return sens.maxAcceptedDistance
        }
        switch sens {
        case .strict:
            return min(0.36, max(0.25, intra * 1.45))
        case .balanced:
            return min(0.44, max(0.30, intra * 1.65))
        case .sensitive:
            return min(0.54, max(0.36, intra * 1.95))
        }
    }
    
    private func effectiveThreshold(forNoiseFraction noiseFrac: Float) -> Float {
        let base = baseQuietThreshold()
        let snrLift = min(Float(0.22), sqrt(max(0, noiseFrac - 0.015)) * 0.58)
        return min(0.62, base + snrLift)
    }
    
    private func refreshCalibrationSummary() {
        templateLock.lock()
        let p80 = calibratedIntraP80
        let aliasCount = learnedAliases.count
        templateLock.unlock()
        
        let quietTh = baseQuietThreshold()
        let apply = {
            let coreBadge: String
            if self.isInstantModelReady && self.isInstantZeroLatencyEnabled {
                let micTag = self.useAppleVoiceProcessing ? "Mic Apple" : "GTCRN"
                let lockTag = (self.isInstantOwnerLockEnabled && self.isSpeakerModelReady) ? "🔒 Khóa giọng ON" : "🔓 Khóa giọng TẮT"
                let rescueTag = self.isZipformerReady ? " + 🚀 6000h Tự cứu" : ""
                self.calibrationSummary = "⚡ AI 0s v4\(rescueTag) (\(micTag)) • \(lockTag)"
                return
            } else if self.useAppleVoiceProcessing && self.isZipformerReady && self.isNeuralVadActive {
                if self.isAppleVoiceIsolationActive {
                    coreBadge = "🎙️ Mic Apple (Tách giọng nói) + AI 6000h ON"
                } else {
                    coreBadge = "🎙️ Mic Apple (Voice DSP) + AI 6000h ON"
                }
            } else if self.isZipformerReady && self.isNeuralVadActive && self.isNeuralDenoiserActive {
                coreBadge = "🚀 AI 6000h + GTCRN + Dual-Pass ON"
            } else if self.isZipformerReady && self.isNeuralVadActive {
                coreBadge = "🚀 AI 6000h + Fast Silero ON"
            } else if self.isNeuralVadActive {
                coreBadge = "🧠 Silero Neural ON"
            } else {
                coreBadge = "🛡️ Lọc vật lý"
            }
            let aliasTag = aliasCount > 0 ? " • \(aliasCount) từ riêng" : ""
            let ownerTag: String
            if self.isOwnerVoiceLockEnabled && self.ownerVoiceClipsCount > 0 && self.isSpeakerModelReady {
                ownerTag = " • 🔒 Giọng chủ ON (\(self.ownerVoiceClipsCount) lượt)"
            } else if self.ownerVoiceClipsCount > 0 && self.isSpeakerModelReady {
                ownerTag = " • 🔓 Đã có giọng chủ (tắt)"
            } else {
                ownerTag = ""
            }
            let text: String
            if let intra = p80 {
                text = String(format: "%@%@%@ • Hiệu chỉnh v4 (ngưỡng %.2f)", coreBadge, ownerTag, aliasTag, quietTh)
                _ = intra
            } else if self.isZipformerReady {
                text = "\(coreBadge)\(ownerTag)\(aliasTag) • Đọc nối nhanh 14 lá!"
            } else {
                text = "\(coreBadge)\(ownerTag) • Thu 3–5 mẫu/lá để hiệu chỉnh"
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
    
    // MARK: - Owner Voiceprint Lock (CAM++ 192-dim Offline Speaker Verification v8.0)
    private func l2NormalizeVector(_ v: [Float]) -> [Float] {
        var sq: Float = 0
        for x in v { sq += x * x }
        let norm = sqrt(sq)
        guard norm > 1e-8 else { return v }
        let inv = 1.0 / norm
        return v.map { $0 * inv }
    }
    
    private func rebuildOwnerVoiceCentroidLocked() {
        guard let first = ownerVoiceClips.first, !first.isEmpty else {
            ownerVoiceCentroid = []
            return
        }
        let dim = first.count
        var acc = [Float](repeating: 0, count: dim)
        var validCount = 0
        for clip in ownerVoiceClips where clip.count == dim {
            for i in 0..<dim { acc[i] += clip[i] }
            validCount += 1
        }
        guard validCount > 0 else {
            ownerVoiceCentroid = []
            return
        }
        ownerVoiceCentroid = l2NormalizeVector(acc)
    }
    
    private func loadOwnerVoiceprintFromDisk() {
        guard let url = docsFileURL(ownerVoiceFileName),
              let data = try? Data(contentsOf: url),
              let store = try? JSONDecoder().decode(OwnerVoiceprintStoreV1.self, from: data),
              store.dim > 0, !store.clips.isEmpty else {
            DispatchQueue.main.async {
                self.ownerVoiceClipsCount = 0
                if self.isOwnerVoiceLockEnabled {
                    self.isOwnerVoiceLockEnabled = false
                }
            }
            return
        }
        let validClips = store.clips
            .filter { $0.count == store.dim }
            .prefix(maxOwnerVoiceClips)
            .map { l2NormalizeVector($0) }
        templateLock.lock()
        ownerVoiceClips = Array(validClips)
        rebuildOwnerVoiceCentroidLocked()
        let count = ownerVoiceClips.count
        templateLock.unlock()
        let apply = {
            self.ownerVoiceClipsCount = count
            if count == 0 && self.isOwnerVoiceLockEnabled {
                self.isOwnerVoiceLockEnabled = false
            }
            self.refreshCalibrationSummary()
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }
    
    private func saveOwnerVoiceprintToDisk() {
        templateLock.lock()
        let clipsSnap = ownerVoiceClips
        let centSnap = ownerVoiceCentroid
        templateLock.unlock()
        guard let url = docsFileURL(ownerVoiceFileName) else { return }
        if clipsSnap.isEmpty || centSnap.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let store = OwnerVoiceprintStoreV1(version: 1, dim: centSnap.count, clips: clipsSnap, centroid: centSnap)
        if let data = try? JSONEncoder().encode(store) {
            try? data.write(to: url, options: .atomic)
        }
    }
    
    public func clearOwnerVoiceprint() {
        templateLock.lock()
        ownerVoiceClips.removeAll()
        ownerVoiceCentroid.removeAll()
        syncedOwnerVoiceLockEnabled = false
        templateLock.unlock()
        saveOwnerVoiceprintToDisk()
        let apply = {
            self.ownerVoiceClipsCount = 0
            self.lastOwnerSimilarity = 0.0
            self.isOwnerVoiceLockEnabled = false
            self.refreshCalibrationSummary()
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }
    
    /// Trích xuất vector vân giọng chủ 192 chiều (CAM++ INT8, ~20ms) — CHỈ gọi trên processingQueue
    private func extractSpeakerEmbedding(from samples: [Float]) -> [Float]? {
        #if canImport(SherpaOnnx)
        guard let ext = self.speakerExtractor, samples.count >= 1600 else { return nil }
        var seg = samples
        var absSampled: [Float] = []
        absSampled.reserveCapacity((seg.count + 1) / 2)
        var idx = 0
        while idx < seg.count {
            absSampled.append(abs(seg[idx]))
            idx += 2
        }
        absSampled.sort()
        let p95Idx = min(absSampled.count - 1, max(0, Int(Float(absSampled.count - 1) * 0.95)))
        let p95 = absSampled.isEmpty ? Float(0) : absSampled[p95Idx]
        if p95 > 1e-4 {
            let gain = min(Float(18.0), Float(0.18) / p95)
            for i in 0..<seg.count {
                seg[i] = max(-0.98, min(0.98, seg[i] * gain))
            }
        }
        let rawEmb: [Float] = autoreleasepool {
            let stream = ext.createStream()
            stream.acceptWaveform(samples: seg, sampleRate: 16000)
            stream.inputFinished()
            guard ext.isReady(stream: stream) else { return [] }
            return ext.compute(stream: stream)
        }
        guard !rawEmb.isEmpty else { return nil }
        return l2NormalizeVector(rawEmb)
        #else
        return nil
        #endif
    }
    
    /// So khớp vân giọng hiện tại với hồ sơ chủ máy (hỗ trợ cả vân giọng thu trên mic live lẫn vân giọng nhúng trong AI 0s v4) — CHỈ gọi trên processingQueue
    private func evaluateOwnerVoiceMatch(
        for samples: [Float],
        sens: PersonalAISensitivity
    ) -> (active: Bool, allowed: Bool, boosted: Bool, similarity: Float, threshold: Float) {
        let snap = currentOwnerVoiceLockSnapshot()
        let instantSnap = currentInstantModeSnapshot()
        let hasLiveEnrolled = snap.enabled && !snap.centroid.isEmpty
        let hasEmbeddedLock = instantSnap.enabled && instantSnap.ownerLock && (self.instantVoiceEngine != nil)
        guard (hasLiveEnrolled || hasEmbeddedLock), isSpeakerModelLoadedOnQueue else {
            return (false, true, false, 1.0, 0.0)
        }
        guard let emb = extractSpeakerEmbedding(from: samples), !emb.isEmpty else {
            return (true, false, false, 0.0, sens.ownerMinSimShort)
        }
        var bestSim: Float = -1.0
        if !snap.centroid.isEmpty && emb.count == snap.centroid.count {
            var centDot: Float = 0
            for i in 0..<emb.count { centDot += emb[i] * snap.centroid[i] }
            var maxClipDot: Float = -1.0
            for clip in snap.clips where clip.count == emb.count {
                var d: Float = 0
                for i in 0..<emb.count { d += emb[i] * clip[i] }
                if d > maxClipDot { maxClipDot = d }
            }
            let liveSim: Float = (maxClipDot > -0.9) ? (0.60 * centDot + 0.40 * maxClipDot) : centDot
            if liveSim > bestSim { bestSim = liveSim }
        }
        if hasEmbeddedLock, let embCent = self.instantVoiceEngine?.embeddedGlobalOwnerCentroid(), embCent.count == emb.count {
            var embDot: Float = 0
            for i in 0..<emb.count { embDot += emb[i] * embCent[i] }
            if embDot > bestSim { bestSim = embDot }
        }
        let sim = max(Float(0.0), bestSim)
        let req: Float = (samples.count >= 11200) ? sens.ownerMinSimBurst : sens.ownerMinSimShort
        DispatchQueue.main.async {
            self.lastOwnerSimilarity = sim
        }
        return (true, sim >= req, sim >= (req + 0.06), sim, req)
    }
    
    /// Bắt đầu phiên thu Vân Giọng Chủ (3 lượt đọc ngắn 3–5 lá bài, tự tách bằng Silero VAD & tự lưu CAM++ 192 chiều)
    public func startOwnerVoiceEnrollment(
        onSampleCaptured: @escaping (Bool, Int, String) -> Void,
        onError: ((String) -> Void)? = nil
    ) {
        stopRecording()
        self.currentTrainingLabel = nil
        self.onTrainingSampleCaptured = nil
        self.isEnrollingOwnerOnQueue = true
        self.onOwnerEnrollCaptured = onSampleCaptured
        self.onCardRecognized = nil
        self.onRejectedNoise = nil
        self.onExternalStatusSync = nil
        self.onErrorCallback = onError
        self.activeSilenceFramesToEnd = 13
        DispatchQueue.main.async {
            self.isTrainingMode = false
            self.isEnrollingOwnerVoice = true
            self.lastStatusMessage = "🔒 Hãy đọc tự nhiên 1 cụm 4–5 lá bài (vd: \"Một hai ba bốn năm\") để khóa vân giọng chủ..."
        }
        startAudioEngineInternal()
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
        self.isEnrollingOwnerOnQueue = false
        self.onOwnerEnrollCaptured = nil
        self.onCardRecognized = nil
        self.onRejectedNoise = nil
        self.onExternalStatusSync = nil
        self.onErrorCallback = onError
        self.activeSilenceFramesToEnd = 13
        DispatchQueue.main.async {
            self.isTrainingMode = true
            self.isEnrollingOwnerVoice = false
            if label.isRejectClass {
                self.lastStatusMessage = "🛡️ Hãy nói những từ ngoài lề / tạp âm hay gặp (vd: 'chia đi', 'ừ', 'nhanh'...) để AI học bỏ qua..."
            } else {
                self.lastStatusMessage = "🎙️ Hãy đọc tự nhiên \"\(label.displaySymbol)\" (2–5 lần để AI nhớ đúng giọng riêng của bạn)..."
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
        self.currentTrainingLabel = nil
        self.onTrainingSampleCaptured = nil
        self.isEnrollingOwnerOnQueue = false
        self.onOwnerEnrollCaptured = nil
        self.onCardRecognized = onCardRecognized
        self.onRejectedNoise = onRejectedNoise
        self.onExternalStatusSync = onStatusChange
        self.onErrorCallback = onError
        self.activeSilenceFramesToEnd = 8
        DispatchQueue.main.async {
            self.isTrainingMode = false
            self.isEnrollingOwnerVoice = false
            if self.isInstantModelReady && self.isInstantZeroLatencyEnabled {
                self.lastStatusMessage = self.isZipformerReady
                    ? "⚡ AI 0s + 🚀 6000h Song Song đang nghe..."
                    : "⚡ AI Tức Thời 0s đang nghe..."
            } else if self.isZipformerReady {
                self.lastStatusMessage = "🚀 AI Tiếng Việt 6000h + Fast Silero đang nghe..."
            } else {
                self.lastStatusMessage = "🧠 AI Giọng Nói đang nghe..."
            }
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
        self.isEnrollingOwnerOnQueue = false
        self.onOwnerEnrollCaptured = nil
        self.onCardRecognized = nil
        self.onRejectedNoise = nil
        self.onExternalStatusSync = nil
        self.onErrorCallback = nil
        
        DispatchQueue.main.async {
            self.isRecording = false
            self.isTrainingMode = false
            self.isEnrollingOwnerVoice = false
            self.isAppleVpioRunning = false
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
    
    /// Khởi động lại sạch AVAudioEngine (giữ nguyên toàn bộ callbacks & chế độ train/live) khi bật/tắt Mic Apple hoặc sau cuộc gọi đến
    private func restartAudioEnginePreservingCallbacks() {
        audioLock.lock()
        isAcceptingAudio = false
        resampleRemainder48k.removeAll(keepingCapacity: false)
        meterHpPrevIn = 0.0
        meterHpPrevOut = 0.0
        audioLock.unlock()
        
        sessionID = UUID()
        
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
        startAudioEngineInternal()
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
        let useAppleVP = currentUseAppleVoiceProcessingSnapshot()
        
        do {
            // Chế độ mặc định (.default + gain 1.0): thu xa nhạy 4x–8x đặt bàn kết hợp GTCRN + Dual-Pass 6000h.
            // Chế độ Mic Apple (.voiceChat + setVoiceProcessingEnabled): kích hoạt chống ồn đa-mic phần cứng & mở khóa "Tách giọng nói" của iOS!
            let sessionMode: AVAudioSession.Mode = useAppleVP ? .voiceChat : .default
            try audioSession.setCategory(.playAndRecord, mode: sessionMode, options: [.defaultToSpeaker, .allowBluetooth])
            if useAppleVP {
                try? audioSession.setPreferredSampleRate(48000.0)
                try? audioSession.setPreferredIOBufferDuration(0.01)
            } else {
                try? audioSession.setPreferredSampleRate(16000.0)
                try? audioSession.setPreferredIOBufferDuration(0.005)
            }
            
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
            
            // Bật Voice Processing phần cứng (AEC + AGC + Noise Suppression + hỗ trợ iOS Voice Isolation) TRƯỚC khi lấy outputFormat
            var vpioEnabledNow = false
            if useAppleVP {
                do {
                    try inputNode.setVoiceProcessingEnabled(true)
                    inputNode.isVoiceProcessingBypassed = false
                    inputNode.isVoiceProcessingAGCEnabled = true
                    if #available(iOS 17.0, *) {
                        var duckingConfig = AVAudioVoiceProcessingOtherAudioDuckingConfiguration()
                        duckingConfig.duckingLevel = .min
                        inputNode.voiceProcessingOtherAudioDuckingConfiguration = duckingConfig
                    }
                    vpioEnabledNow = true
                } catch {
                    vpioEnabledNow = false
                }
            }
            
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0 && format.channelCount > 0 else {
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
            
            let vpioFlagForQueue = vpioEnabledNow
            processingQueue.async { [weak self] in
                guard let self = self else { return }
                self.isAppleVpioActiveOnQueue = vpioFlagForQueue
                self.resetStreamingVadStateOnQueue(clearNoiseProfile: true)
            }
            
            let tapBufferSize: AVAudioFrameCount = (vpioEnabledNow || format.sampleRate > 24000) ? 960 : 320
            inputNode.installTap(onBus: 0, bufferSize: tapBufferSize, format: format) { [weak self] buffer, _ in
                guard let self = self else { return }
                self.handleAudioTapBuffer(buffer, session: activeSession)
            }
            self.isTapInstalled = true
            
            engine.prepare()
            try engine.start()
            
            self.refreshAppleMicModeStatus()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.refreshAppleMicModeStatus()
            }
            
            let devName = self.currentInputDeviceName
            let syncCb = self.onExternalStatusSync
            let statusMsg: String
            if self.isInstantModelReady && self.isInstantZeroLatencyEnabled {
                statusMsg = vpioEnabledNow ? "⚡ AI 0s + Mic Apple đang nghe..." : "⚡ AI 0s + 6000h đang nghe..."
            } else if vpioEnabledNow && self.isZipformerReady {
                statusMsg = "🎙️ Mic Apple + AI 6000h đang nghe..."
            } else if self.isZipformerReady {
                statusMsg = "🚀 AI 6000h + Fast Silero đang nghe..."
            } else {
                statusMsg = "🧠 Silero Neural đang nghe..."
            }
            DispatchQueue.main.async {
                self.isRecording = true
                self.isAppleVpioRunning = vpioEnabledNow
                self.clarityStatus = statusMsg
                self.clarityColor = "gray"
                self.refreshCalibrationSummary()
            }
            syncCb?(true, 0.0, statusMsg, "gray", devName)
            
        } catch {
            let msg = "Lỗi khởi động mic AI Giọng Nói: \(error.localizedDescription)"
            onErrorCallback?(msg)
            stopRecording()
        }
    }
    
    // MARK: - Real-Time Audio Tap -> Resample 16kHz -> Fast Clean-Reset Silero VAD Streaming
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
    
    /// Fast Clean-Reset Silero VAD Streaming (~174ms tổng độ trễ từ lúc dứt chữ -> ra lá bài!):
    /// - Warmup 160ms đầu kẹp gain <= 1.5x -> không bao giờ kích hoạt rác phòng trống lúc mới mở mic.
    /// - Nhánh 1 (HP80 liên tục): PCM sạch cho Zipformer-vi 6000h & Personal AI v4.
    /// - Nhánh 2 (Biquad HP180 + AGC mượt p15 tối đa 5x kẹp nền <= 0.012 + dither -68dB): cấp riêng vào Silero VAD.
    /// - Fast Clean-Reset: sau khi Silero xác nhận tiếng người thật, nếu năng lượng sạch rơi về nền 4 gói (128ms)
    ///   -> chốt ngay đoạn sạch (kèm 96ms pre-roll) và `vad.reset()` sạch LSTM để sẵn sàng bắt lá kế tiếp tức thì!
    private func processIncomingAudio16k(_ samples16k: [Float], session: UUID) {
        guard self.sessionID == session else { return }
        let isRejectTrain = (self.currentTrainingLabel?.isRejectClass == true)
        let instantSnap = currentInstantModeSnapshot()
        let useInstant0sNow = instantSnap.enabled
            && (self.instantVoiceEngine != nil)
            && (self.currentTrainingLabel == nil)
            && !self.isEnrollingOwnerOnQueue
            && (self.onCardRecognized != nil)
        
        if isRejectTrain || (!useInstant0sNow && !isSileroVadLoadedOnQueue) {
            feedFallbackEnergyVAD(samples16k, session: session, isRejectClass: isRejectTrain)
            return
        }
        
        #if canImport(SherpaOnnx)
        // Khử ồn nơ-ron GTCRN thời gian thực (535KB, ~3ms/gói) trước cả AI 0s lẫn Silero/Zipformer!
        // Khi người dùng bật Chống ồn Mic Apple (VPIO phần cứng đang hoạt động): BỎ QUA GTCRN để tránh lọc chồng làm méo phụ âm ngắn!
        // Khi dùng chế độ Đặt bàn mặc định: GTCRN chạy liên tục đồng bộ 1:1 với `rawPreDenoiserQueue`.
        let useSoftwareDenoiser = !isAppleVpioActiveOnQueue
        let feedSamples: [Float]
        let alignedRawSamples: [Float]
        rawPreDenoiserQueue.append(contentsOf: samples16k)
        if useSoftwareDenoiser, let denoiser = self.onlineDenoiser {
            let denoised = denoiser.run(samples: samples16k, sampleRate: 16000)
            feedSamples = denoised.samples
            let nOut = feedSamples.count
            if nOut > 0 {
                if rawPreDenoiserQueue.count >= nOut {
                    alignedRawSamples = Array(rawPreDenoiserQueue.prefix(nOut))
                    rawPreDenoiserQueue.removeFirst(nOut)
                } else {
                    var paddedRaw = rawPreDenoiserQueue
                    rawPreDenoiserQueue.removeAll(keepingCapacity: true)
                    if paddedRaw.count < nOut {
                        paddedRaw.append(contentsOf: repeatElement(Float(0), count: nOut - paddedRaw.count))
                    }
                    alignedRawSamples = paddedRaw
                }
            } else {
                alignedRawSamples = []
            }
        } else {
            feedSamples = samples16k
            alignedRawSamples = rawPreDenoiserQueue
            rawPreDenoiserQueue.removeAll(keepingCapacity: true)
        }
        guard !feedSamples.isEmpty else { return }
        let chunkStartCursor = streamSampleCursor
        streamSampleCursor += Int64(feedSamples.count)
        
        // NHÁNH SONG SONG LAI: AI TỨC THỜI ~0s v4 + AI 6000h TỰ ĐỘNG CỨU DỰ PHÒNG
        // - Nếu AI 0s khớp chắc chắn -> nổ ngay tức thời (~10ms) & xả sạch bộ đệm Silero để tuyệt đối không nhảy đúp!
        // - Nếu AI 0s chưa khớp (đọc cực chậm, đổi phòng/mic lạ, từ đồng nghĩa xì/át/tư/ri/ẩn) -> tự rơi xuống Silero + 6000h cứu ngay!
        if useInstant0sNow, let instant = self.instantVoiceEngine {
            let sens = currentSensitivitySnapshot()
            let useLock = instantSnap.ownerLock && self.isSpeakerModelLoadedOnQueue
            let ownerSnap = currentOwnerVoiceLockSnapshot()
            let liveCent: [Float]? = ownerSnap.centroid.isEmpty ? nil : ownerSnap.centroid
            let stepOut = instant.processSamples(
                cleanSamples: feedSamples,
                rawSamples: alignedRawSamples,
                sensitivity: sens,
                ownerLockEnabled: useLock,
                liveOwnerCentroid: liveCent,
                computeOwnerEmbedding: useLock ? { [weak self] winSamples in
                    self?.extractSpeakerEmbedding(from: winSamples)
                } : nil
            )
            if !stepOut.rejectionLogs.isEmpty {
                for item in stepOut.rejectionLogs {
                    DispatchQueue.main.async {
                        guard self.sessionID == session else { return }
                        self.onRejectedNoise?(1.0, item.rms, item.reason)
                    }
                }
            }
            if !stepOut.detections.isEmpty {
                for det in stepOut.detections {
                    let emitPos = chunkStartCursor + Int64(det.sampleOffsetInChunk)
                    lastInstantFireSamplePos = emitPos
                    recentInstantEmissions.append((label: det.label, samplePos: emitPos))
                    let pruneFloor = emitPos - 72_000
                    if recentInstantEmissions.count > 12 {
                        recentInstantEmissions.removeAll(where: { $0.samplePos < pruneFloor })
                    }
                    let tag = det.usedOwnerLock
                        ? String(format: "⚡0s🔒 %.2f", det.ownerSimilarity)
                        : "⚡0s"
                    DispatchQueue.main.async {
                        self.lastOwnerSimilarity = det.ownerSimilarity
                    }
                    self.emitAcceptedCard(
                        label: det.label,
                        confidence: det.confidence,
                        distance: max(0.0, 1.0 - det.probability),
                        sourceTag: tag,
                        session: session,
                        isInstant0s: true
                    )
                }
                // Xả sạch bộ đệm Silero ngay tại rìa kết thúc từ vừa nổ 0s để chống nhảy đúp mà vẫn giữ 64ms đệm đầu cho lá kế tiếp!
                if let vad = self.sileroVad {
                    vad.reset()
                    vad.clear()
                }
                sileroPending512.removeAll(keepingCapacity: true)
                rawPending512.removeAll(keepingCapacity: true)
                let keepTail = min(1024, cleanRing.count)
                if keepTail > 0 {
                    cleanRing = Array(cleanRing[(cleanRing.count - keepTail)..<cleanRing.count])
                    if rawRing.count >= keepTail {
                        rawRing = Array(rawRing[(rawRing.count - keepTail)..<rawRing.count])
                    } else {
                        rawRing = cleanRing
                    }
                } else {
                    cleanRing.removeAll(keepingCapacity: true)
                    rawRing.removeAll(keepingCapacity: true)
                }
                cleanRingBaseSample = -cleanRing.count
                inActiveSpeech = false
                activeSpeechStartIndex = 0
                speechPeakRms = 0.0
                speechActiveChunks = 0
                quietAfterSpeechChunks = 0
                return
            }
        }
        
        guard let vad = self.sileroVad else { return }
        sileroPending512.append(contentsOf: feedSamples)
        rawPending512.append(contentsOf: alignedRawSamples)
        
        // Hệ số Butterworth High-Pass bậc 2 tại 180Hz @ 16kHz (Direct Form II Transposed)
        let b0: Float = 0.9512454212
        let b1: Float = -1.9024908424
        let b2: Float = 0.9512454212
        let a1: Float = -1.9001124192
        let a2: Float = 0.9048692656
        let preRollSamples = 3 * 512 // 96ms giữ trọn phụ âm đầu (/m/, /s/, /tɕ/, /b/, /k/)
        
        while sileroPending512.count >= 512 {
            let denChunk = Array(sileroPending512.prefix(512))
            sileroPending512.removeFirst(512)
            let preChunk: [Float]
            if rawPending512.count >= 512 {
                preChunk = Array(rawPending512.prefix(512))
                rawPending512.removeFirst(512)
            } else {
                preChunk = denChunk
                rawPending512.removeAll(keepingCapacity: true)
            }
            let chunkIdx = vadChunkCounter
            vadChunkCounter += 1
            
            // 1. Lọc song song HP80 (nhánh GTCRN + nhánh thô bảo toàn /k/) và Biquad HP180 (nhánh Silero VAD)
            var cleanChunk = [Float](repeating: 0, count: 512)
            var rawHpChunk = [Float](repeating: 0, count: 512)
            var vadHpChunk = [Float](repeating: 0, count: 512)
            var cleanSq: Float = 0
            var rawSq: Float = 0
            var vadSq: Float = 0
            var cIn = hp80PrevIn
            var cOut = hp80PrevOut
            var rIn = rawHp80PrevIn
            var rOut = rawHp80PrevOut
            var z1 = vadHp180Z1
            var z2 = vadHp180Z2
            
            for i in 0..<512 {
                let x = denChunk[i]
                let cy = 0.969 * (cOut + x - cIn)
                cIn = x
                cOut = cy
                cleanChunk[i] = cy
                cleanSq += cy * cy
                
                let rx = preChunk[i]
                let ry = 0.969 * (rOut + rx - rIn)
                rIn = rx
                rOut = ry
                rawHpChunk[i] = ry
                rawSq += ry * ry
                
                let vy = b0 * x + z1
                z1 = b1 * x - a1 * vy + z2
                z2 = b2 * x - a2 * vy
                vadHpChunk[i] = vy
                vadSq += vy * vy
            }
            hp80PrevIn = cIn
            hp80PrevOut = cOut
            rawHp80PrevIn = rIn
            rawHp80PrevOut = rOut
            vadHp180Z1 = z1
            vadHp180Z2 = z2
            
            let cleanRms = sqrt(cleanSq / 512.0)
            let rawRms = sqrt(rawSq / 512.0)
            let vadRms = sqrt(vadSq / 512.0)
            
            cleanRing.append(contentsOf: cleanChunk)
            rawRing.append(contentsOf: rawHpChunk)
            if cleanRing.count > cleanRingCapacity + 16_000 {
                let drop = cleanRing.count - cleanRingCapacity
                cleanRing.removeFirst(drop)
                if rawRing.count >= drop {
                    rawRing.removeFirst(drop)
                } else {
                    rawRing.removeAll(keepingCapacity: true)
                }
                cleanRingBaseSample += drop
                if inActiveSpeech {
                    activeSpeechStartIndex = max(0, activeSpeechStartIndex - drop)
                }
            }
            
            // 2. AGC mượt theo p15 của 800ms gần nhất + warmup 160ms đầu chống rác mở mic
            vadRmsRing.append(vadRms)
            if vadRmsRing.count > 25 {
                vadRmsRing.removeFirst(vadRmsRing.count - 25)
            }
            let sortedVadRms = vadRmsRing.sorted()
            let p15Vad = sortedVadRms[Int(Float(sortedVadRms.count - 1) * 0.15)]
            let maxGainNow: Float = (chunkIdx < 5) ? 1.5 : 5.0
            let targetGain = min(maxGainNow, max(Float(1.0), Float(0.012) / max(p15Vad, Float(0.001))))
            if !vadGainBootstrapped {
                vadCurrentGain = targetGain
                vadGainBootstrapped = true
            } else {
                let alpha: Float = (targetGain < vadCurrentGain) ? 0.25 : (chunkIdx < 8 ? 0.15 : 0.04)
                vadCurrentGain += (targetGain - vadCurrentGain) * alpha
            }
            
            var vadInChunk = [Float](repeating: 0, count: 512)
            let needDither = (vadRms * vadCurrentGain < 0.0005)
            let invCeil: Float = 1.0 / 0.92
            var seed = vadDitherSeed
            for i in 0..<512 {
                var s = tanhf(vadHpChunk[i] * vadCurrentGain * invCeil) * 0.92
                if needDither {
                    seed ^= seed << 13
                    seed ^= seed >> 17
                    seed ^= seed << 5
                    let u = (Float(seed & 0xFFFF) / 32767.5) - 1.0
                    s += u * 0.000606
                }
                vadInChunk[i] = s
            }
            vadDitherSeed = seed
            
            // 3. Chạy Silero VAD Neural Streaming + Fast Clean-Reset Endpointer
            vad.acceptWaveform(samples: vadInChunk)
            let detected = vad.isSpeechDetected()
            
            if detected {
                noiseDelayChunks.removeAll(keepingCapacity: true)
                if !inActiveSpeech {
                    inActiveSpeech = true
                    activeSpeechStartIndex = max(0, cleanRing.count - preRollSamples)
                    speechPeakRms = cleanRms
                    speechActiveChunks = 1
                    quietAfterSpeechChunks = 0
                } else {
                    speechActiveChunks += 1
                    if cleanRms > speechPeakRms { speechPeakRms = cleanRms }
                    if speechActiveChunks >= 4 {
                        // Fast Clean-Reset v8.0 (5 gói = 160ms + kẹp quietTh <= 0.012 & 6% đỉnh):
                        // Không bao giờ reset LSTM giữa chừng khi phụ âm đầu (/b/, /s/, /t/, /m/) của lá kế tiếp vừa vào!
                        let quietTh = min(Float(0.012), max(bgCleanRms * 1.50, speechPeakRms * 0.06))
                        if cleanRms < quietTh {
                            quietAfterSpeechChunks += 1
                            if quietAfterSpeechChunks >= 5 {
                                let startIdx = max(0, min(activeSpeechStartIndex, cleanRing.count))
                                let segFull = Array(cleanRing[startIdx..<cleanRing.count])
                                let rawSegFull: [Float]
                                if rawRing.count == cleanRing.count {
                                    rawSegFull = Array(rawRing[startIdx..<rawRing.count])
                                } else {
                                    rawSegFull = segFull
                                }
                                
                                vad.reset()
                                vad.clear()
                                // Giữ lại đúng 96ms cuối trong cleanRing + rawRing làm pre-roll cho từ kế tiếp khi đọc dồn nhanh
                                let keepCount = min(preRollSamples, cleanRing.count)
                                if keepCount > 0 {
                                    cleanRing = Array(cleanRing[(cleanRing.count - keepCount)..<cleanRing.count])
                                    if rawRing.count >= keepCount {
                                        rawRing = Array(rawRing[(rawRing.count - keepCount)..<rawRing.count])
                                    } else {
                                        rawRing = cleanRing
                                    }
                                } else {
                                    cleanRing.removeAll(keepingCapacity: true)
                                    rawRing.removeAll(keepingCapacity: true)
                                }
                                cleanRingBaseSample = -cleanRing.count
                                inActiveSpeech = false
                                activeSpeechStartIndex = 0
                                speechPeakRms = 0.0
                                speechActiveChunks = 0
                                quietAfterSpeechChunks = 0
                                
                                guard self.sessionID == session else { return }
                                if segFull.count >= frameSize {
                                    let segEndSample = streamSampleCursor - Int64(sileroPending512.count)
                                    let segStartSample = segEndSample - Int64(segFull.count)
                                    let passRawSeg: [Float]? = useSoftwareDenoiser ? rawSegFull : nil
                                    handleConfirmedSpeechSegment(
                                        segFull,
                                        rawSegSamples: passRawSeg,
                                        recentNoise: recentNoiseSamples,
                                        bgNoiseFallback: bgCleanRms,
                                        bgRawFallback: bgRawRms,
                                        segStartSample: segStartSample,
                                        segEndSample: segEndSample,
                                        session: session
                                    )
                                }
                                continue
                            }
                        } else {
                            quietAfterSpeechChunks = 0
                        }
                    }
                }
            } else {
                inActiveSpeech = false
                activeSpeechStartIndex = 0
                speechPeakRms = 0.0
                speechActiveChunks = 0
                quietAfterSpeechChunks = 0
                
                // Hàng đợi trễ 160ms (5 gói) + cổng chặn xung đột biến -> cập nhật cả nền sạch GTCRN lẫn nền phòng THẬT trước GTCRN
                noiseDelayChunks.append((samples: cleanChunk, rms: cleanRms, rawRms: rawRms))
                if noiseDelayChunks.count > 5 {
                    let pure = noiseDelayChunks.removeFirst()
                    if !bgCleanInitialized {
                        bgCleanRms = max(0.0003, min(0.025, pure.rms))
                        bgRawRms = max(0.0005, min(0.050, pure.rawRms))
                        bgCleanInitialized = true
                    } else {
                        if pure.rms < bgCleanRms {
                            bgCleanRms = max(0.0003, bgCleanRms * 0.85 + pure.rms * 0.15)
                        } else if pure.rms < max(bgCleanRms * 1.8, Float(0.006)) {
                            bgCleanRms = min(0.035, bgCleanRms * 0.96 + pure.rms * 0.04)
                        }
                        if pure.rawRms < bgRawRms {
                            bgRawRms = max(0.0005, bgRawRms * 0.85 + pure.rawRms * 0.15)
                        } else if pure.rawRms < max(bgRawRms * 1.8, Float(0.012)) {
                            bgRawRms = min(0.050, bgRawRms * 0.96 + pure.rawRms * 0.04)
                        }
                    }
                    if pure.rms <= max(bgCleanRms * 2.2, Float(0.006)) {
                        recentNoiseSamples.append(contentsOf: pure.samples)
                        if recentNoiseSamples.count > recentNoiseLimit {
                            recentNoiseSamples.removeFirst(recentNoiseSamples.count - recentNoiseLimit)
                        }
                    }
                }
            }
            
            // 4. Nhánh chốt tự nhiên của Silero (khi môi trường ồn quạt lớn khiến năng lượng không tụt rõ trước khi Silero tự đóng)
            while !vad.isEmpty() {
                let segment = vad.front()
                let segStart = segment.start
                let segCount = segment.n
                let fallbackSamples = segment.samples
                vad.pop()
                guard self.sessionID == session else { return }
                guard segCount >= frameSize else { continue }
                
                let rawLocalStart = segStart - cleanRingBaseSample
                let localStart = max(0, rawLocalStart - preRollSamples)
                let localEnd = min(cleanRing.count, rawLocalStart + segCount)
                let cleanSegSamples: [Float]
                let rawSegSamples: [Float]
                if rawLocalStart >= 0 && localEnd > localStart && localEnd <= cleanRing.count {
                    cleanSegSamples = Array(cleanRing[localStart..<localEnd])
                    if rawRing.count == cleanRing.count {
                        rawSegSamples = Array(rawRing[localStart..<localEnd])
                    } else {
                        rawSegSamples = cleanSegSamples
                    }
                } else {
                    cleanSegSamples = fallbackSamples
                    rawSegSamples = fallbackSamples
                }
                if cleanSegSamples.count >= frameSize {
                    let ringEndSample = streamSampleCursor - Int64(sileroPending512.count)
                    let segEndSample: Int64
                    let segStartSample: Int64
                    if rawLocalStart >= 0 && localEnd > localStart && localEnd <= cleanRing.count {
                        segEndSample = ringEndSample - Int64(cleanRing.count - localEnd)
                        segStartSample = segEndSample - Int64(cleanSegSamples.count)
                    } else {
                        segEndSample = ringEndSample
                        segStartSample = ringEndSample - Int64(cleanSegSamples.count)
                    }
                    let passRawSeg: [Float]? = useSoftwareDenoiser ? rawSegSamples : nil
                    handleConfirmedSpeechSegment(
                        cleanSegSamples,
                        rawSegSamples: passRawSeg,
                        recentNoise: recentNoiseSamples,
                        bgNoiseFallback: bgCleanRms,
                        bgRawFallback: bgRawRms,
                        segStartSample: segStartSample,
                        segEndSample: segEndSample,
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
                        processFinalUtterancePiece(
                            fullPiece: captured,
                            recentNoise: recentNoiseSamples,
                            noiseFloor: fallbackNoiseFloor,
                            peakRms: peak,
                            isRejectClass: isRejectClass,
                            session: session
                        )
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
            return max(Float(0.0003), sqrt(sq / Float(noiseSamples.count)))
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
        return max(Float(0.0003), frms[Int(Float(nf - 1) * 0.30)])
    }
    
    /// Phát liên tiếp 2–8 lá bài khi người dùng đọc nối nhanh liền hơi (v8.0) — CHỈ chấp nhận khi 100% là từ bài chuẩn & khớp giọng chủ (nếu bật khóa)
    private func tryEmitRapidCardBurst(
        words: [String],
        zipRes: ZipformerDecodeResult,
        segAudio: [Float],
        peakRms: Float,
        sens: PersonalAISensitivity,
        inChatterCooldown: Bool,
        session: UUID
    ) -> Bool {
        guard words.count >= 2 && words.count <= 8 else { return false }
        if words.count == 2 {
            let pair = "\(words[0]) \(words[1])"
            if pair == "dạ không" || pair == "không bỏ" || pair == "bỏ không" || pair == "không không" {
                return false
            }
        }
        var mapped: [(word: String, label: PersonalVoiceCardLabel)] = []
        mapped.reserveCapacity(words.count)
        for w in words {
            guard let lbl = coreCardWordMap[w] else { return false }
            mapped.append((w, lbl))
        }
        
        // Kiểm tra Khóa Vân Giọng Chủ (nếu bật): trên chuỗi dài >= 0.70s CAM++ tách giọng chủ vs người lạ cực gắt!
        let ownerEval = evaluateOwnerVoiceMatch(for: segAudio, sens: sens)
        if ownerEval.active && !ownerEval.allowed {
            let phrase = words.joined(separator: " ")
            DispatchQueue.main.async {
                guard self.sessionID == session else { return }
                self.lastDistance = 1.0
                self.onRejectedNoise?(
                    1.0,
                    peakRms,
                    String(format: "🔒 Khác giọng chủ (\"%@\", sim=%.2f < %.2f)", phrase, ownerEval.similarity, ownerEval.threshold)
                )
            }
            return true // đã xử lý & chặn sạch người khác đọc nối bài!
        }
        
        var needBurstLP = sens.zipBurstMinLogProb - (ownerEval.boosted ? Float(0.25) : Float(0.0))
        if inChatterCooldown {
            needBurstLP = max(needBurstLP, Float(-0.85))
        }
        if zipRes.hasLogProb && zipRes.avgLogProb < needBurstLP {
            return false
        }
        let hasWeakSingleLetter = words.contains(where: { $0 == "k" || $0 == "c" || $0 == "j" })
        if hasWeakSingleLetter && zipRes.hasLogProb && zipRes.avgLogProb < -0.85 {
            return false
        }
        
        recentOovChatterUntil = 0
        let conf: Int
        if zipRes.hasLogProb {
            let q = max(Float(0.0), min(Float(1.0), Float(1.0) + zipRes.avgLogProb / Float(2.2)))
            conf = max(76, min(99, Int(round(Float(76.0) + q * Float(23.0)))))
        } else {
            conf = 95
        }
        for item in mapped {
            emitAcceptedCard(
                label: item.label,
                confidence: conf,
                distance: 0.04,
                sourceTag: "burst:\(item.word)",
                session: session
            )
        }
        return true
    }
    
    /// Xử lý đoạn giọng nói người thật do Fast Silero VAD cắt ra (hỗ trợ thu Vân Giọng Chủ, đọc nối nhanh 2–8 lá & Dual-Pass 6000h)
    private func handleConfirmedSpeechSegment(
        _ segSamples: [Float],
        rawSegSamples: [Float]? = nil,
        recentNoise: [Float],
        bgNoiseFallback: Float,
        bgRawFallback: Float = 0.0015,
        segStartSample: Int64 = 0,
        segEndSample: Int64 = 0,
        session: UUID
    ) {
        // Chống vang đuôi khi AI 0s vừa nổ ngay trước đó (< 130ms) trên 1 mẩu ngắn (< 260ms): bỏ qua đuôi vang tàn!
        if currentTrainingLabel == nil && !isEnrollingOwnerOnQueue && segEndSample > 0 {
            if segSamples.count < 4200 && segStartSample < (lastInstantFireSamplePos + 2080) {
                return
            }
        }
        // Nhánh 0: Thu mẫu Vân Giọng Chủ (CAM++ 192-chiều, v8.0)
        if isEnrollingOwnerOnQueue {
            guard isSpeakerModelLoadedOnQueue else {
                DispatchQueue.main.async {
                    guard self.sessionID == session else { return }
                    self.onOwnerEnrollCaptured?(false, self.ownerVoiceClipsCount, "⚠️ Đang nạp model vân giọng, vui lòng đợi 1 giây rồi thử lại.")
                }
                return
            }
            let nfEnroll = segSamples.count / hopSize
            var enrollPk: Float = 0
            if nfEnroll >= 5 {
                for f in 0..<nfEnroll {
                    let st = f * hopSize
                    var sq: Float = 0
                    for i in st..<(st + hopSize) {
                        let s = segSamples[i]
                        sq += s * s
                    }
                    let r = sqrt(sq / Float(hopSize))
                    if r > enrollPk { enrollPk = r }
                }
            }
            guard segSamples.count >= 8000 && enrollPk >= 0.012 else {
                DispatchQueue.main.async {
                    guard self.sessionID == session else { return }
                    self.onOwnerEnrollCaptured?(false, self.ownerVoiceClipsCount, "Đoạn đọc hơi ngắn hoặc nhỏ — hãy đọc liền 4–5 lá (vd: \"Một hai ba bốn năm\") rõ tiếng hơn!")
                }
                return
            }
            let cappedSeg = segSamples.count > 72_000 ? Array(segSamples.prefix(72_000)) : segSamples
            guard let emb = extractSpeakerEmbedding(from: cappedSeg) else {
                DispatchQueue.main.async {
                    guard self.sessionID == session else { return }
                    self.onOwnerEnrollCaptured?(false, self.ownerVoiceClipsCount, "Chưa trích được vân giọng — vui lòng đọc lại rõ hơn.")
                }
                return
            }
            templateLock.lock()
            ownerVoiceClips.append(emb)
            if ownerVoiceClips.count > maxOwnerVoiceClips {
                ownerVoiceClips.removeFirst(ownerVoiceClips.count - maxOwnerVoiceClips)
            }
            rebuildOwnerVoiceCentroidLocked()
            let newCount = ownerVoiceClips.count
            syncedOwnerVoiceLockEnabled = true
            templateLock.unlock()
            saveOwnerVoiceprintToDisk()
            UserDefaults.standard.set(true, forKey: "personal_voice_ai_owner_lock_enabled")
            let durSec = Float(cappedSeg.count) / Float(targetSampleRate)
            let msg = String(format: "✅ Đã lưu lượt #%d vân giọng chủ (%.1fs) • Khóa Giọng Chủ ĐÃ BẬT!", newCount, durSec)
            DispatchQueue.main.async {
                guard self.sessionID == session else { return }
                self.ownerVoiceClipsCount = newCount
                self.isOwnerVoiceLockEnabled = true
                self.lastStatusMessage = msg
                self.refreshCalibrationSummary()
                self.onOwnerEnrollCaptured?(true, newCount, msg)
            }
            return
        }
        
        let pureNoiseRms = computeRobustNoiseRms(from: recentNoise, fallback: bgNoiseFallback)
        let minValleyFrames = (currentTrainingLabel != nil) ? 10 : 8
        let ranges = splitSegmentRangesBySilentValleys(segSamples, noiseFloor: pureNoiseRms, minValleyFrames: minValleyFrames)
        let alignedRaw: [Float]? = (rawSegSamples?.count == segSamples.count) ? rawSegSamples : nil
        
        // Nhánh v8.0 Whole-Burst Fast Path (chế độ trực tiếp):
        // 1) Kiểm tra cổng nền phòng toàn đoạn (kể cả ngưỡng động rawRoomSnr >= 1.65 cho âm trung bình-to)
        // 2) Khi đọc nối nhanh nhiều lá liền hơi (>= 0.55s hoặc >= 2 mảnh, <= 4.2s): giải mã trọn chuỗi 1 lần:
        //    - 100% là lá bài chuẩn -> nhả đủ 2–8 lá đúng thứ tự không bị chặt phụ âm!
        //    - Lẫn từ nói chuyện ngoài lề -> chặn cả câu 100% + cooldown 0.6s!
        if currentTrainingLabel == nil && isZipformerLoadedOnQueue {
            let nfAll = segSamples.count / hopSize
            if nfAll >= 5 {
                var segPeakRms: Float = 0
                for f in 0..<nfAll {
                    let st = f * hopSize
                    var sq: Float = 0
                    for i in st..<(st + hopSize) {
                        let s = segSamples[i]
                        sq += s * s
                    }
                    let r = sqrt(sq / Float(hopSize))
                    if r > segPeakRms { segPeakRms = r }
                }
                guard segPeakRms >= max(Float(0.0012), pureNoiseRms * 2.2) else { return }
                var segRawPeakRms: Float = segPeakRms
                if let rpAll = alignedRaw, rpAll.count / hopSize >= 5 {
                    let rnfAll = rpAll.count / hopSize
                    var rPkAll: Float = 0
                    for f in 0..<rnfAll {
                        let st = f * hopSize
                        var sq: Float = 0
                        for i in st..<(st + hopSize) {
                            let s = rpAll[i]
                            sq += s * s
                        }
                        let r = sqrt(sq / Float(hopSize))
                        if r > rPkAll { rPkAll = r }
                    }
                    segRawPeakRms = rPkAll
                }
                let segRawRoomSnr: Float = segRawPeakRms / max(bgRawFallback, Float(0.0005))
                let sensSnap = currentSensitivitySnapshot()
                let ownerSnap = currentOwnerVoiceLockSnapshot()
                let instantSnap = currentInstantModeSnapshot()
                let ownerLockActive = ((ownerSnap.enabled && !ownerSnap.centroid.isEmpty) || (instantSnap.enabled && instantSnap.ownerLock && self.instantVoiceEngine != nil)) && isSpeakerModelLoadedOnQueue
                let effMinPk: Float = sensSnap.liveMinPeakRms * (ownerLockActive ? Float(0.70) : Float(1.0))
                if segPeakRms < effMinPk {
                    DispatchQueue.main.async {
                        guard self.sessionID == session else { return }
                        self.lastDistance = 1.0
                        self.onRejectedNoise?(1.0, segPeakRms, String(format: "Âm nền quá nhỏ (rms=%.4f < %.4f)", segPeakRms, effMinPk))
                    }
                    return
                }
                if segPeakRms < sensSnap.liveFaintPeakRms && segRawRoomSnr < sensSnap.liveMinRawRoomSnr {
                    DispatchQueue.main.async {
                        guard self.sessionID == session else { return }
                        self.lastDistance = 1.0
                        self.onRejectedNoise?(1.0, segPeakRms, String(format: "Tạp âm phòng / TV xa (roomSNR=%.1f < %.1f)", segRawRoomSnr, sensSnap.liveMinRawRoomSnr))
                    }
                    return
                }
                if segRawRoomSnr < 1.65 {
                    DispatchQueue.main.async {
                        guard self.sessionID == session else { return }
                        self.lastDistance = 1.0
                        self.onRejectedNoise?(1.0, segPeakRms, String(format: "Tạp âm nền động (roomSNR=%.1f < 1.7)", segRawRoomSnr))
                    }
                    return
                }
                
                if (segSamples.count >= 8800 || ranges.count >= 2) && segSamples.count <= 67_200 {
                    let wholeZip = decodeWithZipformer(segSamples, maxGain: sensSnap.zipMaxDecodeGain)
                    let wholeWords = wholeZip.text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                    if wholeWords.count >= 2 {
                        let inCd = (CACurrentMediaTime() < recentOovChatterUntil)
                        if wholeWords.allSatisfy({ coreCardWordMap[$0] != nil }) {
                            activeSegmentStartSample = segStartSample
                            activeSegmentEndSample = segEndSample
                            activeSegmentIsBurst = true
                            if tryEmitRapidCardBurst(
                                words: wholeWords,
                                zipRes: wholeZip,
                                segAudio: segSamples,
                                peakRms: segPeakRms,
                                sens: sensSnap,
                                inChatterCooldown: inCd,
                                session: session
                            ) {
                                return
                            }
                        } else {
                            let rescueWords: Set<String> = [
                                "thôi", "rồi", "hay", "ha", "ai", "hơi", "ơi", "ờ", "à",
                                "ngô", "mô", "mộ", "cát", "tắt", "gắt", "app", "ap", "áp", "á", "ad", "đắt", "đất", "ớt",
                                "cao", "cá", "cà"
                            ]
                            let canRescuePerPiece = (ranges.count >= 2 && wholeWords.count == ranges.count && wholeWords.allSatisfy({ coreCardWordMap[$0] != nil || rescueWords.contains($0) }))
                            if !canRescuePerPiece {
                                recentOovChatterUntil = CACurrentMediaTime() + 0.6
                                let wholeText = wholeZip.text
                                DispatchQueue.main.async {
                                    guard self.sessionID == session else { return }
                                    self.lastDistance = 1.0
                                    self.onRejectedNoise?(1.0, segPeakRms, "Câu nói chuyện lọt vào (\"\(wholeText)\")")
                                }
                                return
                            }
                        }
                    }
                }
            }
        }
        
        for range in ranges {
            guard self.sessionID == session else { return }
            let piece = Array(segSamples[range])
            let rawPiece: [Float]? = alignedRaw.map { Array($0[range]) }
            let nf = piece.count / hopSize
            guard nf >= 5 else { continue }
            
            var peakRms: Float = 0
            var firstActive: Int? = nil
            var lastActive: Int? = nil
            var frameRms = [Float](repeating: 0, count: nf)
            for f in 0..<nf {
                let start = f * hopSize
                var sq: Float = 0
                for i in start..<(start + hopSize) {
                    let s = piece[i]
                    sq += s * s
                }
                let r = sqrt(sq / Float(hopSize))
                frameRms[f] = r
                if r > peakRms { peakRms = r }
            }
            // Cổng lọc nền phòng trống cơ bản (ngưỡng chống im lặng/TV xa chi tiết theo độ nhạy nằm ở Branch 2 live)
            guard peakRms >= max(Float(0.0012), pureNoiseRms * 2.2) else { continue }
            
            let actThresh = max(pureNoiseRms * 1.55, peakRms * 0.14)
            for f in 0..<nf {
                if frameRms[f] >= actThresh {
                    if firstActive == nil { firstActive = f }
                    lastActive = f
                }
            }
            guard let first = firstActive, let last = lastActive else { continue }
            let coreFrames = last - first + 1
            let maxAllowedCoreFrames = (currentTrainingLabel != nil) ? 145 : 380
            if coreFrames < 5 || coreFrames > maxAllowedCoreFrames {
                if currentTrainingLabel != nil {
                    DispatchQueue.main.async {
                        self.onTrainingSampleCaptured?(false, "Đoạn nói quá ngắn (<50ms) hoặc quá dài (>1.45s) — hãy đọc gọn 1 lá bài.")
                    }
                } else if coreFrames > maxAllowedCoreFrames {
                    let durSec = Float(coreFrames) * 0.01
                    DispatchQueue.main.async {
                        guard self.sessionID == session else { return }
                        self.onRejectedNoise?(1.0, peakRms, String(format: "Câu nói chuyện dài (%.2fs)", durSec))
                    }
                }
                continue
            }
            
            // Ước lượng đỉnh thô + SNR đoạn thô HP80 (p15 vs peak) + SNR so với nền phòng THẬT trước GTCRN (`bgRawFallback`)
            var rawSnr: Float = 0
            var rawPeakRms: Float = peakRms
            if let rp = rawPiece {
                let rnf = rp.count / hopSize
                if rnf >= 5 {
                    var rFrms = [Float](repeating: 0, count: rnf)
                    var rPk: Float = 0
                    for f in 0..<rnf {
                        let st = f * hopSize
                        var sq: Float = 0
                        for i in st..<(st + hopSize) {
                            let s = rp[i]
                            sq += s * s
                        }
                        let r = sqrt(sq / Float(hopSize))
                        rFrms[f] = r
                        if r > rPk { rPk = r }
                    }
                    rFrms.sort()
                    let rBg = rFrms[Int(Float(rnf - 1) * 0.15)]
                    rawSnr = rPk / max(rBg, Float(1e-5))
                    rawPeakRms = rPk
                }
            }
            let rawRoomSnr: Float = rawPeakRms / max(bgRawFallback, Float(0.0005))
            
            // Giữ trọn nguyên đoạn `piece` (kèm toàn bộ phụ âm gió nhẹ /s/, /tɕ/, /m/) cho Zipformer-vi!
            // (Chỉ cắt lõi gọn bên trong `tightTrimForV4` riêng cho DTW v4)
            activeSegmentStartSample = segStartSample + Int64(range.lowerBound)
            activeSegmentEndSample = segStartSample + Int64(range.upperBound)
            activeSegmentIsBurst = false
            processFinalUtterancePiece(
                fullPiece: piece,
                rawPiece: rawPiece,
                rawSnr: rawSnr,
                rawPeakRms: rawPeakRms,
                rawRoomSnr: rawRoomSnr,
                recentNoise: recentNoise,
                noiseFloor: pureNoiseRms,
                peakRms: peakRms,
                isRejectClass: false,
                session: session
            )
        }
    }
    
    /// Tách chỉ số mẫu các lá bài đọc liền hơi trong cùng 1 đoạn Silero CHỈ KHI có khe lặng thật >= minValleyFrames*10ms
    private func splitSegmentRangesBySilentValleys(_ samples: [Float], noiseFloor: Float, minValleyFrames: Int = 8) -> [Range<Int>] {
        let win = hopSize
        let nf = samples.count / win
        guard nf >= 30 else { return [0..<samples.count] }
        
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
        
        let valleyThresh = min(Float(0.012), max(noiseFloor * 1.45, max(peak * 0.08, Float(0.0012))))
        var splitPoints: [Int] = []
        var valleyStart: Int? = nil
        var seenSpeech = false
        
        for f in 0..<nf {
            if frameRms[f] >= valleyThresh {
                if let vs = valleyStart, seenSpeech {
                    if (f - vs) >= minValleyFrames {
                        splitPoints.append((vs + f) / 2)
                    }
                }
                valleyStart = nil
                seenSpeech = true
            } else if seenSpeech && valleyStart == nil {
                valleyStart = f
            }
        }
        
        guard !splitPoints.isEmpty else { return [0..<samples.count] }
        var ranges: [Range<Int>] = []
        var prevFrame = 0
        for sp in splitPoints {
            if sp - prevFrame >= 6 {
                let lo = max(0, prevFrame * win)
                let hi = min(samples.count, sp * win)
                if hi > lo { ranges.append(lo..<hi) }
            }
            prevFrame = sp
        }
        if nf - prevFrame >= 6 {
            let lo = max(0, prevFrame * win)
            if samples.count > lo { ranges.append(lo..<samples.count) }
        }
        return ranges.isEmpty ? [0..<samples.count] : ranges
    }
    
    /// Cắt lõi gọn chặt (18% đỉnh hoặc 1.6x nền, chỉ giữ 20ms mép) riêng cho DTW v4 -> bỏ 30–55% khung im lặng gây nhầm lẫn!
    private func tightTrimForV4(_ samples: [Float], noiseFloor: Float, allowRelaxed: Bool) -> [Float]? {
        let win = hopSize
        let nf = samples.count / win
        guard nf >= 5 else { return nil }
        var frameRms = [Float](repeating: 0, count: nf)
        var pk: Float = 0
        for f in 0..<nf {
            let st = f * win
            var sq: Float = 0
            for i in st..<(st + win) {
                let s = samples[i]
                sq += s * s
            }
            let r = sqrt(sq / Float(win))
            frameRms[f] = r
            if r > pk { pk = r }
        }
        guard pk > 0.0006 else { return nil }
        let thresh = max(noiseFloor * 1.60, max(pk * 0.18, Float(0.0006)))
        var f0: Int? = nil
        var f1: Int? = nil
        for f in 0..<nf {
            if frameRms[f] >= thresh {
                if f0 == nil { f0 = f }
                f1 = f
            }
        }
        guard let first = f0, let last = f1 else { return nil }
        let core = last - first + 1
        let minCore = allowRelaxed ? 4 : 5
        guard core >= minCore else { return nil }
        if !allowRelaxed && core > 145 { return nil }
        let s0 = max(0, (first - 2) * win)
        let s1 = min(samples.count, (last + 3) * win)
        return Array(samples[s0..<s1])
    }
    
    // MARK: - 6000h Zipformer-vi Single-Word Decode (~21ms) + Token Log-Prob Confidence
    private struct ZipformerDecodeResult {
        let text: String
        let avgLogProb: Float
        let hasLogProb: Bool
    }
    
    private func decodeWithZipformer(_ fullPiece: [Float], padCount: Int = 1280, maxGain: Float = 18.0) -> ZipformerDecodeResult {
        #if canImport(SherpaOnnx)
        guard let rec = self.zipformerRecognizer, fullPiece.count >= frameSize else {
            return ZipformerDecodeResult(text: "", avgLogProb: -9.9, hasLogProb: false)
        }
        var seg = fullPiece
        // Làm mượt 15ms hai đầu (240 mẫu) tránh cạnh bậc thang nhiễu nền gây méo phụ âm đầu
        let fade = min(seg.count / 4, 240)
        if fade > 1 {
            let denom = Float(fade - 1)
            for i in 0..<fade {
                let g = Float(i) / denom
                seg[i] *= g
                seg[seg.count - 1 - i] *= g
            }
        }
        // Chuẩn hóa bền vững theo bách phân vị p95 + giới hạn mềm tanhf (trần gain theo mức độ nhạy 14x/18x/24x chống thổi tạp âm phòng -55dBFS thành chữ ảo!)
        var absSampled: [Float] = []
        absSampled.reserveCapacity((seg.count + 1) / 2)
        var idx = 0
        while idx < seg.count {
            absSampled.append(abs(seg[idx]))
            idx += 2
        }
        absSampled.sort()
        let p95Idx = min(absSampled.count - 1, max(0, Int(Float(absSampled.count - 1) * 0.95)))
        let p95Amp = absSampled.isEmpty ? Float(0) : absSampled[p95Idx]
        let gain = min(maxGain, Float(0.22) / max(p95Amp, Float(1e-4)))
        let invCeil: Float = 1.0 / 0.92
        for i in 0..<seg.count {
            seg[i] = tanhf(seg[i] * gain * invCeil) * 0.92
        }
        
        var padded = [Float](repeating: 0, count: padCount + seg.count + padCount)
        padded.replaceSubrange(padCount..<(padCount + seg.count), with: seg)
        
        let result = rec.decode(samples: padded, sampleRate: 16000)
        let rawText = result.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tokenCount = Int(result.result.pointee.count)
        var sumLP: Float = 0
        var validLP = 0
        if tokenCount > 0, let lpPtr = result.result.pointee.ys_log_probs {
            for i in 0..<tokenCount {
                let v = lpPtr[i]
                if v.isFinite {
                    sumLP += v
                    validLP += 1
                }
            }
        }
        let avgLP: Float = validLP > 0 ? (sumLP / Float(validLP)) : -9.9
        return ZipformerDecodeResult(text: rawText, avgLogProb: avgLP, hasLogProb: validLP > 0)
        #else
        return ZipformerDecodeResult(text: "", avgLogProb: -9.9, hasLogProb: false)
        #endif
    }
    
    // MARK: - Hybrid Decision Core v7.5: Pure Dual-Pass 6000h Zipformer-vi + Silence/Room-SNR Shield + Personal AI v4
    private func processFinalUtterancePiece(
        fullPiece: [Float],
        rawPiece: [Float]? = nil,
        rawSnr: Float = 0,
        rawPeakRms: Float = 0,
        rawRoomSnr: Float = 999,
        recentNoise: [Float],
        noiseFloor: Float,
        peakRms: Float,
        isRejectClass: Bool,
        session: UUID
    ) {
        // --- NHÁNH 1: CHẾ ĐỘ TRAIN MẪU ---
        if let label = currentTrainingLabel {
            let zipRes: ZipformerDecodeResult = isRejectClass
                ? ZipformerDecodeResult(text: "", avgLogProb: -9.9, hasLogProb: false)
                : decodeWithZipformer(fullPiece)
            let zipWords = zipRes.text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let trimmedV4 = tightTrimForV4(fullPiece, noiseFloor: noiseFloor, allowRelaxed: isRejectClass) ?? fullPiece
            let liveNoiseMel: [Float]? = (recentNoise.count >= frameSize) ? computePercentileNoiseMelPowerV4(from: recentNoise) : nil
            let featV4 = extractRawFeaturesV4(from: trimmedV4, noiseMel: liveNoiseMel)
            guard let feat = featV4 else {
                DispatchQueue.main.async {
                    self.onTrainingSampleCaptured?(false, "Không đủ khung âm thanh — hãy đọc rõ âm tiết hơn.")
                }
                return
            }
            if !label.isRejectClass && !isSileroVadLoadedOnQueue && feat.voicedCoreFrames < 1 {
                DispatchQueue.main.async {
                    self.onTrainingSampleCaptured?(false, "⚠️ Nghe giống tạp âm/gió hơn là giọng nói — hãy đọc rõ lại!")
                }
                return
            }
            
            var outlierWarning = ""
            if !label.isRejectClass,
               let existingDist = checkIntraLabelConsistencyV4(rawFeatures: feat.flatData, frameWeights: feat.frameWeights, frameCount: feat.frameCount, for: label),
               existingDist > 0.48 {
                outlierWarning = " (⚠️ hơi lệch các lần trước — nếu dính ồn hãy bấm Hoàn tác)"
            }
            
            // Chỉ ghi nhận biệt danh Zipformer khi bản ghi train có độ tin cậy hợp lý (tránh học rác khi thu dính ồn)
            let goodZipForAlias = (!zipRes.hasLogProb || zipRes.avgLogProb >= -2.00)
            let singleZipWord: String? = (!label.isRejectClass && zipWords.count == 1 && goodZipForAlias) ? zipWords[0] : nil
            let pcmData = encodeInt16PCM(trimmedV4)
            let template = VoiceFeatureTemplateV4(
                id: UUID().uuidString,
                label: label,
                frameCount: feat.frameCount,
                featureDim: featureDim,
                rawData: feat.flatData,
                frameWeights: feat.frameWeights,
                pcm16Data: pcmData,
                zipformerWord: singleZipWord,
                createdAt: Date().timeIntervalSince1970
            )
            templateLock.lock()
            rawTemplatesByLabel[label, default: []].append(template)
            let newCount = rawTemplatesByLabel[label]?.count ?? 0
            templateLock.unlock()
            
            rebuildSpeakerCalibration()
            saveTemplatesToDisk()
            refreshPublishedCounts()
            
            var zipNote = ""
            if let zw = singleZipWord {
                if builtInCardLabel(for: zw) == nil && !blockedAliasWords.contains(zw) {
                    zipNote = " • đã học phát âm \"\(zw)\""
                } else {
                    zipNote = " • nghe \"\(zw)\""
                }
            }
            let msg = label.isRejectClass
                ? "🛡️ Đã thêm mẫu Bỏ qua #\(newCount) (\(feat.frameCount * 10)ms)"
                : "✅ Đã lưu mẫu #\(newCount) lá \(label.displaySymbol) (\(feat.frameCount * 10)ms\(zipNote))\(outlierWarning)"
            DispatchQueue.main.async {
                guard self.sessionID == session else { return }
                self.lastStatusMessage = msg
                self.onTrainingSampleCaptured?(true, msg)
            }
            return
        }
        
        // --- NHÁNH 2: NHẬN DIỆN TRỰC TIẾP (PURE DUAL-PASS 6000h v8.0 + KHIÊN CHỐNG TẠP ÂM + ĐỌC NỐI NHANH + KHÓA GIỌNG CHỦ) ---
        let sens = currentSensitivitySnapshot()
        let zipReady = isZipformerLoadedOnQueue
        let ownerLockSnap = currentOwnerVoiceLockSnapshot()
        let instantSnap = currentInstantModeSnapshot()
        let isOwnerLockActive = ((ownerLockSnap.enabled && !ownerLockSnap.centroid.isEmpty) || (instantSnap.enabled && instantSnap.ownerLock && self.instantVoiceEngine != nil)) && isSpeakerModelLoadedOnQueue
        let effMinPeakRms: Float = sens.liveMinPeakRms * (isOwnerLockActive ? Float(0.70) : Float(1.0))
        
        // Khiên chặn nhảy bậy khi im lặng / tiếng phòng / TV bàn khác / tạp âm nền động:
        // 1) Chặn ngay mọi âm dưới ngưỡng năng lượng đỉnh tối thiểu theo mức độ nhạy (hạ nhẹ 30% khi đã khóa giọng chủ)
        if peakRms < effMinPeakRms {
            DispatchQueue.main.async {
                guard self.sessionID == session else { return }
                self.lastDistance = 1.0
                self.onRejectedNoise?(1.0, peakRms, String(format: "Âm nền quá nhỏ (rms=%.4f < %.4f)", peakRms, effMinPeakRms))
            }
            return
        }
        let isFaintSignal = (peakRms < sens.liveFaintPeakRms)
        // 2) Với tín hiệu nhỏ/xa, bắt buộc đỉnh thô phải vượt rõ nền phòng THẬT trước GTCRN
        if isFaintSignal && rawRoomSnr < sens.liveMinRawRoomSnr {
            DispatchQueue.main.async {
                guard self.sessionID == session else { return }
                self.lastDistance = 1.0
                self.onRejectedNoise?(1.0, peakRms, String(format: "Tạp âm phòng / TV xa (roomSNR=%.1f < %.1f)", rawRoomSnr, sens.liveMinRawRoomSnr))
            }
            return
        }
        // 3) Cổng nền động toàn dải: kể cả âm >= 0.020 vẫn phải vượt nền phòng thật >= 1.65x (chặn gió quạt/tiếng ồn liên tục!)
        if rawRoomSnr < 1.65 {
            DispatchQueue.main.async {
                guard self.sessionID == session else { return }
                self.lastDistance = 1.0
                self.onRejectedNoise?(1.0, peakRms, String(format: "Tạp âm nền động (roomSNR=%.1f < 1.7)", rawRoomSnr))
            }
            return
        }
        // Tách giọng nhỏ nhưng nổi rõ trong phòng yên (`rawRoomSnr >= 7.0`) khỏi tạp âm phòng thực sự (`rawRoomSnr < 7.0`):
        let isAmbientFaint = isFaintSignal && (rawRoomSnr < 7.0)
        
        // 0. Kiểm tra có mẫu tự train (DTW v4) hay lớp Bỏ qua không (chỉ trích xuất v4 khi thực sự cần để tiết kiệm CPU!)
        templateLock.lock()
        let hasAnyUserTemplates = !normTemplatesByLabel.isEmpty
        templateLock.unlock()
        
        // Trích xuất đặc trưng v4 nếu cần (có mẫu tự train hoặc thiếu Silero VAD)
        // Cố ý dùng khối `if` tường minh thay vì toán tử 3 ngôi `? [Float] : nil` để tránh lỗi thiếu contextual type trong Swift 5 (xem DEBUG_LOG.md)
        var featV4: (flatData: [Float], frameWeights: [Float], frameCount: Int, voicedCoreFrames: Int, noiseFraction: Float)? = nil
        if hasAnyUserTemplates || !isSileroVadLoadedOnQueue {
            let trimmedV4 = tightTrimForV4(fullPiece, noiseFloor: noiseFloor, allowRelaxed: false) ?? fullPiece
            let liveNoiseMel: [Float]? = (recentNoise.count >= frameSize) ? computePercentileNoiseMelPowerV4(from: recentNoise) : nil
            featV4 = extractRawFeaturesV4(from: trimmedV4, noiseMel: liveNoiseMel)
        }
        
        if !isSileroVadLoadedOnQueue, let feat = featV4, feat.voicedCoreFrames < 1 {
            DispatchQueue.main.async {
                guard self.sessionID == session else { return }
                self.onRejectedNoise?(1.0, peakRms, "Gió quạt / tạp âm vô thanh")
            }
            return
        }
        
        let v4Outcome: V4ClassifyOutcome? = featV4.flatMap {
            classifyWithPersonalV4(
                rawFeatures: $0.flatData,
                frameWeights: $0.frameWeights,
                frameCount: $0.frameCount,
                noiseFraction: $0.noiseFraction
            )
        }
        
        // 1. Giải mã + điểm tin cậy ys_log_probs bằng 6000h Zipformer-vi (~20ms, pad=80ms, trần gain theo mức độ nhạy)
        let decodeGainCap = sens.zipMaxDecodeGain
        let zipRes = decodeWithZipformer(fullPiece, maxGain: decodeGainCap)
        let zipText = zipRes.text
        let zipWords = zipText.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        
        // A. Kiểm tra lớp 15 `🛡️ Bỏ qua` do người dùng tự train
        let builtInSingle = (zipWords.count == 1) ? builtInCardLabel(for: zipWords[0]) : nil
        let isHighConfBuiltIn: Bool = {
            guard let match = builtInSingle else { return false }
            guard zipRes.hasLogProb else { return true }
            let minLP: Float = match.isLoose
                ? sens.zipLooseMinLogProb
                : (aceMultiSubwordWords.contains(zipWords[0]) ? sens.zipAceSubwordMinLogProb : sens.zipCoreMinLogProb)
            return zipRes.avgLogProb >= minLP
        }()
        if let v4 = v4Outcome, v4.rejectedByNegativeClass && !isHighConfBuiltIn {
            DispatchQueue.main.async {
                guard self.sessionID == session else { return }
                self.lastDistance = v4.distance
                self.onRejectedNoise?(v4.distance, peakRms, v4.rejectReason)
            }
            return
        }
        
        // B. Xử lý chuỗi >= 2 từ: nếu 100% là lá bài đọc nối nhanh -> nhả đủ tất cả các lá; nếu có từ nói chuyện -> chặn tuyệt đối + cooldown 0.6s!
        let inChatterCooldown = (CACurrentMediaTime() < recentOovChatterUntil)
        if zipWords.count >= 2 {
            if zipWords.allSatisfy({ coreCardWordMap[$0] != nil }),
               tryEmitRapidCardBurst(
                   words: zipWords,
                   zipRes: zipRes,
                   segAudio: fullPiece,
                   peakRms: peakRms,
                   sens: sens,
                   inChatterCooldown: inChatterCooldown,
                   session: session
               ) {
                return
            }
            recentOovChatterUntil = CACurrentMediaTime() + 0.6
            DispatchQueue.main.async {
                guard self.sessionID == session else { return }
                self.lastDistance = v4Outcome?.distance ?? 1.0
                self.onRejectedNoise?(v4Outcome?.distance ?? 1.0, peakRms, "Lời nói ngoài (\"\(zipText)\")")
            }
            return
        }
        
        // Bộ kiểm tra Khóa Vân Giọng Chủ (chạy tối đa 1 lần/đoạn ~20ms, CHỈ khi có ứng viên lá bài để tiết kiệm CPU!)
        var cachedOwnerEval: (active: Bool, allowed: Bool, boosted: Bool, similarity: Float, threshold: Float)? = nil
        func verifyOwnerVoiceIfLocked(candidateText: String) -> (allowed: Bool, boosted: Bool) {
            if !isOwnerLockActive { return (true, false) }
            let ev: (active: Bool, allowed: Bool, boosted: Bool, similarity: Float, threshold: Float)
            if let existing = cachedOwnerEval {
                ev = existing
            } else {
                let computed = evaluateOwnerVoiceMatch(for: fullPiece, sens: sens)
                cachedOwnerEval = computed
                ev = computed
            }
            if !ev.allowed {
                DispatchQueue.main.async {
                    guard self.sessionID == session else { return }
                    self.lastDistance = 1.0
                    self.onRejectedNoise?(
                        1.0,
                        peakRms,
                        String(format: "🔒 Khác giọng chủ (\"%@\", sim=%.2f < %.2f)", candidateText, ev.similarity, ev.threshold)
                    )
                }
                return (false, false)
            }
            return (true, ev.boosted)
        }
        
        // C. Ưu tiên cao nhất: 6000h Zipformer-vi (GTCRN / Mic Apple) — ĐÚNG CHỮ ĐÚNG SỐ mới nhảy (không đồng âm lỏng)!
        var lowConfidenceReason: String? = nil
        let primaryWord: String = (zipWords.count == 1) ? zipWords[0] : ""
        if zipWords.count == 1 {
            let word = zipWords[0]
            if let builtIn = builtInSingle {
                let blockFaintSingleLetter = isAmbientFaint && (word == "k" || word == "c" || word == "j")
                let ownerCheck = verifyOwnerVoiceIfLocked(candidateText: word)
                if !ownerCheck.allowed { return }
                var baseMinLP: Float = builtIn.isLoose
                    ? sens.zipLooseMinLogProb
                    : (aceMultiSubwordWords.contains(word) ? sens.zipAceSubwordMinLogProb : sens.zipCoreMinLogProb)
                if isAmbientFaint {
                    baseMinLP = max(baseMinLP, Float(-0.70))
                } else if ownerCheck.boosted {
                    baseMinLP -= 0.25
                }
                let minLP = inChatterCooldown ? max(baseMinLP, Float(-0.75)) : baseMinLP
                if !blockFaintSingleLetter && (!zipRes.hasLogProb || zipRes.avgLogProb >= minLP) {
                    recentOovChatterUntil = 0
                    let agreesV4 = (v4Outcome?.label == builtIn.label)
                    let conf: Int
                    if agreesV4 {
                        conf = 99
                    } else if zipRes.hasLogProb {
                        let q = max(Float(0.0), min(Float(1.0), Float(1.0) + zipRes.avgLogProb / Float(2.2)))
                        conf = max(72, min(98, Int(round(Float(72.0) + q * Float(26.0)))))
                    } else {
                        conf = 95
                    }
                    let dist = agreesV4 ? (v4Outcome?.distance ?? 0.04) : 0.05
                    emitAcceptedCard(label: builtIn.label, confidence: conf, distance: dist, sourceTag: "6000h:\(word)", session: session)
                    return
                } else {
                    lowConfidenceReason = String(format: "Mơ hồ do tạp âm (\"%@\", lp=%.2f < %.2f)", word, zipRes.avgLogProb, minLP)
                }
            }
        }
        
        // C1b. Kiểm lại có chọn lọc với đệm pad=140ms CHỈ khi Pass 1 (80ms) trượt sang từ mờ của lá 2 ("hai") hoặc lá A ("một/xì/át/ách"):
        //      Tắt trên tạp âm nền nhỏ `isAmbientFaint` (vẫn chạy cho giọng đọc nhỏ sạch trong phòng yên!); 0ms ảnh hưởng mọi lá khác!
        let haiBlurWords: Set<String> = ["thôi", "rồi", "hay", "ha", "ai", "hơi", "ơi", "ờ", "à"]
        let aceBlurWords: Set<String> = ["ngô", "mô", "mộ", "cát", "tắt", "gắt", "app", "ap", "áp", "á", "ad", "đắt", "đất", "ớt"]
        let aceExactWords: Set<String> = ["một", "xì", "sì", "át", "ách"]
        let wantHai140 = haiBlurWords.contains(primaryWord) || primaryWord == "hai"
        let wantAce140 = aceBlurWords.contains(primaryWord) || aceExactWords.contains(primaryWord)
        if !isAmbientFaint && (wantHai140 || wantAce140) {
            let zip140 = decodeWithZipformer(fullPiece, padCount: 2240, maxGain: decodeGainCap)
            let w140 = zip140.text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if w140.count == 1 {
                let w0 = w140[0]
                if wantHai140 && w0 == "hai" {
                    let ownerCheck = verifyOwnerVoiceIfLocked(candidateText: w0)
                    if !ownerCheck.allowed { return }
                    let baseHai140LP = sens.zipCoreMinLogProb - (ownerCheck.boosted ? Float(0.25) : Float(0.0))
                    let need140LP = inChatterCooldown ? max(baseHai140LP, Float(-0.75)) : baseHai140LP
                    let pass140Core = (!zip140.hasLogProb || zip140.avgLogProb >= need140LP)
                    let pass140Agree = (!inChatterCooldown && primaryWord == "hai" && max(zipRes.avgLogProb, zip140.avgLogProb) >= sens.zipDualAgreeMinLogProb)
                    if pass140Core || pass140Agree {
                        recentOovChatterUntil = 0
                        let bestLP = max(zipRes.avgLogProb, zip140.avgLogProb)
                        let q = max(Float(0.0), min(Float(1.0), Float(1.0) + bestLP / Float(2.2)))
                        let conf = zip140.hasLogProb ? max(78, min(98, Int(round(Float(78.0) + q * Float(20.0))))) : 94
                        emitAcceptedCard(label: .two, confidence: conf, distance: 0.05, sourceTag: "6000h140:hai", session: session)
                        return
                    }
                } else if wantAce140 && aceExactWords.contains(w0) {
                    let ownerCheck = verifyOwnerVoiceIfLocked(candidateText: w0)
                    if !ownerCheck.allowed { return }
                    let baseAce140LP: Float = (aceMultiSubwordWords.contains(w0) ? sens.zipAceSubwordMinLogProb : sens.zipCoreMinLogProb) - (ownerCheck.boosted ? Float(0.25) : Float(0.0))
                    let needAce140LP = inChatterCooldown ? max(baseAce140LP, Float(-0.75)) : baseAce140LP
                    let passAce140Core = (!zip140.hasLogProb || zip140.avgLogProb >= needAce140LP)
                    let passAce140Agree = (!inChatterCooldown && aceExactWords.contains(primaryWord) && max(zipRes.avgLogProb, zip140.avgLogProb) >= sens.zipDualAgreeMinLogProb)
                    if passAce140Core || passAce140Agree {
                        recentOovChatterUntil = 0
                        let bestLP = max(zipRes.avgLogProb, zip140.avgLogProb)
                        let q = max(Float(0.0), min(Float(1.0), Float(1.0) + bestLP / Float(2.2)))
                        let conf = zip140.hasLogProb ? max(78, min(98, Int(round(Float(78.0) + q * Float(20.0))))) : 94
                        emitAcceptedCard(label: .ace, confidence: conf, distance: 0.05, sourceTag: "6000h140:\(w0)", session: session)
                        return
                    }
                }
            }
        }
        
        // C2. Nhánh 2 — Dual-Pass Consensus trên luồng HP80 thô (`rawRing`, KHÔNG qua GTCRN):
        //     Cứu các âm bật ngắn ("ca"/"ka"/"k") và lá A ("một"/"át"/"ách"/"xì") khi GTCRN làm yếu; TẮT trên tạp âm nhỏ `isAmbientFaint`.
        //     Khi Pass 1 đã trả rỗng `""` (im lặng), CHỈ cho phép cứu đúng tiếng bật "ca/ka/k" to gần mic (`rawSnr >= 5.5 && rawPeakRms >= 0.025`).
        let minRawSnrForC2: Float = inChatterCooldown ? 6.0 : 4.0
        if !isAmbientFaint, let rp = rawPiece, rawSnr >= minRawSnrForC2 {
            let caFamily: Set<String> = ["k", "ca", "ka", "cao", "cá", "cà"]
            let rawFallbackTriggers: Set<String> = ["", "cao", "cá", "cà", "gian", "thôi", "ờ", "rồi", "ha", "ai", "à"]
            if rawFallbackTriggers.contains(primaryWord) || aceBlurWords.contains(primaryWord) || coreCardWordMap[primaryWord] != nil {
                let rawZip = decodeWithZipformer(rp, maxGain: decodeGainCap)
                let rawWords = rawZip.text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                if rawWords.count == 1 {
                    let rw = rawWords[0]
                    let agreeLP = sens.zipDualAgreeMinLogProb
                    let passEmptyRawGuard = (primaryWord != "") || ((rw == "k" || rw == "ca" || rw == "ka") && rawSnr >= 5.5 && rawPeakRms >= 0.025)
                    if passEmptyRawGuard, let rawCore = coreCardWordMap[rw] {
                        let ownerCheck = verifyOwnerVoiceIfLocked(candidateText: rw)
                        if !ownerCheck.allowed { return }
                        // 2a. HP80 thô đạt ngưỡng logProb chuẩn (riêng "k"/"c" đơn bắt buộc SNR >= 5.0 hoặc GTCRN cũng nghe cùng họ)
                        let baseRawLP: Float = (aceMultiSubwordWords.contains(rw) ? sens.zipAceSubwordMinLogProb : sens.zipCoreMinLogProb) - (ownerCheck.boosted ? Float(0.25) : Float(0.0))
                        let needRawLP = inChatterCooldown ? max(baseRawLP, Float(-0.85)) : baseRawLP
                        let passRawCoreLP = (!rawZip.hasLogProb || rawZip.avgLogProb >= needRawLP)
                        let passSingleLetterGuard = (rw != "k" || rawSnr >= 5.0 || caFamily.contains(primaryWord))
                            && (rw != "c" || rawSnr >= 5.0 || primaryWord == "c" || primaryWord == "xì" || primaryWord == "sì")
                        if passRawCoreLP && passSingleLetterGuard {
                            recentOovChatterUntil = 0
                            let q = max(Float(0.0), min(Float(1.0), Float(1.0) + rawZip.avgLogProb / Float(2.2)))
                            let conf = rawZip.hasLogProb ? max(74, min(98, Int(round(Float(74.0) + q * Float(24.0))))) : 95
                            emitAcceptedCard(label: rawCore, confidence: conf, distance: 0.05, sourceTag: "raw6000h:\(rw)", session: session)
                            return
                        }
                        // 2b. Đồng thuận 2 luồng: CẢ GTCRN và HP80 thô độc lập giải mã ra ĐÚNG 1 lá lõi (tắt trong 0.6s cooldown nói chuyện)
                        if !inChatterCooldown, let denCore = coreCardWordMap[primaryWord], denCore == rawCore {
                            let bestLP = max(zipRes.avgLogProb, rawZip.avgLogProb)
                            if (!zipRes.hasLogProb && !rawZip.hasLogProb) || bestLP >= agreeLP {
                                recentOovChatterUntil = 0
                                let q = max(Float(0.0), min(Float(1.0), Float(1.0) + bestLP / Float(2.8)))
                                let conf = max(78, min(96, Int(round(Float(78.0) + q * Float(18.0)))))
                                emitAcceptedCard(label: rawCore, confidence: conf, distance: 0.06, sourceTag: "dual6000h:\(primaryWord)+\(rw)", session: session)
                                return
                            }
                        }
                        // 2c. Đồng thuận họ "ca" -> K: GTCRN nghe "cao/cá/cà/ca/k/ka" + HP80 thô giữ rõ bật hơi "k/ca/ka" ở SNR sạch (>= 5.0)
                        if !inChatterCooldown,
                           caFamily.contains(primaryWord),
                           (rw == "k" || rw == "ca" || rw == "ka"),
                           rawSnr >= 5.0,
                           (!rawZip.hasLogProb || rawZip.avgLogProb >= agreeLP) {
                            recentOovChatterUntil = 0
                            let q = max(Float(0.0), min(Float(1.0), Float(1.0) + rawZip.avgLogProb / Float(2.8)))
                            let conf = rawZip.hasLogProb ? max(78, min(95, Int(round(Float(78.0) + q * Float(17.0))))) : 90
                            emitAcceptedCard(label: .king, confidence: conf, distance: 0.06, sourceTag: "dualK:\(primaryWord)+\(rw)", session: session)
                            return
                        }
                    }
                }
            }
        }
        
        // C2b. Bộ xác thực trượt nguyên âm đôi /a->i/ đã train từ 26 mẫu "hai" thật (khử kép EQ mic + âm lượng, <0.1ms):
        //      Khóa siêu chặt 0.84 / 0.81 / 0.78 (0.85 trong 0.6s sau hội thoại) — KHÔNG chạy trên tạp âm nhỏ, im lặng "" hay câu >= 2 từ!
        if !isAmbientFaint && (haiBlurWords.contains(primaryWord) || primaryWord == "hai") {
            let needHaiSim = inChatterCooldown ? max(sens.haiGlideMinSim, Float(0.85)) : sens.haiGlideMinSim
            let haiSim = evaluateHaiGlideSimilarity(for: fullPiece)
            if haiSim >= needHaiSim {
                let ownerCheck = verifyOwnerVoiceIfLocked(candidateText: "hai")
                if !ownerCheck.allowed { return }
                recentOovChatterUntil = 0
                let conf = max(84, min(98, Int(round(haiSim * Float(100.0)))))
                emitAcceptedCard(
                    label: .two,
                    confidence: conf,
                    distance: max(Float(0.02), Float(1.0) - haiSim),
                    sourceTag: "hai2:\(primaryWord)",
                    session: session
                )
                return
            }
        }
        
        // C3. Biệt danh tự học từ mẫu train trên máy (vd đọc "ẩn" -> Zipformer nghe "à"):
        // Bắt buộc không trong cooldown hội thoại + không phải tạp âm nhỏ + khớp giọng chủ (nếu bật) + logProb >= -1.50 + d <= 0.18!
        if !inChatterCooldown && !isAmbientFaint && zipWords.count == 1 && builtInSingle == nil {
            let word = zipWords[0]
            templateLock.lock()
            let aliasMatch = learnedAliases[word]
            templateLock.unlock()
            if let aliasLabel = aliasMatch {
                let passAliasLP = (!zipRes.hasLogProb || zipRes.avgLogProb >= -1.50)
                let exactLabelDist = featV4.flatMap {
                    computePersonalV4Distance(
                        rawFeatures: $0.flatData,
                        frameWeights: $0.frameWeights,
                        frameCount: $0.frameCount,
                        forLabel: aliasLabel
                    )
                }
                if passAliasLP, let dLbl = exactLabelDist, dLbl <= 0.18 {
                    let ownerCheck = verifyOwnerVoiceIfLocked(candidateText: word)
                    if !ownerCheck.allowed { return }
                    let conf = max(85, min(98, Int(round((1.0 - dLbl / 0.30) * 100.0))))
                    emitAcceptedCard(label: aliasLabel, confidence: conf, distance: dLbl, sourceTag: "6000h+v4:\(word)", session: session)
                    return
                } else {
                    lowConfidenceReason = String(
                        format: "Chặn biệt danh ồn (\"%@\", lp=%.2f, d=%.2f)",
                        word,
                        zipRes.avgLogProb,
                        exactLabelDist ?? 1.0
                    )
                }
            }
        }
        
        // D. Dự phòng Personal AI v4:
        //    - Khi Zipformer 6000h đang hoạt động (`zipReady == true`): TẮT HOÀN TOÀN không đoán chữ từ DTW sau khi 6000h đã loại!
        //    - Chỉ bật khi máy thiếu file model Zipformer (`!zipReady`).
        if !zipReady, let v4 = v4Outcome, v4.accepted, let lbl = v4.label {
            emitAcceptedCard(label: lbl, confidence: v4.confidence, distance: v4.distance, sourceTag: "v4", session: session)
            return
        }
        
        // E. Loại bỏ sạch mọi tạp âm / từ ngoài lề / kết quả mơ hồ
        let reason: String
        if let lowConf = lowConfidenceReason {
            reason = lowConf
        } else if !zipText.isEmpty {
            reason = String(format: "Ngoài 14 lá (\"%@\", lp=%.2f)", zipText, zipRes.avgLogProb)
        } else if let v4 = v4Outcome {
            reason = v4.rejectReason
        } else {
            reason = "Không khớp 14 lá bài"
        }
        DispatchQueue.main.async {
            guard self.sessionID == session else { return }
            self.lastDistance = v4Outcome?.distance ?? 1.0
            self.onRejectedNoise?(v4Outcome?.distance ?? 1.0, peakRms, reason)
        }
    }
    
    private func emitAcceptedCard(
        label: PersonalVoiceCardLabel,
        confidence: Int,
        distance: Float,
        sourceTag: String,
        session: UUID,
        isInstant0s: Bool = false
    ) {
        // Cổng khử trùng lặp chính xác tới từng mẫu 16kHz khi AI 0s & AI 6000h chạy song song:
        // Nếu AI 0s đã nổ đúng lá này trong cùng khung âm thanh -> bỏ qua bản 6000h để tuyệt đối không nhảy đúp 2 lần!
        if !isInstant0s && currentTrainingLabel == nil && activeSegmentEndSample > 0 {
            let loBound = activeSegmentStartSample - 3200 // -200ms
            let hiBound = activeSegmentEndSample + 1600   // +100ms
            if let matchIdx = recentInstantEmissions.firstIndex(where: { $0.label == label && $0.samplePos >= loBound && $0.samplePos <= hiBound }) {
                recentInstantEmissions.remove(at: matchIdx)
                return
            }
            // Nếu 6000h đang chốt 1 từ đơn (< 550ms) mà AI 0s đã chốt 1 lá nằm gọn bên trong chính từ đơn đó -> không bắn thêm lá xung đột!
            let segLen = activeSegmentEndSample - activeSegmentStartSample
            if !activeSegmentIsBurst && segLen < 8800 {
                if recentInstantEmissions.contains(where: { $0.samplePos >= (activeSegmentStartSample + 400) && $0.samplePos <= activeSegmentEndSample }) {
                    return
                }
            }
        }
        DispatchQueue.main.async {
            guard self.sessionID == session else { return }
            self.lastPredictedLabel = label
            self.lastConfidence = confidence
            self.lastDistance = distance
            self.lastStatusMessage = "\(isInstant0s ? "⚡" : "🚀") Nhận: \(label.displaySymbol) (\(confidence)%, \(sourceTag))"
            self.onCardRecognized?(label, confidence, distance)
        }
    }
    
    // MARK: - Int16 PCM Codec (ARM64 Alignment-Safe)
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
        data.withUnsafeBytes { (rawBuf: UnsafeRawBufferPointer) in
            for i in 0..<count {
                let b0 = UInt16(rawBuf[i * 2])
                let b1 = UInt16(rawBuf[i * 2 + 1])
                let sample = Int16(bitPattern: b0 | (b1 << 8))
                out[i] = Float(sample) * inv
            }
        }
        return out
    }
    
    // MARK: - Personal AI v4 Feature Extraction (Area-Norm Mel 100–3800Hz + Global F0 + Energy/Onset Weights)
    private func computePercentileNoiseMelPowerV4(from noiseSamples: [Float]) -> [Float]? {
        guard noiseSamples.count >= frameSize, let setup = fftSetup else { return nil }
        var pre = [Float](repeating: 0, count: noiseSamples.count)
        pre[0] = noiseSamples[0]
        for i in 1..<noiseSamples.count {
            pre[i] = noiseSamples[i] - 0.90 * noiseSamples[i - 1]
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
        let medIdx = sampleCount / 2
        var outMel = [Float](repeating: 0, count: numMelBands)
        for m in 0..<numMelBands {
            var sorted = bandValues[m]
            sorted.sort()
            outMel[m] = sorted[medIdx]
        }
        return outMel
    }
    
    private func extractRawFeaturesV4(
        from rawSamples: [Float],
        noiseMel: [Float]?
    ) -> (flatData: [Float], frameWeights: [Float], frameCount: Int, voicedCoreFrames: Int, noiseFraction: Float)? {
        guard rawSamples.count >= frameSize, let setup = fftSetup else { return nil }
        
        // Pre-emphasis dịu 0.90 (không thổi phồng nhiễu >3.8kHz như 0.97)
        var pre = [Float](repeating: 0, count: rawSamples.count)
        pre[0] = rawSamples[0]
        for i in 1..<rawSamples.count {
            pre[i] = rawSamples[i] - 0.90 * rawSamples[i - 1]
        }
        
        let rawFrames = 1 + (rawSamples.count - frameSize) / hopSize
        guard rawFrames >= 5 else { return nil }
        
        var frameRms = [Float](repeating: 0, count: rawFrames)
        var maxFrameRms: Float = 0
        for f in 0..<rawFrames {
            let offset = f * hopSize
            var sq: Float = 0
            for i in 0..<frameSize {
                let s = rawSamples[offset + i]
                sq += s * s
            }
            let r = sqrt(sq / Float(frameSize))
            frameRms[f] = r
            if r > maxFrameRms { maxFrameRms = r }
        }
        let coreEnergyThresh = maxFrameRms * 0.18
        
        var melMatrix = Array(repeating: [Float](repeating: 0, count: numMelBands), count: rawFrames)
        var rawPitches = [Float](repeating: 0, count: rawFrames)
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
            
            let (pVal, isVoiced) = estimateYinPitchV4(rawSamples, offset: offset, length: frameSize)
            rawPitches[f] = pVal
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
            
            for m in 0..<numMelBands {
                var rawM: Float = 0
                for entry in melFilters[m] { rawM += powerSpec[entry.bin] * entry.weight }
                totalRawMelPower += rawM
                if let nm = noiseMel {
                    melMatrix[f][m] = max(rawM - 0.85 * nm[m], 0.08 * rawM)
                } else {
                    melMatrix[f][m] = rawM
                }
            }
        }
        
        let meanRawFramePower = totalRawMelPower / Float(max(1, rawFrames))
        let noiseFramePower: Float = noiseMel?.reduce(0, +) ?? 0
        let noiseFrac = min(Float(0.50), noiseFramePower / max(meanRawFramePower, 1e-9))
        
        var totalCleanPower: Float = 0
        for f in 0..<rawFrames {
            for m in 0..<numMelBands { totalCleanPower += melMatrix[f][m] }
        }
        let meanMelPower = max(totalCleanPower / Float(rawFrames * numMelBands), 1e-12)
        let invMeanMel = 1.0 / meanMelPower
        
        var mfccs = Array(repeating: [Float](repeating: 0, count: numMFCC), count: rawFrames)
        var highLowRatios = [Float](repeating: 0, count: rawFrames)
        var logMel = [Float](repeating: 0, count: numMelBands)
        
        for f in 0..<rawFrames {
            var lowSum: Float = 0
            var highSum: Float = 0
            for m in 0..<numMelBands {
                let normM = melMatrix[f][m] * invMeanMel
                logMel[m] = log(normM + 0.04)
                if m < 13 { lowSum += normM } else { highSum += normM }
            }
            highLowRatios[f] = log((highSum + 0.08) / (lowSum + 0.08))
            
            for k in 0..<numMFCC {
                var sum: Float = 0
                let row = dctMatrix[k]
                for m in 0..<numMelBands { sum += row[m] * logMel[m] }
                mfccs[f][k] = sum
            }
        }
        
        // 5-point Delta-MFCC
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
        
        // Lọc trung vị 3 khung cho Log-F0 (GIỮ NGUYÊN CAO ĐỘ TUYỆT ĐỐI để chuẩn hóa toàn cục theo người nói!)
        var smoothPitch = rawPitches
        if rawFrames >= 3 {
            for f in 1..<(rawFrames - 1) {
                let triple = [rawPitches[f - 1], rawPitches[f], rawPitches[f + 1]].filter { $0 > 0 }.sorted()
                if triple.count == 3 { smoothPitch[f] = triple[1] }
                else if triple.count == 2 { smoothPitch[f] = 0.5 * (triple[0] + triple[1]) }
                else { smoothPitch[f] = 0 }
            }
        }
        
        // Delta-F0 (bắt chính xác hướng lên của thanh sắc/hỏi vs hướng xuống của thanh huyền/nặng)
        var deltaPitch = [Float](repeating: 0, count: rawFrames)
        for f in 0..<rawFrames {
            let a = smoothPitch[max(0, f - 2)]
            let b = smoothPitch[min(rawFrames - 1, f + 2)]
            if a > 0 && b > 0 {
                deltaPitch[f] = min(2.5, max(-2.5, (b - a) * 6.0))
            }
        }
        
        // Trọng số năng lượng từng khung (0.15..1.0) -> khung đệm lặng KHÔNG bao giờ lấn át lõi âm tiết trong DTW!
        let invPk = 1.0 / max(maxFrameRms, 1e-6)
        let energyWeights = frameRms.map { min(Float(1.0), max(Float(0.15), pow($0 * invPk, 0.7))) }
        
        // Ghép 30 chiều và chuẩn hóa độ dài tối đa maxTemplateFrames
        let targetFrames = min(rawFrames, maxTemplateFrames)
        var flat = [Float](repeating: 0, count: targetFrames * featureDim)
        var outWeights = [Float](repeating: 1.0, count: targetFrames)
        let onsetFrames = max(3, Int(Float(targetFrames) * 0.30))
        
        for t in 0..<targetFrames {
            let srcF = (targetFrames == rawFrames) ? t : min(rawFrames - 1, Int(round(Float(t) * Float(rawFrames - 1) / Float(max(1, targetFrames - 1)))))
            let base = t * featureDim
            for k in 0..<numMFCC {
                flat[base + k] = mfccs[srcF][k]
                flat[base + numMFCC + k] = deltas[srcF][k]
            }
            flat[base + 26] = smoothPitch[srcF]
            flat[base + 27] = deltaPitch[srcF]
            flat[base + 28] = smoothPitch[srcF] > 0 ? 1.0 : 0.0
            flat[base + 29] = highLowRatios[srcF]
            // Nhấn mạnh 1.8x vùng phụ âm đầu & chuyển tiếp phụ âm-nguyên âm (30% đầu từ)
            outWeights[t] = energyWeights[srcF] * (t < onsetFrames ? Float(1.8) : Float(1.0))
        }
        
        return (flat, outWeights, targetFrames, voicedCoreCount, noiseFrac)
    }
    
    /// YIN CMNDF v4: dải 76Hz–421Hz bắt trọn giọng nam trầm miền Nam (90–120Hz)
    private func estimateYinPitchV4(_ samples: [Float], offset: Int, length: Int) -> (Float, Bool) {
        let minLag = 38   // ~421 Hz
        let maxLag = 210  // ~76 Hz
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
            if bestTau == 0 && v < 0.22 {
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
        
        if bestTau == 0 && minCmndf < 0.38 {
            bestTau = minTau
        }
        
        let isVoiced = (minCmndf < 0.50)
        let logPitch = bestTau > 0 ? log2(Float(targetSampleRate) / Float(bestTau)) : 0
        return (logPitch, isVoiced)
    }
    
    private func buildUnitCosineVectorsV4(
        _ raw: [Float],
        frameCount: Int,
        mean: [Float],
        std: [Float],
        pitchMedian: Float,
        pitchStd: Float
    ) -> [Float] {
        var out = [Float](repeating: 0, count: frameCount * featureDim)
        for f in 0..<frameCount {
            let base = f * featureDim
            var normSq: Float = 0
            for d in 0..<featureDim {
                let z: Float
                if d == 26 {
                    // Chuẩn hóa F0 toàn cục theo người nói (chỉ trên khung hữu thanh -> bảo toàn độ cao thanh điệu!)
                    let p = raw[base + 26]
                    z = (p > 0) ? min(3.0, max(-3.0, (p - pitchMedian) / max(0.06, pitchStd))) : 0.0
                } else {
                    z = min(3.5, max(-3.5, (raw[base + d] - mean[d]) / std[d]))
                }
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
    
    private func checkIntraLabelConsistencyV4(
        rawFeatures: [Float],
        frameWeights: [Float],
        frameCount: Int,
        for label: PersonalVoiceCardLabel
    ) -> Float? {
        templateLock.lock()
        let list = normTemplatesByLabel[label] ?? []
        let mean = speakerMean
        let std = speakerStd
        let pMed = speakerPitchMedian
        let pStd = speakerPitchStd
        templateLock.unlock()
        
        guard list.count >= 2 else { return nil }
        let queryUnit = buildUnitCosineVectorsV4(rawFeatures, frameCount: frameCount, mean: mean, std: std, pitchMedian: pMed, pitchStd: pStd)
        var best: Float = 2.0
        for tpl in list {
            let d = computeWeightedCosineDTW(
                a: queryUnit, weightsA: frameWeights, countA: frameCount,
                b: tpl.unitVectors, weightsB: tpl.frameWeights, countB: tpl.frameCount
            )
            if d < best { best = d }
        }
        return best
    }
    
    /// Tính khoảng cách Cosine DTW v4 trực tiếp tới 1 lá bài cụ thể (dùng để xác thực biệt danh tự học chống tạp âm!)
    private func computePersonalV4Distance(
        rawFeatures: [Float],
        frameWeights: [Float],
        frameCount: Int,
        forLabel label: PersonalVoiceCardLabel
    ) -> Float? {
        templateLock.lock()
        let list = normTemplatesByLabel[label] ?? []
        let mean = speakerMean
        let std = speakerStd
        let pMed = speakerPitchMedian
        let pStd = speakerPitchStd
        templateLock.unlock()
        
        guard !list.isEmpty else { return nil }
        let queryUnit = buildUnitCosineVectorsV4(rawFeatures, frameCount: frameCount, mean: mean, std: std, pitchMedian: pMed, pitchStd: pStd)
        var best: Float = 2.0
        for tpl in list {
            let ratio = Float(max(frameCount, tpl.frameCount)) / Float(max(1, min(frameCount, tpl.frameCount)))
            if ratio > 3.0 { continue }
            let d = computeWeightedCosineDTW(
                a: queryUnit, weightsA: frameWeights, countA: frameCount,
                b: tpl.unitVectors, weightsB: tpl.frameWeights, countB: tpl.frameCount
            )
            if d < best { best = d }
        }
        return best < 2.0 ? best : nil
    }
    
    private struct V4ClassifyOutcome {
        let accepted: Bool
        let label: PersonalVoiceCardLabel?
        let confidence: Int
        let distance: Float
        let margin: Float
        let trainedCardLabelCount: Int
        let rejectedByNegativeClass: Bool
        let rejectReason: String
    }
    
    private func classifyWithPersonalV4(
        rawFeatures: [Float],
        frameWeights: [Float],
        frameCount: Int,
        noiseFraction: Float
    ) -> V4ClassifyOutcome? {
        templateLock.lock()
        let snapshot = normTemplatesByLabel
        let mean = speakerMean
        let std = speakerStd
        let pMed = speakerPitchMedian
        let pStd = speakerPitchStd
        let intraP80 = calibratedIntraP80
        let sens = syncedSensitivity
        templateLock.unlock()
        
        let queryUnit = buildUnitCosineVectorsV4(rawFeatures, frameCount: frameCount, mean: mean, std: std, pitchMedian: pMed, pitchStd: pStd)
        var cardScores: [(label: PersonalVoiceCardLabel, score: Float)] = []
        
        for label in PersonalVoiceCardLabel.cardLabels {
            guard let list = snapshot[label], !list.isEmpty else { continue }
            var dists: [Float] = []
            dists.reserveCapacity(list.count)
            for tpl in list {
                let ratio = Float(max(frameCount, tpl.frameCount)) / Float(max(1, min(frameCount, tpl.frameCount)))
                if ratio > 3.0 { continue }
                let d = computeWeightedCosineDTW(
                    a: queryUnit, weightsA: frameWeights, countA: frameCount,
                    b: tpl.unitVectors, weightsB: tpl.frameWeights, countB: tpl.frameCount
                )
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
        
        let evaluatedCardCount = cardScores.count
        let best = cardScores[0]
        let secondScore: Float = evaluatedCardCount > 1 ? cardScores[1].score : (best.score + 0.25)
        let margin = secondScore - best.score
        let maxDist = effectiveThreshold(forNoiseFraction: noiseFraction)
        
        // Kiểm tra lớp thứ 15 `🛡️ Bỏ qua`
        if let rejectList = snapshot[.reject], !rejectList.isEmpty {
            var bestReject: Float = 2.0
            for tpl in rejectList {
                let ratio = Float(max(frameCount, tpl.frameCount)) / Float(max(1, min(frameCount, tpl.frameCount)))
                if ratio > 3.0 { continue }
                let d = computeWeightedCosineDTW(
                    a: queryUnit, weightsA: frameWeights, countA: frameCount,
                    b: tpl.unitVectors, weightsB: tpl.frameWeights, countB: tpl.frameCount
                )
                if d < bestReject { bestReject = d }
            }
            if bestReject <= best.score + 0.04 {
                return V4ClassifyOutcome(
                    accepted: false, label: nil, confidence: 0, distance: best.score, margin: margin,
                    trainedCardLabelCount: evaluatedCardCount,
                    rejectedByNegativeClass: true,
                    rejectReason: String(format: "Giống mẫu Bỏ qua (rej=%.2f vs %.2f)", bestReject, best.score)
                )
            }
        }
        
        let clearWinnerBonus: Float = (evaluatedCardCount >= 2 && margin >= 0.09) ? 0.04 : 0.0
        let finalMaxDist = min(0.64, maxDist + clearWinnerBonus)
        if best.score > finalMaxDist {
            return V4ClassifyOutcome(
                accepted: false, label: best.label, confidence: 0, distance: best.score, margin: margin,
                trainedCardLabelCount: evaluatedCardCount,
                rejectedByNegativeClass: false,
                rejectReason: String(format: "Ngoài bộ train (d=%.2f > %.2f)", best.score, finalMaxDist)
            )
        }
        
        let exactMatchFloor: Float = (intraP80 ?? 0.20) * 1.15
        let minMargin = sens.minTopMargin
        if evaluatedCardCount >= 2 && best.score > exactMatchFloor && margin < minMargin {
            return V4ClassifyOutcome(
                accepted: false, label: best.label, confidence: 0, distance: best.score, margin: margin,
                trainedCardLabelCount: evaluatedCardCount,
                rejectedByNegativeClass: false,
                rejectReason: String(format: "Lời nói ngoài mơ hồ (biên %.2f < %.2f)", margin, minMargin)
            )
        }
        
        let distQuality = max(0.0, min(1.0, (maxDist * 1.15 - best.score) / max(0.18, maxDist)))
        let marginQuality = max(0.0, min(1.0, margin / 0.18))
        let conf = Int(round((0.60 * distQuality + 0.40 * marginQuality) * 100.0))
        return V4ClassifyOutcome(
            accepted: true, label: best.label, confidence: max(1, min(99, conf)),
            distance: best.score, margin: margin, trainedCardLabelCount: evaluatedCardCount,
            rejectedByNegativeClass: false, rejectReason: ""
        )
    }
    
    /// Energy-Weighted & Onset-Boosted Cosine Symmetric Sakoe-Chiba DTW
    private func computeWeightedCosineDTW(
        a: [Float],
        weightsA: [Float],
        countA: Int,
        b: [Float],
        weightsB: [Float],
        countB: Int
    ) -> Float {
        let band = max(6, Int(ceil(Float(max(countA, countB)) * 0.30)))
        let inf = Float.greatestFiniteMagnitude
        var prevRow = [Float](repeating: inf, count: countB + 1)
        var currRow = [Float](repeating: inf, count: countB + 1)
        var prevW = [Float](repeating: 1.0, count: countB + 1)
        var currW = [Float](repeating: 1.0, count: countB + 1)
        prevRow[0] = 0
        prevW[0] = 0
        
        let dim = featureDim
        for i in 1...countA {
            for j in 0...countB { currRow[j] = inf }
            let center = Int(round(Float(i) * Float(countB) / Float(countA)))
            let jStart = max(1, center - band)
            let jEnd = min(countB, center + band)
            let baseA = (i - 1) * dim
            let wa = weightsA[i - 1]
            
            for j in jStart...jEnd {
                let baseB = (j - 1) * dim
                var dot: Float = 0
                for d in 0..<dim {
                    dot += a[baseA + d] * b[baseB + d]
                }
                let w = 0.5 * (wa + weightsB[j - 1])
                let cost = max(Float(0.0), 1.0 - dot) * w
                let fromDiag = prevRow[j - 1] < inf ? (prevRow[j - 1] + 2.0 * cost) : inf
                let fromUp = prevRow[j] < inf ? (prevRow[j] + cost) : inf
                let fromLeft = currRow[j - 1] < inf ? (currRow[j - 1] + cost) : inf
                
                if fromDiag <= fromUp && fromDiag <= fromLeft {
                    currRow[j] = fromDiag
                    currW[j] = prevW[j - 1] + 2.0 * w
                } else if fromUp <= fromLeft {
                    currRow[j] = fromUp
                    currW[j] = prevW[j] + w
                } else {
                    currRow[j] = fromLeft
                    currW[j] = currW[j - 1] + w
                }
            }
            swap(&prevRow, &currRow)
            swap(&prevW, &currW)
        }
        
        let total = prevRow[countB]
        let totalW = prevW[countB]
        guard total < inf && totalW > 1e-6 else { return 2.0 }
        return total / totalW
    }
    
    // MARK: - Trained Double-Centered 'hai' Glide Verifier (16x24 = 384 Floats, EQ-Invariant & Loudness-Invariant, <0.1ms)
    /// Tâm quỹ đạo trượt nguyên âm đôi /h -> a -> i/ train từ 26 lượt đọc "hai" thật (2 phòng/EQ khác nhau).
    /// Khử trung bình 2 chiều (per-frame & per-band CMS) xóa sạch 100% đặc tính EQ mic/phòng -> không bao giờ học vẹt mic hay nhảy giả trên im lặng/OOV!
    private static let haiGlideCentroid: [Float] = [
        -0.00019, 0.00044, 0.01767, -0.07454, -0.08450, -0.10093, -0.09735, -0.11555, -0.12193, -0.07513, -0.05006, -0.02759,
        -0.02908, 0.00854, 0.04757, 0.05281, 0.06603, 0.08305, 0.08657, 0.08117, 0.06996, 0.08840, 0.09026, 0.08440,
        -0.00546, 0.02892, 0.03076, 0.00068, -0.01539, -0.03160, -0.02045, -0.01889, -0.03910, -0.03250, -0.00956, -0.00791,
        -0.00015, 0.00797, 0.01360, -0.01104, -0.00417, 0.01258, 0.02335, 0.01411, 0.00736, 0.02108, 0.01840, 0.01744,
        -0.02141, 0.01298, 0.00480, 0.01502, -0.00571, -0.01230, 0.03235, 0.04010, 0.00619, 0.02195, 0.03531, 0.02781,
        0.03480, 0.01394, -0.00707, -0.03805, -0.03878, -0.02503, -0.01238, -0.02283, -0.02084, -0.00986, -0.01621, -0.01479,
        -0.03322, -0.00578, -0.01194, 0.00879, -0.00996, -0.00659, 0.05194, 0.05098, 0.02402, 0.05409, 0.07145, 0.06918,
        0.08266, 0.05771, -0.00853, -0.04895, -0.05671, -0.04601, -0.03803, -0.04791, -0.04316, -0.03669, -0.04003, -0.03732,
        -0.03568, -0.01571, -0.02081, 0.00018, -0.01043, -0.00518, 0.05554, 0.05802, 0.04675, 0.06245, 0.08580, 0.08106,
        0.10136, 0.07395, 0.00032, -0.04907, -0.06297, -0.05422, -0.05111, -0.05936, -0.05149, -0.05086, -0.05167, -0.04686,
        -0.03575, -0.01647, -0.02254, -0.00959, -0.01064, -0.00398, 0.05048, 0.06067, 0.04846, 0.06664, 0.08822, 0.08295,
        0.09878, 0.08580, 0.01593, -0.04049, -0.06355, -0.05904, -0.05853, -0.06314, -0.04590, -0.05756, -0.05826, -0.05248,
        -0.03727, -0.01895, -0.02680, -0.00766, -0.01426, -0.00584, 0.04752, 0.06345, 0.05978, 0.07794, 0.08168, 0.07009,
        0.09483, 0.08883, 0.03285, -0.03238, -0.06313, -0.05778, -0.05270, -0.06148, -0.05617, -0.06399, -0.06073, -0.05783,
        -0.04040, -0.01997, -0.02318, -0.00552, -0.01205, -0.00158, 0.04449, 0.06291, 0.06712, 0.06056, 0.06549, 0.04835,
        0.07557, 0.09074, 0.05479, -0.01610, -0.06243, -0.05586, -0.04241, -0.05412, -0.05721, -0.06334, -0.05940, -0.05645,
        -0.03208, -0.01563, -0.01741, 0.00305, -0.00288, 0.00987, 0.03556, 0.06313, 0.06255, 0.02727, 0.02964, 0.02438,
        0.03534, 0.04272, 0.05583, 0.01760, -0.04323, -0.05101, -0.03422, -0.03347, -0.03376, -0.04986, -0.04831, -0.04509,
        -0.01787, -0.01243, -0.01259, 0.01552, 0.00575, 0.01549, 0.02657, 0.05991, 0.05343, 0.00985, -0.00264, 0.00055,
        -0.02191, -0.02137, 0.02780, 0.05521, -0.01503, -0.03859, -0.02769, -0.01634, -0.00510, -0.02280, -0.02771, -0.02800,
        0.00245, -0.00816, -0.00183, 0.02347, 0.02387, 0.02460, -0.00206, 0.02928, 0.02818, -0.01357, -0.03608, -0.04049,
        -0.06825, -0.05268, -0.00651, 0.04566, 0.03876, -0.00093, -0.00455, 0.01040, 0.02069, 0.00099, -0.00524, -0.00801,
        0.02827, 0.00578, 0.01150, 0.03238, 0.03324, 0.03008, -0.02114, -0.03133, 0.00024, -0.02944, -0.06057, -0.05921,
        -0.07303, -0.07283, -0.02962, 0.01813, 0.05512, 0.03612, 0.01481, 0.02409, 0.02574, 0.02915, 0.01661, 0.01590,
        0.05239, 0.01629, 0.01970, 0.03232, 0.03997, 0.04404, -0.02567, -0.06157, -0.02310, -0.04826, -0.07700, -0.07487,
        -0.09296, -0.09154, -0.05524, 0.00702, 0.05839, 0.05239, 0.03129, 0.04156, 0.03957, 0.03948, 0.03948, 0.03633,
        0.06605, 0.01599, 0.01694, 0.00912, 0.03527, 0.03786, -0.05258, -0.08563, -0.06041, -0.05782, -0.08056, -0.07870,
        -0.09852, -0.09385, -0.05234, 0.01425, 0.06556, 0.06586, 0.04712, 0.05726, 0.05422, 0.05382, 0.06263, 0.05846,
        0.06791, 0.01859, 0.02017, -0.02643, 0.01674, 0.00088, -0.08211, -0.11040, -0.09480, -0.07383, -0.08678, -0.07019,
        -0.08842, -0.08019, -0.04409, 0.02193, 0.07403, 0.08432, 0.07192, 0.08077, 0.06021, 0.07297, 0.08572, 0.08109,
        0.04811, 0.01762, 0.01763, -0.04533, -0.02387, -0.03865, -0.09626, -0.12407, -0.11731, -0.08873, -0.07870, -0.05809,
        -0.07817, -0.06429, -0.03651, 0.02585, 0.08482, 0.10088, 0.09155, 0.09545, 0.07339, 0.09074, 0.10454, 0.09941
    ]
    
    /// Tính độ tương đồng Cosine (khớp 1:1 với Python `extract_dc_swift_exact`) giữa đoạn tiếng và quỹ đạo chuẩn "hai"
    private func evaluateHaiGlideSimilarity(for samples: [Float]) -> Float {
        guard melFilters.count == numMelBands, let setup = fftSetup else { return 0 }
        let nf = samples.count / hopSize
        guard nf >= 5 else { return 0 }
        
        var frms = [Float](repeating: 0, count: nf)
        var pk: Float = 0
        for f in 0..<nf {
            let st = f * hopSize
            var sq: Float = 0
            for i in st..<(st + hopSize) {
                let s = samples[i]
                sq += s * s
            }
            let r = sqrtf(sq / Float(hopSize))
            frms[f] = r
            if r > pk { pk = r }
        }
        guard pk > 0.0006 else { return 0 }
        
        let th = max(pk * Float(0.18), Float(0.0006))
        var f0: Int? = nil
        var f1: Int? = nil
        for f in 0..<nf {
            if frms[f] >= th {
                if f0 == nil { f0 = f }
                f1 = f
            }
        }
        guard let first = f0, let last = f1 else { return 0 }
        let coreFrames = last - first + 1
        // Chặn xung quá ngắn (<100ms) hoặc âm kéo dài bất thường (>650ms)
        guard coreFrames >= 10 && coreFrames <= 65 else { return 0 }
        
        let s0 = max(0, (first - 2) * hopSize)
        let s1 = min(samples.count, (last + 3) * hopSize)
        let xLen = s1 - s0
        guard xLen >= frameSize else { return 0 }
        
        var pre = [Float](repeating: 0, count: xLen)
        pre[0] = samples[s0]
        for i in 1..<xLen {
            pre[i] = samples[s0 + i] - Float(0.95) * samples[s0 + i - 1]
        }
        let nfr = 1 + (xLen - frameSize) / hopSize
        guard nfr >= 4 else { return 0 }
        
        let halfFFT = fftSize / 2
        var realBuf = [Float](repeating: 0, count: halfFFT)
        var imagBuf = [Float](repeating: 0, count: halfFFT)
        var powerSpec = [Float](repeating: 0, count: halfFFT)
        var windowed = [Float](repeating: 0, count: fftSize)
        var mel = [Float](repeating: 0, count: nfr * numMelBands)
        var sumMel: Float = 0
        
        for f in 0..<nfr {
            let off = f * hopSize
            for i in 0..<frameSize { windowed[i] = pre[off + i] * hammingWindow[i] }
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
            let base = f * numMelBands
            for b in 0..<numMelBands {
                var s: Float = 0
                for entry in melFilters[b] {
                    s += powerSpec[entry.bin] * entry.weight
                }
                mel[base + b] = s
                sumMel += s
            }
        }
        
        let meanM = max(sumMel / Float(nfr * numMelBands), Float(1e-12))
        let invMeanM = Float(1.0) / meanM
        var dc = [Float](repeating: 0, count: nfr * numMelBands)
        for i in 0..<dc.count {
            dc[i] = logf(mel[i] * invMeanM + Float(0.03))
        }
        // Khử trung bình theo từng khung (xóa đường bao âm lượng E(t))
        let invBands = Float(1.0) / Float(numMelBands)
        for f in 0..<nfr {
            let base = f * numMelBands
            var fSum: Float = 0
            for b in 0..<numMelBands { fSum += dc[base + b] }
            let fMean = fSum * invBands
            for b in 0..<numMelBands { dc[base + b] -= fMean }
        }
        // Khử trung bình theo từng dải tần (CMS: xóa 100% đặc tính EQ mic/phòng H(f)!)
        let invFrames = Float(1.0) / Float(nfr)
        for b in 0..<numMelBands {
            var bSum: Float = 0
            for f in 0..<nfr { bSum += dc[f * numMelBands + b] }
            let bMean = bSum * invFrames
            for f in 0..<nfr { dc[f * numMelBands + b] -= bMean }
        }
        
        // Nội suy tuyến tính về đúng 16 khung x 24 băng = 384 chiều
        let tSteps = 16
        let vecLen = tSteps * numMelBands
        guard Self.haiGlideCentroid.count == vecLen else { return 0 }
        var vec = [Float](repeating: 0, count: vecLen)
        let scaleT = Float(nfr - 1) / Float(tSteps - 1)
        for t in 0..<tSteps {
            let pos = Float(t) * scaleT
            let i0 = min(nfr - 1, max(0, Int(floorf(pos))))
            let i1 = min(nfr - 1, i0 + 1)
            let frac = pos - Float(i0)
            let w0 = Float(1.0) - frac
            let dstBase = t * numMelBands
            let src0 = i0 * numMelBands
            let src1 = i1 * numMelBands
            for b in 0..<numMelBands {
                vec[dstBase + b] = dc[src0 + b] * w0 + dc[src1 + b] * frac
            }
        }
        
        var normSq: Float = 0
        vDSP_svesq(vec, 1, &normSq, vDSP_Length(vecLen))
        let norm = sqrtf(normSq)
        guard norm > Float(1e-6) else { return 0 }
        
        var dot: Float = 0
        vDSP_dotpr(vec, 1, Self.haiGlideCentroid, 1, &dot, vDSP_Length(vecLen))
        return dot / norm
    }
}
