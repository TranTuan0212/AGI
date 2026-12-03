import Foundation
import AVFoundation
import UIKit

/// Chế độ âm thanh phản hồi ngay sau khi nhận thành công một lá bài bằng giọng nói
public enum VoiceFeedbackMode: Int, CaseIterable, Identifiable {
    case off = 0
    case ting = 1
    case speakCard = 2
    
    public var id: Int { rawValue }
    
    public var shortTitle: String {
        switch self {
        case .off: return "🔇 Tắt"
        case .ting: return "🔔 Ting"
        case .speakCard: return "🗣️ Đọc số"
        }
    }
    
    public var descriptionVN: String {
        switch self {
        case .off:
            return "Không phát âm thanh phản hồi khi nhận lá bài."
        case .ting:
            return "Phát tiếng \"Ting\" ngắn gọn 0ms ngay khi nhận mỗi lá và \"Ting-Ting\" khi chia đủ bài. An toàn tuyệt đối, không dội mic kể cả loa ngoài."
        case .speakCard:
            return "Đọc lại tên lá vừa nhận bằng giọng Việt (Át, Hai... Bồi, Đầm, Già, Không). Khuyên dùng khi đeo tai nghe để tránh dội loa vào mic."
        }
    }
}

/// Service phát tiếng "Ting" (tổng hợp WAV trong RAM bằng AVAudioPlayer) và đọc lại tên lá (AVSpeechSynthesizer)
/// chạy chung trên AVAudioSession đang mở (.playAndRecord / .voiceChat) để không làm gián đoạn mic,
/// kêu rõ cả khi iPhone gạt nút Im lặng và phát thẳng vào tai nghe Bluetooth/AirPods.
public final class VoiceFeedbackAudioService: NSObject, AVSpeechSynthesizerDelegate {
    public static let shared = VoiceFeedbackAudioService()
    
    /// Thông báo trạng thái TTS đang phát qua loa ngoài (không phải tai nghe) để AI Tự Train tự chặn dội âm
    public var onSpeakerTTSStateChanged: ((Bool) -> Void)? = nil
    
    private let synthesizer = AVSpeechSynthesizer()
    private let vietnameseVoice: AVSpeechSynthesisVoice?
    
    private var tingPlayers: [AVAudioPlayer] = []
    private var tingPoolIndex: Int = 0
    private var completePlayer: AVAudioPlayer?
    
    private let impactGenerator = UIImpactFeedbackGenerator(style: .light)
    private let notifyGenerator = UINotificationFeedbackGenerator()
    private var isSpeakerTTSActive: Bool = false
    private var activeUtteranceID: ObjectIdentifier? = nil
    
    private override init() {
        self.vietnameseVoice = AVSpeechSynthesisVoice(language: "vi-VN")
        super.init()
        
        // Giữ nguyên AVAudioSession của ứng dụng (.playAndRecord / .voiceChat), KHÔNG chiếm quyền hay ngắt mic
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
    
    /// Phát phản hồi ngay khi nhận thành công 1 lá bài từ giọng nói (Apple Speech hoặc AI Tự Train)
    public func playCardConfirmed(
        card: Card,
        includeSuit: Bool = false,
        isRoundComplete: Bool = false,
        mode: VoiceFeedbackMode
    ) {
        guard mode != .off else { return }
        
        let execute = {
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
                let phrase = self.spokenText(for: card, includeSuit: includeSuit, isRoundComplete: isRoundComplete)
                self.speakVietnamese(phrase)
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
    
    /// Phát thử âm thanh trong màn hình Cài đặt (chỉ kích hoạt session .playback nếu mic đang TẮT)
    public func playPreview(mode: VoiceFeedbackMode, isMicActive: Bool) {
        guard mode != .off else { return }
        
        let execute = {
            if !isMicActive {
                let session = AVAudioSession.sharedInstance()
                try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try? session.setActive(true)
            }
            
            switch mode {
            case .off:
                break
            case .ting:
                self.playSingleTingChime()
                self.impactGenerator.impactOccurred()
            case .speakCard:
                self.speakVietnamese("Năm, Bồi, Đầm")
                self.impactGenerator.impactOccurred()
            }
        }
        
        if Thread.isMainThread {
            execute()
        } else {
            DispatchQueue.main.async(execute: execute)
        }
    }
    
    /// Dừng ngay giọng đọc TTS nếu đang đọc dở (ví dụ khi reset ván hoặc tắt mic)
    public func stopSpeakingIfNeeded() {
        let execute = {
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
    
    // MARK: - Internal Playback Helpers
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
    
    private func speakVietnamese(_ text: String) {
        guard !text.isEmpty else { return }
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = vietnameseVoice ?? AVSpeechSynthesisVoice(language: "vi-VN")
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, max(AVSpeechUtteranceMinimumSpeechRate, 0.56))
        utterance.pitchMultiplier = 1.02
        utterance.volume = 1.0
        utterance.preUtteranceDelay = 0.0
        utterance.postUtteranceDelay = 0.0
        
        activeUtteranceID = ObjectIdentifier(utterance)
        if !isUsingHeadphonesOrBluetoothOutput() {
            isSpeakerTTSActive = true
            onSpeakerTTSStateChanged?(true)
        } else if isSpeakerTTSActive {
            isSpeakerTTSActive = false
            onSpeakerTTSStateChanged?(false)
        }
        
        synthesizer.speak(utterance)
    }
    
    private func spokenText(for card: Card, includeSuit: Bool, isRoundComplete: Bool) -> String {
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
        
        return isRoundComplete ? "\(base), xong" : base
    }
    
    // MARK: - AVSpeechSynthesizerDelegate
    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        guard activeUtteranceID == ObjectIdentifier(utterance) else { return }
        activeUtteranceID = nil
        if isSpeakerTTSActive {
            isSpeakerTTSActive = false
            onSpeakerTTSStateChanged?(false)
        }
    }
    
    public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        guard activeUtteranceID == ObjectIdentifier(utterance) else { return }
        activeUtteranceID = nil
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
