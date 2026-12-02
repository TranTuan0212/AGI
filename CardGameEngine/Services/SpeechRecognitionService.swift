import Foundation
import Speech
import AVFoundation

public class SpeechRecognitionService: ObservableObject {
    @Published public var isRecording: Bool = false
    @Published public var recognizedText: String = ""
    @Published public var errorMessage: String? = nil
    
    @Published public var currentInputDeviceName: String = "📱 Micro thân máy"
    @Published public var isBluetoothInput: Bool = false
    
    @Published public var audioLevel: Float = 0.0
    @Published public var clarityStatus: String = "⚪ Sẵn sàng"
    @Published public var clarityColor: String = "gray"
    @Published public var customLMStatus: String = "🍎 Apple tiêu chuẩn"
    
    // Detailed Voice Logs with per-word timestamps (Before & After Apple edits)
    @Published public var voiceLogs: [String] = []
    private var lastSpokenText: String = ""
    private var packetIndex: Int = 0
    private var lastRmsUpdateTime: CFTimeInterval = 0
    
    public func clearVoiceLogs() {
        voiceLogs.removeAll()
        lastSpokenText = ""
        packetIndex = 0
    }
    
    public func getFormattedVoiceLog() -> String {
        return voiceLogs.joined(separator: "\n\n")
    }
    
    public func appendActionLog(_ note: String) {
        let work = {
            if let last = self.voiceLogs.last {
                self.voiceLogs[self.voiceLogs.count - 1] = last + "\n" + note
            } else {
                self.voiceLogs.append(note)
            }
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }

    public func appendExternalPacketLog(engineTag: String, text: String, segmentID: Int) {
        let work = {
            self.packetIndex += 1
            let pIdx = self.packetIndex
            let previousText = self.lastSpokenText
            self.lastSpokenText = text

            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm:ss.SSS"
            let timeStr = formatter.string(from: Date())

            var logItem = "[\(timeStr)] \(engineTag) Gói #\(pIdx) [Seg #\(segmentID)]: \"\(text)\""
            if !previousText.isEmpty && previousText != text {
                if text.hasPrefix(previousText) {
                    let added = String(text.dropFirst(previousText.count)).trimmingCharacters(in: .whitespaces)
                    if !added.isEmpty {
                        logItem += "\n  ➕ [TỪ NỐI THÊM]: \"+\(added)\""
                    }
                } else {
                    logItem += "\n  🔄 [CÂU MỚI]: Trước: \"\(previousText)\" ➔ Sau: \"\(text)\""
                }
            }
            self.voiceLogs.append(logItem)
            if self.voiceLogs.count > 200 {
                self.voiceLogs.removeFirst(self.voiceLogs.count - 200)
            }
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }
    
    private let speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: "vi-VN"))
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var audioEngine: AVAudioEngine?
    
    // Thread synchronization lock for CoreAudio realtime tap vs Speech completion
    private let lock = NSLock()
    public private(set) var isAcceptingAudio: Bool = false
    private var activeRequest: SFSpeechAudioBufferRecognitionRequest? = nil
    private var isSwitchingRequest: Bool = false
    private var stagingBuffers: [AVAudioPCMBuffer] = []
    private var lastPhraseBreakTime: CFTimeInterval = 0
    
    // Chỉ tách ngữ cảnh sau lá 10 KHI có khoảng lặng thật (>= 0.16s) — tuyệt đối không cắt giữa lúc đang nói liền hơi!
    private var pendingBreakAfterTen: Bool = false
    private var lastSpeechAudioTime: CFTimeInterval = 0
    
    // Box kiểu Any để giữ SFSpeechLanguageModel.Configuration (iOS 17+) mà vẫn tương thích target iOS 16.0
    private var customLMConfigBox: Any? = nil
    private var isCustomLMDisabledByError: Bool = false
    
    // Tap installation state to prevent calling removeTap when no tap exists
    private var isTapInstalled: Bool = false
    
    // Unique session ID to invalidate trailing callbacks from previous sessions
    private var sessionID: UUID = UUID()
    
    // Unique task ID to invalidate callbacks from superseded recognition tasks
    private var currentTaskID: UUID = UUID()
    
    // Incremental segment ID per recognition task to notify ViewModel on phrase/task resets
    private var segmentID: Int = 0
    private var currentOnResult: ((String, Int) -> Void)? = nil
    
