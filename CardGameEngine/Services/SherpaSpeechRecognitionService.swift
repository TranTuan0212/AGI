import Foundation
import AVFoundation
#if canImport(SherpaOnnx)
import SherpaOnnx
#endif

/// SherpaSpeechRecognitionService: Nhận diện giọng nói tiếng Việt OFFLINE 100%
/// Sử dụng mô hình Zipformer INT8 qua Sherpa-ONNX.
/// Hoàn toàn KHÔNG phụ thuộc Apple Speech, KHÔNG bị iOS ép tự sửa từ trong quá khứ,
/// hoạt động liên tục không giới hạn 60 giây và có độ trễ cực thấp (~20-40ms).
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
    @Published public var engineName: String = "Sherpa-ONNX Zipformer (Offline AI)"
    
    private var audioEngine: AVAudioEngine?
    private var audioConverter: AVAudioConverter?
    private var targetFormat: AVAudioFormat?
    
    #if canImport(SherpaOnnx)
    private var recognizer: SherpaOnnxRecognizer?
    #endif
    
    private let processingQueue = DispatchQueue(label: "com.trantuan.cardgame.sherpa.audio", qos: .userInteractive)
    private var lastResultText: String = ""
    private var segmentCounter: Int = 0
    private var lastRmsUpdateTime: Double = 0
    private var activeSessionToken: UUID = UUID()
    
    // Khuếch đại mềm tự động (Software AGC) bù cho mode .measurement khi nói nhỏ hoặc để máy xa trên bàn
    private var softwareGain: Float = 1.0
    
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
    
    /// Nạp mô hình Zipformer INT8 tiếng Việt trong nền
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
            let hasBpeVocab = !bpeVocab.isEmpty
            
            // Danh sách từ khóa ưu tiên (Hotwords) viết IN HOA, đã kiểm chứng tách BPE 100% khớp bpe.vocab & tokens.txt
            // Chỉ kích hoạt với modified_beam_search khi có file bpe.vocab
            let hotwordsList = [
                "ÁT", "XÌ", "BỒI", "BỒ", "ĐẦM", "GIÀ", "QUY", "KA",
                "CƠ", "RÔ", "TÉP", "CHUỒN", "BÍCH",
                "MƯỜI", "CHÍN", "TÁM", "BẢY", "BẨY", "SÁU", "NĂM", "LĂM", "BỐN", "TƯ", "BA", "HAI", "HEO", "MỘT",
                "ĐÔI", "SÁM", "TỨ QUÝ",
                "KHÔNG", "ÚP", "ỐP", "BỎ"
            ].joined(separator: "\n")
            
            let createdRecognizer: SherpaOnnxRecognizer = autoreleasepool {
                let transducerConfig = sherpaOnnxOnlineTransducerModelConfig(
                    encoder: encoder,
                    decoder: decoder,
                    joiner: joiner
                )
                
                let modelConfig = sherpaOnnxOnlineModelConfig(
                    tokens: tokens,
                    transducer: transducerConfig,
                    numThreads: 3,
                    provider: "cpu",
                    modelingUnit: hasBpeVocab ? "bpe" : "cjkchar",
                    bpeVocab: bpeVocab
                )
                
                let featConfig = sherpaOnnxFeatureConfig(sampleRate: 16000, featureDim: 80)
                
                var recognizerConfig = sherpaOnnxOnlineRecognizerConfig(
                    featConfig: featConfig,
                    modelConfig: modelConfig,
                    enableEndpoint: true,
                    rule1MinTrailingSilence: 1.2,
                    rule2MinTrailingSilence: 0.55,
                    rule3MinUtteranceLength: 20.0,
                    decodingMethod: hasBpeVocab ? "modified_beam_search" : "greedy_search",
                    maxActivePaths: 4,
                    hotwordsScore: hasBpeVocab ? 2.0 : 0.0,
                    hotwordsBuf: hasBpeVocab ? hotwordsList : "",
                    hotwordsBufSize: hasBpeVocab ? hotwordsList.utf8.count : 0
                )
                
                return SherpaOnnxRecognizer(config: &recognizerConfig)
            }
            
            self.recognizer = createdRecognizer
            DispatchQueue.main.async {
                self.isModelLoaded = true
                self.isModelLoading = false
                self.modelLoadError = nil
                self.clarityStatus = hasBpeVocab ? "🟢 AI Offline + Hotwords sẵn sàng" : "🟢 AI Offline sẵn sàng"
                print("[SherpaASR] ✅ Đã khởi tạo thành công Sherpa-ONNX Zipformer (bpeVocab=\(hasBpeVocab))!")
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
            try audioSession.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetooth])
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
            #if canImport(SherpaOnnx)
            self.recognizer?.reset()
            #endif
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
                        if rms > 0.05 {
                            self.clarityStatus = "🟢 Nghe rất rõ ▂▃▅"
                            self.clarityColor = "green"
                        } else if rms > 0.012 {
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
    
    /// Xử lý chunk âm thanh (kèm Software AGC mềm) và truyền vào Sherpa-ONNX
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
        
        // Software AGC mềm: nâng độ nhạy cho giọng nói nhỏ/xa mà không khuếch đại nền im lặng
        var sumSq: Float = 0.0
        for s in samples {
            sumSq += s * s
        }
        let rms = sqrt(sumSq / Float(max(1, frameLength)))
        if rms > 0.004 {
            let targetRms: Float = 0.12
            let desiredGain = min(4.5, max(1.0, targetRms / rms))
            let alpha: Float = desiredGain < softwareGain ? 0.35 : 0.22
            softwareGain = softwareGain + (desiredGain - softwareGain) * alpha
        } else {
            // Hạ dần hệ số về 1.0 khi yên lặng để không khuếch đại tạp âm nền
            softwareGain = softwareGain * 0.90 + 1.0 * 0.10
        }
        
        if softwareGain > 1.02 {
            let gain = softwareGain
            for i in 0..<frameLength {
                let boosted = samples[i] * gain
                // Soft limiter tanh chống vỡ tiếng
                samples[i] = boosted > 0.85 || boosted < -0.85 ? tanh(boosted) : boosted
            }
        }
        
        recognizer.acceptWaveform(samples: samples, sampleRate: 16000)
        while recognizer.isReady() {
            recognizer.decode()
        }
        
        let isEndpoint = recognizer.isEndpoint()
        let result = recognizer.getResult()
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
        
        // Khi người dùng ngắt câu (Endpoint), reset stream VÀ TĂNG segmentCounter
        // để GameViewModel làm mới bộ đếm câu mới, không bao giờ nuốt lá đầu của câu tiếp theo!
        if isEndpoint {
            recognizer.reset()
            self.lastResultText = ""
            self.segmentCounter += 1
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
            #if canImport(SherpaOnnx)
            self.recognizer?.reset()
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
