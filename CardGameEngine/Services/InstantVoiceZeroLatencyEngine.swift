import Foundation
import Accelerate

/// Kết quả nhận diện tức thời ~0s từ mạng streaming InstantVoiceCNN v4 (IVC2, 80-4000Hz)
public struct InstantVoiceDetection {
    public let label: PersonalVoiceCardLabel
    public let confidence: Int
    public let probability: Float
    public let ownerSimilarity: Float
    public let usedOwnerLock: Bool
    public let sampleOffsetInChunk: Int
}

/// Đầu ra từng gói xử lý streaming kèm nhật ký chẩn đoán (không bao giờ im lặng mù thông tin)
public struct InstantVoiceStepOutput {
    public let detections: [InstantVoiceDetection]
    public let rejectionLogs: [(rms: Float, reason: String)]
}

/// Bộ giải mã streaming tức thời ~0s (hop 20ms, cửa sổ 415ms, chạy <0.4ms bằng Apple Accelerate vDSP)
/// Khớp 1:1 với file trọng số nhị phân `InstantVoiceModel/instant_voice_v1.bin` (định dạng IVC2).
/// Toàn bộ hàm chạy tuần tự trên `processingQueue` của PersonalVoiceAIService (không tạo lock trên luồng real-time).
final class InstantVoiceZeroLatencyEngine {
    static let sampleRate: Int = 16_000
    static let nFFT: Int = 512
    static let log2N: vDSP_Length = 9
    static let halfFFT: Int = 256
    static let specBins: Int = 257
    static let winLen: Int = 400
    static let frameHop: Int = 160
    static let nMels: Int = 40
    static let nFrames: Int = 40
    static let winSamples: Int = (nFrames - 1) * frameHop + winLen // 6640 mẫu (415ms)
    static let streamHop: Int = 320 // 20ms mỗi nhịp quét
    static let numRawClasses: Int = 16
    static let numMergedClasses: Int = 15
    static let spkDim: Int = 192

    // Ánh xạ lớp gộp 1..14 -> PersonalVoiceCardLabel (0 = NONE; 13 = K = K_CA + K_GIA; 14 = HIDDEN)
    private static let mergedClassLabels: [PersonalVoiceCardLabel?] = [
        nil,
        .ace, .two, .three, .four, .five, .six, .seven,
        .eight, .nine, .ten, .jack, .queen, .king, .hidden
    ]

    // Trọng số đã fold BatchNorm + bảng lọc Mel + 15 tâm vân giọng CAM++ (192 chiều)
    private let melFBT: [Float]          // [257 x 40] row-major để nhân trực tiếp vDSP_mmul(power[40x257], melFBT[257x40])
    private let ownerCentroids: [[Float]] // 15 vector [192]: index 0 = global centroid, 1..14 = per-card centroids
    private let stemWMat: [Float]        // [64 x 120] ghép [w[:,:,0], w[:,:,1], w[:,:,2]]
    private let stemB: [Float]           // [64]

    private let b1DwW: [Float]; private let b1DwB: [Float] // [64 x 5], [64]
    private let b1PwW: [Float]; private let b1PwB: [Float] // [96 x 64], [96]

    private let b2DwW: [Float]; private let b2DwB: [Float] // [96 x 5], [96]
    private let b2PwW: [Float]; private let b2PwB: [Float] // [96 x 96], [96]

    private let b3DwW: [Float]; private let b3DwB: [Float] // [96 x 5], [96]
    private let b3PwW: [Float]; private let b3PwB: [Float] // [128 x 96], [128]

    private let b4DwW: [Float]; private let b4DwB: [Float] // [128 x 5], [128]
    private let b4PwW: [Float]; private let b4PwB: [Float] // [128 x 128], [128]

    private let fc1W: [Float]; private let fc1B: [Float]   // [64 x 512], [64]
    private let fc2W: [Float]; private let fc2B: [Float]   // [16 x 64], [16]

    // Tài nguyên DSP tái sử dụng (0 cấp phát rác trên mỗi hop 20ms)
    private let hannWin: [Float]
    private let fftSetup: FFTSetup
    private var preEmphBuf = [Float](repeating: 0, count: winSamples)
    private var fftReal = [Float](repeating: 0, count: halfFFT)
    private var fftImag = [Float](repeating: 0, count: halfFFT)
    private var powerBuf = [Float](repeating: 0, count: nFrames * specBins) // [40 x 257]
    private var melTmpBuf = [Float](repeating: 0, count: nFrames * nMels)   // [40 x 40] (T x M)
    private var melFeatBuf = [Float](repeating: 0, count: nMels * nFrames)  // [40 x 40] (M x T)

