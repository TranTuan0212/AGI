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
    private var lastSpeechAudioTime: CFTimeInterval = 0
    
    // Theo dõi nền nhiễu thích ứng (.voiceChat) và tự làm mới phiên Apple sau >= 4 lá khi micro hạ giọng thật >= 0.22s
    // (100% âm thanh thật từ micro, KHÔNG bơm buffer im lặng giả để Apple không bị nhân đôi chữ!)
    private var noiseFloorRms: Float = 0.0020
    private var peakRmsSinceLastPacket: Float = 0.0
    private var postBatchSilenceArmed: Bool = false
    private var postBatchSilenceStartTime: CFTimeInterval = 0
    private let postBatchSilenceThresholdSec: Double = 0.22
    
    // Ưu tiên giải mã On-Device (Neural Engine iPhone, 0ms độ trễ mạng) + tự động fallback êm về Cloud nếu máy thiếu gói vi-VN
    private var preferOnDeviceRecognition: Bool = true
    private var isUsingOnDeviceCurrently: Bool = false
    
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
        // Danh sách từ khóa tinh gọn (không lặp hoa/thường thừa để giảm tải beam-search trên Neural Engine iPhone)
        var list = [
            "Át", "Xì", "Át cơ", "Át rô", "Át tép", "Át chuồn", "Át bích",
            "K", "Già", "Ka", "Ca", "Cây", "Da", "Dà",
            "Q", "Đầm", "Quy", "Qui", "Kiu", "Huy",
            "J", "Bồi", "Bồ", "Bồn", "Bùi", "Ri", "Gi", "Di", "Dê", "Dây", "Chây", "Duy", "Con bồi", "Lá bồi",
            "Bồi cơ", "Bồi rô", "Bồi tép", "Bồi chuồn", "Bồi bích",
            "Đôi", "Sám", "Tứ quý",
            "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10",
            "Mười", "Chín", "Tám", "Bảy", "Sáu", "Năm", "Bốn", "Ba", "Hai", "Heo", "Một",
            "Cơ", "Rô", "Tép", "Chuồn", "Bích",
            "Bỏ", "Bỏ bài", "Ốp", "Úp", "Ấp", "Không", "Không thấy",
            "Mười bồi", "10 bồi", "Mười bồ", "10 bồ", "Mười đầm", "10 đầm", "Mười già", "10 già",
            "Mười át", "10 át", "Mười xì", "10 xì", "Mười không", "10 không",
            "Năm mười", "Sáu mười", "Bảy mười", "Tám mười", "Chín mười"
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
    
    /// Cấu hình chung cho mọi Apple Speech request: ưu tiên On-Device (Neural Engine 0ms mạng) + .dictation + tắt dấu câu + contextualStrings gọn
    private func configureRecognitionRequest(_ request: SFSpeechAudioBufferRecognitionRequest) {
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        if #available(iOS 16, *) {
            request.addsPunctuation = false
        }
        if #available(iOS 13, *),
           preferOnDeviceRecognition,
           let recognizer = speechRecognizer,
           recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
            isUsingOnDeviceCurrently = true
        } else {
            if #available(iOS 13, *) {
                request.requiresOnDeviceRecognition = false
            }
            isUsingOnDeviceCurrently = false
        }
        request.contextualStrings = Self.getContextualStrings()
    }
    
    /// Kiểm tra lỗi thiếu gói offline On-Device để tự lùi êm sang Cloud mà không làm ngắt mic người dùng
    private func shouldFallbackFromOnDevice(error: NSError) -> Bool {
        guard isUsingOnDeviceCurrently && preferOnDeviceRecognition else { return false }
        let msg = error.localizedDescription.lowercased()
        if msg.contains("asset") || msg.contains("model") || msg.contains("cache") ||
           msg.contains("on-device") || msg.contains("offline") || msg.contains("dictation") ||
           error.code == 201 || error.code == 209 {
            return true
        }
        return false
    }
    
    /// Đánh dấu chờ micro hạ giọng thật >= 0.15s (tính từ SAU lúc chốt lá thứ 3+) để tự mở phiên Apple sạch
    /// bằng chính luồng âm thanh thật + stagingBuffers 0ms, giữ câu ngắn <= 3 lá mà không cắt ngang lúc đang nói!
    public func armCleanRefreshAfterBatch() {
        let now = CACurrentMediaTime()
        lock.lock()
        postBatchSilenceArmed = true
        postBatchSilenceStartTime = now
        lock.unlock()
    }
    
    public func cancelCleanRefreshAfterBatch() {
        lock.lock()
        postBatchSilenceArmed = false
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
        let peakRms = self.peakRmsSinceLastPacket
        self.peakRmsSinceLastPacket = 0.0
        let floorRms = self.noiseFloorRms
        self.lock.unlock()
        let modeTag = self.isUsingOnDeviceCurrently ? " [OnDevice]" : " [Cloud]"
        let metricsTag = String(format: " [rms=%.4f nền=%.4f]", peakRms, floorRms)
        
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        let timeStr = formatter.string(from: Date())
        
        var logItem = "[\(timeStr)] 🎙️ Gói #\(pIdx)\(modeTag)\(tag)\(metricsTag): \"\(text)\""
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
        postBatchSilenceArmed = false
        postBatchSilenceStartTime = 0
        stagingBuffers.removeAll()
        recentAudioRing.removeAll()
        recentAudioRingDuration = 0.0
        noiseFloorRms = 0.0020
        peakRmsSinceLastPacket = 0.0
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
        self.preferOnDeviceRecognition = true
        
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
                        // Tự fallback êm sang Cloud nếu máy chưa tải xong gói On-Device vi-VN
                        if self.sessionID == newSessionID && self.isRecording && self.shouldFallbackFromOnDevice(error: nsError) {
                            self.preferOnDeviceRecognition = false
                            self.restartRecognitionTask(newSessionID: newSessionID, onResult: onResult)
                            return
                        }
                        // Non-fatal transient completion or silent segment error
                        if self.sessionID == newSessionID && self.isRecording && transientCodes.contains(nsError.code) {
                            self.restartRecognitionTask(newSessionID: newSessionID, onResult: onResult)
                            return
                        }
                        
                        // Task aborted or fatal failure
                        self.lock.lock()
                        self.isAcceptingAudio = false
                        self.postBatchSilenceArmed = false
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
            
            // Nếu khởi tạo đồng bộ thất bại khi đang thử On-Device -> tự fallback ngay sang Cloud!
            var finalSuccess = success
            var finalTask = createdTask
            if (!finalSuccess || finalTask == nil) && self.isUsingOnDeviceCurrently && self.preferOnDeviceRecognition {
                self.preferOnDeviceRecognition = false
                self.configureRecognitionRequest(recognitionRequest)
                recognitionTaskError = nil
                finalSuccess = ObjcTryCatch({
                    finalTask = speechRecognizer.recognitionTask(with: recognitionRequest) { [weak self] result, error in
                        guard let self = self, self.sessionID == newSessionID, self.currentTaskID == initialTaskID else { return }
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
                            if self.sessionID == newSessionID && self.isRecording && transientCodes.contains(nsError.code) {
                                self.restartRecognitionTask(newSessionID: newSessionID, onResult: onResult)
                            }
                        } else if isFinal {
                            DispatchQueue.main.async {
                                guard self.sessionID == newSessionID, self.isRecording else { return }
                                self.restartRecognitionTask(newSessionID: newSessionID, onResult: onResult)
                            }
                        }
                    }
                }, &recognitionTaskError)
            }
            
            guard finalSuccess, let task = finalTask else {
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

            // Thread-safe audio tap: bufferSize 512 (~10.6ms @ 48kHz, ~32ms @ 16kHz) để giảm độ trễ đẩy âm thanh sang bộ giải mã
            inputNode.installTap(onBus: 0, bufferSize: 512, format: recordingFormat) { [weak self] buffer, _ in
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
                
                var shouldTriggerBatchClean = false
                self.lock.lock()
                if currentRms > self.peakRmsSinceLastPacket {
                    self.peakRmsSinceLastPacket = currentRms
                }
                // Ngưỡng nhận biết đang có tiếng nói (hiệu chỉnh theo log thật .voiceChat: nền ~0.001–0.003, giọng nói ~0.009–0.08)
                let speechThresh = max(Float(0.0065), self.noiseFloorRms * 2.5)
                if currentRms > speechThresh {
                    self.lastSpeechAudioTime = now
                    if self.postBatchSilenceArmed {
                        self.postBatchSilenceStartTime = now
                    }
                } else if currentRms < max(Float(0.0080), self.noiseFloorRms * 1.8) {
                    self.noiseFloorRms = min(0.020, max(0.0008, self.noiseFloorRms * 0.96 + currentRms * 0.04))
                }
                
                if self.isAcceptingAudio {
                    if self.isSwitchingRequest {
                        if self.stagingBuffers.count < 48, let copied = self.copyAudioBuffer(buffer) {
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
                        // Đẩy thẳng buffer gốc thời gian thực từ micro vào Apple Speech (0ms, không bơm im lặng giả!)
                        _ = ObjcTryCatch({
                            request.append(buffer)
                        }, nil)
                        
                        // Sau khi chốt lá và micro hạ giọng thật >= 0.18s TÍNH TỪ SAU lúc chốt lá -> tự mở phiên sạch
                        if self.postBatchSilenceArmed &&
                           (now - self.postBatchSilenceStartTime) >= self.postBatchSilenceThresholdSec &&
                           (now - self.lastSpeechAudioTime) >= self.postBatchSilenceThresholdSec {
                            self.postBatchSilenceArmed = false
                            shouldTriggerBatchClean = true
                        }
                    }
                }
                self.lock.unlock()
                
                if shouldTriggerBatchClean {
                    self.startCleanPhraseAfterBatch()
                }
            }
            self.isTapInstalled = true
            
            engine.prepare()
            try engine.start()
            
            // Enable buffer acceptance only after engine successfully starts
            self.lock.lock()
            self.isAcceptingAudio = true
            self.postBatchSilenceArmed = false
            self.postBatchSilenceStartTime = 0
            self.recentAudioRing.removeAll()
            self.recentAudioRingDuration = 0.0
            self.noiseFloorRms = 0.0020
            self.peakRmsSinceLastPacket = 0.0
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
            self.postBatchSilenceArmed = false
            self.peakRmsSinceLastPacket = 0.0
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
                            if self.sessionID == newSessionID && self.currentTaskID == newTaskID && self.isRecording && self.shouldFallbackFromOnDevice(error: nsError) {
                                self.preferOnDeviceRecognition = false
                                self.restartRecognitionTask(newSessionID: newSessionID, onResult: onResult)
                            } else if self.sessionID == newSessionID && self.currentTaskID == newTaskID && self.isRecording && transientCodes.contains(nsError.code) {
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
        guard tailPeakRms >= max(Float(0.0065), noiseFloorRms * 2.5) else {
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
        switchToFreshRecognitionTask(
            useValleyReplay: true,
            logTagPrefix: "Khóa sau 10",
            cooldownSec: 0.20,
            requireSilenceSec: 0.0
        )
    }

    /// Tự mở phiên Apple Speech mới sạch sau khi câu hiện tại đã chốt >= 4 lá và micro vừa hạ giọng thật >= 0.22s:
    /// Giữ câu gọn không kéo quá dài mà vẫn hạn chế mở lại phiên quá dày, dùng 100% âm thanh thật + stagingBuffers 0ms!
    private func startCleanPhraseAfterBatch() {
        switchToFreshRecognitionTask(
            useValleyReplay: false,
            logTagPrefix: "Làm mới 4 lá",
            cooldownSec: 0.45,
            requireSilenceSec: 0.16
        )
    }

    private func switchToFreshRecognitionTask(
        useValleyReplay: Bool,
        logTagPrefix: String,
        cooldownSec: Double,
        requireSilenceSec: Double
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self,
                  self.isRecording,
                  let onResult = self.currentOnResult,
                  let speechRecognizer = self.speechRecognizer,
                  speechRecognizer.isAvailable else { return }

            let now = CACurrentMediaTime()
            guard now - self.lastPhraseBreakTime >= cooldownSec else { return }

            // Đưa audio tap sang staging buffer và trích xuất đoạn từ mới sau đáy thung lũng (nếu khóa sau 10)
            self.lock.lock()
            if requireSilenceSec > 0 && (now - self.lastSpeechAudioTime) < requireSilenceSec {
                // Người dùng vừa cất tiếng lại trong lúc chuyển luồng -> hủy làm mới để không cắt chữ mới!
                self.lock.unlock()
                return
            }
            self.postBatchSilenceArmed = false
            let replayBuffers: [AVAudioPCMBuffer]
            let replayMs: Int
            if useValleyReplay {
                (replayBuffers, replayMs) = self.selectPostValleyReplayBuffersLocked(now: now)
            } else {
                (replayBuffers, replayMs) = ([], 0)
            }
            self.recentAudioRing.removeAll(keepingCapacity: true)
            self.recentAudioRingDuration = 0.0
            self.peakRmsSinceLastPacket = 0.0
            let oldRequest = self.activeRequest
            self.activeRequest = nil
            self.isSwitchingRequest = true
            self.stagingBuffers.removeAll()
            self.lock.unlock()

            self.lastPhraseBreakTime = now

            let activeSessionID = self.sessionID
            let newTaskID = UUID()
            self.currentTaskID = newTaskID
            self.segmentID += 1
            let currentSegmentID = self.segmentID
            self.lastSpokenText = ""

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

            let tagLabel = useValleyReplay ? " [\(logTagPrefix) | replay=\(replayMs)ms]" : " [\(logTagPrefix)]"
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
                        if self.sessionID == activeSessionID && self.currentTaskID == newTaskID && self.isRecording && self.shouldFallbackFromOnDevice(error: nsError) {
                            self.preferOnDeviceRecognition = false
                            self.restartRecognitionTask(newSessionID: activeSessionID, onResult: onResult)
                        } else if self.sessionID == activeSessionID && self.currentTaskID == newTaskID && self.isRecording && transientCodes.contains(nsError.code) {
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
            if self.isAcceptingAudio {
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
        postBatchSilenceArmed = false
        postBatchSilenceStartTime = 0
        stagingBuffers.removeAll()
        recentAudioRing.removeAll()
        recentAudioRingDuration = 0.0
        noiseFloorRms = 0.0020
        peakRmsSinceLastPacket = 0.0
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
