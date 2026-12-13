import Foundation
import AVFoundation
import UIKit

/// Chế độ âm thanh phản hồi ngay sau khi nhập/nhận thành công một lá bài (bấm tay, giọng nói hoặc remote)
public enum VoiceFeedbackMode: Int, CaseIterable, Identifiable {
    case off = 0
    case ting = 1
    case speakCard = 2
    
    public var id: Int { rawValue }
    
    public var shortTitle: String {
        switch self {
        case .off: return "🔇 Tắt"
        case .ting: return "🔔 Ting"
        case .speakCard: return "🗣️ Đọc lá bài"
        }
    }
    
    public var descriptionVN: String {
        switch self {
        case .off:
            return "Không phát âm thanh khi nhập từng lá bài."
        case .ting:
            return "Phát tiếng \"Ting\" ngắn gọn 0ms khi nhập mỗi lá và \"Ting-Ting\" khi chia đủ bài. An toàn tuyệt đối, không dội mic kể cả loa ngoài."
        case .speakCard:
            return "Đọc tên lá bài tương ứng (có chất đọc đủ vd: \"Năm cơ\", không chất chỉ đọc \"Năm\", bài ẩn đọc \"Không\") cho cả bấm tay và giọng nói."
        }
    }
}

/// Service phát tiếng "Ting" (tổng hợp WAV trong RAM bằng AVAudioPlayer), đọc tên lá bài (có/không chất)
/// và đọc to bảng kết quả (đọc xoay vòng 2 lượt qua 2 nhà lớn nhất kèm lý do thắng) bằng AVSpeechSynthesizer tiếng Việt.
/// Chạy chung trên AVAudioSession đang mở (.playAndRecord / .voiceChat) khi mic bật, và chuyển sang .playback khi mic tắt
/// để luôn kêu to rõ ngay cả khi iPhone gạt nút Im lặng.
public final class VoiceFeedbackAudioService: NSObject, AVSpeechSynthesizerDelegate {
    public static let shared = VoiceFeedbackAudioService()
    
    /// Tốc độ đọc chậm rãi, rõ ràng trên giọng tiếng Việt iOS
    private static let cardSpeechRate: Float = 0.48
    private static let resultSpeechRate: Float = 0.43
    
    /// Thông báo trạng thái TTS đang phát qua loa ngoài (không phải tai nghe) để AI Tự Train tự chặn dội âm
    public var onSpeakerTTSStateChanged: ((Bool) -> Void)? = nil
    
    private let synthesizer = AVSpeechSynthesizer()
    private let vietnameseVoice: AVSpeechSynthesisVoice?
    
    private var tingPlayers: [AVAudioPlayer] = []
    private var tingPoolIndex: Int = 0
    private var completePlayer: AVAudioPlayer?
    
    private let impactGenerator = UIImpactFeedbackGenerator(style: .light)
    private let notifyGenerator = UINotificationFeedbackGenerator()
    
    // Thread-safe flag để SpeechRecognitionService.stopRecording() KHÔNG tắt AVAudioSession khi TTS đang chờ/đang đọc
    private let stateLock = NSLock()
    private var _isSpeechActiveOrScheduled: Bool = false
    public var isSpeakingOrPending: Bool {
        stateLock.lock()
        let active = _isSpeechActiveOrScheduled
        stateLock.unlock()
        return active
    }
    
    private var pendingSpeakWorkItem: DispatchWorkItem? = nil
    private var isSpeakerTTSActive: Bool = false
    private var activeUtteranceID: ObjectIdentifier? = nil
    