    public static func getContextualStrings() -> [String] {
        var list = [
            "Át", "Xì", "Át cơ", "Át rô", "Át tép", "Át chuồn", "Át bích", "át", "xì", "át cơ", "át rô", "át tép", "át chuồn", "át bích",
            "K", "Già", "Ka", "Ca", "Cây", "Da", "Dà", "Dạ", "k", "già", "ka", "ca", "cây", "da", "dà", "dạ",
            "Q", "Đầm", "Quy", "Qui", "Kiu", "Huy", "q", "đầm", "quy", "qui", "kiu", "huy",
            "J", "Bồi", "Bồ", "Bồn", "Bùi", "Bui", "Ri", "Gi", "Di", "Dê", "Dây", "Day", "Chây", "Giây", "Duy", "Con bồi", "Lá bồi",
            "j", "bồi", "bồ", "bồn", "bùi", "bui", "ri", "gi", "di", "dê", "dây", "day", "chây", "giây", "duy",
            "Bồi cơ", "Bồi rô", "Bồi tép", "Bồi chuồn", "Bồi bích", "bồi cơ", "bồi rô", "bồi tép", "bồi chuồn", "bồi bích",
            "Đôi", "Sám", "Tứ quý", "đôi", "sám", "tứ quý",
            "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10",
            "Mười", "Chín", "Tám", "Bảy", "Sáu", "Năm", "Bốn", "Ba", "Hai", "Heo", "Một",
            "mười", "chín", "tám", "bảy", "sáu", "năm", "bốn", "ba", "hai", "heo", "một",
            "Cơ", "Rô", "Tép", "Chuồn", "Bích", "cơ", "rô", "tép", "chuồn", "bích",
            "Bỏ", "Bỏ bài", "Bỏ qua", "Bài ẩn", "bỏ", "bỏ bài", "bỏ qua", "bài ẩn",
            "Ốp", "Ốp bài", "Lá ốp", "Cây ốp", "ốp", "ốp bài", "lá ốp", "cây ốp",
            "Úp", "Úp bài", "Lá úp", "Cây úp", "úp", "úp bài", "lá úp", "cây úp",
            "Ấp", "Ấp bài", "Lá ấp", "Cây ấp", "ấp", "ấp bài", "lá ấp", "cây ấp",
            "Không", "Không thấy", "Lá không", "Con không", "không", "không thấy", "lá không", "con không",
            "Mười bồi", "10 bồi", "Mười bồ", "10 bồ", "Mười đầm", "10 đầm", "Mười già", "10 già",
            "Mười át", "10 át", "Mười xì", "10 xì", "Mười quy", "10 quy", "Mười ka", "10 ka", "Mười không", "10 không",
            "mười bồi", "mười bồ", "mười đầm", "mười già", "mười không",
            "Năm mười", "Sáu mười", "Bảy mười", "Tám mười", "Chín mười", "Hai mười", "Ba mười", "Bốn mười"
        ]
        let customWords = VietnameseCardVoiceParser.getAllCustomKeywords()
        for word in customWords {
            if !list.contains(word) {
                list.append(word)
            }
        }
        return list
    }
    
    private var routeChangeObserver: NSObjectProtocol?
    
