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
    
    /// Ngưỡng khoảng cách Symmetric DTW dự phòng khi chưa đủ mẫu để tự hiệu chỉnh theo giọng người dùng
    public var maxAcceptedDistance: Float {
        switch self {
        case .strict: return 0.84
        case .balanced: return 0.98
        case .sensitive: return 1.14
        }
    }
}

/// Một mẫu giọng nói v2: lưu đặc trưng 29 chiều thô (rawData) + bản PCM 16kHz Int16 nén gọn (~8KB/mẫu)
/// để các bản nâng cấp tương lai tự tính lại đặc trưng mà KHÔNG cần người dùng phải thu âm lại!
private struct VoiceFeatureTemplateV2: Codable {
    let id: String
    let label: PersonalVoiceCardLabel
    let frameCount: Int
    let featureDim: Int
    let rawData: [Float] // phẳng hóa: frameCount * 29 (chưa Global Speaker Norm)
    let pcm16Data: Data? // âm thanh 16kHz Int16 đã cắt gọn biên để tái trích xuất vĩnh viễn
    let createdAt: TimeInterval
}

private struct PersonalVoiceTemplateStoreV2: Codable {
    let version: Int
    let templates: [VoiceFeatureTemplateV2]
}

private struct NormalizedTemplate {
    let id: String
    let label: PersonalVoiceCardLabel
    let frameCount: Int
    let data: [Float] // đã chuẩn hóa Global Speaker Z-Score
}