    private override init() {
        self.vietnameseVoice = AVSpeechSynthesisVoice(language: "vi-VN")
        super.init()
        
        // Giữ nguyên AVAudioSession của ứng dụng (.playAndRecord / .playback), KHÔNG để iOS tự tắt session giữa chừng
        self.synthesizer.usesApplicationAudioSession = true
        self.synthesizer.delegate = self
        
        let tingData = Self.synthesizeSingleTingWav()
        for _ in 0..<3 {
            if let p = try? AVAudioPlayer(data: tingData) {
                p.volume = 0.88
                p.prepareToPlay()
                tingPlayers.append(p)
            }
        }
        
        let completeData = Self.synthesizeRoundCompleteWav()
        if let p = try? AVAudioPlayer(data: completeData) {
            p.volume = 0.92
            p.prepareToPlay()
            completePlayer = p
        }
    }
    
    private func setSpeechBusyFlag(_ busy: Bool) {
        stateLock.lock()
        _isSpeechActiveOrScheduled = busy
        stateLock.unlock()
    }
    
    /// Phát phản hồi ngay khi chốt thành công 1 lá bài (áp dụng thống nhất cho bấm tay, giữ vuốt chất, giọng nói và remote)
    /// - `includeSuit`: `true` nếu lá có chất (!card.isRankOnly && !card.isHidden) -> đọc "Năm cơ", `false` -> đọc "Năm"
    /// - `willAnnounceResults`: `true` nếu ngay sau lá này sẽ đọc to bảng kết quả (ở chế độ `.speakCard` sẽ gộp thẳng vào câu đọc kết quả thành 1 utterance duy nhất để tránh iOS nuốt câu thứ 2!)
    public func playCardConfirmed(
        card: Card,
        includeSuit: Bool,
        isRoundComplete: Bool = false,
        willAnnounceResults: Bool = false,
        isMicActive: Bool = false,
        mode: VoiceFeedbackMode
    ) {
        guard mode != .off else { return }
        
        if mode == .speakCard && willAnnounceResults {
            // Đánh dấu ngay đang chuẩn bị đọc kết quả để stopRecording() không tắt AVAudioSession
            setSpeechBusyFlag(true)
            let haptic = { self.notifyGenerator.notificationOccurred(.success) }
            if Thread.isMainThread { haptic() } else { DispatchQueue.main.async(execute: haptic) }
            return
        }
        
        let execute = {
            self.ensurePlaybackSessionIfIdle(isMicActive: isMicActive)
            switch mode {
            case .off:
                break
            case .ting:
                if isRoundComplete {
                    self.playRoundCompleteChime()
                    self.notifyGenerator.notificationOccurred(.success)
                } else {
                    self.playSingleTingChime()
                    self.impactGenerator.impactOccurred()
                }
            case .speakCard:
                let phrase = self.spokenText(for: card, includeSuit: includeSuit, appendDoneSuffix: isRoundComplete)
                self.scheduleSpeakVietnamese(
                    phrase,
                    rate: Self.cardSpeechRate,
                    delaySec: 0.0,
                    isMicActiveProvider: { isMicActive }
                )
                if isRoundComplete {
                    self.notifyGenerator.notificationOccurred(.success)
                } else {
                    self.impactGenerator.impactOccurred()
                }
            }
        }
        
        if Thread.isMainThread {
            execute()
        } else {
            DispatchQueue.main.async(execute: execute)
        }
    }
    
    /// Đọc to 2 nhà lớn nhất xoay vòng 2 lượt kèm lý do thắng khi hiện bảng kết quả
    /// Gộp `leadingCard` (nếu có) thành ĐÚNG 1 AVSpeechUtterance duy nhất (preUtteranceDelay = 0) để không bao giờ bị iOS nuốt câu!
    public func announceTopTwoResults(
        players: [Player],
        gameType: GameType,
        leadingCard: Card? = nil,
        delaySec: TimeInterval = 0.18,
        isMicActiveProvider: @escaping () -> Bool = { false }
    ) {
        let resultScript = Self.buildTopTwoResultSpeech(players: players, gameType: gameType)
        guard !resultScript.isEmpty else { return }
        
        let fullScript: String
        if let card = leadingCard {
            let includeSuit = (!card.isRankOnly && !card.isHidden)
            let cardName = self.spokenText(for: card, includeSuit: includeSuit, appendDoneSuffix: false)
            fullScript = "\(cardName). \(resultScript)"
        } else {
            fullScript = resultScript
        }
        
        // Đánh dấu ngay lập tức (đồng bộ trước khi hàm trả về) để stopRecording() không gọi setActive(false)
        setSpeechBusyFlag(true)
        
        let execute = {
            self.scheduleSpeakVietnamese(
                fullScript,
                rate: Self.resultSpeechRate,
                delaySec: delaySec,
                isMicActiveProvider: isMicActiveProvider
            )
        }
        
        if Thread.isMainThread {
            execute()
        } else {
            DispatchQueue.main.async(execute: execute)
        }
    }
    
