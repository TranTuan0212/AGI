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
    
    // Ring Buffer 0.45s kèm mức RMS từng khung để tìm đáy thung lũng âm tiết (Syllable Valley) khi khóa ngữ cảnh sau lá 10
    private struct AudioFrameRecord {
        let buffer: AVAudioPCMBuffer
        let rms: Float
        let timestamp: CFTimeInterval
        let durationSec: Double
    }
    private var recentAudioRing: [AudioFrameRecord] = []
    private var recentAudioRingDuration: Double = 0.0
    private let maxRingDurationSec: Double = 0.45
    private var pendingBreakAfterTen: Bool = false
    private var lastSpeechAudioTime: CFTimeInterval = 0
    
    // Adaptive 1-Shot Syllable-Valley Silence Stretcher (hiệu chỉnh cho mode: .voiceChat có chống ồn phần cứng + AGC):
    // Tự phát hiện đáy trũng âm tiết (~30ms) ngay cả khi đọc nhanh, bơm thầm lặng đúng 1 lần/chữ (0.40s nền -88 dBFS)
    // và giới hạn trần tối đa 2 lần chưa được Apple phản hồi để tuyệt đối không bao giờ bơm nhồi gây đơ hàng đợi!
    private var noiseFloorRms: Float = 0.0030
    private var inSyllable: Bool = false
    private var syllableDurationSec: Double = 0.0
    private var syllablePeakRms: Float = 0.0
    private var valleyDurationSec: Double = 0.0
    private var lastSilenceInjectTime: CFTimeInterval = 0.0
    private var silenceInjectionsSinceLastPacket: Int = 0
    private var unackedSilenceInjections: Int = 0
    private let maxUnackedSilenceInjections: Int = 2
    private var peakRmsSinceLastPacket: Float = 0.0
    private var cachedSilenceChunks: [AVAudioPCMBuffer] = []
    private var cachedSilenceSampleRate: Double = 0.0
    private var cachedSilenceChannelCount: AVAudioChannelCount = 0
    private let injectedSilenceChunkCount: Int = 8       // 8 x 50ms = 0.40s im lặng thầm lặng (gọn, không nghẽn hàng đợi Apple)
    private let injectedSilenceChunkSec: Double = 0.050
    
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
    }
    
    /// Cấu hình chung cho mọi Apple Speech request: .dictation + bật dấu câu tự động (kết hợp bơm im lặng đáy âm tiết) + contextualStrings
    private func configureRecognitionRequest(_ request: SFSpeechAudioBufferRecognitionRequest) {
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if #available(iOS 16, *) {
            request.addsPunctuation = true
        }
        request.contextualStrings = Self.getContextualStrings()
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
        let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",.:;?!"))
        let prevTrim = previousText.trimmingCharacters(in: trimSet).lowercased()
        let bestTrim = bestText.trimmingCharacters(in: trimSet).lowercased()
        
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
                let cleanedBest = bestText.trimmingCharacters(in: trimSet)
                let prefixPart: String
                if cleanedBest.hasSuffix("14") || cleanedBest.hasSuffix("11") {
                    prefixPart = String(cleanedBest.dropLast(2)) + "10, " + faceMatch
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
        
        self.lock.lock()
        let injectedCount = self.silenceInjectionsSinceLastPacket
        self.silenceInjectionsSinceLastPacket = 0
        if text != previousText {
            self.unackedSilenceInjections = 0
        }
        let peakRms = self.peakRmsSinceLastPacket
        self.peakRmsSinceLastPacket = 0.0
        let floorRms = self.noiseFloorRms
        self.lock.unlock()
        let metricsTag = String(format: " [rms=%.4f nền=%.4f bơm=x%d]", peakRms, floorRms, injectedCount)
        
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let timeStr = formatter.string(from: Date())
        
        var logItem = "[\(timeStr)] 🎙️ Gói #\(pIdx)\(tag)\(metricsTag): \"\(text)\""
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
        recentAudioRing.removeAll()
        recentAudioRingDuration = 0.0
        resetSilenceStretcherLocked(resetNoiseFloor: true)
        cachedSilenceChunks.removeAll()
        cachedSilenceSampleRate = 0.0
        cachedSilenceChannelCount = 0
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
            // Bật chống ồn phần cứng 3-mic + AGC của iOS (.voiceChat) để nhạy đều trên mọi máy (13, 14 Pro Max) cả ở nơi ồn
            try audioSession.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetooth])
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
            
            let success = ObjcTryCatch({
                createdTask = speechRecognizer.recognitionTask(with: recognitionRequest) { [weak self] result, error in
                    guard let self = self else { return }
                    
                    // Ignore stale results from past sessions or superseded tasks
                    guard self.sessionID == newSessionID, self.currentTaskID == initialTaskID else { return }
                    
                    if let result = result {
                        self.handleRecognitionResult(
                            result,
                            tag: "",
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
                
                let frameDuration = Double(buffer.frameLength) / max(1.0, buffer.format.sampleRate)
                
                self.lock.lock()
                if currentRms > self.peakRmsSinceLastPacket {
                    self.peakRmsSinceLastPacket = currentRms
                }
                if currentRms > max(Float(0.012), self.noiseFloorRms * 3.0) {
                    self.lastSpeechAudioTime = now
                }
                
                if self.isAcceptingAudio {
                    if self.isSwitchingRequest {
                        if self.stagingBuffers.count < 24, let copied = self.copyAudioBuffer(buffer) {
                            self.stagingBuffers.append(copied)
                        }
                    } else if let request = self.activeRequest {
                        if let copied = self.copyAudioBuffer(buffer) {
                            self.recentAudioRing.append(
                                AudioFrameRecord(buffer: copied, rms: currentRms, timestamp: now, durationSec: frameDuration)
                            )
                            self.recentAudioRingDuration += frameDuration
                            while self.recentAudioRingDuration > self.maxRingDurationSec && self.recentAudioRing.count > 1 {
                                let dropped = self.recentAudioRing.removeFirst()
                                self.recentAudioRingDuration -= dropped.durationSec
                            }
                        }
                        self.appendBufferWithSilentCommaStretcherLocked(buffer, to: request, bufferEndTime: now)
                    }
                }
                self.lock.unlock()
            }
            self.isTapInstalled = true
            
            engine.prepare()
            try engine.start()
            
            // Enable buffer acceptance only after engine successfully starts
            self.lock.lock()
            self.isAcceptingAudio = true
            self.pendingBreakAfterTen = false
            self.recentAudioRing.removeAll()
            self.recentAudioRingDuration = 0.0
            self.resetSilenceStretcherLocked(resetNoiseFloor: true)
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
        DispatchQueue.main.async { [weak self] in
            guard let self = self, self.sessionID == newSessionID && self.isRecording else { return }
            guard let speechRecognizer = self.speechRecognizer, speechRecognizer.isAvailable else { return }
            
            // Step 1: Chuyển audio tap sang stagingBuffers 0ms để không mất 1ms âm thanh nào khi restart do isFinal
            self.lock.lock()
            let oldRequest = self.activeRequest
            self.activeRequest = nil
            self.isSwitchingRequest = true
            self.stagingBuffers.removeAll()
            self.recentAudioRing.removeAll(keepingCapacity: true)
            self.recentAudioRingDuration = 0.0
            self.resetSilenceStretcherLocked(resetNoiseFloor: false)
            self.lock.unlock()
            
            let oldTask = self.recognitionTask
            self.recognitionRequest = nil
            self.recognitionTask = nil
            _ = ObjcTryCatch({
                oldRequest?.endAudio()
            }, nil)
            _ = ObjcTryCatch({
                oldTask?.cancel()
            }, nil)
            
            let newTaskID = UUID()
            self.currentTaskID = newTaskID
            self.segmentID += 1
            let currentSegmentID = self.segmentID
            self.lastSpokenText = ""
            self.recognizedText = ""
            
            // Đợi 20ms để XPC Apple nhả sạch phiên cũ (toàn bộ tiếng nói trong 20ms đã được giữ an toàn trong stagingBuffers)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
                guard let self = self, self.sessionID == newSessionID, self.currentTaskID == newTaskID, self.isRecording else { return }
                guard let speechRecognizer = self.speechRecognizer, speechRecognizer.isAvailable else { return }
                
                let newRequest = SFSpeechAudioBufferRecognitionRequest()
                self.configureRecognitionRequest(newRequest)
                
                var createdTask: SFSpeechRecognitionTask? = nil
                _ = ObjcTryCatch({
                    createdTask = speechRecognizer.recognitionTask(with: newRequest) { [weak self] result, error in
                        guard let self = self, self.sessionID == newSessionID, self.currentTaskID == newTaskID, self.isRecording else { return }
                        if let result = result {
                            self.handleRecognitionResult(
                                result,
                                tag: " [Câu mới]",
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
                
                self.recognitionRequest = newRequest
                self.recognitionTask = createdTask
                
                // Gắn request mới & xả toàn bộ stagingBuffers (0ms mất tiếng!)
                self.lock.lock()
                let buffered = self.stagingBuffers
                self.stagingBuffers.removeAll()
                self.isSwitchingRequest = false
                if self.isAcceptingAudio {
                    self.activeRequest = newRequest
                    for buf in buffered {
                        _ = ObjcTryCatch({
                            newRequest.append(buf)
                        }, nil)
                    }
                }
                self.lock.unlock()
            }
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

    /// Cắt bản sao một lát con [startFrame ..< startFrame + frameCount] từ buffer gốc để chèn im lặng đúng đáy âm tiết
    private func copyAudioSlice(_ buffer: AVAudioPCMBuffer, startFrame: Int, frameCount: Int) -> AVAudioPCMBuffer? {
        guard frameCount > 0,
              startFrame >= 0,
              startFrame + frameCount <= Int(buffer.frameLength),
              let slice = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(frameCount)) else {
            return nil
        }
        slice.frameLength = AVAudioFrameCount(frameCount)
        let channelCount = Int(buffer.format.channelCount)
        if let src = buffer.floatChannelData, let dst = slice.floatChannelData {
            for ch in 0..<channelCount {
                memcpy(dst[ch], src[ch].advanced(by: startFrame), frameCount * MemoryLayout<Float>.size)
            }
        }
        return slice
    }

    /// Reset trạng thái máy dò đáy âm tiết (PHẢI gọi khi đang giữ `self.lock`)
    private func resetSilenceStretcherLocked(resetNoiseFloor: Bool) {
        if resetNoiseFloor {
            noiseFloorRms = 0.0030
        }
        inSyllable = false
        syllableDurationSec = 0.0
        syllablePeakRms = 0.0
        valleyDurationSec = 0.0
        lastSilenceInjectTime = 0.0
        silenceInjectionsSinceLastPacket = 0
        unackedSilenceInjections = 0
        peakRmsSinceLastPacket = 0.0
    }

    /// Khởi tạo sẵn 10 khối im lặng giả x 50ms (= 0.50s, nhiễu nền siêu nhỏ -88 dBFS) đúng chuẩn format hiện tại của micro.
    /// Lưu ý: PHẢI được gọi khi đang giữ `self.lock`.
    private func ensureSilenceChunksLocked(matching format: AVAudioFormat) {
        guard format.sampleRate > 0, format.channelCount > 0 else { return }
        if !cachedSilenceChunks.isEmpty &&
            cachedSilenceSampleRate == format.sampleRate &&
            cachedSilenceChannelCount == format.channelCount {
            return
        }
        cachedSilenceChunks.removeAll(keepingCapacity: true)
        cachedSilenceSampleRate = format.sampleRate
        cachedSilenceChannelCount = format.channelCount
        
        let chunkFrames = max(64, AVAudioFrameCount(round(format.sampleRate * injectedSilenceChunkSec)))
        let channelCount = Int(format.channelCount)
        var seed: UInt32 = 0x12345678
        
        for _ in 0..<injectedSilenceChunkCount {
            guard let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames) else { continue }
            chunk.frameLength = chunkFrames
            if let dst = chunk.floatChannelData {
                let total = Int(chunkFrames)
                for ch in 0..<channelCount {
                    let ptr = dst[ch]
                    for i in 0..<total {
                        seed = seed &* 1664525 &+ 1013904223
                        let norm = Float(Int32(bitPattern: seed)) / Float(Int32.max)
                        ptr[i] = norm * 0.00004  // ~-88 dBFS comfort floor, hoàn toàn im lặng nhưng tự nhiên với log-mel ASR
                    }
                }
            } else if let int16Dst = chunk.int16ChannelData {
                let total = Int(chunkFrames)
                for ch in 0..<channelCount {
                    memset(int16Dst[ch], 0, total * MemoryLayout<Int16>.size)
                }
            }
            cachedSilenceChunks.append(chunk)
        }
    }

    /// Phân tích từng lát ~5ms trong buffer để tìm đúng đáy trũng âm tiết (~30ms) khi người dùng đọc nhanh,
    /// rồi đẩy buffer vào Apple Speech kèm đúng 1 lần bơm 0.40s im lặng thầm lặng cho mỗi chữ (không ảnh hưởng recentAudioRing).
    /// Ngưỡng thích ứng hiệu chỉnh cho `mode: .voiceChat` (đã bật chống ồn 3-mic + AGC phần cứng) kèm trần tối đa 2 lần chờ Apple phản hồi.
    /// Lưu ý: PHẢI được gọi khi đang giữ `self.lock`.
    private func appendBufferWithSilentCommaStretcherLocked(
        _ buffer: AVAudioPCMBuffer,
        to request: SFSpeechAudioBufferRecognitionRequest,
        bufferEndTime: CFTimeInterval
    ) {
        let totalFrames = Int(buffer.frameLength)
        let sampleRate = buffer.format.sampleRate
        guard totalFrames > 0, sampleRate > 0, let channelData = buffer.floatChannelData?[0] else {
            _ = ObjcTryCatch({
                request.append(buffer)
            }, nil)
            return
        }
        
        let totalDur = Double(totalFrames) / sampleRate
        let bufferStartTime = bufferEndTime - totalDur
        let sliceTargetFrames = max(64, Int(round(sampleRate * 0.005))) // lát ~5ms (240 @ 48kHz, 80 @ 16kHz) bắt chuẩn đáy âm tiết khi đọc nhanh
        var injectionOffsets: [Int] = []
        
        var offset = 0
        while offset < totalFrames {
            let count = min(sliceTargetFrames, totalFrames - offset)
            var sum: Float = 0.0
            for i in offset..<(offset + count) {
                let s = channelData[i]
                sum += s * s
            }
            let sliceRms = sqrt(sum / Float(count))
            let sliceDur = Double(count) / sampleRate
            let sliceEndTime = bufferStartTime + Double(offset + count) / sampleRate
            
            let speechStartThresh = max(Float(0.014), noiseFloorRms * 3.5)
            if !inSyllable {
                if sliceRms >= speechStartThresh {
                    inSyllable = true
                    syllableDurationSec = sliceDur
                    syllablePeakRms = sliceRms
                    valleyDurationSec = 0.0
                } else if sliceRms < max(Float(0.025), noiseFloorRms * 2.5) {
                    noiseFloorRms = min(0.025, max(0.0008, noiseFloorRms * 0.94 + sliceRms * 0.06))
                }
            } else {
                // Đáy im lặng thật phải tụt sát nền phòng (tối đa 10% đỉnh & <= 0.006 ở phòng êm) để KHÔNG cắt đôi đuôi "-m/-t" của Năm/Một/Tám!
                let valleyThresh = max(noiseFloorRms * 2.2, min(syllablePeakRms * 0.10, Float(0.006)))
                if sliceRms >= valleyThresh {
                    syllableDurationSec += sliceDur
                    if sliceRms > syllablePeakRms {
                        syllablePeakRms = sliceRms
                    }
                    valleyDurationSec = 0.0
                    // Không âm tiết tiếng Việt nào kéo dài ổn định > 0.55s -> nếu liên tục > 0.55s thì là nền ồn ổn định, tự nâng noiseFloor!
                    if syllableDurationSec >= 0.55 && sliceRms <= 0.045 {
                        noiseFloorRms = min(0.025, max(0.0008, noiseFloorRms * 0.85 + sliceRms * 0.15))
                        if sliceRms < max(Float(0.012), noiseFloorRms * 2.4) {
                            inSyllable = false
                            syllableDurationSec = 0.0
                            syllablePeakRms = 0.0
                            valleyDurationSec = 0.0
                        }
                    }
                } else {
                    valleyDurationSec += sliceDur
                    let peakStrongEnough = syllablePeakRms >= max(Float(0.022), noiseFloorRms * 4.2)
                    if syllableDurationSec >= 0.110 &&
                       peakStrongEnough &&
                       valleyDurationSec >= 0.045 &&
                       (sliceEndTime - lastSilenceInjectTime) >= 0.24 {
                        // Mỗi chữ chỉ bơm đúng 1 lần (inSyllable -> false ngay), đồng thời khóa trần maxUnackedSilenceInjections
                        // để tạp âm chỗ ồn không bao giờ bơm dồn x8 gây nghẽn hàng đợi Apple!
                        if unackedSilenceInjections < maxUnackedSilenceInjections {
                            injectionOffsets.append(offset + count)
                            lastSilenceInjectTime = sliceEndTime
                            silenceInjectionsSinceLastPacket += 1
                            unackedSilenceInjections += 1
                        }
                        inSyllable = false
                        syllableDurationSec = 0.0
                        syllablePeakRms = 0.0
                        valleyDurationSec = 0.0
                    } else if (!peakStrongEnough || syllableDurationSec < 0.110) && valleyDurationSec >= 0.065 {
                        // Tiếng lách cách / tạp âm ngắn < 110ms -> xả sạch, không bơm im lặng
                        inSyllable = false
                        syllableDurationSec = 0.0
                        syllablePeakRms = 0.0
                        valleyDurationSec = 0.0
                    }
                }
            }
            
            offset += count
        }
        
        // Không có điểm đáy âm tiết trong buffer này -> đẩy thẳng buffer gốc 0-copy
        guard !injectionOffsets.isEmpty else {
            _ = ObjcTryCatch({
                request.append(buffer)
            }, nil)
            return
        }
        
        ensureSilenceChunksLocked(matching: buffer.format)
        var cursor = 0
        for splitFrame in injectionOffsets {
            let chunkLen = splitFrame - cursor
            if chunkLen > 0 {
                if cursor == 0 && chunkLen == totalFrames {
                    _ = ObjcTryCatch({
                        request.append(buffer)
                    }, nil)
                } else if let slice = copyAudioSlice(buffer, startFrame: cursor, frameCount: chunkLen) {
                    _ = ObjcTryCatch({
                        request.append(slice)
                    }, nil)
                }
            }
            // Bơm thầm lặng đúng 1 lần 0.40s im lặng giả ngay điểm đáy âm tiết
            for silenceChunk in cachedSilenceChunks {
                _ = ObjcTryCatch({
                    request.append(silenceChunk)
                }, nil)
            }
            cursor = splitFrame
        }
        
        if cursor < totalFrames,
           let tailSlice = copyAudioSlice(buffer, startFrame: cursor, frameCount: totalFrames - cursor) {
            _ = ObjcTryCatch({
                request.append(tailSlice)
            }, nil)
        }
    }

    /// Tìm đáy thung lũng năng lượng (Syllable Valley) trong 0.32s vừa qua khi người dùng đang đọc liền hơi sau số 10:
    /// - Nếu 0.10s cuối đang yên lặng (chưa đọc từ mới): trả về 0ms replay để mở sạch hoàn toàn.
    /// - Nếu 0.10s cuối đang có tiếng nói mới (đã bắt đầu đọc "bảy" / "bồi" trước khi Apple trả "10"):
    ///   tìm điểm đáy năng lượng thấp nhất (khoảnh khắc đóng môi giữa "mười" và từ tiếp theo) trong [now-0.30s, now-0.04s]
    ///   và chỉ phát lại phần từ mới sau đáy thung lũng (tối đa 240ms) — KHÔNG phát lại chữ "mười" trước đó!
    /// Lưu ý: PHẢI được gọi khi đang giữ `self.lock`.
    private func selectPostValleyReplayBuffersLocked(now: CFTimeInterval) -> (buffers: [AVAudioPCMBuffer], replayMs: Int) {
        guard !recentAudioRing.isEmpty else { return ([], 0) }
        
        // Kiểm tra đuôi 0.10s gần nhất có đang phát âm từ mới không (hiệu chỉnh cho mode: .voiceChat)
        let tailWindowStart = now - 0.10
        var tailPeakRms: Float = 0.0
        for rec in recentAudioRing where rec.timestamp >= tailWindowStart {
            if rec.rms > tailPeakRms {
                tailPeakRms = rec.rms
            }
        }
        guard tailPeakRms >= max(Float(0.014), noiseFloorRms * 3.2) else {
            return ([], 0)
        }
        
        // Tìm đáy thung lũng (RMS thấp nhất) trong khoảng [now - 0.24s, now - 0.04s]
        // Chỉ phát lại khi thực sự có 1 vùng lõm rõ rệt trước đỉnh âm tiết mới (minValleyRms < tailPeakRms * 0.55)
        // để tránh phát lại chính đuôi chữ "mười" nếu người dùng đang kéo dài nguyên âm mà chưa sang từ mới!
        let searchMinTime = now - 0.24
        let searchMaxTime = now - 0.04
        var valleyIdx: Int? = nil
        var minValleyRms: Float = .greatestFiniteMagnitude
        
        for (idx, rec) in recentAudioRing.enumerated() {
            if rec.timestamp >= searchMinTime && rec.timestamp <= searchMaxTime {
                if rec.rms <= minValleyRms {
                    minValleyRms = rec.rms
                    valleyIdx = idx
                }
            }
        }
        
        guard let startIdx = valleyIdx, minValleyRms < tailPeakRms * 0.55 else {
            return ([], 0)
        }
        
        // Lấy từ đáy thung lũng -> hết ring buffer, giới hạn tối đa 0.24s để không bao giờ kéo ngược vào chữ "mười"
        let slice = Array(recentAudioRing[startIdx...])
        var chosen: [AVAudioPCMBuffer] = []
        var totalSec: Double = 0.0
        for rec in slice.reversed() {
            if totalSec + rec.durationSec > 0.24 && !chosen.isEmpty {
                break
            }
            chosen.append(rec.buffer)
            totalSec += rec.durationSec
        }
        chosen.reverse()
        return (chosen, Int(round(totalSec * 1000.0)))
    }

    /// Khóa ngữ cảnh Apple Speech ngay sau khi chốt lá 10 ("mười") kèm Syllable-Valley Replay & staging buffer:
    /// Xóa sạch chữ "10" khỏi bộ nhớ Apple để ép Apple nhận từ tiếp theo ("bồi", "bảy"...) là từ mới độc lập,
    /// ngăn tuyệt đối việc gộp thành "14"/"11"/"57"/"77", đồng thời không làm nuốt chữ tiếp theo khi đọc liền hơi.
    public func startFreshPhraseAfterTen() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self,
                  self.isRecording,
                  let onResult = self.currentOnResult,
                  let speechRecognizer = self.speechRecognizer,
                  speechRecognizer.isAvailable else { return }

            let now = CACurrentMediaTime()
            guard now - self.lastPhraseBreakTime >= 0.25 else { return }
            self.lastPhraseBreakTime = now

            let activeSessionID = self.sessionID
            let newTaskID = UUID()
            self.currentTaskID = newTaskID
            self.segmentID += 1
            let currentSegmentID = self.segmentID
            self.lastSpokenText = ""

            // Đưa audio tap sang staging buffer và trích xuất đoạn từ mới sau đáy thung lũng (nếu đang đọc liền hơi)
            self.lock.lock()
            let (replayBuffers, replayMs) = self.selectPostValleyReplayBuffersLocked(now: now)
            self.recentAudioRing.removeAll(keepingCapacity: true)
            self.recentAudioRingDuration = 0.0
            self.resetSilenceStretcherLocked(resetNoiseFloor: false)
            let oldRequest = self.activeRequest
            self.activeRequest = nil
            self.isSwitchingRequest = true
            self.stagingBuffers.removeAll()
            self.lock.unlock()

            let oldTask = self.recognitionTask

            // Đóng gọn request cũ TRƯỚC khi mở request mới (iOS chỉ cho phép 1 task chạy tại một thời điểm)
            _ = ObjcTryCatch({
                oldRequest?.endAudio()
            }, nil)
            _ = ObjcTryCatch({
                oldTask?.cancel()
            }, nil)

            let newRequest = SFSpeechAudioBufferRecognitionRequest()
            self.configureRecognitionRequest(newRequest)

            let tagLabel = " [Khóa sau 10 | replay=\(replayMs)ms]"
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
                            tag: tagLabel,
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

            // Gắn request mới & xả lần lượt: (1) đoạn từ mới sau đáy thung lũng -> (2) stagingBuffers trong lúc chuyển đổi
            self.lock.lock()
            let buffered = self.stagingBuffers
            self.stagingBuffers.removeAll()
            self.isSwitchingRequest = false
            self.activeRequest = newRequest
            for buf in replayBuffers {
                _ = ObjcTryCatch({
                    newRequest.append(buf)
                }, nil)
            }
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
        recentAudioRing.removeAll()
        recentAudioRingDuration = 0.0
        resetSilenceStretcherLocked(resetNoiseFloor: true)
        cachedSilenceChunks.removeAll()
        cachedSilenceSampleRate = 0.0
        cachedSilenceChannelCount = 0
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