/// Engine AI Tự Train Giọng Nói Cá Nhân v2 (100% thuần Swift + Apple Accelerate vDSP):
/// - VAD tinh chỉnh riêng theo mức âm thực tế iPhone `.voiceChat` (bắt trọn giọng nhẹ 0.007+ & từ ngắn 50ms, không để giọng nhẹ kéo nền ồn lên).
/// - Chuẩn hóa RMS từng âm tiết về 0.10 trước khi trích MFCC -> đọc nhỏ và đọc to cho ra đặc trưng đồng nhất 100%.
/// - 29 đặc trưng chuyên tiếng Việt: 13 Static MFCC + 13 5-point Δ-MFCC + YIN Pitch F0 lọc trung vị 3 khung (chống nhảy quãng tám) + Log-Energy + Zero-Crossing Rate (ZCR).
/// - Global Speaker Normalization trên toàn bộ 14 lá + Leave-One-Out Auto-Calibration tự đặt ngưỡng DTW theo chính giọng & micro của máy + Top-3 voting.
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
    @Published public var calibrationSummary: String = "Chưa hiệu chỉnh (cần thu mẫu)"
    @Published public var sensitivity: PersonalAISensitivity {
        didSet {
            UserDefaults.standard.set(sensitivity.rawValue, forKey: "personal_voice_ai_sensitivity")
            refreshCalibrationSummary()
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
    private let featureDim: Int = 29       // 13 MFCC + 13 5pt-Delta + 1 YIN Pitch + 1 Energy + 1 ZCR
    private let maxTemplateFrames: Int = 44
    
    private var fftSetup: FFTSetup?
    private var hammingWindow: [Float] = []
    private var melFilters: [[(bin: Int, weight: Float)]] = []
    private var dctMatrix: [[Float]] = []
    private var featureWeights: [Float] = []
    private var totalFeatureWeight: Float = 1.0
    
    // Templates lưu trong RAM (bảo vệ bằng templateLock) & file JSON v2 trong Documents
    private let templateLock = NSLock()
    private var rawTemplatesByLabel: [PersonalVoiceCardLabel: [VoiceFeatureTemplateV2]] = [:]
    private var normTemplatesByLabel: [PersonalVoiceCardLabel: [NormalizedTemplate]] = [:]
    private var speakerMean: [Float] = []
    private var speakerStd: [Float] = []
    private var hasGlobalSpeakerNorm: Bool = false
    private var calibratedIntraP80: Float? = nil
    private let storageFileNameV2 = "personal_voice_ai_templates_v2.json"
    private let legacyStorageFileNameV1 = "personal_voice_ai_templates_v1.json"
    
    // Hardware Audio Engine & Endpoint State
    private var audioEngine: AVAudioEngine?
    private var isTapInstalled: Bool = false
    private let audioLock = NSLock()
    private var isAcceptingAudio: Bool = false
    private var sessionID: UUID = UUID()
    private var lastRmsUpdateTime: CFTimeInterval = 0
    
    // Bộ cắt âm tiết (Endpoint Detector) tinh chỉnh theo mức âm thật iPhone .voiceChat
    private var resampleRemainder48k: [Float] = []
    private var pendingResampled16k: [Float] = []
    private var preRollSamples: [Float] = []
    private let preRollLimit: Int = 1120   // 70ms @ 16kHz giữ trọn phụ âm bật/xát đầu từ (s-, x-, ch-, t-, b-)
    private var noiseFloorRms: Float = 0.0018
    private var inSpeech: Bool = false
    private var consecutiveSpeechFrames: Int = 0
    private var quietFramesInSpeech: Int = 0
    private var utteranceSamples: [Float] = []
    private var utterancePeakRms: Float = 0.0
    private var activeSilenceFramesToEnd: Int = 8 // 80ms cho live, 130ms cho train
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
        
        // 4. Trọng số 29 đặc trưng sau Global Speaker Normalization (unit variance):
        //    - c1..c6 (1.25): nguyên âm & formant F1/F2
        //    - c7..c13 (0.90): phụ âm & sắc thái âm thanh
        //    - Δc1..Δc13 (0.75): chuyển tiếp âm vị (5-point delta mượt)
        //    - YIN Pitch (1.20): thanh điệu tiếng Việt (an toàn, không áp đảo MFCC)
        //    - Log-Energy (0.65): nhịp đóng/mở âm tiết
        //    - ZCR (1.40): phân biệt sắc nét phụ âm xát/bật ("Sáu", "Xì", "Chín", "Tư", "Tám") vs âm vang ("Năm", "Ba", "Bồi")
        var w = [Float](repeating: 0.90, count: featureDim)
        for i in 0..<6 { w[i] = 1.25 }
        for i in 6..<numMFCC { w[i] = 0.90 }
        for i in numMFCC..<(numMFCC * 2) { w[i] = 0.75 }
        w[26] = 1.20
        w[27] = 0.65
        w[28] = 1.40
        featureWeights = w
        totalFeatureWeight = w.reduce(0, +)
        
        // Giá trị chuẩn hóa mặc định khi chưa có đủ mẫu cho Global Speaker Norm
        speakerMean = [Float](repeating: 0, count: featureDim)
        var defStd = [Float](repeating: 1.0, count: featureDim)
        for i in 0..<numMFCC { defStd[i] = 4.0 }
        for i in numMFCC..<(numMFCC * 2) { defStd[i] = 1.6 }
        defStd[26] = 1.0
        defStd[27] = 1.0
        defStd[28] = 0.12
        speakerStd = defStd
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
    
    // MARK: - Template Storage, Speaker Normalization & Auto-Calibration
    private func storageURL() -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent(storageFileNameV2)
    }
    
    private func legacyV1URL() -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent(legacyStorageFileNameV1)
    }
    
    private func loadTemplatesFromDisk() {
        guard let url = storageURL(), let data = try? Data(contentsOf: url) else {
            // Nếu có dữ liệu v1 cũ, nhắc người dùng thu lại 1 lần duy nhất cho v2 (v2 lưu kèm PCM để mãi sau không phải thu lại)
            if let oldUrl = legacyV1URL(), FileManager.default.fileExists(atPath: oldUrl.path) {
                DispatchQueue.main.async {
                    self.lastStatusMessage = "✨ Đã nâng cấp AI v2 (nhạy & chính xác hơn) — vui lòng thu lại 4–5 mẫu/lá một lần duy nhất!"
                }
            }
            rebuildSpeakerCalibration()
            refreshPublishedCounts()
            return
        }
        if let store = try? JSONDecoder().decode(PersonalVoiceTemplateStoreV2.self, from: data) {
            templateLock.lock()
            rawTemplatesByLabel.removeAll()
            for t in store.templates where t.featureDim == featureDim && t.rawData.count == t.frameCount * t.featureDim {
                rawTemplatesByLabel[t.label, default: []].append(t)
            }
            templateLock.unlock()
        }
        rebuildSpeakerCalibration()
        refreshPublishedCounts()
    }
    
    private func saveTemplatesToDisk() {
        templateLock.lock()
        let allTemplates = rawTemplatesByLabel.values.flatMap { $0 }
        templateLock.unlock()
        
        guard let url = storageURL() else { return }
        let store = PersonalVoiceTemplateStoreV2(version: 2, templates: allTemplates)
        if let encoded = try? JSONEncoder().encode(store) {
            try? encoded.write(to: url, options: .atomic)
        }
    }
    
    /// Tính Global Speaker Mean/Std trên toàn bộ mẫu đã train + tự hiệu chỉnh ngưỡng DTW Leave-One-Out theo chính giọng người dùng
    private func rebuildSpeakerCalibration() {
        templateLock.lock()
        let snapshot = rawTemplatesByLabel
        templateLock.unlock()
        
        let allTemplates = snapshot.values.flatMap { $0 }
        let nonEmptyLabels = snapshot.values.filter { !$0.isEmpty }.count
        
        var mean = [Float](repeating: 0, count: featureDim)
        var std = [Float](repeating: 1, count: featureDim)
        var useGlobal = false
        
        if allTemplates.count >= 4 && nonEmptyLabels >= 2 {
            var totalFrames = 0
            for tpl in allTemplates {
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
                for tpl in allTemplates {
                    for f in 0..<tpl.frameCount {
                        let base = f * featureDim
                        for d in 0..<featureDim {
                            let diff = tpl.rawData[base + d] - mean[d]
                            variance[d] += diff * diff
                        }
                    }
                }
                for d in 0..<featureDim {
                    let minFloor: Float = (d == 28) ? 0.04 : 0.12
                    std[d] = max(sqrt(variance[d] * invN), minFloor)
                }
                useGlobal = true
            }
        }
        
        if !useGlobal {
            for d in 0..<featureDim { mean[d] = 0 }
            for i in 0..<numMFCC { std[i] = 4.0 }
            for i in numMFCC..<(numMFCC * 2) { std[i] = 1.6 }
            std[26] = 1.0
            std[27] = 1.0
            std[28] = 0.12
        }
        
        func normalizeFlat(_ raw: [Float], frameCount: Int) -> [Float] {
            var out = [Float](repeating: 0, count: raw.count)
            for f in 0..<frameCount {
                let base = f * featureDim
                for d in 0..<featureDim {
                    let v = (raw[base + d] - mean[d]) / std[d]
                    out[base + d] = min(3.5, max(-3.5, v))
                }
            }
            return out
        }
        
        var normMap: [PersonalVoiceCardLabel: [NormalizedTemplate]] = [:]
        for (label, list) in snapshot where !list.isEmpty {
            normMap[label] = list.map {
                NormalizedTemplate(
                    id: $0.id,
                    label: label,
                    frameCount: $0.frameCount,
                    data: normalizeFlat($0.rawData, frameCount: $0.frameCount)
                )
            }
        }
        
        // Leave-One-Out Auto-Calibration: đo khoảng cách tự nhiên giữa các mẫu CÙNG LÁ của chính người dùng
        var intraScores: [Float] = []
        for (_, list) in normMap where list.count >= 2 {
            for i in 0..<list.count {
                var ds: [Float] = []
                for j in 0..<list.count where j != i {
                    let d = computeDTWDistance(a: list[i].data, countA: list[i].frameCount, b: list[j].data, countB: list[j].frameCount)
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
    
    private func effectiveMaxAcceptedDistance() -> Float {
        templateLock.lock()
        let p80 = calibratedIntraP80
        templateLock.unlock()
        
        guard let intra = p80 else {
            return sensitivity.maxAcceptedDistance
        }
        switch sensitivity {
        case .strict:
            return min(1.04, max(0.76, intra * 1.35))
        case .balanced:
            return min(1.22, max(0.92, intra * 1.62))
        case .sensitive:
            return min(1.38, max(1.06, intra * 1.88))
        }
    }
    
    private func refreshCalibrationSummary() {
        templateLock.lock()
        let p80 = calibratedIntraP80
        let globalOn = hasGlobalSpeakerNorm
        templateLock.unlock()
        
        let thresh = effectiveMaxAcceptedDistance()
        let text: String
        if let intra = p80 {
            text = String(format: "🎯 Đã hiệu chỉnh theo giọng bạn (ngưỡng %.2f • độ lệch nội bộ %.2f)", thresh, intra)
        } else if globalOn {
            text = String(format: "🎯 Đang chuẩn hóa giọng (ngưỡng %.2f • nên thu ≥3 mẫu/lá)", thresh)
        } else {
            text = "Chưa đủ mẫu hiệu chỉnh (nên thu 4–5 mẫu/lá)"
        }
        
        let apply = { self.calibrationSummary = text }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }
    
    private func refreshPublishedCounts() {
        templateLock.lock()
        var counts: [PersonalVoiceCardLabel: Int] = [:]
        var total = 0
        var trainedLabels = 0
        for label in PersonalVoiceCardLabel.allCases {
            let c = rawTemplatesByLabel[label]?.count ?? 0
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
            self.lastStatusMessage = "🎙️ Hãy đọc tự nhiên \"\(label.displaySymbol)\" (nên thu 4–5 lần với tốc độ thật khi chơi)..."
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
            let msg = "Chưa có mẫu giọng AI Tự Train v2. Hãy vào Cài đặt → Train AI Giọng Nói để thu 4–5 mẫu/lá trước."
            onError?(msg)
            return
        }
        self.currentTrainingLabel = nil
        self.onTrainingSampleCaptured = nil
        self.onCardRecognized = onCardRecognized
        self.onRejectedNoise = onRejectedNoise
        self.onExternalStatusSync = onStatusChange
        self.onErrorCallback = onError
        self.activeSilenceFramesToEnd = 8 // 80ms im lặng -> phản hồi nhanh mà không cắt ngang phụ âm đóng
        DispatchQueue.main.async {
            self.isTrainingMode = false
            self.lastStatusMessage = "🧠 AI Tự Train v2 đang nghe..."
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
            noiseFloorRms = 0.0018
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
    
    // MARK: - Real-Time Tap Resampling & Sensitive Adaptive Syllable Endpointing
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
            if currentRms > 0.025 {
                status = "🟢 Nghe rất rõ ▂▃▅"
                color = "green"
            } else if currentRms > 0.007 {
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
        
        // Resample liền mạch về 16kHz mono (48kHz giữ remainder 0..2 mẫu để không bị đứt pha)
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
        
        // Xử lý từng lát 10ms (160 mẫu @ 16kHz) với ngưỡng nhạy đúng chuẩn giọng thật .voiceChat (0.0079–0.0150)
        while pendingResampled16k.count >= hopSize {
            let slice = Array(pendingResampled16k.prefix(hopSize))
            pendingResampled16k.removeFirst(hopSize)
            
            var sq: Float = 0
            for s in slice { sq += s * s }
            let rms = sqrt(sq / Float(hopSize))
            
            let startThresh = max(Float(0.0045), noiseFloorRms * 2.4)
            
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
                    // CHỈ cập nhật nền ồn trên khung thật sự yên (< 0.0055) để giọng đọc nhẹ KHÔNG kéo nền ồn lên!
                    if rms < max(Float(0.0055), noiseFloorRms * 1.6) {
                        noiseFloorRms = min(0.015, max(0.0004, noiseFloorRms * 0.96 + rms * 0.04))
                    }
                }
            } else {
                utteranceSamples.append(contentsOf: slice)
                if rms > utterancePeakRms {
                    utterancePeakRms = rms
                }
                
                let endThresh = max(noiseFloorRms * 1.7, min(utterancePeakRms * 0.12, Float(0.0055)))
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
                    
                    // Ngưỡng đỉnh giọng thực tế >= 0.0065 (bắt trọn giọng nhẹ 0.0079 của iPhone .voiceChat!)
                    let minStrongPeak = max(Float(0.0065), floor * 2.8)
                    if captured.count >= Int(targetSampleRate * 0.09) && peak >= minStrongPeak {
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
    
    // MARK: - Utterance Trimming, 29-Dim Feature Extraction, Training & DTW Classification
    private func processCompletedUtterance(_ rawSamples: [Float], peakRms: Float, noiseFloor: Float, session: UUID) {
        guard let trimmed = trimSilence(rawSamples, peakRms: peakRms, noiseFloor: noiseFloor) else {
            if currentTrainingLabel != nil {
                DispatchQueue.main.async {
                    self.onTrainingSampleCaptured?(false, "Âm quá ngắn hoặc quá nhỏ — hãy đọc rõ hơn một chút.")
                }
            }
            return
        }
        
        guard let features = extractRawFeatures(from: trimmed) else {
            if currentTrainingLabel != nil {
                DispatchQueue.main.async {
                    self.onTrainingSampleCaptured?(false, "Không đủ khung âm thanh — hãy đọc rõ âm tiết hơn.")
                }
            }
            return
        }
        
        // Nhánh 1: Đang ở chế độ Train mẫu
        if let label = currentTrainingLabel {
            // Kiểm tra chất lượng mẫu so với các mẫu cũ cùng lá (nếu đã có >= 2 mẫu) để cảnh báo sớm nếu thu dính tạp âm
            var outlierWarning = ""
            if let existingDist = checkIntraLabelConsistency(rawFeatures: features.flatData, frameCount: features.frameCount, for: label),
               existingDist > 1.25 {
                outlierWarning = " (⚠️ hơi lệch mẫu trước — nếu vừa có tạp âm hãy bấm Hoàn tác)"
            }
            
            let pcmData = encodeInt16PCM(trimmed)
            let template = VoiceFeatureTemplateV2(
                id: UUID().uuidString,
                label: label,
                frameCount: features.frameCount,
                featureDim: featureDim,
                rawData: features.flatData,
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
            
            let msg = "✅ Đã lưu mẫu #\(newCount) cho lá \(label.displaySymbol) (\(features.frameCount * 10)ms)\(outlierWarning)"
            DispatchQueue.main.async {
                guard self.sessionID == session else { return }
                self.lastStatusMessage = msg
                self.onTrainingSampleCaptured?(true, msg)
            }
            return
        }
        
        // Nhánh 2: Đang ở chế độ Nhận Diện Trực Tiếp (Live Recognition)
        guard let result = classify(rawFeatures: features.flatData, frameCount: features.frameCount) else {
            return
        }
        
        let maxDist = effectiveMaxAcceptedDistance()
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
    
    private func encodeInt16PCM(_ samples: [Float]) -> Data {
        var data = Data(capacity: samples.count * 2)
        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            var v = Int16(clamped * Float(Int16.max)).littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        return data
    }
    
    /// Cắt gọn phần im lặng thừa ở đầu và đuôi âm tiết, giữ biên 30ms đầu/đuôi cho phụ âm xát/bật yếu ("s-", "x-", "ch-")
    private func trimSilence(_ samples: [Float], peakRms: Float, noiseFloor: Float) -> [Float]? {
        let win = hopSize // 10ms
        let numFrames = samples.count / win
        guard numFrames >= 6 else { return nil }
        
        let thresh = max(noiseFloor * 1.5, peakRms * 0.06)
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
        
        guard let first = firstActive, let last = lastActive, (last - first + 1) >= 5 else {
            return nil // lõi âm tiết < 50ms -> tiếng gõ/tạp âm tức thời
        }
        
        let startIdx = max(0, (first - 3) * win)
        let endIdx = min(samples.count, (last + 4) * win)
        return Array(samples[startIdx..<endIdx])
    }
    
    /// Trích xuất 29 đặc trưng thô/khung sau khi chuẩn hóa RMS âm tiết về 0.10:
    /// 13 Static MFCC + 13 5-point Δ-MFCC + YIN Pitch F0 lọc trung vị 3 khung + Log-Energy + ZCR
    private func extractRawFeatures(from rawSamples: [Float]) -> (flatData: [Float], frameCount: Int)? {
        guard rawSamples.count >= frameSize, let setup = fftSetup else { return nil }
        
        // 0. Utterance RMS Normalization về chuẩn 0.10 -> đọc nhỏ (0.008) và đọc to (0.12) cho phổ MFCC đồng nhất 100%!
        var totalSq: Float = 0
        vDSP_svesq(rawSamples, 1, &totalSq, vDSP_Length(rawSamples.count))
        let uttRms = sqrt(totalSq / Float(rawSamples.count))
        let gain = min(Float(25.0), Float(0.10) / max(uttRms, 1e-5))
        var samples = [Float](repeating: 0, count: rawSamples.count)
        var g = gain
        vDSP_vsmul(rawSamples, 1, &g, &samples, 1, vDSP_Length(rawSamples.count))
        
        // 1. Pre-emphasis y[n] = x[n] - 0.97 * x[n-1]
        var pre = [Float](repeating: 0, count: samples.count)
        pre[0] = samples[0]
        for i in 1..<samples.count {
            pre[i] = samples[i] - 0.97 * samples[i - 1]
        }
        
        let rawFrames = 1 + (samples.count - frameSize) / hopSize
        guard rawFrames >= 5 else { return nil }
        
        var mfccs = [[Float]]()
        mfccs.reserveCapacity(rawFrames)
        var pitches = [Float](repeating: 0, count: rawFrames)
        var energies = [Float](repeating: 0, count: rawFrames)
        var zcrs = [Float](repeating: 0, count: rawFrames)
        
        let halfFFT = fftSize / 2
        var realBuf = [Float](repeating: 0, count: halfFFT)
        var imagBuf = [Float](repeating: 0, count: halfFFT)
        var powerSpec = [Float](repeating: 0, count: halfFFT)
        var windowed = [Float](repeating: 0, count: fftSize)
        
        for f in 0..<rawFrames {
            let offset = f * hopSize
            
            // Năng lượng khung, ZCR và YIN Pitch trên tín hiệu gốc đã chuẩn hóa RMS (trước pre-emphasis)
            var rawEnergy: Float = 0
            var zeroCrossings = 0
            var prevS = samples[offset]
            rawEnergy += prevS * prevS
            for i in 1..<frameSize {
                let s = samples[offset + i]
                rawEnergy += s * s
                if (prevS >= 0 && s < 0) || (prevS < 0 && s >= 0) {
                    zeroCrossings += 1
                }
                prevS = s
            }
            energies[f] = log(max(rawEnergy / Float(frameSize), 1e-9))
            zcrs[f] = Float(zeroCrossings) / Float(frameSize - 1)
            pitches[f] = estimateYinPitchLogHz(samples, offset: offset, length: frameSize)
            
            // Cửa sổ Hamming + zero-pad 512 mẫu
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
        
        // 2. 5-point Delta-MFCC: (2*(c[t+2]-c[t-2]) + (c[t+1]-c[t-1])) / 10 (mượt và ít nhiễu hơn 3-point)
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
        
        // 3. Lọc trung vị 3 khung (Median-3) cho YIN Pitch để diệt sạch gai nhảy quãng tám
        var smoothPitch = pitches
        if rawFrames >= 3 {
            for f in 1..<(rawFrames - 1) {
                let triple = [pitches[f - 1], pitches[f], pitches[f + 1]].filter { $0 > 0 }.sorted()
                if triple.count == 3 {
                    smoothPitch[f] = triple[1]
                } else if triple.count == 2 {
                    smoothPitch[f] = 0.5 * (triple[0] + triple[1])
                } else {
                    smoothPitch[f] = 0
                }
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
        
        // 4. Chuẩn hóa Log-Energy (zero-mean unit-variance)
        let meanE = energies.reduce(0, +) / Float(rawFrames)
        let varE = energies.reduce(Float(0)) { $0 + ($1 - meanE) * ($1 - meanE) } / Float(rawFrames)
        let stdE = max(sqrt(varE), 0.15)
        let normEnergy = energies.map { min(2.5, max(-2.5, ($0 - meanE) / stdE)) }
        
        // 5. Ghép 29 chiều thô và giới hạn tối đa maxTemplateFrames khung để DTW luôn < 5ms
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
            flat[base + 28] = zcrs[srcF]
        }
        
        return (flat, targetFrames)
    }
    
    /// Ước lượng tần số cơ bản F0 (84Hz – 421Hz) bằng YIN CMNDF: chọn cực tiểu đầu tiên < 0.22 để chống nhảy quãng tám
    private func estimateYinPitchLogHz(_ samples: [Float], offset: Int, length: Int) -> Float {
        let minLag = 38   // ~421 Hz @ 16kHz
        let maxLag = 190  // ~84 Hz @ 16kHz
        let winLen = length - maxLag
        guard winLen > 40 else { return 0 }
        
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
        
        var bestTau = 0
        var tau = minLag
        while tau < maxLag {
            if cmndf[tau] < 0.22 {
                while tau + 1 < maxLag && cmndf[tau + 1] < cmndf[tau] {
                    tau += 1
                }
                bestTau = tau
                break
            }
            tau += 1
        }
        
        if bestTau == 0 {
            var minVal: Float = 0.35
            for t in minLag..<maxLag {
                if cmndf[t] < minVal {
                    minVal = cmndf[t]
                    bestTau = t
                }
            }
        }
        
        guard bestTau > 0 else { return 0 }
        let hz = Float(targetSampleRate) / Float(bestTau)
        return log2(hz)
    }
    
    private func applyCurrentSpeakerNormalization(_ raw: [Float], frameCount: Int, mean: [Float], std: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: raw.count)
        for f in 0..<frameCount {
            let base = f * featureDim
            for d in 0..<featureDim {
                let v = (raw[base + d] - mean[d]) / std[d]
                out[base + d] = min(3.5, max(-3.5, v))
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
        let normQuery = applyCurrentSpeakerNormalization(rawFeatures, frameCount: frameCount, mean: mean, std: std)
        var best: Float = 9.99
        for tpl in list {
            let d = computeDTWDistance(a: normQuery, countA: frameCount, b: tpl.data, countB: tpl.frameCount)
            if d < best { best = d }
        }
        return best
    }
    
    /// So khớp Symmetric Sakoe-Chiba DTW trên đặc trưng đã Global Speaker Normalization + bỏ phiếu Top-3 có trọng số
    private func classify(rawFeatures: [Float], frameCount: Int) -> (label: PersonalVoiceCardLabel, confidence: Int, distance: Float)? {
        templateLock.lock()
        let snapshot = normTemplatesByLabel
        let mean = speakerMean
        let std = speakerStd
        templateLock.unlock()
        
        let normQuery = applyCurrentSpeakerNormalization(rawFeatures, frameCount: frameCount, mean: mean, std: std)
        var classScores: [(label: PersonalVoiceCardLabel, score: Float)] = []
        
        for (label, list) in snapshot where !list.isEmpty {
            var dists: [Float] = []
            dists.reserveCapacity(list.count)
            for tpl in list {
                let ratio = Float(max(frameCount, tpl.frameCount)) / Float(max(1, min(frameCount, tpl.frameCount)))
                if ratio > 2.8 { continue }
                let d = computeDTWDistance(
                    a: normQuery, countA: frameCount,
                    b: tpl.data, countB: tpl.frameCount
                )
                dists.append(d)
            }
            guard !dists.isEmpty else { continue }
            dists.sort()
            // Top-3 weighted voting chống nhiễu 1 mẫu train lệch
            let score: Float
            if dists.count >= 3 {
                score = 0.45 * dists[0] + 0.35 * dists[1] + 0.20 * dists[2]
            } else if dists.count == 2 {
                score = 0.55 * dists[0] + 0.45 * dists[1]
            } else {
                score = dists[0]
            }
            classScores.append((label, score))
        }
        
        guard !classScores.isEmpty else { return nil }
        classScores.sort { $0.score < $1.score }
        
        let best = classScores[0]
        let secondScore: Float = classScores.count > 1 ? classScores[1].score : (best.score + 0.30)
        let maxDist = effectiveMaxAcceptedDistance()
        
        // Tính % độ tự tin trực quan quanh ngưỡng tự hiệu chỉnh
        let distQuality = max(0.0, min(1.0, (maxDist * 1.15 - best.score) / max(0.35, maxDist * 0.70)))
        let marginQuality = max(0.0, min(1.0, (secondScore - best.score) / 0.22))
        let conf = Int(round((0.60 * distQuality + 0.40 * marginQuality) * 100.0))
        
        return (best.label, max(1, min(99, conf)), best.score)
    }
    
    /// Symmetric Sakoe-Chiba Constrained DTW căn theo đường chéo chuẩn hóa theo (countA + countB)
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
        return total / Float(countA + countB)
    }
}