    /// Phát thử âm thanh lá bài trong màn hình Cài đặt
    public func playPreview(mode: VoiceFeedbackMode, isMicActive: Bool) {
        guard mode != .off else { return }
        
        let execute = {
            self.ensurePlaybackSessionIfIdle(isMicActive: isMicActive)
            switch mode {
            case .off:
                break
            case .ting:
                self.playSingleTingChime()
                self.impactGenerator.impactOccurred()
            case .speakCard:
                self.scheduleSpeakVietnamese(
                    "Năm cơ, Át, Bồi rô",
                    rate: Self.cardSpeechRate,
                    delaySec: 0.0,
                    isMicActiveProvider: { isMicActive }
                )
                self.impactGenerator.impactOccurred()
            }
        }
        
        if Thread.isMainThread {
            execute()
        } else {
            DispatchQueue.main.async(execute: execute)
        }
    }
    
    /// Phát thử giọng đọc bảng kết quả (đọc vòng tròn 2 lượt qua 2 nhà lớn nhất + lý do thắng)
    public func playResultAnnouncementPreview(isMicActive: Bool) {
        setSpeechBusyFlag(true)
        let execute = {
            let round = "Nhất Tụ 2, Liêng Đầm Già Át, Át rô. Nhì Tụ 1, 9 điểm, Già rô."
            self.scheduleSpeakVietnamese(
                "\(round) \(round)",
                rate: Self.resultSpeechRate,
                delaySec: 0.0,
                isMicActiveProvider: { isMicActive }
            )
            self.impactGenerator.impactOccurred()
        }
        if Thread.isMainThread {
            execute()
        } else {
            DispatchQueue.main.async(execute: execute)
        }
    }
    
    /// Dừng ngay giọng đọc TTS (và hủy mọi lịch đọc đang chờ) khi đóng bảng kết quả, reset ván hoặc tắt âm
    public func stopSpeakingIfNeeded() {
        setSpeechBusyFlag(false)
        let execute = {
            self.pendingSpeakWorkItem?.cancel()
            self.pendingSpeakWorkItem = nil
            self.activeUtteranceID = nil
            if self.synthesizer.isSpeaking {
                self.synthesizer.stopSpeaking(at: .immediate)
            }
            if self.isSpeakerTTSActive {
                self.isSpeakerTTSActive = false
                self.onSpeakerTTSStateChanged?(false)
            }
        }
        if Thread.isMainThread {
            execute()
        } else {
            DispatchQueue.main.async(execute: execute)
        }
    }
    
    /// Kiểm tra đường ra âm thanh hiện tại có phải tai nghe (Bluetooth / có dây) hay không
    public func isUsingHeadphonesOrBluetoothOutput() -> Bool {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        for out in outputs {
            switch out.portType {
            case .bluetoothHFP, .bluetoothA2DP, .bluetoothLE, .headphones, .usbAudio, .carAudio:
                return true
            default:
                continue
            }
        }
        return false
    }
    