    public init() {
        updateAudioInputDevice()
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateAudioInputDevice()
        }
        NotificationCenter.default.addObserver(forName: .licenseLost, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.isRecording else { return }
            self.stopRecording(callEndAudio: false)
        }
        prepareVietnameseCustomLMIfSupported()
    }
    
    /// Biên dịch Custom Language Model tiếng Việt on-device (iOS 17+) ưu tiên cực mạnh 15 lá bài và cụm "mười bồi"
    private func prepareVietnameseCustomLMIfSupported() {
        guard #available(iOS 17, *) else {
            DispatchQueue.main.async {
                self.customLMStatus = "🍎 Apple tiêu chuẩn (iOS < 17)"
            }
            return
        }
        guard let recognizer = speechRecognizer, recognizer.supportsOnDeviceRecognition else {
            DispatchQueue.main.async {
                self.customLMStatus = "🍎 Apple tiêu chuẩn (chưa có gói vi-VN on-device)"
            }
            return
        }
        DispatchQueue.main.async {
            self.customLMStatus = "⏳ Đang nạp Custom LM tiếng Việt..."
        }
        
        Task.detached(priority: .utility) { [weak self] in
            guard let self = self else { return }
            do {
                let data = SFCustomLanguageModelData(
                    locale: Locale(identifier: "vi-VN"),
                    identifier: "com.trantuan.cardgame.voice.vi",
                    version: "1.1"
                ) {
                    SFCustomLanguageModelData.PhraseCount(phrase: "mười bồi", count: 500)
                    SFCustomLanguageModelData.PhraseCount(phrase: "mười bồ", count: 250)
                    SFCustomLanguageModelData.PhraseCount(phrase: "mười đầm", count: 350)
                    SFCustomLanguageModelData.PhraseCount(phrase: "mười già", count: 350)
                    SFCustomLanguageModelData.PhraseCount(phrase: "mười át", count: 250)
                    SFCustomLanguageModelData.PhraseCount(phrase: "mười xì", count: 250)
                    SFCustomLanguageModelData.PhraseCount(phrase: "mười không", count: 350)
                    SFCustomLanguageModelData.PhraseCount(phrase: "bồi", count: 500)
                    SFCustomLanguageModelData.PhraseCount(phrase: "đầm", count: 400)
                    SFCustomLanguageModelData.PhraseCount(phrase: "già", count: 400)
                    SFCustomLanguageModelData.PhraseCount(phrase: "mười", count: 500)
                    SFCustomLanguageModelData.PhraseCount(phrase: "không", count: 350)
                    SFCustomLanguageModelData.PhraseCount(phrase: "năm mười bảy", count: 400)
                    SFCustomLanguageModelData.PhraseCount(phrase: "một mười bảy", count: 400)
                    SFCustomLanguageModelData.PhraseCount(phrase: "một mười bảy mười bồi", count: 400)
                    SFCustomLanguageModelData.PhraseCountsFromTemplates(
                        classes: [
                            "card": ["một", "hai", "ba", "bốn", "năm", "sáu", "bảy", "tám", "chín", "mười", "bồi", "đầm", "già", "át", "xì", "không", "úp", "ốp", "bỏ"],
                            "face": ["bồi", "đầm", "già", "át", "xì", "không"],
                            "num": ["một", "hai", "ba", "bốn", "năm", "sáu", "bảy", "tám", "chín", "mười"]
                        ]
                    ) {
                        SFCustomLanguageModelData.TemplatePhraseCountGenerator.Template("<card>", count: 200)
                        SFCustomLanguageModelData.TemplatePhraseCountGenerator.Template("mười <face>", count: 450)
                        SFCustomLanguageModelData.TemplatePhraseCountGenerator.Template("<num> mười <card>", count: 300)
                        SFCustomLanguageModelData.TemplatePhraseCountGenerator.Template("<card> <card>", count: 200)
                    }
                }
                
                let fm = FileManager.default
                let cacheDir = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
                let lmDir = cacheDir.appendingPathComponent("CardGameCustomLM_v1_1", isDirectory: true)
                try? fm.createDirectory(at: lmDir, withIntermediateDirectories: true)
                
                let trainingURL = lmDir.appendingPathComponent("card_training_vi.bin")
                let compiledModelURL = lmDir.appendingPathComponent("CustomLanguageModel")
                let compiledVocabURL = lmDir.appendingPathComponent("CustomVocabulary")
                
                if fm.fileExists(atPath: trainingURL.path) {
                    try? fm.removeItem(at: trainingURL)
                }
                try await data.export(to: trainingURL)
                
                let config = SFSpeechLanguageModel.Configuration(
                    languageModel: compiledModelURL,
                    vocabulary: compiledVocabURL
                )
                
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    SFSpeechLanguageModel.prepareCustomLanguageModel(
                        for: trainingURL,
                        configuration: config,
                        ignoresCache: false
                    ) { error in
                        if let error = error {
                            continuation.resume(throwing: error)
                        } else {
                            continuation.resume(returning: ())
                        }
                    }
                }
                
                DispatchQueue.main.async {
                    self.customLMConfigBox = config
                    self.isCustomLMDisabledByError = false
                    self.customLMStatus = "🟢 Apple + Custom LM (Chống ghép số)"
                }
            } catch {
                DispatchQueue.main.async {
                    self.customLMConfigBox = nil
                    self.customLMStatus = "🍎 Apple tiêu chuẩn (Custom LM không khả dụng)"
                }
            }
        }
    }
    
    /// Cấu hình chung cho mọi Apple Speech request: .search + tắt dấu câu + contextualStrings + Custom LM (iOS 17+)
    private func configureRecognitionRequest(_ request: SFSpeechAudioBufferRecognitionRequest) {
        request.shouldReportPartialResults = true
        request.taskHint = .search
        if #available(iOS 16, *) {
            request.addsPunctuation = false
        }
        request.contextualStrings = Self.getContextualStrings()
        if #available(iOS 17, *),
           !isCustomLMDisabledByError,
           let cfg = customLMConfigBox as? SFSpeechLanguageModel.Configuration,
           speechRecognizer?.supportsOnDeviceRecognition == true {
            request.requiresOnDeviceRecognition = true
            request.customizedLanguageModel = cfg
        }
    }
    
    /// Đánh dấu chờ khoảng lặng thật (>= 0.16s) sau khi vừa chốt lá 10 để tách ngữ cảnh an toàn (không cắt giữa lúc đang nói!)
    public func armSilenceBreakAfterTen() {
        lock.lock()
        pendingBreakAfterTen = true
        lock.unlock()
    }
    
    public func cancelSilenceBreakAfterTen() {
        lock.lock()
        pendingBreakAfterTen = false
        lock.unlock()
    }
    
    /// Kiểm tra danh sách giả thuyết phụ (N-best transcriptions & alternativeSubstrings) khi Apple vừa biến đuôi "10" -> "14"/"11"
    private func resolveTranscriptionWithAlternatives(
        from result: SFSpeechRecognitionResult,
        previousText: String
    ) -> (text: String, segments: [SFTranscriptionSegment], altNote: String?) {
        let best = result.bestTranscription
        let bestText = best.formattedString
        let prevTrim = previousText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let bestTrim = bestText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        
        let faceKeywords = ["bồi", "bồ", "bùi", "bồn", "bổi", "đầm", "già"]
        let mutatedTenTo14Or11 = (prevTrim.hasSuffix("10") || prevTrim.hasSuffix("mười")) &&
                                 (bestTrim.hasSuffix("14") || bestTrim.hasSuffix("11"))
        
        var altSummaries: [String] = []
        if result.transcriptions.count > 1 {
            for alt in result.transcriptions.dropFirst().prefix(4) {
                let altStr = alt.formattedString
                altSummaries.append("\"\(altStr)\"")
                if mutatedTenTo14Or11 {
                    let lowerAlt = altStr.lowercased()
                    if faceKeywords.contains(where: { lowerAlt.contains($0) }) {
                        return (altStr, alt.segments, "🎯 [CHỌN PHƯƠNG ÁN PHỤ]: Apple=\"\(bestText)\" ➔ Chọn=\"\(altStr)\"")
                    }
                }
            }
        }
        
        if let lastSeg = best.segments.last, !lastSeg.alternativeSubstrings.isEmpty {
            let subs = lastSeg.alternativeSubstrings.prefix(4)
            if mutatedTenTo14Or11,
               let faceMatch = subs.first(where: { sub in faceKeywords.contains(where: { sub.lowercased().contains($0) }) }) {
                let prefixPart: String
                if bestText.hasSuffix("14") || bestText.hasSuffix("11") {
                    prefixPart = String(bestText.dropLast(2)) + "10 " + faceMatch
                } else {
                    prefixPart = bestText + " " + faceMatch
                }
                return (prefixPart, best.segments, "🎯 [PHỤ ÂM PHỤ]: Apple=\"\(bestText)\" ➔ Chọn=\"\(prefixPart)\"")
            }
            altSummaries.append("seg[\(lastSeg.substring) ➔ \(subs.joined(separator: ", "))]")
        }
        
        let note = altSummaries.isEmpty ? nil : "🔎 [Gợi ý phụ Apple]: \(altSummaries.joined(separator: " | "))"
        return (bestText, best.segments, note)
    }
    
    /// Xử lý kết quả nhận diện hợp nhất cho cả task chính, task restart, và task tách sau khoảng lặng
    private func handleRecognitionResult(
        _ result: SFSpeechRecognitionResult,
        tag: String,
        targetSessionID: UUID,
        targetTaskID: UUID,
        targetSegmentID: Int,
        onResult: @escaping (String, Int) -> Void
    ) {
        let previousText = self.lastSpokenText
        let resolved = resolveTranscriptionWithAlternatives(from: result, previousText: previousText)
        let text = resolved.text
        let segments = resolved.segments
        
        self.packetIndex += 1
        let pIdx = self.packetIndex
        self.lastSpokenText = text
        
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let timeStr = formatter.string(from: Date())
        
        var logItem = "[\(timeStr)] 🎙️ Gói #\(pIdx)\(tag): \"\(text)\""
        if let altNote = resolved.altNote {
            logItem += "\n  \(altNote)"
        }
        if !previousText.isEmpty && previousText != text {
            if !text.hasPrefix(previousText) {
                logItem += "\n  🛡️ [ĐÃ CHỐT - BỎ QUA APPLE SỬA]: Trước: \"\(previousText)\" ➔ Sau: \"\(text)\""
            } else {
                let added = String(text.dropFirst(previousText.count)).trimmingCharacters(in: .whitespaces)
                if !added.isEmpty {
                    logItem += "\n  ➕ [TỪ NỐI THÊM]: \"+\(added)\""
                }
            }
        }
        
        for s in segments {
            let startFmt = String(format: "%.2fs", s.timestamp)
            let endFmt = String(format: "%.2fs", s.timestamp + s.duration)
            let confFmt = String(format: "%.0f%%", s.confidence * 100)
            logItem += "\n  • \"\(s.substring)\" [\(startFmt) - \(endFmt), tin cậy: \(confFmt)]"
        }
        
        DispatchQueue.main.async {
            guard self.sessionID == targetSessionID, self.currentTaskID == targetTaskID, self.isRecording else { return }
            self.recognizedText = text
            self.voiceLogs.append(logItem)
            if self.voiceLogs.count > 200 {
                self.voiceLogs.removeFirst(self.voiceLogs.count - 200)
            }
            onResult(text, targetSegmentID)
        }
    }
    
    deinit {
        if let observer = routeChangeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }
    
    public func updateAudioInputDevice() {
        let audioSession = AVAudioSession.sharedInstance()
        let currentInputs = audioSession.currentRoute.inputs
        if let primary = currentInputs.first {
            let portType = primary.portType
            let isBT = (portType == .bluetoothHFP || portType == .bluetoothA2DP || portType == .bluetoothLE)
            let icon = isBT ? "🎧" : "📱"
            DispatchQueue.main.async {
                self.isBluetoothInput = isBT
                self.currentInputDeviceName = "\(icon) \(primary.portName)"
            }
        } else if let available = audioSession.availableInputs?.first {
            let portType = available.portType
            let isBT = (portType == .bluetoothHFP || portType == .bluetoothA2DP || portType == .bluetoothLE)
            let icon = isBT ? "🎧" : "📱"
            DispatchQueue.main.async {
                self.isBluetoothInput = isBT
                self.currentInputDeviceName = "\(icon) \(available.portName)"
            }
        } else {
            DispatchQueue.main.async {
                self.isBluetoothInput = false
                self.currentInputDeviceName = "📱 Micro thân máy"
            }
        }
    }
    
    public func requestAuthorization(completion: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { authStatus in
            DispatchQueue.main.async {
                switch authStatus {
                case .authorized:
                    AVAudioSession.sharedInstance().requestRecordPermission { granted in
                        DispatchQueue.main.async {
                            completion(granted)
                        }
                    }
                default:
                    completion(false)
                }
            }
        }
    }
    
    public func startRecording(onResult: @escaping (String) -> Void, onError: ((String) -> Void)? = nil) {
        startRecording(onResult: { text, _ in onResult(text) }, onError: onError)
    }
    
    private func stopHardwareSynchronously() {
        lock.lock()
        isAcceptingAudio = false
        isSwitchingRequest = false
        pendingBreakAfterTen = false
        stagingBuffers.removeAll()
        activeRequest = nil
        lock.unlock()
        
        if let engine = self.audioEngine {
            if isTapInstalled {
                _ = ObjcTryCatch({
                    engine.inputNode.removeTap(onBus: 0)
                }, nil)
                self.isTapInstalled = false
            }
            if engine.isRunning {
                engine.stop()
            }
            self.audioEngine = nil
        }
        self.recognitionRequest?.endAudio()
        self.recognitionRequest = nil
        self.recognitionTask?.cancel()
        self.recognitionTask = nil
    }

    public func startRecording(onResult: @escaping (String, Int) -> Void, onError: ((String) -> Void)? = nil) {
        // Kiểm tra bản quyền giọng nói trước khi khởi động microphone
        LicenseService.shared.checkLicenseOffline()
        guard LicenseService.shared.isVoiceUnlocked else {
            let msg = "Chức năng giọng nói chưa được kích hoạt bản quyền."
            self.errorMessage = msg
            onError?(msg)
            return
        }

        // Kiểm tra quyền ghi âm trước khi gọi AudioSession
        let audioSession = AVAudioSession.sharedInstance()
        if audioSession.recordPermission == .denied {
            let msg = "Quyền micro bị từ chối. Vui lòng bật Micro trong Cài đặt iPhone để nói bài."
            self.errorMessage = msg
            onError?(msg)
            return
        }

        // Dừng phần cứng đồng bộ an toàn, không kích hoạt deactivation race condition
        stopHardwareSynchronously()
        
        guard let speechRecognizer = speechRecognizer, speechRecognizer.isAvailable else {
            let msg = "Nhận diện giọng nói tiếng Việt hiện không khả dụng trên thiết bị."
            self.errorMessage = msg
            onError?(msg)
            return
        }
        
        let newSessionID = UUID()
        self.sessionID = newSessionID
        let initialTaskID = UUID()
        self.currentTaskID = initialTaskID
        self.segmentID = 1
        let initialSegmentID = self.segmentID
        self.currentOnResult = onResult
        
        do {
            try audioSession.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetooth])
            try? audioSession.setPreferredSampleRate(16000.0)
            try? audioSession.setPreferredIOBufferDuration(0.005)
            
            // Prefer Bluetooth microphone if connected
            if let availableInputs = audioSession.availableInputs {
                let bluetoothInput = availableInputs.first(where: {
                    $0.portType == .bluetoothHFP || $0.portType == .bluetoothLE
                })
                if let bluetoothInput = bluetoothInput {
                    try? audioSession.setPreferredInput(bluetoothInput)
                }
            }
            
            do {
                try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
            } catch {
                // Thử lại 1 lần nếu AudioSession đang bận chuyển trạng thái
                usleep(50000)
                try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
            }
            self.updateAudioInputDevice()
            
            let recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
            self.recognitionRequest = recognitionRequest
            self.configureRecognitionRequest(recognitionRequest)
            
            // Re-instantiate fresh AVAudioEngine per recording session
            let engine = AVAudioEngine()
            self.audioEngine = engine
            
            let inputNode = engine.inputNode
            let recordingFormat = inputNode.outputFormat(forBus: 0)
            
            guard recordingFormat.sampleRate > 0 else {
                let msg = "Lỗi âm thanh: Không tìm thấy thiết bị thu âm hợp lệ."
                self.errorMessage = msg
                onError?(msg)
                stopRecording()
                return
            }
            
            var recognitionTaskError: NSError? = nil
            var createdTask: SFSpeechRecognitionTask? = nil
            let usedCustomLM = (self.customLMConfigBox != nil && !self.isCustomLMDisabledByError)
            
            let success = ObjcTryCatch({
                createdTask = speechRecognizer.recognitionTask(with: recognitionRequest) { [weak self] result, error in
                    guard let self = self else { return }
                    
                    // Ignore stale results from past sessions or superseded tasks
                    guard self.sessionID == newSessionID, self.currentTaskID == initialTaskID else { return }
                    
                    if let result = result {
                        self.handleRecognitionResult(
                            result,
                            tag: usedCustomLM ? " [LM]" : "",
                            targetSessionID: newSessionID,
                            targetTaskID: initialTaskID,
                            targetSegmentID: initialSegmentID,
                            onResult: onResult
                        )
                    }
                    
                    let isFinal = result?.isFinal ?? false
                    let transientCodes: Set<Int> = [203, 1110, 1100, 1101, 1107]
                    if let error = error {
                        let nsError = error as NSError
                        // Nếu Custom LM on-device gặp lỗi asset/cache, tự động hạ về Apple Speech tiêu chuẩn và chạy tiếp không gián đoạn
                        if usedCustomLM && !self.isCustomLMDisabledByError && self.sessionID == newSessionID && self.isRecording {
                            let lower = error.localizedDescription.lowercased()
                            if lower.contains("asset") || lower.contains("model") || lower.contains("cache") || lower.contains("local") || lower.contains("language") {
                                self.isCustomLMDisabledByError = true
                                DispatchQueue.main.async {
                                    self.customLMStatus = "🍎 Apple tiêu chuẩn (fallback tự động)"
                                }
                                self.restartRecognitionTask(newSessionID: newSessionID, onResult: onResult)
                                return
                            }
                        }
                        // Non-fatal transient completion or silent segment error
                        if self.sessionID == newSessionID && self.isRecording && transientCodes.contains(nsError.code) {
                            self.restartRecognitionTask(newSessionID: newSessionID, onResult: onResult)
                            return
                        }
                        
                        // Task aborted or fatal failure
                        self.lock.lock()
                        self.isAcceptingAudio = false
                        self.pendingBreakAfterTen = false
                        self.activeRequest = nil
                        self.lock.unlock()
                        
                        let localized = error.localizedDescription
                        let friendlyMsg: String
                        if localized.contains("Asset") || localized.contains("model") || localized.contains("cache") {
                            friendlyMsg = "⚠️ iOS chưa hoàn tất biên dịch model tiếng Việt. Vui lòng thử lại sau."
                        } else {
                            friendlyMsg = "⚠️ Giọng nói gián đoạn: \(localized)"
                        }
                        
                        DispatchQueue.main.async {
                            guard self.sessionID == newSessionID else { return }
                            self.errorMessage = friendlyMsg
                            onError?(friendlyMsg)
                            self.stopRecording(callEndAudio: false)
                        }
                    } else if isFinal {
                        // Natural phrase completion: seamlessly continue listening for next cards!
                        DispatchQueue.main.async {
                            guard self.sessionID == newSessionID, self.isRecording else { return }
                            self.restartRecognitionTask(newSessionID: newSessionID, onResult: onResult)
                        }
                    }
                }
            }, &recognitionTaskError)
            
            guard success, let task = createdTask else {
                let reason = recognitionTaskError?.localizedDescription ?? "Hệ thống nhận diện giọng nói không khởi động được (model on-device chưa sẵn sàng)."
                let msg = "⚠️ \(reason)"
                DispatchQueue.main.async {
                    self.errorMessage = msg
                    onError?(msg)
                }
                stopRecording(callEndAudio: false)
                return
            }
            self.recognitionTask = task

            // Thread-safe audio tap: wrapped in ObjcTryCatch to prevent crash on late buffer delivery
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self] buffer, _ in
                guard let self = self else { return }
                
                let now = CACurrentMediaTime()
                var currentRms: Float = 0.0
                if let channelData = buffer.floatChannelData?[0] {
                    let frameLength = Int(buffer.frameLength)
                    if frameLength > 0 {
                        var sum: Float = 0.0
                        for i in 0..<frameLength {
                            let sample = channelData[i]
                            sum += sample * sample
                        }
                        currentRms = sqrt(sum / Float(frameLength))
                    }
                }
                
                // Throttled UI RMS update (~12 FPS)
                if now - self.lastRmsUpdateTime > 0.08 {
                    self.lastRmsUpdateTime = now
                    let rmsForUI = currentRms
                    DispatchQueue.main.async {
                        guard self.isRecording else { return }
                        self.audioLevel = rmsForUI
                        if rmsForUI > 0.08 {
                            self.clarityStatus = "🟢 Nghe rất rõ ▂▃▅"
                            self.clarityColor = "green"
                        } else if rmsForUI > 0.02 {
                            self.clarityStatus = "🟡 Hơi nhỏ ▂_ _"
                            self.clarityColor = "yellow"
                        } else {
                            self.clarityStatus = "⚪ Đang chờ tiếng..."
                            self.clarityColor = "gray"
                        }
                    }
                }
                
                var shouldTriggerSilenceBreak = false
                self.lock.lock()
                if currentRms > 0.015 {
                    self.lastSpeechAudioTime = now
                } else if self.pendingBreakAfterTen && !self.isSwitchingRequest && (now - self.lastSpeechAudioTime) >= 0.16 {
                    self.pendingBreakAfterTen = false
                    shouldTriggerSilenceBreak = true
                }
                
                if self.isAcceptingAudio {
                    if self.isSwitchingRequest {
                        if self.stagingBuffers.count < 16, let copied = self.copyAudioBuffer(buffer) {
                            self.stagingBuffers.append(copied)
                        }
                    } else if let request = self.activeRequest {
                        _ = ObjcTryCatch({
                            request.append(buffer)
                        }, nil)
                    }
                }
                self.lock.unlock()
                
                if shouldTriggerSilenceBreak {
                    self.startFreshPhraseAfterTen()
                }
            }
            self.isTapInstalled = true
            
            engine.prepare()
            try engine.start()
            
            // Enable buffer acceptance only after engine successfully starts
            self.lock.lock()
            self.isAcceptingAudio = true
            self.pendingBreakAfterTen = false
            self.lastSpeechAudioTime = CACurrentMediaTime()
            self.activeRequest = recognitionRequest
            self.lock.unlock()
            
            DispatchQueue.main.async {
                self.isRecording = true
                self.errorMessage = nil
            }
            
        } catch {
            let msg = "Lỗi âm thanh: \(error.localizedDescription)"
            DispatchQueue.main.async {
                self.errorMessage = msg
                onError?(msg)
                self.stopRecording(callEndAudio: false)
            }
        }
    }
    
    private func restartRecognitionTask(newSessionID: UUID, onResult: @escaping (String, Int) -> Void) {
        guard self.sessionID == newSessionID && self.isRecording else { return }
        guard let speechRecognizer = self.speechRecognizer, speechRecognizer.isAvailable else { return }
        
        // Step 1: Cleanly finish old request & cancel old task
        self.lock.lock()
        self.activeRequest = nil
        self.lock.unlock()
        self.recognitionRequest?.endAudio()
        self.recognitionTask = nil
        self.recognitionRequest = nil
        
        let newTaskID = UUID()
        self.currentTaskID = newTaskID
        
        self.segmentID += 1
        let currentSegmentID = self.segmentID
        DispatchQueue.main.async {
            self.recognizedText = ""
        }
        
        // Wait 30ms for Apple XPC connection to release clean state
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            guard let self = self, self.sessionID == newSessionID, self.currentTaskID == newTaskID, self.isRecording else { return }
            guard let speechRecognizer = self.speechRecognizer, speechRecognizer.isAvailable else { return }
            
            let newRequest = SFSpeechAudioBufferRecognitionRequest()
            self.configureRecognitionRequest(newRequest)
            
            self.recognitionRequest = newRequest
            
            self.lock.lock()
            self.activeRequest = newRequest
            self.lock.unlock()
            
            let usedCustomLM = (self.customLMConfigBox != nil && !self.isCustomLMDisabledByError)
            var createdTask: SFSpeechRecognitionTask? = nil
            _ = ObjcTryCatch({
                createdTask = speechRecognizer.recognitionTask(with: newRequest) { [weak self] result, error in
                    guard let self = self, self.sessionID == newSessionID, self.currentTaskID == newTaskID, self.isRecording else { return }
                    if let result = result {
                        self.handleRecognitionResult(
                            result,
                            tag: usedCustomLM ? " [LM]" : "",
                            targetSessionID: newSessionID,
                            targetTaskID: newTaskID,
                            targetSegmentID: currentSegmentID,
                            onResult: onResult
                        )
                    }
                    let isFinal = result?.isFinal ?? false
                    let transientCodes: Set<Int> = [203, 1110, 1100, 1101, 1107]
                    if let error = error {
                        let nsError = error as NSError
                        if self.sessionID == newSessionID && self.currentTaskID == newTaskID && self.isRecording && transientCodes.contains(nsError.code) {
                            self.restartRecognitionTask(newSessionID: newSessionID, onResult: onResult)
                        }
                    } else if isFinal {
                        DispatchQueue.main.async {
                            guard self.sessionID == newSessionID, self.currentTaskID == newTaskID, self.isRecording else { return }
                            self.restartRecognitionTask(newSessionID: newSessionID, onResult: onResult)
                        }
                    }
                }
            }, nil)
            self.recognitionTask = createdTask
        }
    }
    
    /// Tạo bản sao an toàn buffer âm thanh CoreAudio khi đang chuyển request (staging buffer 0ms)
    private func copyAudioBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let channelCount = Int(buffer.format.channelCount)
        let frameCount = Int(buffer.frameLength)
        if let src = buffer.floatChannelData, let dst = copy.floatChannelData {
            for ch in 0..<channelCount {
                memcpy(dst[ch], src[ch], frameCount * MemoryLayout<Float>.size)
            }
        }
        return copy
    }

    /// Tách nhanh ngữ cảnh Apple Speech ngay sau khi chốt lá 10 ("mười") kèm staging buffer không rơi khung âm:
    /// Ngăn Apple ghép "10 + bồi" thành "11" (A) hoặc "14" (4), và ngăn ghép "5 + 10 + 7" thành "57".
    public func startFreshPhraseAfterTen() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self,
                  self.isRecording,
                  let onResult = self.currentOnResult,
                  let speechRecognizer = self.speechRecognizer,
                  speechRecognizer.isAvailable else { return }

            let now = CACurrentMediaTime()
            guard now - self.lastPhraseBreakTime >= 0.35 else { return }
            self.lastPhraseBreakTime = now

            let activeSessionID = self.sessionID
            let newTaskID = UUID()
            self.currentTaskID = newTaskID
            self.segmentID += 1
            let currentSegmentID = self.segmentID
            self.lastSpokenText = ""

            // Đưa luồng audio tap sang chế độ staging buffer trong ~1-2ms chuyển đổi để không mất âm đầu từ tiếp theo
            self.lock.lock()
            let oldRequest = self.activeRequest
            self.activeRequest = nil
            self.isSwitchingRequest = true
            self.stagingBuffers.removeAll()
            self.lock.unlock()

            let oldTask = self.recognitionTask

            // Đóng gọn request cũ TRƯỚC khi mở request mới (trong khi stagingBuffers đang hứng toàn bộ khung âm)
            _ = ObjcTryCatch({
                oldRequest?.endAudio()
            }, nil)
            _ = ObjcTryCatch({
                oldTask?.cancel()
            }, nil)

            let newRequest = SFSpeechAudioBufferRecognitionRequest()
            self.configureRecognitionRequest(newRequest)

            let usedCustomLM = (self.customLMConfigBox != nil && !self.isCustomLMDisabledByError)
            var createdTask: SFSpeechRecognitionTask? = nil
            _ = ObjcTryCatch({
                createdTask = speechRecognizer.recognitionTask(with: newRequest) { [weak self] result, error in
                    guard let self = self,
                          self.sessionID == activeSessionID,
                          self.currentTaskID == newTaskID,
                          self.isRecording else { return }

                    if let result = result {
                        self.handleRecognitionResult(
                            result,
                            tag: usedCustomLM ? " [Tách lặng sau 10 + LM]" : " [Tách lặng sau 10]",
                            targetSessionID: activeSessionID,
                            targetTaskID: newTaskID,
                            targetSegmentID: currentSegmentID,
                            onResult: onResult
                        )
                    }

                    let isFinal = result?.isFinal ?? false
                    let transientCodes: Set<Int> = [203, 1110, 1100, 1101, 1107]
                    if let error = error {
                        let nsError = error as NSError
                        if self.sessionID == activeSessionID && self.currentTaskID == newTaskID && self.isRecording && transientCodes.contains(nsError.code) {
                            self.restartRecognitionTask(newSessionID: activeSessionID, onResult: onResult)
                        }
                    } else if isFinal {
                        DispatchQueue.main.async {
                            guard self.sessionID == activeSessionID, self.currentTaskID == newTaskID, self.isRecording else { return }
                            self.restartRecognitionTask(newSessionID: activeSessionID, onResult: onResult)
                        }
                    }
                }
            }, nil)

            self.recognitionRequest = newRequest
            self.recognitionTask = createdTask

            // Gắn request mới & xả toàn bộ buffer âm thanh vừa đệm trong lúc chuyển đổi theo đúng thứ tự
            self.lock.lock()
            let buffered = self.stagingBuffers
            self.stagingBuffers.removeAll()
            self.isSwitchingRequest = false
            self.activeRequest = newRequest
            for buf in buffered {
                _ = ObjcTryCatch({
                    newRequest.append(buf)
                }, nil)
            }
            self.lock.unlock()
        }
    }

    public func commitCurrentSegment() {
        // Ghi âm liên tục, mượt mà: không ngắt hủy recognition task để đảm bảo không bị giật/khựng âm thanh
    }
    
    public func resetSegment() {
        // Ghi âm liên tục, mượt mà: không ngắt hủy recognition task
    }
    
    public func stopRecording(callEndAudio: Bool = true) {
        self.currentOnResult = nil
        // Step 1: Immediately cut off buffer delivery under lock
        lock.lock()
        isAcceptingAudio = false
        isSwitchingRequest = false
        pendingBreakAfterTen = false
        stagingBuffers.removeAll()
        let requestToClean = activeRequest
        activeRequest = nil
        lock.unlock()
        
        // Invalidate session ID so background handlers drop trailing events
        let currentDeadSessionID = UUID()
        sessionID = currentDeadSessionID
        
        // Instant 0ms UI update on main thread
        DispatchQueue.main.async {
            self.isRecording = false
            self.audioLevel = 0.0
            self.clarityStatus = "⚪ Sẵn sàng"
            self.clarityColor = "gray"
        }
        
        let engineToStop = self.audioEngine
        let wasTapInstalled = self.isTapInstalled
        let taskToCancel = self.recognitionTask
        let req = self.recognitionRequest ?? requestToClean
        
        self.audioEngine = nil
        self.isTapInstalled = false
        self.recognitionRequest = nil
        self.recognitionTask = nil
        
        // Perform hardware teardown on background queue to ensure 0ms UI latency
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // Step 2: Remove tap first while engine is still valid, then stop engine
            if let engine = engineToStop {
                if wasTapInstalled {
                    _ = ObjcTryCatch({
                        engine.inputNode.removeTap(onBus: 0)
                    }, nil)
                }
                if engine.isRunning {
                    engine.stop()
                }
            }
            
            // Step 3: Only call endAudio() if stopping normally (NOT when task already errored or completed)
            if callEndAudio {
                _ = ObjcTryCatch({
                    req?.endAudio()
                }, nil)
            }
            
            // Step 4: Safely cancel recognition task if still active
            _ = ObjcTryCatch({
                taskToCancel?.cancel()
            }, nil)
            
            // Step 5: Deactivate audio session to return hardware to normal state ONLY if no new session has started
            if self?.sessionID == currentDeadSessionID {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }
}