    // Bộ đệm trung gian mạng nơ-ron (tái sử dụng 100%)
    private var stemCols = [Float](repeating: 0, count: 120 * 40)
    private var hStem = [Float](repeating: 0, count: 64 * 40)
    private var hB1Dw = [Float](repeating: 0, count: 64 * 20)
    private var hB1 = [Float](repeating: 0, count: 96 * 20)
    private var hB2Dw = [Float](repeating: 0, count: 96 * 20)
    private var hB2 = [Float](repeating: 0, count: 96 * 20)
    private var hB3Dw = [Float](repeating: 0, count: 96 * 10)
    private var hB3 = [Float](repeating: 0, count: 128 * 10)
    private var hB4Dw = [Float](repeating: 0, count: 128 * 10)
    private var hB4 = [Float](repeating: 0, count: 128 * 10)
    private var poolFeat = [Float](repeating: 0, count: 512)
    private var fc1Out = [Float](repeating: 0, count: 64)
    private var logits16 = [Float](repeating: 0, count: numRawClasses)
    private var probs15 = [Float](repeating: 0, count: numMergedClasses)

    // Trạng thái streaming thời gian thực (hop 20ms = 320 mẫu)
    private var cleanPending = [Float]()
    private var rawPending = [Float]()
    private var cleanRing = [Float]()
    private var rawRing = [Float]()
    private var cleanHpPrevIn: Float = 0.0
    private var cleanHpPrevOut: Float = 0.0
    private var rawHpPrevIn: Float = 0.0
    private var rawHpPrevOut: Float = 0.0

    private var hopIndex: Int = 0
    private var bgRawRms: Float = 0.0020
    private var bgInit: Bool = false
    private var noiseDelay = [Float]()

    private var armed: Bool = true
    private var dippedSinceFire: Bool = true
    private var lastFiredClass: Int = 0
    private var lastFiredHop: Int = -100
    private var peakWinRms: Float = 0.0

    private var consecClass: Int = 0
    private var consecProbs = [Float]()
    private var noneCount: Int = 0
    private var nonCardSpeechHops: Int = 0
    private var chatterGuardUntilHop: Int = -1
    private var burstBestLabel: Int = 0
    private var burstBestProb: Float = 0.0
    private var burstBestRms: Float = 0.0
    private var burstDidEmit: Bool = false

    /// Trả về vector tâm vân giọng toàn cục 192 chiều (đã chuẩn hóa L2) để chia sẻ với nhánh 6000h khi bật Khóa giọng
    func embeddedGlobalOwnerCentroid() -> [Float] {
        return ownerCentroids[0]
    }