    // MARK: - Result Speech Formatting (Top 2 Players Round-Robin x2 + Win Reason)
    public static func buildTopTwoResultSpeech(players: [Player], gameType: GameType) -> String {
        let ranked = players
            .filter { $0.rankOrder != nil && !$0.cards.contains(where: { $0.isHidden }) }
            .sorted {
                let r0 = $0.rankOrder ?? 999
                let r1 = $1.rankOrder ?? 999
                if r0 != r1 { return r0 < r1 }
                return $0.score > $1.score
            }
        
        guard !ranked.isEmpty else {
            return "Không xác định được nhà thắng vì có lá bài ẩn."
        }
        
        let first = ranked[0]
        let reason1 = buildWinReason(for: first, gameType: gameType)
        
        if ranked.count >= 2 {
            let second = ranked[1]
            let reason2 = buildWinReason(for: second, gameType: gameType)
            let oneLoop: String
            if first.rankOrder == second.rankOrder {
                oneLoop = "Hòa \(first.name) và \(second.name), cùng \(reason1)."
            } else {
                oneLoop = "Nhất \(first.name), \(reason1). Nhì \(second.name), \(reason2)."
            }
            return "\(oneLoop) \(oneLoop)"
        } else {
            let oneLoop = "Nhất \(first.name), \(reason1)."
            return "\(oneLoop) \(oneLoop)"
        }
    }
    
    private static func buildWinReason(for player: Player, gameType: GameType) -> String {
        let cleanTitle = normalizeVietnameseResultForSpeech(player.resultTitle)
        if gameType == .binh9 && !player.isLung && player.resultDetail.contains("Chi 1:") {
            let cleanDetail = normalizeVietnameseResultForSpeech(player.resultDetail)
            if cleanTitle.isEmpty {
                return cleanDetail
            }
            return "\(cleanTitle), \(cleanDetail)"
        }
        if !cleanTitle.isEmpty {
            return cleanTitle
        }
        let cleanDetail = normalizeVietnameseResultForSpeech(player.resultDetail)
        return cleanDetail.isEmpty ? "bài lớn hơn" : cleanDetail
    }
    
    /// Chuẩn hóa chuỗi kết quả hiển thị (emoji, ký hiệu chất ♥♦♣♠, chữ cái lá bài A/J/Q/K, đơn vị 21đ) sang tiếng Việt đọc mượt
    public static func normalizeVietnameseResultForSpeech(_ raw: String) -> String {
        var s = raw
        
        // 1. Bỏ emoji & ký hiệu trang trí
        let stripSymbols = ["🔥", "⚡", "👑", "⭐", "🏆", "🎉", "💀", "⚠️", "⚠", "❌", "✅", "🌟", "➔", "•", "[", "]"]
        for sym in stripSymbols {
            s = s.replacingOccurrences(of: sym, with: " ")
        }
        
        // 2. Chuyển cụm chất bài đặc biệt & ký hiệu chất sang tiếng Việt
        s = s.replacingOccurrences(of: "Chuồn (Tép)", with: "chuồn")
        s = s.replacingOccurrences(of: "(Bù/Tịt)", with: "bù")
        s = s.replacingOccurrences(of: "Móm / Cháy", with: "Móm cháy")
        s = s.replacingOccurrences(of: "♥", with: " cơ")
        s = s.replacingOccurrences(of: "♦", with: " rô")
        s = s.replacingOccurrences(of: "♣", with: " chuồn")
        s = s.replacingOccurrences(of: "♠", with: " bích")
        
        // 3. Chuyển "21đ" -> "21 điểm", "2/2 nhà" -> "2 trên 2 nhà"
        s = s.replacingOccurrences(
            of: "(\\d+)đ(?![A-Za-zÀ-ỹ])",
            with: "$1 điểm",
            options: .regularExpression
        )
        s = s.replacingOccurrences(
            of: "(\\d+)/(\\d+)\\s*nhà",
            with: "$1 trên $2 nhà",
            options: .regularExpression
        )
        
        // 4. Đổi chữ cái đại diện lá bài đứng độc lập (chỉ chữ IN HOA đứng riêng để không chạm từ tiếng Việt)
        s = s.replacingOccurrences(of: "(?<![A-Za-zÀ-ỹ])A(?![A-Za-zÀ-ỹ])", with: "Át", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?<![A-Za-zÀ-ỹ])J(?![A-Za-zÀ-ỹ])", with: "Bồi", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?<![A-Za-zÀ-ỹ])Q(?![A-Za-zÀ-ỹ])", with: "Đầm", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?<![A-Za-zÀ-ỹ])K(?![A-Za-zÀ-ỹ])", with: "Già", options: .regularExpression)
        
