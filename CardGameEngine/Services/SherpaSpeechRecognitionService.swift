import Foundation
import AVFoundation
#if canImport(SherpaOnnx)
import SherpaOnnx
#endif

/// SherpaSpeechRecognitionService: Nhận diện giọng nói tiếng Việt OFFLINE 100%
/// Kết hợp 2 tầng AI trên thiết bị:
/// 1) Silero VAD Neural (`silero_vad.onnx`, 629 KB): chỉ mở cổng khi có giọng nói người thật, chặn triệt để tạp âm/quạt/thở/chạm tay.
/// 2) Zipformer2-30M INT8 (`hynt/Zipformer-30M-RNNT-6000h`, 6.000 giờ tiếng Việt) qua `SherpaOnnxOfflineRecognizer`:
///    xuất chữ rời tự nhiên, KHÔNG BAO GIỜ tự ghép số trước/sau 10 như Apple ("5-10-7" -> "NĂM MƯỜI BẢY", "10 bồi" -> "MƯỜI BỒI").
public class SherpaSpeechRecognitionService: ObservableObject {
    public static let shared = SherpaSpeechRecognitionService()
    
    @Published public var isRecording: Bool = false
    @Published public var recognizedText: String = ""
    @Published public var audioLevel: Float = 0.0
    @Published public var clarityStatus: String = "Sẵn sàng"
    @Published public var clarityColor: String = "gray"
    @Published public var errorMessage: String? = nil
    @Published public var isModelLoaded: Bool = false
    @Published public var isModelLoading: Bool = true
    @Published public var modelLoadError: String? = nil
    @Published public var engineName: String = "Sherpa-ONNX Zipformer2 + Silero VAD"
    
    private var audioEngine: AVAudioEngine?
    private var audioConverter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    
    #if canImport(SherpaOnnx)
    private var recognizer: SherpaOnnxOfflineRecognizer?
    private var vad: SherpaOnnxVoiceActivityDetectorWrapper?
    #endif
    
    private let processingQueue = DispatchQueue(label: "com.trantuan.cardgame.sherpa.audio", qos: .userInteractive)
    private var lastResultText: String = ""
    private var segmentCounter: Int = 0
    private var lastRmsUpdateTime: Double = 0
    private var activeSessionToken: UUID = UUID()
    
    // Bộ đệm cuốn chiếu phục vụ giải mã live trong lúc Silero VAD đang xác nhận có tiếng nói người thật
    private var isInSpeech: Bool = false
    private var preRollSamples: [Float] = []
    private var phraseSamples: [Float] = []
    private var trailingSilenceSamples: Int = 0
    private var samplesSinceLastDecode: Int = 0
    private var lastDecodeEndTime: CFTimeInterval = 0
    
    // Dự phòng Energy VAD (chỉ dùng nếu thiếu file silero_vad.onnx)
    private var fallbackNoiseFloor: Float = 0.004
    private var fallbackSpeechStreak: Int = 0
    private var fallbackPeakRms: Float = 0.0
    
    private let sampleRateHz: Int = 16000
    private let preRollMaxSamples: Int = 2880          // 0.18s đệm trước giữ trọn phụ âm đầu
    private let minIncrementalSamples: Int = 4000      // 0.25s tối thiểu mới chạy giải mã cuốn chiếu
    private let incrementalStepSamples: Int = 3520     // ~0.22s âm thanh mới giữa 2 lần giải mã live
    private let incrementalCooldownSec: Double = 0.22  // chống dồn hàng đợi CPU
    private let minFinalSegmentSamples: Int = 2240     // 0.14s tối thiểu cho 1 tiếng đơn ("ba", "bồi")
    private let staleSilenceCleanupSamples: Int = 8000 // 0.50s dọn bộ đệm nếu câu quá ngắn không ra segment
    private let maxPhraseSamples: Int = 112000         // 7.0s tối đa cho 1 đoạn cuốn chiếu
    