    init?(modelPath: String) {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: modelPath)) else {
            return nil
        }
        guard data.count >= 28 else { return nil }

        let parsed: (header: [UInt32], tensors: [[Float]])? = data.withUnsafeBytes { (rawBuf: UnsafeRawBufferPointer) -> ([UInt32], [[Float]])? in
            guard let base = rawBuf.baseAddress, rawBuf.count >= 28 else { return nil }
            // Magic "IVC2" (0x49, 0x56, 0x43, 0x32)
            guard rawBuf[0] == 0x49 && rawBuf[1] == 0x56 && rawBuf[2] == 0x43 && rawBuf[3] == 0x32 else { return nil }

            var offset = 4
            func readUInt32() -> UInt32? {
                guard offset + 4 <= rawBuf.count else { return nil }
                var val: UInt32 = 0
                memcpy(&val, base.advanced(by: offset), 4)
                offset += 4
                return UInt32(littleEndian: val)
            }

            var hdr = [UInt32]()
            for _ in 0..<6 {
                guard let v = readUInt32() else { return nil }
                hdr.append(v)
            }
            let version = hdr[0]
            let nMelsRead = Int(hdr[1])
            let nFramesRead = Int(hdr[2])
            let numClsRead = Int(hdr[3])
            let spkDimRead = Int(hdr[4])
            let nTensors = Int(hdr[5])

            guard version == 2,
                  nMelsRead == InstantVoiceZeroLatencyEngine.nMels,
                  nFramesRead == InstantVoiceZeroLatencyEngine.nFrames,
                  numClsRead == InstantVoiceZeroLatencyEngine.numRawClasses,
                  spkDimRead == InstantVoiceZeroLatencyEngine.spkDim,
                  nTensors == 24 else {
                return nil
            }

            var tensors = [[Float]]()
            tensors.reserveCapacity(nTensors)
            for _ in 0..<nTensors {
                guard let countU32 = readUInt32() else { return nil }
                let count = Int(countU32)
                let byteCount = count * MemoryLayout<Float>.size
                guard count > 0, offset + byteCount <= rawBuf.count else { return nil }
                var arr = [Float](repeating: 0, count: count)
                arr.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                    if let dstBase = dst.baseAddress {
                        memcpy(dstBase, base.advanced(by: offset), byteCount)
                    }
                }
                offset += byteCount
                tensors.append(arr)
            }
            return (hdr, tensors)
        }

        guard let (_, tensors) = parsed else { return nil }

        // Kiểm tra kích thước chính xác từng tensor để đảm bảo tuyệt đối không tràn bộ nhớ
        guard tensors[0].count == Self.nMels * Self.specBins,
              tensors[1].count == Self.numMergedClasses * Self.spkDim,
              tensors[2].count == 64 * Self.nMels * 3,
              tensors[3].count == 64,
              tensors[4].count == 64 * 5, tensors[5].count == 64,
              tensors[6].count == 96 * 64, tensors[7].count == 96,
              tensors[8].count == 96 * 5, tensors[9].count == 96,
              tensors[10].count == 96 * 96, tensors[11].count == 96,
              tensors[12].count == 96 * 5, tensors[13].count == 96,
              tensors[14].count == 128 * 96, tensors[15].count == 128,
              tensors[16].count == 128 * 5, tensors[17].count == 128,
              tensors[18].count == 128 * 128, tensors[19].count == 128,
              tensors[20].count == 64 * 512, tensors[21].count == 64,
              tensors[22].count == Self.numRawClasses * 64, tensors[23].count == Self.numRawClasses else {
            return nil
        }

        // Chuyển vị MEL_FB [40 x 257] -> melFBT [257 x 40]
        var fbT = [Float](repeating: 0, count: Self.specBins * Self.nMels)
        let fbRaw = tensors[0]
        for m in 0..<Self.nMels {
            let mOff = m * Self.specBins
            for k in 0..<Self.specBins {
                fbT[k * Self.nMels + m] = fbRaw[mOff + k]
            }
        }
        self.melFBT = fbT

        // Tách 15 vector tâm vân giọng CAM++ [15 x 192]
        var cents = [[Float]]()
        cents.reserveCapacity(Self.numMergedClasses)
        let cFlat = tensors[1]
        for idx in 0..<Self.numMergedClasses {
            let start = idx * Self.spkDim
            cents.append(Array(cFlat[start..<(start + Self.spkDim)]))
        }
        self.ownerCentroids = cents

        // Sắp xếp stemW [64, 40, 3] -> stemWMat [64, 120] với thứ tự [k=0 (40), k=1 (40), k=2 (40)]
        var sMat = [Float](repeating: 0, count: 64 * 120)
        let sRaw = tensors[2]
        for o in 0..<64 {
            let outRow = o * 120
            let rawBase = o * 120
            for c in 0..<Self.nMels {
                let cBase = rawBase + c * 3
                sMat[outRow + c] = sRaw[cBase]
                sMat[outRow + 40 + c] = sRaw[cBase + 1]
                sMat[outRow + 80 + c] = sRaw[cBase + 2]
            }
        }
        self.stemWMat = sMat
        self.stemB = tensors[3]

        self.b1DwW = tensors[4]; self.b1DwB = tensors[5]
        self.b1PwW = tensors[6]; self.b1PwB = tensors[7]
        self.b2DwW = tensors[8]; self.b2DwB = tensors[9]
        self.b2PwW = tensors[10]; self.b2PwB = tensors[11]
        self.b3DwW = tensors[12]; self.b3DwB = tensors[13]
        self.b3PwW = tensors[14]; self.b3PwB = tensors[15]
        self.b4DwW = tensors[16]; self.b4DwB = tensors[17]
        self.b4PwW = tensors[18]; self.b4PwB = tensors[19]
        self.fc1W = tensors[20]; self.fc1B = tensors[21]
        self.fc2W = tensors[22]; self.fc2B = tensors[23]

        // Cửa sổ Hann 400 mẫu khớp 1:1 Python
        var hw = [Float](repeating: 0, count: Self.winLen)
        let invWin = Float(2.0 * Double.pi / Double(Self.winLen))
        for n in 0..<Self.winLen {
            hw[n] = 0.5 * (1.0 - cosf(invWin * Float(n)))
        }
        self.hannWin = hw

        guard let setup = vDSP_create_fftsetup(Self.log2N, FFTRadix(kFFTRadix2)) else {
            return nil
        }
        self.fftSetup = setup

        cleanPending.reserveCapacity(1024)
        rawPending.reserveCapacity(1024)
        cleanRing.reserveCapacity(Self.winSamples + 2048)
        rawRing.reserveCapacity(Self.winSamples + 2048)
        noiseDelay.reserveCapacity(16)
        consecProbs.reserveCapacity(16)
    }

    deinit {
        vDSP_destroy_fftsetup(fftSetup)
    }

    func reset(clearNoiseFloor: Bool) {
        cleanPending.removeAll(keepingCapacity: true)
        rawPending.removeAll(keepingCapacity: true)
        cleanRing.removeAll(keepingCapacity: true)
        rawRing.removeAll(keepingCapacity: true)
        cleanHpPrevIn = 0
        cleanHpPrevOut = 0
        rawHpPrevIn = 0
        rawHpPrevOut = 0
        hopIndex = 0
        armed = true
        dippedSinceFire = true
        lastFiredClass = 0
        lastFiredHop = -100
        peakWinRms = 0
        consecClass = 0
        consecProbs.removeAll(keepingCapacity: true)
        noneCount = 0
        nonCardSpeechHops = 0
        chatterGuardUntilHop = -1
        burstBestLabel = 0
        burstBestProb = 0
        burstBestRms = 0
        burstDidEmit = false
        noiseDelay.removeAll(keepingCapacity: true)
        if clearNoiseFloor {
            bgRawRms = 0.0020
            bgInit = false
        }
    }

    /// Nạp luồng âm thanh 16kHz liên tục (đã qua GTCRN hoặc Mic Apple) và trả ngay các lá bài phát hiện tức thời (~0s) + log chẩn đoán
    func processSamples(
        cleanSamples: [Float],
        rawSamples: [Float],
        sensitivity: PersonalAISensitivity,
        ownerLockEnabled: Bool,
        liveOwnerCentroid: [Float]? = nil,
        computeOwnerEmbedding: (([Float]) -> [Float]?)?
    ) -> InstantVoiceStepOutput {
        guard !cleanSamples.isEmpty else {
            return InstantVoiceStepOutput(detections: [], rejectionLogs: [])
        }
        let count = cleanSamples.count
        let rawMatches = (rawSamples.count == count)
        let pendingBefore = cleanPending.count

        // Lọc HP80 liên tục (0.969) khớp tuyệt đối tập huấn luyện v4 (80-4000Hz)
        var cIn = cleanHpPrevIn
        var cOut = cleanHpPrevOut
        var rIn = rawHpPrevIn
        var rOut = rawHpPrevOut
        cleanPending.reserveCapacity(cleanPending.count + count)
        rawPending.reserveCapacity(rawPending.count + count)
        for i in 0..<count {
            let x = cleanSamples[i]
            let cy = 0.969 * (cOut + x - cIn)
            cIn = x
            cOut = cy
            cleanPending.append(cy)

            let rx = rawMatches ? rawSamples[i] : x
            let ry = 0.969 * (rOut + rx - rIn)
            rIn = rx
            rOut = ry
            rawPending.append(ry)
        }
        cleanHpPrevIn = cIn
        cleanHpPrevOut = cOut
        rawHpPrevIn = rIn
        rawHpPrevOut = rOut

        // Ngưỡng v4 đã kiểm chứng trên mic live (RIR + đọc chậm 0.55x-0.80x + mic sáng HP500/BT + 0 FP hội thoại & quạt)
        let probTh: Float
        let marginTh: Float
        let ownerTh: Float
        let minPk: Float
        let minRoomSnr: Float
        switch sensitivity {
        case .strict:
            probTh = 0.90
            marginTh = 0.56
            ownerTh = 0.36
            minPk = 0.0090
            minRoomSnr = 3.5
        case .balanced:
            probTh = 0.88
            marginTh = 0.52
            ownerTh = 0.33
            minPk = 0.0060
            minRoomSnr = 2.8
        case .sensitive:
            probTh = 0.84
            marginTh = 0.45
            ownerTh = 0.29
            minPk = 0.0045
            minRoomSnr = 2.4
        }

        // Cố ý dùng 28 hop (560ms), KHÔNG dùng 16 hop (320ms) vì đọc rõ chậm 350-450ms sẽ tự kích hoạt khóa chính mình (xem DEBUG_LOG.md)
        let nonCardChatterLimit: Int = 28
        var detections = [InstantVoiceDetection]()
        var rejectionLogs = [(rms: Float, reason: String)]()
        var fRms = [Float](repeating: 0, count: Self.nFrames)
        var consumedSamples = 0

        while cleanPending.count >= Self.streamHop {
            let hopC = Array(cleanPending.prefix(Self.streamHop))
            cleanPending.removeFirst(Self.streamHop)
            consumedSamples += Self.streamHop
            let hopR: [Float]
            if rawPending.count >= Self.streamHop {
                hopR = Array(rawPending.prefix(Self.streamHop))
                rawPending.removeFirst(Self.streamHop)
            } else {
                hopR = hopC
                rawPending.removeAll(keepingCapacity: true)
            }

            cleanRing.append(contentsOf: hopC)
            rawRing.append(contentsOf: hopR)
            if cleanRing.count > Self.winSamples + 1600 {
                let drop = cleanRing.count - Self.winSamples
                cleanRing.removeFirst(drop)
                if rawRing.count >= drop {
                    rawRing.removeFirst(drop)
                } else {
                    rawRing.removeAll(keepingCapacity: true)
                }
            }

            var cSq: Float = 0
            var rSq: Float = 0
            vDSP_dotpr(hopC, 1, hopC, 1, &cSq, vDSP_Length(Self.streamHop))
            vDSP_dotpr(hopR, 1, hopR, 1, &rSq, vDSP_Length(Self.streamHop))
            let cRms = sqrtf(cSq / Float(Self.streamHop))
            let rRms = sqrtf(rSq / Float(Self.streamHop))

            let hi = hopIndex
            hopIndex += 1

            guard cleanRing.count >= Self.winSamples, rawRing.count >= Self.winSamples else {
                if !bgInit {
                    bgRawRms = max(0.0005, min(0.05, rRms))
                    bgInit = true
                }
                continue
            }

            let winStart = cleanRing.count - Self.winSamples
            let rawStart = rawRing.count - Self.winSamples

            // Tính năng lượng 40 khung 10ms trong cửa sổ 415ms
            var winPk: Float = 0
            var rawPk: Float = 0
            for f in 0..<Self.nFrames {
                let cOff = winStart + f * Self.frameHop
                let rOff = rawStart + f * Self.frameHop
                var sqC: Float = 0
                var sqR: Float = 0
                for j in 0..<Self.frameHop {
                    let vc = cleanRing[cOff + j]
                    let vr = rawRing[rOff + j]
                    sqC += vc * vc
                    sqR += vr * vr
                }
                let rc = sqrtf(sqC / Float(Self.frameHop))
                let rr = sqrtf(sqR / Float(Self.frameHop))
                fRms[f] = rc
                if rc > winPk { winPk = rc }
                if rr > rawPk { rawPk = rr }
            }
            let roomSnr = rawPk / max(bgRawRms, 0.0005)

            // Cập nhật nền phòng THẬT trước GTCRN chỉ khi thực sự yên tĩnh
            let isQuietHop = (cRms < max(minPk * 0.80, bgRawRms * 1.45))
            if isQuietHop {
                noiseDelay.append(rRms)
                if noiseDelay.count > 8 {
                    let pr = noiseDelay.removeFirst()
                    if !bgInit {
                        bgRawRms = max(0.0005, min(0.05, pr))
                        bgInit = true
                    } else if pr < bgRawRms {
                        bgRawRms = max(0.0005, bgRawRms * 0.85 + pr * 0.15)
                    } else if pr < max(bgRawRms * 1.8, 0.012) {
                        bgRawRms = min(0.05, bgRawRms * 0.96 + pr * 0.04)
                    }
                }
            } else {
                noiseDelay.removeAll(keepingCapacity: true)
            }

            if !armed {
                if cRms < max(0.007, peakWinRms * 0.24) {
                    dippedSinceFire = true
                }
            }

            // Cổng chặn im lặng & nhiễu nền (bỏ qua CNN để tiết kiệm pin & đảm bảo 0 FP khi yên)
            let isFaint = (winPk < minPk * 2.2)
            if winPk < minPk || roomSnr < 1.7 || (isFaint && roomSnr < minRoomSnr) {
                consecClass = 0
                consecProbs.removeAll(keepingCapacity: true)
                noneCount += 1
                nonCardSpeechHops = 0
                if noneCount == 2 {
                    if !burstDidEmit && burstBestProb >= 0.45 && burstBestLabel > 0,
                       let nearLbl = Self.mergedClassLabels[burstBestLabel] {
                        let reason = String(format: "⚡0s chưa đủ chắc (%@ p=%.2f, rms=%.4f) -> chuyển 6000h", nearLbl.displaySymbol, burstBestProb, burstBestRms)
                        rejectionLogs.append((rms: burstBestRms, reason: reason))
                    }
                    burstBestLabel = 0
                    burstBestProb = 0
                    burstBestRms = 0
                    burstDidEmit = false
                }
                if noneCount >= 2 {
                    armed = true
                }
                continue
            }

            // Trích Log-Mel 40x40 (80-4000Hz) và chạy mạng InstantVoiceCNN v4 (<0.4ms!)
            extractLogMel40x40(from: cleanRing, startOffset: winStart)
            runForwardPassMerged15()

            var top1 = 0
            var p1: Float = probs15[0]
            var p2: Float = -1.0
            for c in 1..<Self.numMergedClasses {
                let p = probs15[c]
                if p > p1 {
                    p2 = p1
                    p1 = p
                    top1 = c
                } else if p > p2 {
                    p2 = p
                }
            }
            let margin = p1 - p2
            let isLoudSpeechHop = (cRms >= max(0.024, bgRawRms * 4.5))

            if top1 > 0 && p1 > burstBestProb {
                burstBestProb = p1
                burstBestLabel = top1
                burstBestRms = winPk
            }

            if top1 == 0 {
                consecClass = 0
                consecProbs.removeAll(keepingCapacity: true)
                noneCount += 1
                if isLoudSpeechHop {
                    nonCardSpeechHops += 1
                    if nonCardSpeechHops >= nonCardChatterLimit {
                        chatterGuardUntilHop = hi + 30
                    }
                } else {
                    nonCardSpeechHops = max(0, nonCardSpeechHops - 2)
                }
                if noneCount >= 2 && (dippedSinceFire || (hi - lastFiredHop) >= 12) {
                    armed = true
                }
                continue
            }

            // Ứng viên lá bài 1..14
            noneCount = 0
            let inChatter = (hi < chatterGuardUntilHop)
            let reqP: Float = inChatter ? max(probTh, 0.94) : probTh
            let reqM: Float = inChatter ? max(marginTh, 0.68) : marginTh

            if p1 >= (reqP - 0.14) && margin >= (reqM - 0.10) {
                if top1 == consecClass {
                    consecProbs.append(p1)
                } else {
                    consecClass = top1
                    consecProbs = [p1]
                }

                if !armed && top1 != lastFiredClass && (hi - lastFiredHop) >= 8 && dippedSinceFire {
                    armed = true
                }

                let nC = consecProbs.count
                let avg2: Float = nC >= 2 ? 0.5 * (consecProbs[nC - 2] + consecProbs[nC - 1]) : 0
                let max2: Float = nC >= 2 ? max(consecProbs[nC - 2], consecProbs[nC - 1]) : 0
                let avg3: Float = nC >= 3 ? (consecProbs[nC - 3] + consecProbs[nC - 2] + consecProbs[nC - 1]) / 3.0 : 0

                let tailRms = (fRms[36] + fRms[37] + fRms[38] + fRms[39]) * 0.25
                var bodyPk: Float = 0
                for f in 10..<38 {
                    if fRms[f] > bodyPk { bodyPk = fRms[f] }
                }
                let wordEnding = (tailRms < bodyPk * 0.90) || (nC >= 3)
                let fast2 = (nC >= 2 && avg2 >= reqP && max2 >= (reqP + 0.02) && margin >= reqM)
                let crisp3 = (!inChatter && nC >= 3 && avg3 >= (reqP - 0.08) && margin >= (reqM - 0.07))

                if armed && wordEnding && (fast2 || crisp3) {
                    var preMin: Float = fRms[0]
                    for f in 1..<12 {
                        if fRms[f] < preMin { preMin = fRms[f] }
                    }
                    let preDipOk = !inChatter || (preMin < bodyPk * 0.25)
                    if preDipOk {
                        var ownerOk = true
                        var ownerSim: Float = 1.0
                        var usedLock = false
                        var effThUsed: Float = ownerTh
                        if ownerLockEnabled, let embFn = computeOwnerEmbedding {
                            let winSlice = Array(cleanRing[winStart..<(winStart + Self.winSamples)])
                            if let emb = embFn(winSlice), emb.count == Self.spkDim {
                                usedLock = true
                                var embGlobalSim: Float = 0
                                var cSim: Float = 0
                                vDSP_dotpr(emb, 1, ownerCentroids[0], 1, &embGlobalSim, vDSP_Length(Self.spkDim))
                                vDSP_dotpr(emb, 1, ownerCentroids[top1], 1, &cSim, vDSP_Length(Self.spkDim))
                                // Nếu chủ máy đã thu thêm vân giọng trực tiếp trên mic iPhone -> lấy độ khớp cao nhất giữa mẫu nhúng & mic live!
                                var gSim = embGlobalSim
                                if let liveC = liveOwnerCentroid, liveC.count == Self.spkDim {
                                    var liveSim: Float = 0
                                    vDSP_dotpr(emb, 1, liveC, 1, &liveSim, vDSP_Length(Self.spkDim))
                                    if liveSim > gSim { gSim = liveSim }
                                    if liveSim > cSim { cSim = liveSim }
                                }
                                ownerSim = 0.65 * gSim + 0.35 * cSim
                                let effTh: Float = (roomSnr < 12.0) ? (ownerTh - 0.04) : ownerTh
                                effThUsed = effTh
                                ownerOk = (ownerSim >= effTh && gSim >= (effTh - 0.06))
                            }
                        }

                        armed = false
                        dippedSinceFire = false
                        lastFiredClass = top1
                        lastFiredHop = hi
                        peakWinRms = bodyPk
                        consecProbs.removeAll(keepingCapacity: true)

                        if ownerOk, let label = Self.mergedClassLabels[top1] {
                            nonCardSpeechHops = 0
                            chatterGuardUntilHop = -1
                            burstDidEmit = true
                            let confPct = max(70, min(99, Int(roundf(p1 * 100.0))))
                            let offsetInChunk = max(0, min(count, consumedSamples - pendingBefore))
                            detections.append(InstantVoiceDetection(
                                label: label,
                                confidence: confPct,
                                probability: p1,
                                ownerSimilarity: ownerSim,
                                usedOwnerLock: usedLock,
                                sampleOffsetInChunk: offsetInChunk
                            ))
                        } else if !ownerOk, let blockedLbl = Self.mergedClassLabels[top1] {
                            burstDidEmit = true
                            let reason = String(format: "🔒 [AI 0s] Khác giọng chủ (%@, sim=%.2f < %.2f)", blockedLbl.displaySymbol, ownerSim, effThUsed)
                            rejectionLogs.append((rms: bodyPk, reason: reason))
                        }
                    }
                }
            } else {
                consecClass = 0
                consecProbs.removeAll(keepingCapacity: true)
                if isLoudSpeechHop {
                    nonCardSpeechHops += 1
                    if nonCardSpeechHops >= nonCardChatterLimit {
                        chatterGuardUntilHop = hi + 30
                    }
                }
            }
        }

        return InstantVoiceStepOutput(detections: detections, rejectionLogs: rejectionLogs)
    }

    // MARK: - Frontend Log-Mel 40x40 khớp tuyệt đối Python (vDSP FFT 512)
    private func extractLogMel40x40(from ring: [Float], startOffset: Int) {
        // 1. Pre-emphasis 0.97
        let first = ring[startOffset]
        preEmphBuf[0] = first
        for i in 1..<Self.winSamples {
            preEmphBuf[i] = ring[startOffset + i] - 0.97 * ring[startOffset + i - 1]
        }

        // 2. 40 khung x Hann 400 -> FFT 512 -> Power spectrum [40 x 257]
        let scale025: Float = 0.25
        for f in 0..<Self.nFrames {
            let fOff = f * Self.frameHop
            // Gói chẵn/lẻ vào split complex (vDSP_fft_zrip) & điền 0 từ 400..511
            for k in 0..<(Self.winLen / 2) {
                let idx = 2 * k
                fftReal[k] = preEmphBuf[fOff + idx] * hannWin[idx]
                fftImag[k] = preEmphBuf[fOff + idx + 1] * hannWin[idx + 1]
            }
            for k in (Self.winLen / 2)..<Self.halfFFT {
                fftReal[k] = 0
                fftImag[k] = 0
            }

            fftReal.withUnsafeMutableBufferPointer { rPtr in
                fftImag.withUnsafeMutableBufferPointer { iPtr in
                    var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                    vDSP_fft_zrip(fftSetup, &split, 1, Self.log2N, FFTDirection(FFT_FORWARD))
                }
            }

            let pBase = f * Self.specBins
            // DC (k=0) & Nyquist (k=256 nằm ở fftImag[0]), chia 4 do vDSP_fft_zrip nhân 2 biên độ
            let dc = fftReal[0]
            let nyq = fftImag[0]
            powerBuf[pBase] = dc * dc * scale025
            powerBuf[pBase + Self.halfFFT] = nyq * nyq * scale025
            for k in 1..<Self.halfFFT {
                let re = fftReal[k]
                let im = fftImag[k]
                powerBuf[pBase + k] = (re * re + im * im) * scale025
            }
        }

        // 3. melTmpBuf [40 x 40] = powerBuf [40 x 257] * melFBT [257 x 40]
        vDSP_mmul(
            powerBuf, 1,
            melFBT, 1,
            &melTmpBuf, 1,
            vDSP_Length(Self.nFrames),
            vDSP_Length(Self.nMels),
            vDSP_Length(Self.specBins)
        )

        // 4. log(mel + 1e-6) + chuyển vị [T x M] -> melFeatBuf [M x T] + chuẩn hóa toàn cửa sổ (CMVN)
        var sum: Float = 0
        var sumSq: Float = 0
        for t in 0..<Self.nFrames {
            let tBase = t * Self.nMels
            for m in 0..<Self.nMels {
                let v = logf(melTmpBuf[tBase + m] + 1e-6)
                melFeatBuf[m * Self.nFrames + t] = v
                sum += v
                sumSq += v * v
            }
        }
        let nTotal = Float(Self.nMels * Self.nFrames)
        let mean = sum / nTotal
        let variance = max(0.0, (sumSq / nTotal) - mean * mean)
        let sd = sqrtf(variance)
        if sd < 1e-4 {
            for i in 0..<(Self.nMels * Self.nFrames) {
                melFeatBuf[i] = 0
            }
        } else {
            let invSd = 1.0 / sd
            for i in 0..<(Self.nMels * Self.nFrames) {
                melFeatBuf[i] = (melFeatBuf[i] - mean) * invSd
            }
        }
    }

    // MARK: - Suy luận mạng DS-Conv1D (vDSP_mmul, 0 cấp phát rác)
    private func runForwardPassMerged15() {
        // Stem Conv1D(40 -> 64, k=3, pad=1, stride=1) qua im2col [120 x 40] + vDSP_mmul
        for c in 0..<40 {
            let srcRow = c * 40
            let dst0 = c * 40
            let dst1 = (40 + c) * 40
            let dst2 = (80 + c) * 40
            stemCols[dst0] = 0
            for t in 1..<40 {
                stemCols[dst0 + t] = melFeatBuf[srcRow + t - 1]
            }
            for t in 0..<40 {
                stemCols[dst1 + t] = melFeatBuf[srcRow + t]
            }
            for t in 0..<39 {
                stemCols[dst2 + t] = melFeatBuf[srcRow + t + 1]
            }
            stemCols[dst2 + 39] = 0
        }
        vDSP_mmul(stemWMat, 1, stemCols, 1, &hStem, 1, 64, 40, 120)
        addBiasAndRelu(&hStem, bias: stemB, channels: 64, length: 40)

        // Block 1: DWConv(64, k=5, s=2) -> PWConv(64 -> 96)
        dwConv1DK5(input: hStem, c: 64, tIn: 40, stride: 2, w: b1DwW, b: b1DwB, out: &hB1Dw)
        vDSP_mmul(b1PwW, 1, hB1Dw, 1, &hB1, 1, 96, 20, 64)
        addBiasAndRelu(&hB1, bias: b1PwB, channels: 96, length: 20)

        // Block 2: DWConv(96, k=5, s=1) -> PWConv(96 -> 96) + Residual
        dwConv1DK5(input: hB1, c: 96, tIn: 20, stride: 1, w: b2DwW, b: b2DwB, out: &hB2Dw)
        vDSP_mmul(b2PwW, 1, hB2Dw, 1, &hB2, 1, 96, 20, 96)
        addBiasResidualAndRelu(&hB2, residual: hB1, bias: b2PwB, channels: 96, length: 20)

        // Block 3: DWConv(96, k=5, s=2) -> PWConv(96 -> 128)
        dwConv1DK5(input: hB2, c: 96, tIn: 20, stride: 2, w: b3DwW, b: b3DwB, out: &hB3Dw)
        vDSP_mmul(b3PwW, 1, hB3Dw, 1, &hB3, 1, 128, 10, 96)
        addBiasAndRelu(&hB3, bias: b3PwB, channels: 128, length: 10)

        // Block 4: DWConv(128, k=5, s=1) -> PWConv(128 -> 128) + Residual
        dwConv1DK5(input: hB3, c: 128, tIn: 10, stride: 1, w: b4DwW, b: b4DwB, out: &hB4Dw)
        vDSP_mmul(b4PwW, 1, hB4Dw, 1, &hB4, 1, 128, 10, 128)
        addBiasResidualAndRelu(&hB4, residual: hB3, bias: b4PwB, channels: 128, length: 10)

        // Position-Aware Temporal Pooling: mean[0:3], mean[3:7], mean[7:10], max[0:10] -> 512
        for c in 0..<128 {
            let row = c * 10
            let m1 = (hB4[row] + hB4[row + 1] + hB4[row + 2]) / 3.0
            let m2 = (hB4[row + 3] + hB4[row + 4] + hB4[row + 5] + hB4[row + 6]) * 0.25
            let m3 = (hB4[row + 7] + hB4[row + 8] + hB4[row + 9]) / 3.0
            var mx = hB4[row]
            for t in 1..<10 {
                let v = hB4[row + t]
                if v > mx { mx = v }
            }
            poolFeat[c] = m1
            poolFeat[128 + c] = m2
            poolFeat[256 + c] = m3
            poolFeat[384 + c] = mx
        }

        // FC1 (512 -> 64) + ReLU
        vDSP_mmul(fc1W, 1, poolFeat, 1, &fc1Out, 1, 64, 1, 512)
        for i in 0..<64 {
            let v = fc1Out[i] + fc1B[i]
            fc1Out[i] = v > 0 ? v : 0
        }

        // FC2 (64 -> 16) + Softmax + Gộp K_CA(13) + K_GIA(14) -> K(13), HIDDEN(15) -> 14
        vDSP_mmul(fc2W, 1, fc1Out, 1, &logits16, 1, vDSP_Length(Self.numRawClasses), 1, 64)
        var maxL: Float = -Float.greatestFiniteMagnitude
        for i in 0..<Self.numRawClasses {
            let v = logits16[i] + fc2B[i]
            logits16[i] = v
            if v > maxL { maxL = v }
        }
        var sumExp: Float = 0
        for i in 0..<Self.numRawClasses {
            let e = expf(logits16[i] - maxL)
            logits16[i] = e
            sumExp += e
        }
        let invSum = 1.0 / max(sumExp, 1e-9)
        for i in 0..<13 {
            probs15[i] = logits16[i] * invSum
        }
        probs15[13] = (logits16[13] + logits16[14]) * invSum
        probs15[14] = logits16[15] * invSum
    }

    @inline(__always)
    private func addBiasAndRelu(_ x: inout [Float], bias: [Float], channels: Int, length: Int) {
        for c in 0..<channels {
            let b = bias[c]
            let row = c * length
            for t in 0..<length {
                let v = x[row + t] + b
                x[row + t] = v > 0 ? v : 0
            }
        }
    }

    @inline(__always)
    private func addBiasResidualAndRelu(_ x: inout [Float], residual: [Float], bias: [Float], channels: Int, length: Int) {
        for c in 0..<channels {
            let b = bias[c]
            let row = c * length
            for t in 0..<length {
                let idx = row + t
                let v = x[idx] + b + residual[idx]
                x[idx] = v > 0 ? v : 0
            }
        }
    }

    @inline(__always)
    private func dwConv1DK5(input: [Float], c: Int, tIn: Int, stride: Int, w: [Float], b: [Float], out: inout [Float]) {
        let tOut = (tIn + stride - 1) / stride
        for ch in 0..<c {
            let inRow = ch * tIn
            let outRow = ch * tOut
            let wOff = ch * 5
            let w0 = w[wOff]
            let w1 = w[wOff + 1]
            let w2 = w[wOff + 2]
            let w3 = w[wOff + 3]
            let w4 = w[wOff + 4]
            let bias = b[ch]
            for t in 0..<tOut {
                let center = t * stride
                let x0: Float = (center - 2 >= 0) ? input[inRow + center - 2] : 0
                let x1: Float = (center - 1 >= 0) ? input[inRow + center - 1] : 0
                let x2: Float = input[inRow + center]
                let x3: Float = (center + 1 < tIn) ? input[inRow + center + 1] : 0
                let x4: Float = (center + 2 < tIn) ? input[inRow + center + 2] : 0
                let v = x0 * w0 + x1 * w1 + x2 * w2 + x3 * w3 + x4 * w4 + bias
                out[outRow + t] = v > 0 ? v : 0
            }
        }
    }
}