        // 5. Dọn từ tiếng Anh/dấu nối sang ngữ điệu tiếng Việt tự nhiên
        s = s.replacingOccurrences(of: "Kicker", with: "lá lẻ")
        s = s.replacingOccurrences(of: "&", with: " và ")
        s = s.replacingOccurrences(of: "|", with: ", ")
        s = s.replacingOccurrences(of: " - ", with: ", ")
        s = s.replacingOccurrences(of: "-", with: " ")
        s = s.replacingOccurrences(of: "/", with: " ")
        s = s.replacingOccurrences(of: "(", with: ", ")
        s = s.replacingOccurrences(of: ")", with: " ")
        s = s.replacingOccurrences(of: ":", with: " ")
        
        // 6. Rút gọn dấu phẩy & khoảng trắng thừa
        s = s.replacingOccurrences(of: "\\s*,\\s*", with: ", ", options: .regularExpression)
        s = s.replacingOccurrences(of: "(,\\s*){2,}", with: ", ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;"))
    }
    
    // MARK: - Internal Playback Helpers
    private func ensurePlaybackSessionIfIdle(isMicActive: Bool) {
        guard !isMicActive else { return }
        let session = AVAudioSession.sharedInstance()
        // Luôn chuyển hẳn sang .playback (âm lượng loa ngoài tối đa, kêu kể cả khi gạt Im lặng) khi mic không thu
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
    }
    
    private func playSingleTingChime() {
        guard !tingPlayers.isEmpty else { return }
        let player = tingPlayers[tingPoolIndex]
        tingPoolIndex = (tingPoolIndex + 1) % tingPlayers.count
        player.stop()
        player.currentTime = 0
        player.play()
    }
    
    private func playRoundCompleteChime() {
        guard let player = completePlayer else {
            playSingleTingChime()
            return
        }
        player.stop()
        player.currentTime = 0
        player.play()
    }
    
    /// Lên lịch đọc ĐÚNG 1 AVSpeechUtterance duy nhất (luôn preUtteranceDelay = 0.0).
    /// Nếu đang có câu cũ đang đọc dở -> gọi stopSpeaking(at: .immediate) rồi chờ tối thiểu 70ms cho XPC iOS dọn sạch
    /// để không bao giờ bị lỗi iOS 16–26 nuốt mất câu mới!
    private func scheduleSpeakVietnamese(
        _ text: String,
        rate: Float,
        delaySec: TimeInterval,
        isMicActiveProvider: @escaping () -> Bool
    ) {
        guard !text.isEmpty else {
            setSpeechBusyFlag(false)
            return
        }
        
        pendingSpeakWorkItem?.cancel()
        pendingSpeakWorkItem = nil
        
        var effectiveDelay = max(0.0, delaySec)
        if synthesizer.isSpeaking {
            activeUtteranceID = nil
            synthesizer.stopSpeaking(at: .immediate)
            effectiveDelay = max(effectiveDelay, 0.07)
        }
        
        setSpeechBusyFlag(true)
        
        let fireSpeak = { [weak self] in
            guard let self = self else { return }
            self.pendingSpeakWorkItem = nil
            
            let micActiveNow = isMicActiveProvider()
            self.ensurePlaybackSessionIfIdle(isMicActive: micActiveNow)
            
            let utterance = AVSpeechUtterance(string: text)
            utterance.voice = self.vietnameseVoice ?? AVSpeechSynthesisVoice(language: "vi-VN")
            utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, rate))
            utterance.pitchMultiplier = 1.0
            utterance.volume = 1.0
            utterance.preUtteranceDelay = 0.0
            utterance.postUtteranceDelay = 0.0
            
            self.activeUtteranceID = ObjectIdentifier(utterance)
            if micActiveNow && !self.isUsingHeadphonesOrBluetoothOutput() {
                self.isSpeakerTTSActive = true
                self.onSpeakerTTSStateChanged?(true)
            } else if self.isSpeakerTTSActive {
                self.isSpeakerTTSActive = false
                self.onSpeakerTTSStateChanged?(false)
            }
            
            self.synthesizer.speak(utterance)
        }
        
        if effectiveDelay > 0.001 {
            let item = DispatchWorkItem(block: fireSpeak)
            pendingSpeakWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + effectiveDelay, execute: item)
        } else {
            fireSpeak()
        }
    }
    
    private func spokenText(for card: Card, includeSuit: Bool, appendDoneSuffix: Bool) -> String {
        let base: String
        if card.isHidden {
            base = "Không"
        } else {
            let rankWord: String
            switch card.rank {
            case .ace: rankWord = "Át"
            case .two: rankWord = "Hai"
            case .three: rankWord = "Ba"
            case .four: rankWord = "Bốn"
            case .five: rankWord = "Năm"
            case .six: rankWord = "Sáu"
            case .seven: rankWord = "Bảy"
            case .eight: rankWord = "Tám"
            case .nine: rankWord = "Chín"
            case .ten: rankWord = "Mười"
            case .jack: rankWord = "Bồi"
            case .queen: rankWord = "Đầm"
            case .king: rankWord = "Già"
            }
            
            if includeSuit {
                let suitWord: String
                switch card.suit {
                case .hearts: suitWord = "cơ"
                case .diamonds: suitWord = "rô"
                case .clubs: suitWord = "chuồn"
                case .spades: suitWord = "bích"
                }
                base = "\(rankWord) \(suitWord)"
            } else {
                base = rankWord
            }
        }
        
        return appendDoneSuffix ? "\(base), xong" : base
    }
    
    // MARK: - AVSpeechSynthesizerDelegate
    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        guard activeUtteranceID == ObjectIdentifier(utterance) else { return }
        activeUtteranceID = nil
        if pendingSpeakWorkItem == nil {
            setSpeechBusyFlag(false)
        }
        if isSpeakerTTSActive {
            isSpeakerTTSActive = false
            onSpeakerTTSStateChanged?(false)
        }
    }
    
    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        guard activeUtteranceID == ObjectIdentifier(utterance) else { return }
        activeUtteranceID = nil
        if pendingSpeakWorkItem == nil {
            setSpeechBusyFlag(false)
        }
        if isSpeakerTTSActive {
            isSpeakerTTSActive = false
            onSpeakerTTSStateChanged?(false)
        }
    }
    
    // MARK: - In-Memory WAV PCM Synthesis (0MB asset, băng thông < 4kHz nghe rõ cả Bluetooth HFP 8kHz)
    private static func synthesizeSingleTingWav() -> Data {
        let sampleRate = 44100
        let duration = 0.115 // 115ms tiếng chuông gọn trong trẻo
        let count = Int(Double(sampleRate) * duration)
        var samples = [Int16](repeating: 0, count: count)
        
        let f1 = 1760.0 // A6
        let f2 = 3520.0 // A7 (hòa âm sáng, vẫn nằm dưới ngưỡng 4kHz của Bluetooth HFP)
        let attackSamples = Int(Double(sampleRate) * 0.0025)
        let fadeOutStart = count - Int(Double(sampleRate) * 0.008)
        
        for i in 0..<count {
            let t = Double(i) / Double(sampleRate)
            var env = exp(-t / 0.032)
            if i < attackSamples {
                env *= Double(i) / Double(max(1, attackSamples))
            } else if i > fadeOutStart {
                env *= Double(count - i) / Double(max(1, count - fadeOutStart))
            }
            let wave = 0.74 * sin(2.0 * .pi * f1 * t) + 0.24 * sin(2.0 * .pi * f2 * t)
            let val = max(-1.0, min(1.0, wave * env * 0.82))
            samples[i] = Int16(val * Double(Int16.max))
        }
        return encodeMono16BitWav(samples: samples, sampleRate: sampleRate)
    }
    
    private static func synthesizeRoundCompleteWav() -> Data {
        let sampleRate = 44100
        let duration = 0.26 // 260ms: 2 tiếng Ting-Ting đi lên báo đã chia đủ bài
        let count = Int(Double(sampleRate) * duration)
        var mix = [Double](repeating: 0.0, count: count)
        
        func addBellNote(startSec: Double, lengthSec: Double, freqA: Double, freqB: Double, amp: Double, decaySec: Double) {
            let startIdx = Int(startSec * Double(sampleRate))
            let len = Int(lengthSec * Double(sampleRate))
            let attack = Int(0.0025 * Double(sampleRate))
            let fadeOut = Int(0.008 * Double(sampleRate))
            for k in 0..<len {
                let idx = startIdx + k
                guard idx >= 0 && idx < count else { continue }
                let t = Double(k) / Double(sampleRate)
                var env = exp(-t / decaySec)
                if k < attack {
                    env *= Double(k) / Double(max(1, attack))
                } else if k > len - fadeOut {
                    env *= Double(len - k) / Double(max(1, fadeOut))
                }
                let s = (0.72 * sin(2.0 * .pi * freqA * t) + 0.28 * sin(2.0 * .pi * freqB * t)) * env * amp
                mix[idx] += s
            }
        }
        
        // Nhịp 1: C6 (1046.5Hz) + C7 (2093Hz)
        addBellNote(startSec: 0.000, lengthSec: 0.115, freqA: 1046.5, freqB: 2093.0, amp: 0.72, decaySec: 0.032)
        // Nhịp 2: E6 (1318.5Hz) + G6 (1568Hz) đi lên tươi sáng
        addBellNote(startSec: 0.105, lengthSec: 0.150, freqA: 1318.5, freqB: 1568.0, amp: 0.84, decaySec: 0.044)
        
        var samples = [Int16](repeating: 0, count: count)
        for i in 0..<count {
            let clamped = max(-1.0, min(1.0, mix[i]))
            samples[i] = Int16(clamped * Double(Int16.max))
        }
        return encodeMono16BitWav(samples: samples, sampleRate: sampleRate)
    }
    
    private static func encodeMono16BitWav(samples: [Int16], sampleRate: Int) -> Data {
        let dataSize = UInt32(samples.count * 2)
        let chunkSize = UInt32(36) + dataSize
        var data = Data(capacity: 44 + Int(dataSize))
        
        func appendUInt32LE(_ value: UInt32) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        func appendUInt16LE(_ value: UInt16) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        }
        
        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        appendUInt32LE(chunkSize)
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        appendUInt32LE(16)                                // PCM fmt chunk size
        appendUInt16LE(1)                                 // AudioFormat = 1 (PCM)
        appendUInt16LE(1)                                 // NumChannels = 1 (Mono)
        appendUInt32LE(UInt32(sampleRate))                // SampleRate
        appendUInt32LE(UInt32(sampleRate * 2))            // ByteRate
        appendUInt16LE(2)                                 // BlockAlign
        appendUInt16LE(16)                                // BitsPerSample
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        appendUInt32LE(dataSize)
        
        for s in samples {
            var le = s.littleEndian
            withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
        }
        return data
    }
}