    public init() {
        targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)
        initModelAsync()
        NotificationCenter.default.addObserver(forName: .licenseLost, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.isRecording else { return }
            self.stopRecording()
        }
    }
    
    /// Tìm file mô hình trong App Bundle
    private func findModelFile(name: String, ext: String) -> String? {
        let bundle = Bundle.main
        // 1. Tìm trong thư mục con SherpaModel
        if let path = bundle.path(forResource: name, ofType: ext, inDirectory: "SherpaModel") {
            return path
        }
        // 2. Tìm ở thư mục gốc bundle
        if let path = bundle.path(forResource: name, ofType: ext) {
            return path
        }
        // 3. Tìm qua resourceURL
        if let resUrl = bundle.resourceURL {
            let directUrl = resUrl.appendingPathComponent("SherpaModel").appendingPathComponent("\(name).\(ext)")
            if FileManager.default.fileExists(atPath: directUrl.path) {
                return directUrl.path
            }
            let subUrl = resUrl.appendingPathComponent("Resources/SherpaModel").appendingPathComponent("\(name).\(ext)")
            if FileManager.default.fileExists(atPath: subUrl.path) {
                return subUrl.path
            }
        }
        return nil
    }
    
    /// Ghi file hotwords tạm cho SherpaOnnxOfflineRecognizer (modified_beam_search)
    private func prepareHotwordsFile() -> String? {
        // Danh sách từ khóa ưu tiên viết IN HOA, đã kiểm chứng tách BPE 100% khớp bpe.vocab & tokens.txt
        let hotwordsList = [
            "ÁT", "XÌ", "BỒI", "BỒ", "ĐẦM", "GIÀ", "QUY", "KA",
            "CƠ", "RÔ", "TÉP", "CHUỒN", "BÍCH",
            "MƯỜI", "CHÍN", "TÁM", "BẢY", "BẨY", "SÁU", "NĂM", "LĂM", "BỐN", "TƯ", "BA", "HAI", "HEO", "MỘT",
            "ĐÔI", "SÁM", "TỨ QUÝ",
            "KHÔNG", "ÚP", "ỐP", "BỎ"
        ].joined(separator: "\n") + "\n"
        
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent("sherpa_card_hotwords.txt")
        do {
            try hotwordsList.write(to: fileURL, atomically: true, encoding: .utf8)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                return fileURL.path
            }
        } catch {
            print("[SherpaASR] ⚠️ Không ghi được file hotwords tạm: \(error.localizedDescription)")
        }
        return nil
    }
    
    /// Nạp mô hình Zipformer2 INT8 Offline tiếng Việt + Silero VAD Neural trong nền
    public func initModelAsync() {
        DispatchQueue.main.async {
            self.isModelLoading = true
            self.modelLoadError = nil
        }
        processingQueue.async { [weak self] in
            guard let self = self else { return }
            
            #if canImport(SherpaOnnx)
            guard let encoder = self.findModelFile(name: "encoder.int8", ext: "onnx"),
                  let decoder = self.findModelFile(name: "decoder", ext: "onnx"),
                  let joiner = self.findModelFile(name: "joiner.int8", ext: "onnx"),
                  let tokens = self.findModelFile(name: "tokens", ext: "txt") else {
                print("[SherpaASR] ⚠️ Chưa tìm thấy file mô hình SherpaModel trong Bundle.")
                DispatchQueue.main.async {
                    self.isModelLoaded = false
                    self.isModelLoading = false
                    self.modelLoadError = "Không tìm thấy file model SherpaModel trong app"
                    self.clarityStatus = "Chưa có file model AI"
                }
                return
            }
            
            let bpeVocab = self.findModelFile(name: "bpe", ext: "vocab") ?? ""
            let hasBpeVocab = !bpeVocab.isEmpty && FileManager.default.fileExists(atPath: bpeVocab)
            let hotwordsPath = hasBpeVocab ? (self.prepareHotwordsFile() ?? "") : ""
            let useHotwords = hasBpeVocab && !hotwordsPath.isEmpty
            
            let createdRecognizer: SherpaOnnxOfflineRecognizer = autoreleasepool {
                let transducerConfig = sherpaOnnxOfflineTransducerModelConfig(
                    encoder: encoder,
                    decoder: decoder,
                    joiner: joiner
                )
                
                // Truyền modelType: "transducer" để đi thẳng vào OfflineRecognizerTransducerImpl (không nạp encoder 2 lần)
                let modelConfig = sherpaOnnxOfflineModelConfig(
                    tokens: tokens,
                    transducer: transducerConfig,
                    numThreads: 3,
                    provider: "cpu",
                    modelType: "transducer",
                    modelingUnit: useHotwords ? "bpe" : "cjkchar",
                    bpeVocab: useHotwords ? bpeVocab : ""
                )
                
                let featConfig = sherpaOnnxFeatureConfig(sampleRate: 16000, featureDim: 80)
                
                // hotwordsScore = 1.0: ưu tiên vừa đủ cho "BỒI/MƯỜI/ĐẦM/GIÀ" khi nói thật, không ép tạp âm thành số
                var recognizerConfig = sherpaOnnxOfflineRecognizerConfig(
                    featConfig: featConfig,
                    modelConfig: modelConfig,
                    decodingMethod: useHotwords ? "modified_beam_search" : "greedy_search",
                    maxActivePaths: 4,
                    hotwordsFile: hotwordsPath,
                    hotwordsScore: useHotwords ? 1.0 : 0.0
                )
                
                return SherpaOnnxOfflineRecognizer(config: &recognizerConfig)
            }
            
            // Nạp Silero VAD Neural (629 KB) để tách chính xác giọng nói người thật khỏi nhiễu nền
            var createdVad: SherpaOnnxVoiceActivityDetectorWrapper? = nil
            if let vadPath = self.findModelFile(name: "silero_vad", ext: "onnx"),
               FileManager.default.fileExists(atPath: vadPath) {
                createdVad = autoreleasepool {
                    let sileroConfig = sherpaOnnxSileroVadModelConfig(
                        model: vadPath,
                        threshold: 0.45,
                        minSilenceDuration: 0.35,
                        minSpeechDuration: 0.12,
                        windowSize: 512,
                        maxSpeechDuration: 7.0
                    )
                    var vadConfig = sherpaOnnxVadModelConfig(
                        sileroVad: sileroConfig,
                        sampleRate: 16000,
                        numThreads: 1,
                        provider: "cpu",
                        debug: 0
                    )
                    return SherpaOnnxVoiceActivityDetectorWrapper(config: &vadConfig, buffer_size_in_seconds: 30.0)
                }
            }
            
            self.recognizer = createdRecognizer
            self.vad = createdVad
            let hasSileroVad = (createdVad != nil)
            DispatchQueue.main.async {
                self.isModelLoaded = true
                self.isModelLoading = false
                self.modelLoadError = nil
                self.clarityStatus = hasSileroVad ? "🟢 AI Offline + Silero VAD sẵn sàng" : "🟢 AI Offline sẵn sàng"
                print("[SherpaASR] ✅ Khởi tạo thành công Zipformer2 (useHotwords=\(useHotwords), sileroVAD=\(hasSileroVad))!")
            }
            #else
            DispatchQueue.main.async {
                self.isModelLoaded = false
                self.isModelLoading = false
                self.modelLoadError = "Thư viện SherpaOnnx chưa được liên kết trong bản build"
                print("[SherpaASR] SherpaOnnx module chưa được link trong target hiện tại.")
            }
            #endif
        }
    }
    
    /// Chuẩn hóa biên độ nhẹ nhàng CHỈ cho đoạn giọng nói đã được Silero VAD xác nhận (không bao giờ khuếch đại nền im lặng!)
    private func gentlyNormalizeConfirmedSpeech(_ rawSamples: [Float]) -> [Float] {
        guard !rawSamples.isEmpty else { return rawSamples }
        var sumSq: Float = 0.0
        for s in rawSamples {
            sumSq += s * s
        }
        let rms = sqrt(sumSq / Float(rawSamples.count))
        // Chỉ bù nhẹ (tối đa 2.0x) khi người dùng nói nhỏ/xa; nếu đã rõ (>= 0.06) giữ nguyên 100% âm gốc
        guard rms > 0.005 && rms < 0.06 else { return rawSamples }
        let gain = min(2.0, 0.08 / rms)
        var out = rawSamples
        for i in 0..<out.count {
            let v = out[i] * gain
            out[i] = (v > 0.90 || v < -0.90) ? tanh(v) : v
        }
        return out
    }
    
    /// Bắt đầu lắng nghe liên tục không bị ngắt quãng
    public func startRecording(
        onResult: @escaping (_ text: String, _ segmentID: Int) -> Void,
        onError: ((_ message: String) -> Void)? = nil
    ) {
        guard !isRecording else { return }
        
        let audioSession = AVAudioSession.sharedInstance()
        switch audioSession.recordPermission {
        case .denied:
            let msg = "Quyền micro bị từ chối. Vui lòng bật Micro trong Cài đặt iPhone để nói bài."
            self.errorMessage = msg
            onError?(msg)
            return
        case .undetermined:
            audioSession.requestRecordPermission { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    if granted {
                        self.startRecording(onResult: onResult, onError: onError)
                    } else {
                        let msg = "Chưa cấp quyền micro. Vui lòng cho phép Micro để nói bài."
                        self.errorMessage = msg
                        onError?(msg)
                    }
                }
            }
            return
        case .granted:
            break
        @unknown default:
            break
        }
        
        do {
            // Dùng mode: .voiceChat để iOS bật lọc ồn nền + lọc ù phần cứng giúp Silero VAD tách giọng nói cực sạch
            try audioSession.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth])
            try? audioSession.setPreferredSampleRate(16000.0)
            try? audioSession.setPreferredIOBufferDuration(0.01)
            if let availableInputs = audioSession.availableInputs,
               let bluetoothInput = availableInputs.first(where: { $0.portType == .bluetoothHFP || $0.portType == .bluetoothLE }) {
                try? audioSession.setPreferredInput(bluetoothInput)
            }
            do {
                try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
            } catch {
                usleep(50000)
                try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
            }
        } catch {
            let msg = "Lỗi kích hoạt AudioSession: \(error.localizedDescription)"
            self.errorMessage = msg
            onError?(msg)
            return
        }
        
        let engine = AVAudioEngine()
        self.audioEngine = engine
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        
        guard inputFormat.sampleRate > 0, let targetFmt = self.targetFormat else {
            let msg = "Không tìm thấy định dạng micro hợp lệ."
            self.errorMessage = msg
            onError?(msg)
            return
        }
        
        guard let converter = AVAudioConverter(from: inputFormat, to: targetFmt) else {
            let msg = "Không thể tạo bộ chuyển đổi âm thanh 16kHz."
            self.errorMessage = msg
            onError?(msg)
            return
        }
        self.audioConverter = converter
        
        let sessionToken = UUID()
        self.activeSessionToken = sessionToken
        
        processingQueue.sync {
            self.segmentCounter += 1
            self.lastResultText = ""
            self.isInSpeech = false
            self.preRollSamples.removeAll(keepingCapacity: true)
            self.phraseSamples.removeAll(keepingCapacity: true)
            self.trailingSilenceSamples = 0
            self.samplesSinceLastDecode = 0
            self.lastDecodeEndTime = 0
            self.fallbackNoiseFloor = 0.004
            self.fallbackSpeechStreak = 0
            self.fallbackPeakRms = 0.0
            #if canImport(SherpaOnnx)
            self.vad?.reset()
            self.vad?.clear()
            #endif
        }
        
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self = self, self.isRecording else { return }
            
            // Tính toán mức âm thanh RMS trực tiếp cho hiển thị UI
            let now = CACurrentMediaTime()
            if now - self.lastRmsUpdateTime > 0.08, let channelData = buffer.floatChannelData?[0] {
                self.lastRmsUpdateTime = now
                let frameCount = Int(buffer.frameLength)
                if frameCount > 0 {
                    var sum: Float = 0.0
                    for i in 0..<frameCount {
                        let s = channelData[i]
                        sum += s * s
                    }
                    let rms = sqrt(sum / Float(frameCount))
                    DispatchQueue.main.async {
                        self.audioLevel = rms
                        if rms > 0.035 {
                            self.clarityStatus = "🟢 Nghe rất rõ ▂▃▅"
                            self.clarityColor = "green"
                        } else if rms > 0.012 {
                            self.clarityStatus = "🟡 Hơi nhỏ ▂▃_"
                            self.clarityColor = "yellow"
                        } else {
                            self.clarityStatus = "⚪ Đang chờ tiếng..."
                            self.clarityColor = "gray"
                        }
                    }
                }
            }
            
            // Bản sao sâu buffer âm thanh để CoreAudio không ghi đè trước khi processingQueue giải mã
            guard let copiedBuffer = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return }
            copiedBuffer.frameLength = buffer.frameLength
            if let src = buffer.floatChannelData, let dst = copiedBuffer.floatChannelData {
                let chCount = Int(buffer.format.channelCount)
                let frames = Int(buffer.frameLength)
                for ch in 0..<chCount {
                    memcpy(dst[ch], src[ch], frames * MemoryLayout<Float>.size)
                }
            }
            
            // Chuyển đổi âm thanh sang chuẩn 16kHz Float32 mono cho Silero VAD + Zipformer2
            self.processingQueue.async {
                self.processAudioBuffer(copiedBuffer, converter: converter, sessionToken: sessionToken, onResult: onResult)
            }
        }
        
        do {
            engine.prepare()
            isRecording = true
            try engine.start()
            clarityStatus = "🎙️ Đang nghe (AI Offline + Silero VAD)..."
            errorMessage = nil
        } catch {
            isRecording = false
            let msg = "Không thể bật micro thu âm: \(error.localizedDescription)"
            errorMessage = msg
            onError?(msg)
            stopRecording()
        }
    }
    
    /// Xử lý chunk âm thanh: Silero VAD Neural lọc tạp âm tuyệt đối + giải mã Zipformer2 6.000 giờ
    private func processAudioBuffer(
        _ inputBuffer: AVAudioPCMBuffer,
        converter: AVAudioConverter,
        sessionToken: UUID,
        onResult: @escaping (_ text: String, _ segmentID: Int) -> Void
    ) {
        #if canImport(SherpaOnnx)
        guard let recognizer = self.recognizer, isRecording, self.activeSessionToken == sessionToken else { return }
        
        guard let targetFmt = self.targetFormat else { return }
        let ratio = Float(16000) / Float(inputBuffer.format.sampleRate)
        let outputFrameCapacity = AVAudioFrameCount(ceil(Float(inputBuffer.frameLength) * ratio)) + 64
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFmt, frameCapacity: outputFrameCapacity) else { return }
        
        var error: NSError?
        var hasSuppliedInput = false
        converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if !hasSuppliedInput {
                outStatus.pointee = .haveData
                hasSuppliedInput = true
                return inputBuffer
            } else {
                outStatus.pointee = .noDataNow
                return nil
            }
        }
        
        guard error == nil, outputBuffer.frameLength > 0, let floatData = outputBuffer.floatChannelData?[0] else {
            return
        }
        
        let frameLength = Int(outputBuffer.frameLength)
        let samples = Array(UnsafeBufferPointer(start: floatData, count: frameLength))
        
        // NHÁNH CHÍNH: Dùng Silero VAD Neural (không bịa số khi im lặng / ồn nền)
        if let vad = self.vad {
            vad.acceptWaveform(samples: samples)
            let speechActive = vad.isSpeechDetected()
            
            if speechActive {
                if !isInSpeech {
                    isInSpeech = true
                    phraseSamples = preRollSamples
                    phraseSamples.append(contentsOf: samples)
                    preRollSamples.removeAll(keepingCapacity: true)
                    trailingSilenceSamples = 0
                    samplesSinceLastDecode = phraseSamples.count
                } else {
                    phraseSamples.append(contentsOf: samples)
                    trailingSilenceSamples = 0
                    samplesSinceLastDecode += frameLength
                }
                if phraseSamples.count > maxPhraseSamples {
                    phraseSamples.removeFirst(phraseSamples.count - maxPhraseSamples)
                }
                
                // Giải mã cuốn chiếu tức thì CHỈ KHI Silero VAD đang xác nhận có giọng nói người thật
                let now = CACurrentMediaTime()
                if vad.isEmpty(),
                   phraseSamples.count >= minIncrementalSamples,
                   samplesSinceLastDecode >= incrementalStepSamples,
                   (now - lastDecodeEndTime) >= incrementalCooldownSec {
                    var padded = gentlyNormalizeConfirmedSpeech(phraseSamples)
                    padded.append(contentsOf: repeatElement(Float(0.0), count: 1280))
                    let result = recognizer.decode(samples: padded, sampleRate: sampleRateHz)
                    lastDecodeEndTime = CACurrentMediaTime()
                    samplesSinceLastDecode = 0
                    let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let currentSegment = self.segmentCounter
                    if !text.isEmpty && text != self.lastResultText {
                        self.lastResultText = text
                        DispatchQueue.main.async {
                            guard self.activeSessionToken == sessionToken, self.isRecording else { return }
                            self.recognizedText = text
                            onResult(text, currentSegment)
                        }
                    }
                }
            } else {
                preRollSamples.append(contentsOf: samples)
                if preRollSamples.count > preRollMaxSamples {
                    preRollSamples.removeFirst(preRollSamples.count - preRollMaxSamples)
                }
                if isInSpeech {
                    trailingSilenceSamples += frameLength
                    if trailingSilenceSamples >= staleSilenceCleanupSamples && vad.isEmpty() {
                        // Tiếng quá ngắn không tạo segment hoàn chỉnh -> dọn bộ đệm sạch sẽ
                        phraseSamples.removeAll(keepingCapacity: true)
                        isInSpeech = false
                        trailingSilenceSamples = 0
                        samplesSinceLastDecode = 0
                        lastResultText = ""
                    }
                }
            }
            
            // Rút toàn bộ đoạn giọng nói sạch đã chốt xong từ hàng đợi Silero VAD để giải mã chốt cuối
            while !vad.isEmpty() {
                let segment = vad.front()
                vad.pop()
                let segSamples = segment.samples
                let currentSegment = self.segmentCounter
                if segSamples.count >= minFinalSegmentSamples {
                    var padded = gentlyNormalizeConfirmedSpeech(segSamples)
                    padded.append(contentsOf: repeatElement(Float(0.0), count: 1920))
                    let result = recognizer.decode(samples: padded, sampleRate: sampleRateHz)
                    lastDecodeEndTime = CACurrentMediaTime()
                    let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty && text != self.lastResultText {
                        self.lastResultText = text
                        DispatchQueue.main.async {
                            guard self.activeSessionToken == sessionToken, self.isRecording else { return }
                            self.recognizedText = text
                            onResult(text, currentSegment)
                        }
                    }
                }
                
                // Chốt xong 1 segment Silero VAD -> làm mới hoàn toàn & tăng segmentCounter
                phraseSamples.removeAll(keepingCapacity: true)
                isInSpeech = false
                trailingSilenceSamples = 0
                samplesSinceLastDecode = 0
                lastResultText = ""
                segmentCounter += 1
            }
            return
        }
        
        // NHÁNH DỰ PHÒNG (chỉ chạy nếu file silero_vad.onnx không có trong bundle): Hysteresis Energy VAD chặt chẽ
        var sumSq: Float = 0.0
        for s in samples { sumSq += s * s }
        let rawRms = sqrt(sumSq / Float(max(1, frameLength)))
        let openThreshold = max(0.018, fallbackNoiseFloor * 3.5)
        let holdThreshold = max(0.009, fallbackNoiseFloor * 2.0)
        
        if !isInSpeech {
            if rawRms >= openThreshold {
                fallbackSpeechStreak += 1
                preRollSamples.append(contentsOf: samples)
                if fallbackSpeechStreak >= 2 {
                    isInSpeech = true
                    phraseSamples = preRollSamples
                    preRollSamples.removeAll(keepingCapacity: true)
                    trailingSilenceSamples = 0
                    samplesSinceLastDecode = phraseSamples.count
                    fallbackPeakRms = rawRms
                }
            } else {
                fallbackSpeechStreak = 0
                fallbackNoiseFloor = min(0.018, max(0.002, fallbackNoiseFloor * 0.96 + rawRms * 0.04))
                preRollSamples.append(contentsOf: samples)
                if preRollSamples.count > preRollMaxSamples {
                    preRollSamples.removeFirst(preRollSamples.count - preRollMaxSamples)
                }
            }
            return
        }
        
        phraseSamples.append(contentsOf: samples)
        samplesSinceLastDecode += frameLength
        fallbackPeakRms = max(fallbackPeakRms, rawRms)
        if rawRms >= holdThreshold {
            trailingSilenceSamples = 0
        } else {
            trailingSilenceSamples += frameLength
        }
        
        let hitEndpoint = (trailingSilenceSamples >= 6400) || (phraseSamples.count >= maxPhraseSamples)
        if hitEndpoint {
            if phraseSamples.count >= minFinalSegmentSamples && fallbackPeakRms >= max(0.022, fallbackNoiseFloor * 3.8) {
                var padded = gentlyNormalizeConfirmedSpeech(phraseSamples)
                padded.append(contentsOf: repeatElement(Float(0.0), count: 1920))
                let result = recognizer.decode(samples: padded, sampleRate: sampleRateHz)
                lastDecodeEndTime = CACurrentMediaTime()
                let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let currentSegment = self.segmentCounter
                if !text.isEmpty && text != self.lastResultText {
                    self.lastResultText = text
                    DispatchQueue.main.async {
                        guard self.activeSessionToken == sessionToken, self.isRecording else { return }
                        self.recognizedText = text
                        onResult(text, currentSegment)
                    }
                }
            }
            phraseSamples.removeAll(keepingCapacity: true)
            preRollSamples.removeAll(keepingCapacity: true)
            isInSpeech = false
            trailingSilenceSamples = 0
            samplesSinceLastDecode = 0
            fallbackSpeechStreak = 0
            fallbackPeakRms = 0.0
            lastResultText = ""
            segmentCounter += 1
        }
        #endif
    }
    
    /// Dừng thu âm
    public func stopRecording() {
        let deadSession = UUID()
        activeSessionToken = deadSession
        let engineToStop = audioEngine
        audioEngine = nil
        audioConverter = nil
        
        if let engine = engineToStop {
            _ = ObjcTryCatch({
                engine.inputNode.removeTap(onBus: 0)
            }, nil)
            if engine.isRunning {
                engine.stop()
            }
        }
        
        processingQueue.async { [weak self] in
            guard let self = self else { return }
            self.lastResultText = ""
            self.isInSpeech = false
            self.preRollSamples.removeAll(keepingCapacity: true)
            self.phraseSamples.removeAll(keepingCapacity: true)
            self.trailingSilenceSamples = 0
            self.samplesSinceLastDecode = 0
            self.fallbackSpeechStreak = 0
            self.fallbackPeakRms = 0.0
            #if canImport(SherpaOnnx)
            self.vad?.reset()
            self.vad?.clear()
            #endif
            if self.activeSessionToken == deadSession {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
        
        let updateUI = {
            self.isRecording = false
            self.audioLevel = 0.0
            self.clarityStatus = "Đã dừng"
            self.clarityColor = "gray"
        }
        if Thread.isMainThread {
            updateUI()
        } else {
            DispatchQueue.main.async(execute: updateUI)
        }
    }
}
