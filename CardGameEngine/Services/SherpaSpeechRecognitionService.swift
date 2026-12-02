import Foundation
import AVFoundation
#if canImport(SherpaOnnx)
import SherpaOnnx
#endif

/// SherpaSpeechRecognitionService: Nhận diện giọng nói tiếng Việt OFFLINE 100%
/// Sử dụng mô hình Zipformer2-30M INT8 (non-streaming, 6.000 giờ tiếng Việt) qua SherpaOnnxOfflineRecognizer,
/// kết hợp Energy VAD + giải mã cuốn chiếu theo thời gian thực (~0.22s/nhịp).
/// Hoàn toàn KHÔNG phụ thuộc Apple Speech, KHÔNG bị iOS ép tự ghép số ("10 bồi" -> "14", "5-10-7" -> "57"),
/// và hoạt động liên tục không giới hạn 60 giây.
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
    @Published public var engineName: String = "Sherpa-ONNX Zipformer2 (Offline AI)"
    
    private var audioEngine: AVAudioEngine?
    private var audioConverter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    
    #if canImport(SherpaOnnx)
    private var recognizer: SherpaOnnxOfflineRecognizer?
    #endif
    
    private let processingQueue = DispatchQueue(label: "com.trantuan.cardgame.sherpa.audio", qos: .userInteractive)
    private var lastResultText: String = ""
    private var segmentCounter: Int = 0
    private var lastRmsUpdateTime: Double = 0
    private var activeSessionToken: UUID = UUID()
    
    // Khuếch đại mềm tự động (Software AGC) bù cho mode .measurement khi nói nhỏ hoặc để máy xa trên bàn
    private var softwareGain: Float = 1.0
    
    // Trạng thái Energy VAD + bộ đệm cuốn chiếu cho Offline Zipformer2 (16kHz mono)
    private var noiseFloor: Float = 0.0015
    private var isInSpeech: Bool = false
    private var preRollSamples: [Float] = []
    private var phraseSamples: [Float] = []
    private var trailingSilenceSamples: Int = 0
    private var samplesSinceLastDecode: Int = 0
    private var lastDecodeEndTime: CFTimeInterval = 0
    
    private let sampleRateHz: Int = 16000
    private let preRollMaxSamples: Int = 3200          // 0.20s đệm trước để không mất phụ âm đầu
    private let minDecodeSamples: Int = 2400           // 0.15s tối thiểu để bắt nhạy từng tiếng đơn
    private let incrementalStepSamples: Int = 2560     // ~0.16s âm thanh mới giữa 2 lần giải mã cuốn chiếu
    private let incrementalCooldownSec: Double = 0.15  // nhịp giải mã nhanh, vẫn chống dồn hàng đợi
    private let endpointSilenceSamples: Int = 6400     // 0.40s im lặng để chốt câu & chuyển segment mới
    private let maxPhraseSamples: Int = 128000         // 8.0s tối đa cho 1 câu liên tục trước khi cắt segment
    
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
    
    /// Nạp mô hình Zipformer2 INT8 Offline tiếng Việt trong nền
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
                
                var recognizerConfig = sherpaOnnxOfflineRecognizerConfig(
                    featConfig: featConfig,
                    modelConfig: modelConfig,
                    decodingMethod: useHotwords ? "modified_beam_search" : "greedy_search",
                    maxActivePaths: 4,
                    hotwordsFile: hotwordsPath,
                    hotwordsScore: useHotwords ? 2.0 : 0.0
                )
                
                return SherpaOnnxOfflineRecognizer(config: &recognizerConfig)
            }
            
            self.recognizer = createdRecognizer
            DispatchQueue.main.async {
                self.isModelLoaded = true
                self.isModelLoading = false
                self.modelLoadError = nil
                self.clarityStatus = useHotwords ? "🟢 AI Offline + Hotwords sẵn sàng" : "🟢 AI Offline sẵn sàng"
                print("[SherpaASR] ✅ Đã khởi tạo thành công SherpaOnnxOfflineRecognizer Zipformer2 (useHotwords=\(useHotwords))!")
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
            // Dùng mode: .default thay vì .measurement để iOS bật pre-amp phần cứng micro -> nhạy hơn 4-8 lần!
            try audioSession.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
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
            self.softwareGain = 1.0
            self.noiseFloor = 0.0015
            self.isInSpeech = false
            self.preRollSamples.removeAll(keepingCapacity: true)
            self.phraseSamples.removeAll(keepingCapacity: true)
            self.trailingSilenceSamples = 0
            self.samplesSinceLastDecode = 0
            self.lastDecodeEndTime = 0
        }
        
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
            guard let self = self, self.isRecording else { return }
            
            // Tính toán mức âm thanh RMS trực tiếp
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
                        if rms > 0.03 {
                            self.clarityStatus = "🟢 Nghe rất rõ ▂▃▅"
                            self.clarityColor = "green"
                        } else if rms > 0.004 {
                            self.clarityStatus = "🟡 Hơi nhỏ (đã bù âm) ▂▃_"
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
            
            // Chuyển đổi âm thanh sang chuẩn 16kHz Float32 mono cho AI model
            self.processingQueue.async {
                self.processAudioBuffer(copiedBuffer, converter: converter, sessionToken: sessionToken, onResult: onResult)
            }
        }
        
        do {
            engine.prepare()
            isRecording = true
            try engine.start()
            clarityStatus = "🎙️ Đang nghe (AI Offline)..."
            errorMessage = nil
        } catch {
            isRecording = false
            let msg = "Không thể bật micro thu âm: \(error.localizedDescription)"
            errorMessage = msg
            onError?(msg)
            stopRecording()
        }
    }
    
    /// Xử lý chunk âm thanh: Energy VAD + Software AGC mềm + giải mã cuốn chiếu bằng SherpaOnnxOfflineRecognizer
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
        var samples = Array(UnsafeBufferPointer(start: floatData, count: frameLength))
        
        // Đo năng lượng RMS GỐC (trước AGC) để tách tiếng nói / im lặng chuẩn xác
        var sumSq: Float = 0.0
        for s in samples {
            sumSq += s * s
        }
        let rawRms = sqrt(sumSq / Float(max(1, frameLength)))
        
        let speechThreshold = max(0.0025, noiseFloor * 2.0)
        let isSpeechChunk = rawRms >= speechThreshold
        
        if !isSpeechChunk {
            // Cập nhật chậm nền nhiễu phòng khi yên lặng (giới hạn thấp để không bị chai ngưỡng)
            noiseFloor = min(0.012, max(0.0008, noiseFloor * 0.96 + rawRms * 0.04))
        }
        
        // Software AGC mềm: nâng độ nhạy cao cho giọng nói nhỏ/xa mà không khuếch đại nền im lặng
        if rawRms > 0.002 {
            let targetRms: Float = 0.16
            let desiredGain = min(6.0, max(1.0, targetRms / rawRms))
            let alpha: Float = desiredGain < softwareGain ? 0.35 : 0.25
            softwareGain = softwareGain + (desiredGain - softwareGain) * alpha
        } else {
            softwareGain = softwareGain * 0.90 + 1.0 * 0.10
        }
        
        if softwareGain > 1.02 {
            let gain = softwareGain
            for i in 0..<frameLength {
                let boosted = samples[i] * gain
                samples[i] = boosted > 0.88 || boosted < -0.88 ? tanh(boosted) : boosted
            }
        }
        
        if !isInSpeech {
            if isSpeechChunk {
                isInSpeech = true
                phraseSamples = preRollSamples
                phraseSamples.append(contentsOf: samples)
                preRollSamples.removeAll(keepingCapacity: true)
                trailingSilenceSamples = 0
                samplesSinceLastDecode = phraseSamples.count
            } else {
                preRollSamples.append(contentsOf: samples)
                if preRollSamples.count > preRollMaxSamples {
                    preRollSamples.removeFirst(preRollSamples.count - preRollMaxSamples)
                }
                return
            }
        } else {
            phraseSamples.append(contentsOf: samples)
            samplesSinceLastDecode += frameLength
            if isSpeechChunk {
                trailingSilenceSamples = 0
            } else {
                trailingSilenceSamples += frameLength
            }
        }
        
        let now = CACurrentMediaTime()
        let hitEndpoint = (trailingSilenceSamples >= endpointSilenceSamples) || (phraseSamples.count >= maxPhraseSamples)
        let shouldIncrementalDecode = !hitEndpoint &&
            phraseSamples.count >= minDecodeSamples &&
            samplesSinceLastDecode >= incrementalStepSamples &&
            (now - lastDecodeEndTime) >= incrementalCooldownSec
        
        if hitEndpoint {
            if phraseSamples.count >= minDecodeSamples {
                // Thêm 0.12s đệm im lặng ở đuôi để Zipformer2 xả trọn âm tiết cuối cùng
                var padded = phraseSamples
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
            
            // Chốt câu xong: xả bộ đệm & tăng segmentCounter cho câu tiếp theo
            phraseSamples.removeAll(keepingCapacity: true)
            preRollSamples.removeAll(keepingCapacity: true)
            isInSpeech = false
            trailingSilenceSamples = 0
            samplesSinceLastDecode = 0
            lastResultText = ""
            segmentCounter += 1
        } else if shouldIncrementalDecode {
            // Giải mã cuốn chiếu tức thì trong lúc đang đọc bài
            var padded = phraseSamples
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
            self.softwareGain = 1.0
            self.isInSpeech = false
            self.preRollSamples.removeAll(keepingCapacity: true)
            self.phraseSamples.removeAll(keepingCapacity: true)
            self.trailingSilenceSamples = 0
            self.samplesSinceLastDecode = 0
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
