import Foundation
import SwiftUI
import Combine

public enum InputMode: String, CaseIterable, Identifiable {
    case roundRobin = "Chia Tuần Tự (Tụ 1 ➔ Tụ 2 ➔ Tụ 3)"
    case manual = "Chọn Thủ Công Từng Tụ"
    
    public var id: String { rawValue }
    
    public var shortTitle: String {
        switch self {
        case .roundRobin: return "Chia Tuần Tự"
        case .manual: return "Chọn Từng Tụ"
        }
    }
}

/// 3 chế độ hiển thị chính đồng nhất trên thanh điều hướng App Nhập
public enum AppInputViewMode: String, CaseIterable, Identifiable {
    case keyboard = "keyboard"
    case voice = "voice"
    case remote = "remote"

    public var id: String { rawValue }

    public var shortTitle: String {
        switch self {
        case .keyboard: return "⌨️ Bàn phím"
        case .voice: return "🎙️ Giọng nói"
        case .remote: return "📡 Nhận từ xa"
        }
    }
}

public class GameViewModel: ObservableObject {
    @Published public var gameType: GameType = .lieng3 {
        didSet {
            resetTable()
        }
    }
    
    @Published public var suitPreset: SuitRulePreset {
        didSet {
            UserDefaults.standard.set(suitPreset.rawValue, forKey: "saved_suit_preset")
            if hasCalculatedResults {
                calculateResults(announceAudio: false)
            }
        }
    }
    
    @Published public var inputMode: InputMode = .roundRobin
    @Published public var numberOfPlayers: Int = 3 {
        didSet {
            updatePlayerCount()
        }
    }
    
    @Published public var players: [Player] = []
    @Published public var communityCards: [Card] = []
    @Published public var selectedPlayerIndex: Int = 0
    @Published public var isSelectingCommunity: Bool = false
    @Published public var roundRobinPointer: Int = 0
    
    // Result State
    @Published public var hasCalculatedResults: Bool = false
    @Published public var isShowResultModal: Bool = false {
        didSet {
            // Bất cứ lúc nào bảng kết quả hiện lên đều dừng mic ngay lập tức
            if isShowResultModal {
                stopAllVoiceRecording()
            }
        }
    }
    @Published public var isShowingHistory: Bool = false
    @Published public var showdownSummary: String = ""
    @Published public var confrontationMatrix: [[String]] = []
    
    // Match History
    @Published public var history: [MatchHistoryRecord] = []
    
    // Action History for Undo
    private var actionHistory: [(card: Card, target: String)] = []
    public var canUndo: Bool { !actionHistory.isEmpty }
    
    // Voice Recognition - Realtime Confirmed Cards Snapshot
    @Published public var voiceService = SpeechRecognitionService()
    @Published public var personalVoiceAI = PersonalVoiceAIService()
    @Published public var remoteVoiceStream = RemoteVoiceStreamService.shared
    @Published public var voiceBannerText: String? = nil

    /// Sử dụng iPhone làm Mic chống ồn phần cứng (Apple VPIO / 48kHz raw) -> Server1 xử lý chống ồn Discord + AI giải mã số không ghép chữ
    @Published public var useServerVoiceAI: Bool {
        didSet {
            guard oldValue != useServerVoiceAI else { return }
            UserDefaults.standard.set(useServerVoiceAI, forKey: "server1_use_server_voice_ai")
            if isAnyVoiceRecording {
                stopAllVoiceRecording()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    self?.startVoiceRecordingNow()
                }
            }
        }
    }

    // Chống trùng gói khi cùng 1 máy iPhone nhận đồng thời qua /ws/voice và Socket.IO (keyed theo voiceSessionId:seq để không bao giờ nuốt lá sau reconnect)
    private var recentServerVoiceKeys: Set<String> = []
    private var lastServerVoiceCardStamp: (value: String, time: CFAbsoluteTime)? = nil
    private var lastServerVoiceSessionAndCard: (sessionId: String, cardValue: String, time: CFAbsoluteTime)? = nil
    
    // Chỉ sử dụng AI Tự Train / Server AI (đã tắt hoàn toàn Apple Speech ghép chữ)
    public var usePersonalTrainedAI: Bool { true }
    
    // Âm thanh phản hồi khi nhập/nhận lá bài (Mặc định: Đọc tên lá có/không chất tương ứng)
    @Published public var voiceFeedbackMode: VoiceFeedbackMode {
        didSet {
            UserDefaults.standard.set(voiceFeedbackMode.rawValue, forKey: "voice_feedback_mode")
            if voiceFeedbackMode == .off {
                VoiceFeedbackAudioService.shared.stopSpeakingIfNeeded()
            }
        }
    }
    
    // Đọc to 2 nhà lớn nhất (mỗi nhà 2 lần) + lý do thắng khi hiện bảng kết quả (Mặc định: BẬT)
    @Published public var announceResultsEnabled: Bool {
        didSet {
            UserDefaults.standard.set(announceResultsEnabled, forKey: "announce_results_enabled")
            if !announceResultsEnabled {
                VoiceFeedbackAudioService.shared.stopSpeakingIfNeeded()
            }
        }
    }
    
    public var isAnyVoiceRecording: Bool {
        return voiceService.isRecording || personalVoiceAI.isRecording || remoteVoiceStream.isStreamingOrConnecting
    }
    private struct SegmentMirrorSlot {
        let rank: Rank
        let isHidden: Bool
        let isSuppressed: Bool
    }
    public private(set) var confirmedVoiceCards: [Card] = []
    public private(set) var currentSegmentConfirmedCards: [Card] = []
    private var currentSegmentMirrorCards: [SegmentMirrorSlot] = []
    private var pendingTenCard: ParsedVoiceCard? = nil
    private var pendingTenWorkItem: DispatchWorkItem? = nil
    private var processedVoiceCardsCount: Int = 0
    private var currentVoiceSegmentID: Int = 0
    private var lastVoiceCardPlacedTime: CFAbsoluteTime = 0
    private var lastPlacedVoiceRank: Rank? = nil
    private var lastPlacedVoiceWasHidden: Bool = false
    private var lastProcessedTokenIndex: Int = -1
    private var lastProcessedVoiceText: String = ""
    
    // Rank-Only Mode (A->K) for 3 Cây & 2 Lá
    @Published public var isRankOnlyMode: Bool {
        didSet {
            UserDefaults.standard.set(isRankOnlyMode, forKey: "isRankOnlyMode")
            if isReadyToCalculate {
                calculateResults(announceAudio: false)
            }
        }
    }
    
    @Published public var showVoiceLicenseModal: Bool = false
    
    // Voice-Only Mode (Hides keyboard, shows large mic & voice actions)
    @Published public var isVoiceMode: Bool {
        didSet {
            if isVoiceMode && !LicenseService.shared.isVoiceUnlocked {
                DispatchQueue.main.async {
                    self.isVoiceMode = false
                    self.showVoiceLicenseModal = true
                }
                return
            }
            UserDefaults.standard.set(isVoiceMode, forKey: "isVoiceMode")
        }
    }

    // Online Remote Live Keypad Session (Nhập từ màn hình Live Web truyền về App)
    @Published public var isOnlineRemoteMode: Bool = false {
        didSet {
            if isOnlineRemoteMode {
                startOnlineRemoteSession()
            } else {
                stopOnlineRemoteSession()
            }
        }
    }
    @Published public var isOnlineRemoteConnected: Bool = false

    // Live Web Sync Switch (Công tắc đồng bộ bài giọng nói và reset/hoàn tác 2 chiều với Web Live)
    @Published public var isLiveSyncEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isLiveSyncEnabled, forKey: "isLiveSyncEnabled")
            if isLiveSyncEnabled {
                startLiveSyncSession()
            } else if !isOnlineRemoteMode {
                stopLiveSyncSession()
            }
        }
    }

    // Floating Close Button (Nút Đóng nổi thứ 2 trong Bảng Điểm)
    @Published public var isFloatingCloseButtonEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isFloatingCloseButtonEnabled, forKey: "isFloatingCloseButtonEnabled")
        }
    }

    @Published public var floatingCloseButtonRatioX: CGFloat {
        didSet {
            UserDefaults.standard.set(Double(floatingCloseButtonRatioX), forKey: "floatingCloseButtonRatioX")
        }
    }

    @Published public var floatingCloseButtonRatioY: CGFloat {
        didSet {
            UserDefaults.standard.set(Double(floatingCloseButtonRatioY), forKey: "floatingCloseButtonRatioY")
        }
    }

    @Published public var floatingCloseButtonSize: CGFloat {
        didSet {
            UserDefaults.standard.set(Double(floatingCloseButtonSize), forKey: "floatingCloseButtonSize")
        }
    }

    
    public var isRankOnlyActive: Bool {
        return isRankOnlyMode
    }
    
    public func targetCards(for playerIndex: Int) -> Int {
        if gameType == .phom9 {
            return playerIndex == 0 ? 10 : 9
        }
        return gameType.cardsPerPlayer
    }
    
    public func renamePlayer(at index: Int, to newName: String) {
        guard index >= 0 && index < players.count else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            players[index].name = trimmed
        }
    }
    
    private var cancellables = Set<AnyCancellable>()
    
    public init() {
        if let savedPresetRaw = UserDefaults.standard.string(forKey: "saved_suit_preset"),
           let savedPreset = SuitRulePreset(rawValue: savedPresetRaw) {
            self.suitPreset = savedPreset
        } else {
            self.suitPreset = .diamondFirst
        }
        self.isRankOnlyMode = UserDefaults.standard.bool(forKey: "isRankOnlyMode")
        LicenseService.shared.checkLicenseOffline()
        let savedVoice = UserDefaults.standard.bool(forKey: "isVoiceMode")
        self.isVoiceMode = LicenseService.shared.isVoiceUnlocked && savedVoice
        if UserDefaults.standard.object(forKey: "voice_feedback_mode") != nil,
           let savedFeedback = VoiceFeedbackMode(rawValue: UserDefaults.standard.integer(forKey: "voice_feedback_mode")) {
            self.voiceFeedbackMode = savedFeedback
        } else {
            self.voiceFeedbackMode = .off
        }
        if UserDefaults.standard.object(forKey: "announce_results_enabled") != nil {
            self.announceResultsEnabled = UserDefaults.standard.bool(forKey: "announce_results_enabled")
        } else {
            self.announceResultsEnabled = true
        }
        if UserDefaults.standard.object(forKey: "isFloatingCloseButtonEnabled") != nil {
            self.isFloatingCloseButtonEnabled = UserDefaults.standard.bool(forKey: "isFloatingCloseButtonEnabled")
        } else {
            self.isFloatingCloseButtonEnabled = true
        }
        let savedRatioX = UserDefaults.standard.double(forKey: "floatingCloseButtonRatioX")
        self.floatingCloseButtonRatioX = savedRatioX > 0 ? CGFloat(savedRatioX) : 0.85
        let savedRatioY = UserDefaults.standard.double(forKey: "floatingCloseButtonRatioY")
        self.floatingCloseButtonRatioY = savedRatioY > 0 ? CGFloat(savedRatioY) : 0.85
        let savedSize = UserDefaults.standard.double(forKey: "floatingCloseButtonSize")
        self.floatingCloseButtonSize = savedSize > 0 ? CGFloat(savedSize) : 60
        if UserDefaults.standard.object(forKey: "isLiveSyncEnabled") != nil {
            self.isLiveSyncEnabled = UserDefaults.standard.bool(forKey: "isLiveSyncEnabled")
        } else {
            self.isLiveSyncEnabled = true // Mặc định BẬT để sẵn sàng đồng bộ sang Web
        }
        if UserDefaults.standard.object(forKey: "server1_use_server_voice_ai") != nil {
            self.useServerVoiceAI = UserDefaults.standard.bool(forKey: "server1_use_server_voice_ai")
        } else {
            self.useServerVoiceAI = true // Mặc định dùng Mic iPhone -> Server1 Voice AI (tự fallback Offline nếu mất mạng)
        }
        VoiceFeedbackAudioService.shared.onSpeakerTTSStateChanged = { [weak self] active in
            self?.personalVoiceAI.setTTSPlaybackActive(active)
            self?.remoteVoiceStream.setTTSPlaybackActive(active)
        }
        setupInitialPlayers()
        setupVoiceServiceObservation()
        NotificationCenter.default.publisher(for: .appAuthSessionUpdated)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                if self.isLiveSyncEnabled || self.isOnlineRemoteMode || self.useServerVoiceAI {
                    self.startRemoteSocketConnection()
                }
                self.remoteVoiceStream.fetchServerAliases { [weak self] _ in
                    guard let self = self else { return }
                    self.personalVoiceAI.applySyncedServerAliases(self.remoteVoiceStream.serverAliases)
                }
            }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: .licenseLost)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                if self.isAnyVoiceRecording {
                    self.stopAllVoiceRecording()
                }
                if self.isVoiceMode {
                    self.isVoiceMode = false
                }
                self.voiceBannerText = "🔒 Bản quyền giọng nói không còn hiệu lực trên máy chủ."
            }
            .store(in: &cancellables)
        if self.isLiveSyncEnabled || self.useServerVoiceAI {
            startLiveSyncSession()
        }
        // Đồng bộ ngay từ đồng âm đã lưu trên Server1 về cả bộ giải mã Offline trên máy
        self.personalVoiceAI.applySyncedServerAliases(self.remoteVoiceStream.serverAliases)
        self.remoteVoiceStream.fetchServerAliases { [weak self] _ in
            guard let self = self else { return }
            self.personalVoiceAI.applySyncedServerAliases(self.remoteVoiceStream.serverAliases)
        }
    }

    public var activeInputViewMode: AppInputViewMode {
        get {
            if isOnlineRemoteMode { return .remote }
            if isVoiceMode && LicenseService.shared.isVoiceUnlocked { return .voice }
            return .keyboard
        }
        set {
            switch newValue {
            case .keyboard:
                if isOnlineRemoteMode { isOnlineRemoteMode = false }
                if isVoiceMode { isVoiceMode = false }
            case .voice:
                if !LicenseService.shared.isVoiceUnlocked {
                    showVoiceLicenseModal = true
                    return
                }
                if isOnlineRemoteMode { isOnlineRemoteMode = false }
                if !isVoiceMode { isVoiceMode = true }
            case .remote:
                if isVoiceMode { isVoiceMode = false }
                if !isOnlineRemoteMode { isOnlineRemoteMode = true }
            }
        }
    }

    public func cycleVoiceFeedbackMode() {
        switch voiceFeedbackMode {
        case .ting: voiceFeedbackMode = .speakCard
        case .speakCard: voiceFeedbackMode = .off
        case .off: voiceFeedbackMode = .ting
        }
    }

    public func reconnectServerSync() {
        isLiveSyncEnabled = true
        if LiveRemoteSocketService.shared.onServerVoiceCardReceived == nil {
            startRemoteSocketConnection()
        } else {
            LiveRemoteSocketService.shared.forceReconnect()
        }
        remoteVoiceStream.fetchServerAliases { [weak self] _ in
            guard let self = self else { return }
            self.personalVoiceAI.applySyncedServerAliases(self.remoteVoiceStream.serverAliases)
        }
    }
    
    private func setupVoiceServiceObservation() {
        voiceService.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        personalVoiceAI.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        remoteVoiceStream.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
    }
    
    public func stopAllVoiceRecording() {
        personalVoiceAI.stopRecording()
        if remoteVoiceStream.isStreamingOrConnecting {
            remoteVoiceStream.stopStreaming()
        }
        // Apple Speech đã tắt hoàn toàn: chỉ đồng bộ lại trạng thái UI của voiceService,
        // KHÔNG gọi voiceService.stopRecording() để tránh luồng nền gọi AVAudioSession.setActive(false) làm tắt mic AI mới mở.
        if voiceService.isRecording {
            voiceService.syncExternalStatus(
                isRecording: false,
                audioLevel: 0.0,
                clarityStatus: "⚪ Sẵn sàng",
                clarityColor: "gray",
                inputDeviceName: useServerVoiceAI ? remoteVoiceStream.currentInputDeviceName : personalVoiceAI.currentInputDeviceName
            )
        }
    }
    
    private func setupInitialPlayers() {
        players = (0..<numberOfPlayers).map { i in
            Player(name: "Tụ \(i + 1)")
        }
    }
    
    private func updatePlayerCount() {
        if players.count < numberOfPlayers {
            for i in players.count..<numberOfPlayers {
                players.append(Player(name: "Tụ \(i + 1)"))
            }
        } else if players.count > numberOfPlayers {
            players = Array(players.prefix(numberOfPlayers))
        }
        resetTable()
    }
    
    public func resetTable(isFromRemote: Bool = false) {
        LicenseService.shared.checkLicenseOffline()
        let shouldAutoRecord = LicenseService.shared.isVoiceUnlocked && (isVoiceMode || isAnyVoiceRecording)
        if isAnyVoiceRecording {
            stopAllVoiceRecording()
            voiceBannerText = nil
        }
        VoiceFeedbackAudioService.shared.stopSpeakingIfNeeded()
        for i in 0..<players.count {
            players[i].clearCards()
        }
        communityCards.removeAll()
        roundRobinPointer = 0
        selectedPlayerIndex = 0
        isSelectingCommunity = false
        hasCalculatedResults = false
        isShowResultModal = false
        showdownSummary = ""
        confrontationMatrix.removeAll()
        actionHistory.removeAll()
        confirmedVoiceCards.removeAll()
        currentSegmentConfirmedCards.removeAll()
        currentSegmentMirrorCards.removeAll()
        pendingTenWorkItem?.cancel()
        pendingTenWorkItem = nil
        pendingTenCard = nil
        processedVoiceCardsCount = 0
        currentVoiceSegmentID = 0
        lastVoiceCardPlacedTime = 0
        lastPlacedVoiceRank = nil
        lastPlacedVoiceWasHidden = false
        lastProcessedTokenIndex = -1
        lastProcessedVoiceText = ""
        recentServerVoiceKeys.removeAll()
        lastServerVoiceCardStamp = nil
        if remoteVoiceStream.isConnected {
            remoteVoiceStream.sendResetRound()
        }
        
        if shouldAutoRecord {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.autoStartVoiceForNewRound()
            }
        }
        if !isFromRemote && (isLiveSyncEnabled || isOnlineRemoteMode || useServerVoiceAI) {
            LiveRemoteSocketService.shared.sendRemoteCard(cardValue: nil, action: "CLEAR")
            LiveRemoteSocketService.shared.sendClearRoundResult(clearCards: true)
        }
    }
    
    public func startNewRound() {
        LicenseService.shared.checkLicenseOffline()
        let shouldAutoRecord = LicenseService.shared.isVoiceUnlocked && (isVoiceMode || isAnyVoiceRecording)
        if isAnyVoiceRecording {
            stopAllVoiceRecording()
            voiceBannerText = nil
        }
        VoiceFeedbackAudioService.shared.stopSpeakingIfNeeded()
        for i in 0..<players.count {
            players[i].clearCards()
        }
        communityCards.removeAll()
        actionHistory.removeAll()
        isSelectingCommunity = false
        hasCalculatedResults = false
        isShowResultModal = false
        showdownSummary = ""
        confrontationMatrix.removeAll()
        roundRobinPointer = 0
        selectedPlayerIndex = 0
        confirmedVoiceCards.removeAll()
        currentSegmentConfirmedCards.removeAll()
        currentSegmentMirrorCards.removeAll()
        pendingTenWorkItem?.cancel()
        pendingTenWorkItem = nil
        pendingTenCard = nil
        processedVoiceCardsCount = 0
        currentVoiceSegmentID = 0
        lastVoiceCardPlacedTime = 0
        lastPlacedVoiceRank = nil
        lastPlacedVoiceWasHidden = false
        lastProcessedTokenIndex = -1
        lastProcessedVoiceText = ""
        recentServerVoiceKeys.removeAll()
        lastServerVoiceCardStamp = nil
        if remoteVoiceStream.isConnected {
            remoteVoiceStream.sendResetRound()
        }
        
        if shouldAutoRecord {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.autoStartVoiceForNewRound()
            }
        }
        if isLiveSyncEnabled || isOnlineRemoteMode || useServerVoiceAI {
            LiveRemoteSocketService.shared.sendRemoteCard(cardValue: nil, action: "CLEAR")
            LiveRemoteSocketService.shared.sendClearRoundResult(clearCards: true)
        }
    }
    
    public func autoStartVoiceForNewRound() {
        LicenseService.shared.checkLicenseOffline()
        guard LicenseService.shared.isVoiceUnlocked else {
            self.isVoiceMode = false
            self.stopAllVoiceRecording()
            self.voiceBannerText = nil
            self.showVoiceLicenseModal = true
            return
        }

        confirmedVoiceCards.removeAll()
        currentSegmentConfirmedCards.removeAll()
        currentSegmentMirrorCards.removeAll()
        pendingTenWorkItem?.cancel()
        pendingTenWorkItem = nil
        pendingTenCard = nil
        processedVoiceCardsCount = 0
        currentVoiceSegmentID = 0
        lastVoiceCardPlacedTime = 0
        lastPlacedVoiceRank = nil
        lastPlacedVoiceWasHidden = false
        lastProcessedTokenIndex = -1
        lastProcessedVoiceText = ""

        startActiveVoiceEngine(errorDuration: 3.0)
    }
    
    // Check if a card is currently assigned
    public func cardOwner(_ card: Card) -> String? {
        for p in players {
            if p.cards.contains(card) {
                return p.name
            }
        }
        if communityCards.contains(card) {
            return "Bài chung"
        }
        return nil
    }
    
    private var pendingLeadingCardForResult: Card? = nil
    private var isHandlingServerVoiceCard: Bool = false
    
    private func triggerCardEnteredFeedback(card: Card) {
        // Khi đang dùng Mic Server1 hoặc nhận lá bài từ Server1 Voice AI:
        // Không phát tiếng "Ting" và không đọc lại tên lá bài (vì số đã hiển thị trực tiếp lên Web,
        // đồng thời loại bỏ 100% nguy cơ dội âm thanh iPhone quay ngược vào micro).
        if remoteVoiceStream.isStreaming || isHandlingServerVoiceCard || (useServerVoiceAI && isVoiceMode) {
            pendingLeadingCardForResult = nil
            return
        }
        let willShowResults = isReadyToCalculate && gameType != .xiTo2
        let willCombineWithResult = willShowResults && announceResultsEnabled
        if willCombineWithResult && voiceFeedbackMode == .speakCard {
            pendingLeadingCardForResult = card
        } else {
            pendingLeadingCardForResult = nil
        }
        VoiceFeedbackAudioService.shared.playCardConfirmed(
            card: card,
            includeSuit: (!card.isRankOnly && !card.isHidden),
            isRoundComplete: isReadyToCalculate,
            willAnnounceResults: willCombineWithResult,
            isMicActive: isAnyVoiceRecording,
            mode: voiceFeedbackMode
        )
    }
    
    public func replayResultAnnouncement() {
        guard hasCalculatedResults else { return }
        VoiceFeedbackAudioService.shared.announceTopTwoResults(
            players: players,
            gameType: gameType,
            leadingCard: nil,
            delaySec: 0.0,
            isMicActiveProvider: { [weak self] in self?.isAnyVoiceRecording ?? false }
        )
    }
    
    // Handle card click
    public func onCardTapped(_ card: Card, isFromRemote: Bool = false) {
        // If already selected, do NOT remove from keypad! (Users must tap the card on the player's mat to remove)
        if cardOwner(card) != nil {
            return
        }
        
        let historyCountBefore = actionHistory.count
        let commTargetCount = gameType.communityCardsCount
        let allPlayersFull = !players.isEmpty && players.indices.allSatisfy { players[$0].cards.count >= targetCards(for: $0) }
        
        if (isSelectingCommunity || allPlayersFull) && commTargetCount > 0 && communityCards.count < commTargetCount {
            communityCards.append(card)
            actionHistory.append((card: card, target: "COMMUNITY"))
            isSelectingCommunity = communityCards.count < commTargetCount
            if actionHistory.count > historyCountBefore, let added = actionHistory.last?.card {
                triggerCardEnteredFeedback(card: added)
                if !isFromRemote && (isLiveSyncEnabled || isOnlineRemoteMode) {
                    syncSingleCardToWeb(added)
                }
            }
            if isReadyToCalculate {
                calculateResults()
            }
            return
        } else if inputMode == .roundRobin {
            // Find next player who still needs cards
            var dealtToPlayer = false
            var attempts = 0
            while attempts < players.count {
                let idx = (roundRobinPointer + attempts) % players.count
                let targetCount = targetCards(for: idx)
                if players[idx].cards.count < targetCount {
                    players[idx].cards.append(card)
                    actionHistory.append((card: card, target: players[idx].id))
                    
                    // Find next player who actually still needs cards!
                    var nextNeedingIdx: Int? = nil
                    for offset in 1...players.count {
                        let checkIdx = (idx + offset) % players.count
                        if players[checkIdx].cards.count < targetCards(for: checkIdx) {
                            nextNeedingIdx = checkIdx
                            break
                        }
                    }
                    
                    if let next = nextNeedingIdx {
                        roundRobinPointer = next
                        isSelectingCommunity = false
                    } else if commTargetCount > 0 && communityCards.count < commTargetCount {
                        // All players full, but community cards still needed
                        isSelectingCommunity = true
                    }
                    
                    dealtToPlayer = true
                    break
                }
                attempts += 1
            }
            
            // If all players have full cards, deal to community cards
            if !dealtToPlayer && commTargetCount > 0 && communityCards.count < commTargetCount {
                communityCards.append(card)
                actionHistory.append((card: card, target: "COMMUNITY"))
                isSelectingCommunity = communityCards.count < commTargetCount
            }
            
        } else {
            // Manual selection mode
            if isSelectingCommunity {
                if communityCards.count < commTargetCount {
                    communityCards.append(card)
                    actionHistory.append((card: card, target: "COMMUNITY"))
                    isSelectingCommunity = communityCards.count < commTargetCount
                }
            } else if selectedPlayerIndex < players.count {
                let targetCount = targetCards(for: selectedPlayerIndex)
                if players[selectedPlayerIndex].cards.count < targetCount {
                    players[selectedPlayerIndex].cards.append(card)
                    actionHistory.append((card: card, target: players[selectedPlayerIndex].id))
                    
                    // Auto-advance to next player who still needs cards if current player is full
                    if players[selectedPlayerIndex].cards.count == targetCards(for: selectedPlayerIndex) {
                        var nextNeedingIdx: Int? = nil
                        for offset in 1..<players.count {
                            let checkIdx = (selectedPlayerIndex + offset) % players.count
                            if players[checkIdx].cards.count < targetCards(for: checkIdx) {
                                nextNeedingIdx = checkIdx
                                break
                            }
                        }
                        
                        if let next = nextNeedingIdx {
                            selectedPlayerIndex = next
                        } else if commTargetCount > 0 && communityCards.count < commTargetCount {
                            isSelectingCommunity = true
                        }
                    }
                } else if commTargetCount > 0 && communityCards.count < commTargetCount {
                    communityCards.append(card)
                    actionHistory.append((card: card, target: "COMMUNITY"))
                }
            }
        }
        
        if actionHistory.count > historyCountBefore, let added = actionHistory.last?.card {
            triggerCardEnteredFeedback(card: added)
            if !isFromRemote && (isLiveSyncEnabled || isOnlineRemoteMode) {
                syncSingleCardToWeb(added)
            }
        }
        
        // Auto-calculate immediately when all cards are dealt (no need to press "So bài")
        if isReadyToCalculate {
            calculateResults()
        }
    }
    
    // Clear Community Cards (Dấu X xóa nhanh bài chung cho Poker)
    public func clearCommunityCards() {
        actionHistory.removeAll { $0.target == "COMMUNITY" }
        communityCards.removeAll()
        isSelectingCommunity = true
        clearResultsState()
    }

    // Rank-Only Tap Handler (allows multiple taps of the same rank without locking)
    public func onRankTapped(_ rank: Rank, isFromRemote: Bool = false) {
        clearResultsState()
        
        let historyCountBefore = actionHistory.count
        let cardId = "rank_\(rank.rawValue)_\(UUID().uuidString)"
        let card = Card(rank: rank, suit: .spades, customId: cardId, isRankOnly: true)
        let commTargetCount = gameType.communityCardsCount
        let allPlayersFull = !players.isEmpty && players.indices.allSatisfy { players[$0].cards.count >= targetCards(for: $0) }
        
        if (isSelectingCommunity || allPlayersFull) && commTargetCount > 0 && communityCards.count < commTargetCount {
            communityCards.append(card)
            actionHistory.append((card: card, target: "COMMUNITY"))
            isSelectingCommunity = communityCards.count < commTargetCount
            if actionHistory.count > historyCountBefore, let added = actionHistory.last?.card {
                triggerCardEnteredFeedback(card: added)
                if !isFromRemote && (isLiveSyncEnabled || isOnlineRemoteMode) {
                    syncSingleCardToWeb(added)
                }
            }
            if isReadyToCalculate {
                calculateResults()
            }
            return
        } else if inputMode == .roundRobin {
            var nextNeedingIdx: Int? = nil
            for i in 0..<players.count {
                let checkIdx = (roundRobinPointer + i) % players.count
                if players[checkIdx].cards.count < targetCards(for: checkIdx) {
                    nextNeedingIdx = checkIdx
                    break
                }
            }
            
            if let idx = nextNeedingIdx {
                players[idx].cards.append(card)
                actionHistory.append((card: card, target: players[idx].id))
                roundRobinPointer = (idx + 1) % players.count
                selectedPlayerIndex = roundRobinPointer
                
                let allFull = players.indices.allSatisfy { players[$0].cards.count >= targetCards(for: $0) }
                if allFull && commTargetCount > 0 && communityCards.count < commTargetCount {
                    isSelectingCommunity = true
                } else {
                    isSelectingCommunity = false
                }
            } else if commTargetCount > 0 && communityCards.count < commTargetCount {
                communityCards.append(card)
                actionHistory.append((card: card, target: "COMMUNITY"))
                isSelectingCommunity = communityCards.count < commTargetCount
            }
        } else {
            if isSelectingCommunity {
                if communityCards.count < commTargetCount {
                    communityCards.append(card)
                    actionHistory.append((card: card, target: "COMMUNITY"))
                    isSelectingCommunity = communityCards.count < commTargetCount
                }
            } else {
                let targetCount = targetCards(for: selectedPlayerIndex)
                if players[selectedPlayerIndex].cards.count < targetCount {
                    players[selectedPlayerIndex].cards.append(card)
                    actionHistory.append((card: card, target: players[selectedPlayerIndex].id))
                    
                    if players[selectedPlayerIndex].cards.count == targetCount {
                        var nextNeedingIdx: Int? = nil
                        for i in 0..<players.count {
                            let checkIdx = (selectedPlayerIndex + 1 + i) % players.count
                            if players[checkIdx].cards.count < targetCards(for: checkIdx) {
                                nextNeedingIdx = checkIdx
                                break
                            }
                        }
                        if let next = nextNeedingIdx {
                            selectedPlayerIndex = next
                        } else if commTargetCount > 0 && communityCards.count < commTargetCount {
                            isSelectingCommunity = true
                        }
                    }
                } else if commTargetCount > 0 && communityCards.count < commTargetCount {
                    communityCards.append(card)
                    actionHistory.append((card: card, target: "COMMUNITY"))
                    isSelectingCommunity = communityCards.count < commTargetCount
                }
            }
        }
        
        if actionHistory.count > historyCountBefore, let added = actionHistory.last?.card {
            triggerCardEnteredFeedback(card: added)
            if !isFromRemote && (isLiveSyncEnabled || isOnlineRemoteMode) {
                syncSingleCardToWeb(added)
            }
        }
        
        if isReadyToCalculate {
            calculateResults()
        }
    }
    
    // Hidden Card Tap Handler ("Không thấy" button - allows multiple taps without locking)
    public func onHiddenCardTapped(isFromRemote: Bool = false) {
        clearResultsState()
        
        let historyCountBefore = actionHistory.count
        let cardId = "hidden_\(UUID().uuidString)"
        let card = Card(rank: .two, suit: .spades, customId: cardId, isHidden: true)
        let commTargetCount = gameType.communityCardsCount
        let allPlayersFull = !players.isEmpty && players.indices.allSatisfy { players[$0].cards.count >= targetCards(for: $0) }
        
        if (isSelectingCommunity || allPlayersFull) && commTargetCount > 0 && communityCards.count < commTargetCount {
            communityCards.append(card)
            actionHistory.append((card: card, target: "COMMUNITY"))
            isSelectingCommunity = communityCards.count < commTargetCount
            if actionHistory.count > historyCountBefore, let added = actionHistory.last?.card {
                triggerCardEnteredFeedback(card: added)
                if !isFromRemote && (isLiveSyncEnabled || isOnlineRemoteMode) {
                    syncSingleCardToWeb(added)
                }
            }
            if isReadyToCalculate {
                calculateResults()
            }
            return
        } else if inputMode == .roundRobin {
            var nextNeedingIdx: Int? = nil
            for i in 0..<players.count {
                let checkIdx = (roundRobinPointer + i) % players.count
                if players[checkIdx].cards.count < targetCards(for: checkIdx) {
                    nextNeedingIdx = checkIdx
                    break
                }
            }
            
            if let idx = nextNeedingIdx {
                players[idx].cards.append(card)
                actionHistory.append((card: card, target: players[idx].id))
                roundRobinPointer = (idx + 1) % players.count
                selectedPlayerIndex = roundRobinPointer
                
                let allFull = players.indices.allSatisfy { players[$0].cards.count >= targetCards(for: $0) }
                if allFull && commTargetCount > 0 && communityCards.count < commTargetCount {
                    isSelectingCommunity = true
                } else {
                    isSelectingCommunity = false
                }
            } else if commTargetCount > 0 && communityCards.count < commTargetCount {
                communityCards.append(card)
                actionHistory.append((card: card, target: "COMMUNITY"))
                isSelectingCommunity = communityCards.count < commTargetCount
            }
        } else {
            if isSelectingCommunity {
                if communityCards.count < commTargetCount {
                    communityCards.append(card)
                    actionHistory.append((card: card, target: "COMMUNITY"))
                    isSelectingCommunity = communityCards.count < commTargetCount
                }
            } else {
                let targetCount = targetCards(for: selectedPlayerIndex)
                if players[selectedPlayerIndex].cards.count < targetCount {
                    players[selectedPlayerIndex].cards.append(card)
                    actionHistory.append((card: card, target: players[selectedPlayerIndex].id))
                    
                    if players[selectedPlayerIndex].cards.count == targetCount {
                        var nextNeedingIdx: Int? = nil
                        for i in 0..<players.count {
                            let checkIdx = (selectedPlayerIndex + 1 + i) % players.count
                            if players[checkIdx].cards.count < targetCards(for: checkIdx) {
                                nextNeedingIdx = checkIdx
                                break
                            }
                        }
                        if let next = nextNeedingIdx {
                            selectedPlayerIndex = next
                        } else if commTargetCount > 0 && communityCards.count < commTargetCount {
                            isSelectingCommunity = true
                        }
                    }
                } else if commTargetCount > 0 && communityCards.count < commTargetCount {
                    communityCards.append(card)
                    actionHistory.append((card: card, target: "COMMUNITY"))
                    isSelectingCommunity = communityCards.count < commTargetCount
                }
            }
        }
        
        if actionHistory.count > historyCountBefore, let added = actionHistory.last?.card {
            triggerCardEnteredFeedback(card: added)
            if !isFromRemote && (isLiveSyncEnabled || isOnlineRemoteMode) {
                syncSingleCardToWeb(added)
            }
        }
        
        if isReadyToCalculate {
            calculateResults()
        }
    }

    private func syncSingleCardToWeb(_ card: Card) {
        let cardValStr: String
        if card.isHidden {
            cardValStr = "__hidden__"
        } else {
            switch card.rank {
            case .ace: cardValStr = "1"
            case .jack: cardValStr = "11"
            case .queen: cardValStr = "12"
            case .king: cardValStr = "13"
            default: cardValStr = "\(card.rank.rawValue)"
            }
        }
        LiveRemoteSocketService.shared.sendRemoteCard(cardValue: cardValStr, action: "ADD")
    }
    
    // MARK: - Online Remote Live Keypad Session & Live Web Sync
    public func toggleOnlineRemoteMode() {
        isOnlineRemoteMode.toggle()
    }

    public func startLiveSyncSession() {
        startRemoteSocketConnection()
    }

    public func stopLiveSyncSession() {
        if !isOnlineRemoteMode {
            LiveRemoteSocketService.shared.disconnect()
            isOnlineRemoteConnected = false
        }
    }

    public func startOnlineRemoteSession() {
        startRemoteSocketConnection()
    }

    public func stopOnlineRemoteSession() {
        if !isLiveSyncEnabled {
            LiveRemoteSocketService.shared.disconnect()
            isOnlineRemoteConnected = false
        }
    }

    private func startRemoteSocketConnection() {
        let auth = AppAuthManager.shared
        guard auth.isAuthenticated else { return }
        LiveRemoteSocketService.shared.onRemoteCardReceived = { [weak self] cardValue, action in
            guard let self = self, self.isOnlineRemoteMode || self.isLiveSyncEnabled else { return }
            if action == "DELETE" {
                self.undoLastAction(isFromRemote: true)
            } else if action == "CLEAR" {
                self.resetTable(isFromRemote: true)
            } else if let cardVal = cardValue {
                self.processRemoteCardInput(cardVal)
            }
        }
        LiveRemoteSocketService.shared.onServerVoiceCardReceived = { [weak self] cardValue, rawWord, confidence, seq, sourceTag, voiceSessionId in
            guard let self = self, self.isOnlineRemoteMode || self.isLiveSyncEnabled || self.useServerVoiceAI else { return }
            self.handleIncomingServerVoiceCard(
                cardValue: cardValue,
                rawWord: rawWord,
                confidence: confidence ?? 95,
                seq: seq ?? 0,
                sourceTag: sourceTag ?? "server",
                latencyMs: nil,
                voiceSessionId: voiceSessionId ?? ""
            )
        }
        LiveRemoteSocketService.shared.onInitialStateCardsReceived = { [weak self] cards, updatedAtMs in
            guard let self = self else { return }
            // Nếu App Nhập đang trống bàn và vừa nối lại giữa ván (<= 90s), tự đồng bộ bù các lá đã đọc từ phòng Server1
            guard !self.remoteVoiceStream.isMicOnlyMode,
                  self.actionHistory.isEmpty,
                  !self.hasCalculatedResults,
                  !cards.isEmpty else { return }
            let nowMs = Date().timeIntervalSince1970 * 1000.0
            if updatedAtMs > 0 && (nowMs - updatedAtMs) > 90_000 {
                return
            }
            for cardVal in cards {
                if self.isReadyToCalculate { break }
                self.processRemoteCardInput(cardVal)
            }
        }
        LiveRemoteSocketService.shared.onVoiceAliasesUpdated = { [weak self] aliases in
            guard let self = self else { return }
            self.remoteVoiceStream.applyServerAliasesPayload(aliases)
            self.personalVoiceAI.applySyncedServerAliases(aliases)
        }
        LiveRemoteSocketService.shared.onRoundResultReceived = { [weak self] in
            guard let self = self else { return }
            if self.isAnyVoiceRecording {
                self.stopAllVoiceRecording()
                self.voiceBannerText = "✅ Đã hiện bảng kết quả - Đã dừng mic"
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                    if self?.isAnyVoiceRecording == false {
                        self?.voiceBannerText = nil
                    }
                }
            }
        }
        LiveRemoteSocketService.shared.onConnectionStatusChanged = { [weak self] connected in
            DispatchQueue.main.async {
                self?.isOnlineRemoteConnected = connected
            }
        }
        let targetRoom = auth.currentUserId ?? auth.currentUsername
        LiveRemoteSocketService.shared.connect(
            serverURL: auth.serverURL,
            token: auth.authToken,
            roomId: targetRoom
        )
    }

    public func processRemoteCardInput(_ rawValue: String) {
        let clean = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let upper = clean.uppercased()
        if clean == "0" || clean == "__hidden__" {
            onHiddenCardTapped(isFromRemote: true)
            return
        }
        var rank: Rank? = nil
        switch upper {
        case "A": rank = .ace
        case "J": rank = .jack
        case "Q": rank = .queen
        case "K": rank = .king
        default:
            if let num = Int(clean) {
                switch num {
                case 1: rank = .ace
                case 2: rank = .two
                case 3: rank = .three
                case 4: rank = .four
                case 5: rank = .five
                case 6: rank = .six
                case 7: rank = .seven
                case 8: rank = .eight
                case 9: rank = .nine
                case 10: rank = .ten
                case 11: rank = .jack
                case 12: rank = .queen
                case 13: rank = .king
                default: rank = nil
                }
            }
        }
        if let r = rank {
            onRankTapped(r, isFromRemote: true)
        }
    }

    private func handleIncomingServerVoiceCard(
        cardValue: String,
        rawWord: String?,
        confidence: Int,
        seq: Int,
        sourceTag: String,
        latencyMs: Double?,
        voiceSessionId: String = ""
    ) {
        // Chế độ "Chỉ làm Mic" (2 máy iPhone): máy này chỉ đẩy Mic lên Server1, không tự nạp bài cục bộ
        if remoteVoiceStream.isStreaming && remoteVoiceStream.isMicOnlyMode {
            let displayStr = (cardValue == "__hidden__" || cardValue == "0") ? "0" : cardValue
            let wordNote = rawWord ?? displayStr
            voiceBannerText = "🎙️ Đã gửi Server1: \(displayStr) (\"\(wordNote)\")"
            return
        }

        // Khử trùng lặp chuẩn bằng (voiceSessionId + seq), kèm bảo vệ chống trùng từ 2 máy mic khác nhau (< 450ms cùng 1 lá):
        let nowVoiceTs = CFAbsoluteTimeGetCurrent()
        if seq > 0 {
            let dedupKey = "\(voiceSessionId):\(seq)"
            if recentServerVoiceKeys.contains(dedupKey) {
                return
            }
            if !voiceSessionId.isEmpty,
               let lastSess = lastServerVoiceSessionAndCard,
               lastSess.sessionId != voiceSessionId,
               lastSess.cardValue == cardValue,
               (nowVoiceTs - lastSess.time) < 0.45 {
                return
            }
            lastServerVoiceSessionAndCard = (sessionId: voiceSessionId, cardValue: cardValue, time: nowVoiceTs)
            recentServerVoiceKeys.insert(dedupKey)
            if recentServerVoiceKeys.count > 240 {
                recentServerVoiceKeys.removeAll()
                recentServerVoiceKeys.insert(dedupKey)
            }
        } else {
            if let prev = lastServerVoiceCardStamp, prev.value == cardValue, (nowVoiceTs - prev.time) < 0.12 {
                return
            }
            lastServerVoiceCardStamp = (value: cardValue, time: nowVoiceTs)
        }

        if isReadyToCalculate {
            if !isShowResultModal {
                // Người dùng đã đóng bảng kết quả ván cũ -> tự dọn bàn cục bộ để nhận ngay lá bài đầu của ván mới (không bị nuốt số!)
                clearLocalTableForNextIncomingRound()
            } else {
                if isAnyVoiceRecording {
                    stopAllVoiceRecording()
                    self.voiceBannerText = "✅ Đã chia đủ bài - Xong ván!"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                        if self?.isAnyVoiceRecording == false {
                            self?.voiceBannerText = nil
                        }
                    }
                }
                return
            }
        }

        let latNote = latencyMs.map { String(format: ", %.0fms", $0) } ?? ""
        let tag = "☁️ Server1 AI (\(confidence)%\(latNote)) [\(sourceTag)]"
        voiceService.appendExternalPacketLog(engineTag: tag, text: rawWord ?? cardValue, segmentID: seq)
        voiceBannerText = "☁️ Server1: \"\(rawWord ?? cardValue)\""
        isHandlingServerVoiceCard = true
        processRemoteCardInput(cardValue)
        isHandlingServerVoiceCard = false

        if isReadyToCalculate && isAnyVoiceRecording {
            stopAllVoiceRecording()
            self.voiceBannerText = "✅ Đã chia đủ bài - Xong ván!"
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                if self?.isAnyVoiceRecording == false {
                    self?.voiceBannerText = nil
                }
            }
        }
    }

    /// Dọn sạch bàn cục bộ để đón lá đầu của ván mới đến từ Server1 mà không tắt mic đang thu
    private func clearLocalTableForNextIncomingRound() {
        for i in 0..<players.count {
            players[i].clearCards()
        }
        communityCards.removeAll()
        actionHistory.removeAll()
        roundRobinPointer = 0
        selectedPlayerIndex = 0
        isSelectingCommunity = false
        hasCalculatedResults = false
        isShowResultModal = false
        showdownSummary = ""
        confrontationMatrix.removeAll()
    }

    // MARK: - Voice Recognition Handling
    public func toggleVoiceRecognition() {
        if isAnyVoiceRecording {
            stopAllVoiceRecording()
            voiceBannerText = "⏹️ Đã dừng ghi âm"
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                if self?.isAnyVoiceRecording == false {
                    self?.voiceBannerText = nil
                }
            }
        } else {
            // Kiểm tra trạng thái Bản quyền trực tiếp từ Server (không mở khóa từ token cũ trong máy)
            if !LicenseService.shared.isVoiceUnlocked {
                self.voiceBannerText = "🔄 Đang kiểm tra bản quyền từ máy chủ..."
                LicenseService.shared.syncLicenseStatusFromServer(promptPermissionsIfActive: true) { [weak self] unlocked in
                    guard let self = self else { return }
                    if unlocked {
                        self.voiceBannerText = nil
                        self.startVoiceRecordingNow()
                    } else {
                        self.voiceBannerText = nil
                        self.showVoiceLicenseModal = true
                    }
                }
                return
            }

            // Đang mở khóa trên RAM -> bật mic tức thì & đồng bộ kiểm tra nền với Server (nếu Admin vừa xóa key sẽ tự dừng mic ngay)
            LicenseService.shared.syncLicenseStatusFromServer()
            startVoiceRecordingNow()
        }
    }
    
    /// Mở bảng hệ thống iOS để chọn "Tách giọng nói (Voice Isolation)" chính chủ Apple (chỉ lọc âm thanh, KHÔNG dùng Apple Speech ghép chữ)
    public func openAppleMicrophoneModesUI(autoStartMicIfNeeded: Bool = true) {
        if useServerVoiceAI {
            if remoteVoiceStream.denoiseMode == .discordServer {
                remoteVoiceStream.denoiseMode = .appleHardware
            }
            if autoStartMicIfNeeded && !isAnyVoiceRecording && LicenseService.shared.isVoiceUnlocked {
                startVoiceRecordingNow()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    self?.remoteVoiceStream.presentAppleMicrophoneModesUI()
                }
            } else {
                remoteVoiceStream.presentAppleMicrophoneModesUI()
            }
            return
        }
        if !personalVoiceAI.useAppleVoiceProcessing {
            personalVoiceAI.useAppleVoiceProcessing = true
        }
        if autoStartMicIfNeeded && !isAnyVoiceRecording && LicenseService.shared.isVoiceUnlocked {
            startVoiceRecordingNow()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                self?.personalVoiceAI.presentAppleMicrophoneModesUI()
            }
        } else {
            personalVoiceAI.presentAppleMicrophoneModesUI()
        }
    }

    private func startVoiceRecordingNow() {
        currentSegmentConfirmedCards.removeAll()
        currentSegmentMirrorCards.removeAll()
        currentVoiceSegmentID = 0
        lastProcessedTokenIndex = -1
        lastProcessedVoiceText = ""
        startActiveVoiceEngine(errorDuration: 4.0)
    }

    private func startActiveVoiceEngine(errorDuration: Double) {
        guard !isShowResultModal else { return }
        personalVoiceAI.requestMicrophonePermission { [weak self] granted in
            guard let self = self else { return }
            guard !self.isShowResultModal else { return }
            guard granted else {
                self.voiceBannerText = "Chưa cấp quyền microphone trong Cài đặt iPhone."
                return
            }

            if self.useServerVoiceAI,
               AppAuthManager.shared.isAuthenticated,
               let token = AppAuthManager.shared.authToken,
               !token.isEmpty {
                self.startServerVoiceStreaming(token: token, errorDuration: errorDuration)
                return
            }

            self.startLocalPersonalVoiceAI(errorDuration: errorDuration)
        }
    }

    private func startServerVoiceStreaming(token: String, errorDuration: Double) {
        let auth = AppAuthManager.shared
        let targetRoom = auth.currentUserId ?? auth.currentUsername ?? "viewer"
        let sensStr: String
        switch personalVoiceAI.sensitivity {
        case .strict: sensStr = "strict"
        case .balanced: sensStr = "balanced"
        case .sensitive: sensStr = "sensitive"
        }

        // Đảm bảo Socket.IO phòng đang nối để đồng bộ Web & Top 3
        if LiveRemoteSocketService.shared.onServerVoiceCardReceived == nil {
            startRemoteSocketConnection()
        } else if isLiveSyncEnabled || isOnlineRemoteMode || useServerVoiceAI {
            LiveRemoteSocketService.shared.reconnectIfNeeded()
        }

        recentServerVoiceKeys.removeAll()
        let modeTitle = remoteVoiceStream.denoiseMode.shortTitle
        let rolePrefix = remoteVoiceStream.isMicOnlyMode ? "🎙️ Mic rời -> Server1" : "☁️ Mic iPhone -> Server1"
        self.voiceBannerText = "\(rolePrefix) [\(modeTitle)]... Hãy đọc bài"

        remoteVoiceStream.onServerStopMicRequested = { [weak self] msg in
            guard let self = self else { return }
            self.stopAllVoiceRecording()
            self.voiceBannerText = msg
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                if self?.isAnyVoiceRecording == false {
                    self?.voiceBannerText = nil
                }
            }
        }

        remoteVoiceStream.startStreaming(
            serverURL: auth.serverURL,
            token: token,
            roomId: targetRoom,
            sensitivity: sensStr,
            onCardRecognized: { [weak self] cardVal, _, rawWord, conf, sourceTag, latMs, seq, voiceSessionId in
                self?.handleIncomingServerVoiceCard(
                    cardValue: cardVal,
                    rawWord: rawWord,
                    confidence: conf,
                    seq: seq,
                    sourceTag: sourceTag,
                    latencyMs: latMs,
                    voiceSessionId: voiceSessionId
                )
            },
            onRejectedNoise: { [weak self] reason, rms in
                let note = String(format: "🛡️ [Server1 Chặn] %@ (rms=%.4f)", reason, rms)
                self?.voiceService.appendActionLog(note)
            },
            onStatusChange: { [weak self] recording, level, status, color, devName in
                self?.voiceService.syncExternalStatus(
                    isRecording: recording,
                    audioLevel: level,
                    clarityStatus: status,
                    clarityColor: color,
                    inputDeviceName: devName
                )
            },
            onFallbackNeeded: { [weak self] reason in
                guard let self = self else { return }
                guard !self.isShowResultModal else { return }
                self.voiceService.appendActionLog("⚠️ [Fallback Offline] \(reason)")
                self.voiceBannerText = "⚠️ \(reason)"
                self.startLocalPersonalVoiceAI(errorDuration: errorDuration)
            }
        )
    }

    private func startLocalPersonalVoiceAI(errorDuration: Double) {
        let devName = self.personalVoiceAI.currentInputDeviceName
        if self.personalVoiceAI.isInstantModelReady && self.personalVoiceAI.isInstantZeroLatencyEnabled {
            self.voiceBannerText = self.personalVoiceAI.useAppleVoiceProcessing
                ? "⚡🎙️ AI 0s + Mic Apple [\(devName)]... Hãy đọc bài"
                : "⚡ AI 0s + 6000h [\(devName)]... Hãy đọc bài"
        } else {
            self.voiceBannerText = self.personalVoiceAI.useAppleVoiceProcessing
                ? "🎙️ Mic Apple + AI 6000h [\(devName)]... Hãy đọc bài"
                : "🚀 AI Tiếng Việt 6000h [\(devName)]... Hãy đọc bài"
        }
        self.personalVoiceAI.startLiveRecognition(
            onCardRecognized: { [weak self] label, confidence, distance in
                DispatchQueue.main.async {
                    self?.handlePersonalAIRecognizedCard(label: label, confidence: confidence, distance: distance)
                }
            },
            onRejectedNoise: { [weak self] distance, peakRms, reason in
                let note = String(format: "🛡️ [AI Chặn] %@ (d=%.2f rms=%.4f)", reason, distance, peakRms)
                self?.voiceService.appendActionLog(note)
            },
            onStatusChange: { [weak self] recording, level, status, color, devName in
                self?.voiceService.syncExternalStatus(
                    isRecording: recording,
                    audioLevel: level,
                    clarityStatus: status,
                    clarityColor: color,
                    inputDeviceName: devName
                )
            },
            onError: { [weak self] errorMsg in
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.voiceBannerText = errorMsg
                    DispatchQueue.main.asyncAfter(deadline: .now() + errorDuration) { [weak self] in
                        if self?.isAnyVoiceRecording == false {
                            self?.voiceBannerText = nil
                        }
                    }
                }
            }
        )
    }

    private func handlePersonalAIRecognizedCard(label: PersonalVoiceCardLabel, confidence: Int, distance: Float) {
        guard !label.isRejectClass else { return }
        if isReadyToCalculate {
            if !isShowResultModal {
                // Người dùng đã đóng bảng kết quả ván cũ -> tự dọn bàn cục bộ để nhận ngay lá bài đầu của ván mới (không bị nuốt số!)
                clearLocalTableForNextIncomingRound()
            } else {
                if isAnyVoiceRecording {
                    stopAllVoiceRecording()
                    self.voiceBannerText = "✅ Đã chia đủ bài - Xong ván!"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                        if self?.isAnyVoiceRecording == false {
                            self?.voiceBannerText = nil
                        }
                    }
                }
                return
            }
        }
        let enginePrefix = personalVoiceAI.lastStatusMessage.hasPrefix("⚡") ? "⚡ AI 0s" : "🚀 AI 6000h"
        let tag = String(format: "%@ (%d%%, d=%.2f)", enginePrefix, confidence, distance)
        voiceService.appendExternalPacketLog(engineTag: tag, text: label.displaySymbol, segmentID: 0)
        let card = ParsedVoiceCard(rank: label.rank ?? .two, isHidden: label.isHidden)
        executePlaceVoiceCard(card)
        
        if isReadyToCalculate && isAnyVoiceRecording {
            stopAllVoiceRecording()
            self.voiceBannerText = "✅ Đã chia đủ bài - Xong ván!"
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                if self?.isAnyVoiceRecording == false {
                    self?.voiceBannerText = nil
                }
            }
        }
    }
    
    public func flushPendingVoiceCards() {
        if let workItem = pendingTenWorkItem {
            workItem.cancel()
            pendingTenWorkItem = nil
        }
        if let pending = pendingTenCard {
            executePlaceVoiceCard(pending)
            pendingTenCard = nil
        }
    }

    public func processSpokenVoice(_ text: String, segmentID: Int = 0) {
        if segmentID != 0 && segmentID != currentVoiceSegmentID {
            flushPendingVoiceCards()
            currentVoiceSegmentID = segmentID
            currentSegmentConfirmedCards.removeAll()
            currentSegmentMirrorCards.removeAll()
            lastProcessedTokenIndex = -1
            lastProcessedVoiceText = ""
        }
        
        let cleanText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanText != lastProcessedVoiceText else { return }
        let previousVoiceText = lastProcessedVoiceText
        lastProcessedVoiceText = cleanText
        
        let displaySpoken = VietnameseCardVoiceParser.separateDigits(text)
        if currentSegmentConfirmedCards.isEmpty && !displaySpoken.isEmpty {
            voiceBannerText = "🎙️ \"\(displaySpoken)\""
        }
        
        if isReadyToCalculate {
            if voiceService.isRecording {
                voiceService.stopRecording(callEndAudio: false)
                self.voiceBannerText = "✅ Đã chia đủ bài - Xong ván!"
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                    if self?.voiceService.isRecording == false {
                        self?.voiceBannerText = nil
                    }
                }
            }
            return
        }

        let parsedCards = VietnameseCardVoiceParser.parse(text)
        guard !parsedCards.isEmpty else { return }

        // Sửa lỗi nuốt lá khi Apple tự ngầm mở câu mới mà không bắn isFinal (vd: Gói #9 "Chín" -> 1.6s sau Gói #10 chỉ trả đúng "10"):
        // Nếu đã qua >= 0.70s kể từ lá gần nhất, Apple trả về đúng 1 lá hoàn toàn khác lá đầu tiên (không phải cắt ngắn câu cũ
        // và không phải gộp [1,2]->Q / [1,1]->J / [1,3]->K) -> reset bản đối chiếu để chia ngay lá mới (không phải đọc 2 lần!).
        if parsedCards.count == 1,
           !currentSegmentMirrorCards.isEmpty,
           (CFAbsoluteTimeGetCurrent() - lastVoiceCardPlacedTime) >= 0.70 {
            let onlyCand = parsedCards[0]
            let firstMirror = currentSegmentMirrorCards[0]
            let matchesFirst = (!onlyCand.isHidden && !firstMirror.isHidden && onlyCand.rank == firstMirror.rank) ||
                               (onlyCand.isHidden && firstMirror.isHidden)
            let isPrefixOfPrev = !previousVoiceText.isEmpty &&
                                 previousVoiceText.lowercased().hasPrefix(cleanText.lowercased())
            let isTwoCardFaceMerge: Bool = {
                guard currentSegmentMirrorCards.count == 2,
                      !onlyCand.isHidden,
                      !currentSegmentMirrorCards[0].isSuppressed,
                      !currentSegmentMirrorCards[1].isSuppressed,
                      !currentSegmentMirrorCards[0].isHidden,
                      !currentSegmentMirrorCards[1].isHidden else { return false }
                let r0 = currentSegmentMirrorCards[0].rank
                let r1 = currentSegmentMirrorCards[1].rank
                return (onlyCand.rank == .queen && r0 == .ace && r1 == .two) ||
                       (onlyCand.rank == .jack && r0 == .ace && r1 == .ace) ||
                       (onlyCand.rank == .king && r0 == .ace && r1 == .three)
            }()
            if !matchesFirst && !isPrefixOfPrev && !isTwoCardFaceMerge {
                currentSegmentConfirmedCards.removeAll()
                currentSegmentMirrorCards.removeAll()
                lastProcessedTokenIndex = -1
                voiceService.appendActionLog("  🔄 [APPLE TỰ MỞ CÂU MỚI]: \"\(previousVoiceText)\" ➔ \"\(cleanText)\"")
            }
        }

        // BỘ LỌC REALTIME SONG SONG VỚI APPLE
        // So khớp 1-1 chuỗi lá bài của Apple với currentSegmentMirrorCards (gồm cả lá đã chia lẫn lá trùng đã bị antiDup chặn).
        // Lá nào đã báo [CHẶN NHẢY ĐÚP] sẽ bị khóa chết đúng vị trí đó -> sang từ tiếp theo tuyệt đối không bao giờ nhảy lại thành 2 con!
        var mirrorIdx = 0
        var compressedTensCount = 0
        var vanishedSuppressedIndices: [Int] = []
        var newCardsToPlace: [ParsedVoiceCard] = []
        
        var i = 0
        while i < parsedCards.count {
            let candidate = parsedCards[i]
            
            if mirrorIdx < currentSegmentMirrorCards.count {
                let mirrorSlot = currentSegmentMirrorCards[mirrorIdx]
                let matchesMirror = (!candidate.isHidden && !mirrorSlot.isHidden && candidate.rank == mirrorSlot.rank) ||
                                    (candidate.isHidden && mirrorSlot.isHidden)
                
                if mirrorSlot.isSuppressed {
                    if matchesMirror {
                        // Apple vẫn giữ nguyên từ trùng đã bị chặn -> hấp thụ vĩnh viễn, không bao giờ chia lại!
                        mirrorIdx += 1
                        i += 1
                    } else {
                        // Apple tự xóa bóng ma đã bị chặn trước đó -> gỡ slot chặn để không nuốt lá mới kế tiếp!
                        vanishedSuppressedIndices.append(mirrorIdx)
                        mirrorIdx += 1
                    }
                } else if matchesMirror &&
                          candidate.isCompoundTensLead &&
                          mirrorIdx + 1 < currentSegmentMirrorCards.count &&
                          !currentSegmentMirrorCards[mirrorIdx + 1].isSuppressed &&
                          !currentSegmentMirrorCards[mirrorIdx + 1].isHidden &&
                          currentSegmentMirrorCards[mirrorIdx + 1].rank == .ten {
                    // Apple tự gộp 3 lá [X(2..9), 10, Y] thành số ghép 2 chữ số "XY" (vd: "Năm 10 bảy" -> "57" -> ["5__tens__", "7"])
                    // Chữ số hàng chục X đại diện cho CẢ 2 lá đã chốt [X, 10] -> hấp thụ cả 2 lá để lá Y phía sau lên ngay 0ms!
                    mirrorIdx += 2
                    compressedTensCount += 1
                    i += 1
                } else if matchesMirror {
                    mirrorIdx += 1
                    i += 1
                } else if mirrorIdx + 1 < currentSegmentMirrorCards.count &&
                          !currentSegmentMirrorCards[mirrorIdx + 1].isSuppressed &&
                          !candidate.isHidden &&
                          !mirrorSlot.isHidden &&
                          !currentSegmentMirrorCards[mirrorIdx + 1].isHidden &&
                          ((candidate.rank == .queen && mirrorSlot.rank == .ace && currentSegmentMirrorCards[mirrorIdx + 1].rank == .two) ||
                           (candidate.rank == .jack && mirrorSlot.rank == .ace && currentSegmentMirrorCards[mirrorIdx + 1].rank == .ace) ||
                           (candidate.rank == .king && mirrorSlot.rank == .ace && currentSegmentMirrorCards[mirrorIdx + 1].rank == .three)) {
                    // Apple tự động gộp 2 số đã chốt trong quá khứ thành 1 số (ví dụ: [1, 2] -> 12/Q, [1, 1] -> 11/J, [1, 3] -> 13/K)
                    // Token này đại diện cho CẢ 2 LÁ đã chốt trong bản đối chiếu -> Hấp thụ cả 2 lá quá khứ!
                    mirrorIdx += 2
                    lastProcessedTokenIndex = candidate.tokenIndex
                    i += 1
                } else {
                    // Apple sửa đổi từ cũ trong quá khứ -> Theo quy tắc: sau khi Apple sửa đều vô hiệu, giữ nguyên bản đối chiếu
                    mirrorIdx += 1
                    i += 1
                }
            } else {
                // Đã đối chiếu xong toàn bộ các lá (kể cả các vị trí bị chặn) trong bản đối chiếu.
                // Các lá còn lại ở đuôi stream là lá MỚI THẬT SỰ xuất hiện theo thời gian thực!
                let totalShrink = compressedTensCount + vanishedSuppressedIndices.count
                let adjustedThreshold = totalShrink > 0 ? (lastProcessedTokenIndex - totalShrink) : lastProcessedTokenIndex
                if candidate.tokenIndex > adjustedThreshold {
                    newCardsToPlace.append(candidate)
                }
                i += 1
            }
        }
        
        // Nếu các slot bị chặn nằm ở cuối cùng vừa bị Apple tự xóa sạch (vd "Năm năm" -> "Năm"), dọn sạch chúng
        while mirrorIdx < currentSegmentMirrorCards.count && currentSegmentMirrorCards[mirrorIdx].isSuppressed {
            vanishedSuppressedIndices.append(mirrorIdx)
            mirrorIdx += 1
        }
        
        for removeIdx in vanishedSuppressedIndices.reversed() {
            currentSegmentMirrorCards.remove(at: removeIdx)
        }
        
        let totalShrink = compressedTensCount + vanishedSuppressedIndices.count
        if totalShrink > 0 {
            lastProcessedTokenIndex = max(-1, lastProcessedTokenIndex - totalShrink)
        }
        
        // Huỷ bỏ hẹn giờ cũ nếu còn
        if pendingTenWorkItem != nil {
            pendingTenWorkItem?.cancel()
            pendingTenWorkItem = nil
            pendingTenCard = nil
        }

        guard !newCardsToPlace.isEmpty else { return }

        // Lọc bóng ma sửa hồi tố 0ms: khi Apple sửa ngược chữ cũ (vd "Năm một" -> "Năm 115" hoặc "Một năm" -> "1551")
        // khiến 1 gói duy nhất bật ra [X, Y, ...] với X trùng lá vừa chốt và Y khác X (không phải "đôi/sám"):
        // khóa chết bóng ma X trong bản đối chiếu và chốt thẳng lá mới Y ngay 0ms!
        let didAppleRewritePrefix = !previousVoiceText.isEmpty &&
                                    !cleanText.lowercased().hasPrefix(previousVoiceText.lowercased())
        if didAppleRewritePrefix,
           newCardsToPlace.count >= 2,
           let lastConfirmed = currentSegmentConfirmedCards.last {
            let firstNew = newCardsToPlace[0]
            let secondNew = newCardsToPlace[1]
            let firstMatchesLast = (firstNew.isHidden && lastConfirmed.isHidden) ||
                                   (!firstNew.isHidden && !lastConfirmed.isHidden && firstNew.rank == lastConfirmed.rank)
            let secondDiffersFromFirst = (firstNew.isHidden != secondNew.isHidden) ||
                                         (!firstNew.isHidden && !secondNew.isHidden && firstNew.rank != secondNew.rank)
            if !firstNew.wasMultiplied && firstMatchesLast && secondDiffersFromFirst {
                let cloned = newCardsToPlace.removeFirst()
                lastProcessedTokenIndex = max(lastProcessedTokenIndex, cloned.tokenIndex)
                currentSegmentMirrorCards.append(SegmentMirrorSlot(rank: cloned.rank, isHidden: cloned.isHidden, isSuppressed: true))
                voiceService.appendActionLog("  🛡️ [CHẶN NHÂN BẢN HỒI TỐ] Bỏ qua bóng ma Apple sửa: \(cloned.isHidden ? "Không/Ẩn" : cloned.rank.displaySymbol)")
            }
        }

        // Chia bài tức thì 0ms cho mọi lá bài — đồng thời chống nhảy đúp khi đọc nhắc lại cùng 1 số
        // (nếu AI sửa hồi tố gom cả lần 1 + lần 2 thành 2 số trùng nhau trong cùng 1 gói hoặc dội sát < 0.35s
        // mà người dùng KHÔNG đọc "đôi / sám / tứ quý" -> chỉ chốt 1 lá và khóa chết vị trí trùng trong bản đối chiếu!)
        let antiDupWindow: CFAbsoluteTime = 0.35
        var placedTenAsLastCard = false
        var placedAnyCard = false
        for item in newCardsToPlace {
            let now = CFAbsoluteTimeGetCurrent()
            let isSameAsLast = (item.isHidden && lastPlacedVoiceWasHidden) ||
                               (!item.isHidden && !lastPlacedVoiceWasHidden && item.rank == lastPlacedVoiceRank)
            if !item.wasMultiplied && isSameAsLast && (now - lastVoiceCardPlacedTime) < antiDupWindow {
                lastProcessedTokenIndex = max(lastProcessedTokenIndex, item.tokenIndex)
                currentSegmentMirrorCards.append(SegmentMirrorSlot(rank: item.rank, isHidden: item.isHidden, isSuppressed: true))
                voiceService.appendActionLog("  🛡️ [CHẶN NHẢY ĐÚP] Bỏ qua trùng tức thì: \(item.isHidden ? "Không/Ẩn" : item.rank.displaySymbol)")
                continue
            }

            let countBefore = actionHistory.count
            executePlaceVoiceCard(item)
            if actionHistory.count > countBefore {
                placedAnyCard = true
                placedTenAsLastCard = (!item.isHidden && item.rank == .ten)
            }

            if isReadyToCalculate {
                break
            }
        }
        
        guard placedAnyCard else { return }

        // Ngay khi chốt lá 10: khóa & mở ngữ cảnh Apple mới kèm Syllable-Valley Replay
        // để ép Apple nhận từ tiếp theo ("bồi", "bảy"...) là từ độc lập, không thể gộp thành "14"/"11"/"57"/"77"!
        if placedTenAsLastCard && !isReadyToCalculate && voiceService.isRecording {
            voiceService.startFreshPhraseAfterTen()
        }
    }

    private func executePlaceVoiceCard(_ item: ParsedVoiceCard) {
        let countBefore = actionHistory.count
        if item.isHidden {
            onHiddenCardTapped()
        } else if let suit = item.suit {
            let card = Card(rank: item.rank, suit: suit)
            if cardOwner(card) == nil {
                onCardTapped(card)
            } else {
                onRankTapped(item.rank)
            }
        } else {
            onRankTapped(item.rank)
        }

        if actionHistory.count > countBefore, let lastAction = actionHistory.last {
            confirmedVoiceCards.append(lastAction.card)
            currentSegmentConfirmedCards.append(lastAction.card)
            currentSegmentMirrorCards.append(SegmentMirrorSlot(rank: lastAction.card.rank, isHidden: lastAction.card.isHidden, isSuppressed: false))
            lastProcessedTokenIndex = max(lastProcessedTokenIndex, item.tokenIndex)
            lastVoiceCardPlacedTime = CFAbsoluteTimeGetCurrent()
            lastPlacedVoiceWasHidden = item.isHidden
            lastPlacedVoiceRank = item.isHidden ? nil : item.rank
            let suitSuffix = (!lastAction.card.isHidden && !lastAction.card.isRankOnly) ? lastAction.card.suit.rawValue : ""
            voiceService.appendActionLog("  ➔ ✅ [CHIA BÀI] Gán lá \(lastAction.card.isHidden ? "Ẩn" : (lastAction.card.rank.displaySymbol + suitSuffix)) vào \(lastAction.target)")
            
            // Hiển thị trực tiếp luồng bài đã chốt trên banner (tối đa 8 lá gần nhất) để không bị mất chữ khi tách ngữ cảnh sau lá 10
            let cardsFlow = confirmedVoiceCards.suffix(8).map {
                if $0.isHidden { return "Ẩn" }
                return $0.isRankOnly ? $0.rank.displaySymbol : "\($0.rank.displaySymbol)\($0.suit.rawValue)"
            }.joined(separator: " ➔ ")
            self.voiceBannerText = "🎙️ Đã nhận: \(cardsFlow)"
            // Lưu ý: onHiddenCardTapped / onCardTapped / onRankTapped đã tự đồng bộ 1 lần duy nhất sang Web (syncSingleCardToWeb),
            // tuyệt đối không gọi sendRemoteCard lần 2 ở đây để tránh dup lá khi tắt "Dùng Server1"!
        }
    }
    
    public func getVoiceLogText() -> String {
        return voiceService.getFormattedVoiceLog()
    }
    
    public func clearVoiceLogs() {
        voiceService.clearVoiceLogs()
    }
    
    // Clear calculated results when cards change
    private func clearResultsState() {
        pendingLeadingCardForResult = nil
        hasCalculatedResults = false
        isShowResultModal = false
        showdownSummary = ""
        confrontationMatrix.removeAll()
        for i in 0..<players.count {
            players[i].rankOrder = nil
            players[i].score = 0
            players[i].resultTitle = ""
            players[i].resultDetail = ""
            players[i].isLung = false
        }
    }
    
    // Remove specific card: return focus to the exact player that lost the card!
    public func removeCard(_ card: Card) {
        for i in 0..<players.count {
            if let idx = players[i].cards.firstIndex(of: card) {
                players[i].cards.remove(at: idx)
                actionHistory.removeAll { $0.card == card }
                
                // Set focus back to this player so next card tapped goes to this player!
                selectedPlayerIndex = i
                roundRobinPointer = i
                isSelectingCommunity = false
                break
            }
        }
        if let cIdx = communityCards.firstIndex(of: card) {
            communityCards.remove(at: cIdx)
            actionHistory.removeAll { $0.card == card }
            isSelectingCommunity = true
        }
        clearResultsState()
    }
    
    // Undo last card
    public func undoLastAction(isFromRemote: Bool = false) {
        guard let last = actionHistory.popLast() else { return }
        removeCard(last.card)
        lastVoiceCardPlacedTime = 0
        lastPlacedVoiceRank = nil
        lastPlacedVoiceWasHidden = false
        if !isFromRemote && (isLiveSyncEnabled || isOnlineRemoteMode) {
            LiveRemoteSocketService.shared.sendRemoteCard(cardValue: nil, action: "DELETE")
        }
    }
    
    // Random Deal for Testing
    public func autoDealRandom() {
        resetTable()
        var deck = Card.fullDeck52.shuffled()
        
        for i in 0..<players.count {
            let targetCount = targetCards(for: i)
            players[i].cards = Array(deck.prefix(targetCount))
            deck.removeFirst(targetCount)
        }
        
        let commTargetCount = gameType.communityCardsCount
        if commTargetCount > 0 && deck.count >= commTargetCount {
            let commDealt = Array(deck.prefix(commTargetCount))
            communityCards = commDealt
            deck.removeFirst(commTargetCount)
        }
        
        if isReadyToCalculate {
            calculateResults()
        }
    }
    
    // Check if table is ready for calculation
    public var isReadyToCalculate: Bool {
        if gameType == .phom9 {
            guard !players.isEmpty else { return false }
            return players.indices.allSatisfy { players[$0].cards.count == targetCards(for: $0) }
        }
        let allPlayersFull = players.allSatisfy { $0.cards.count == gameType.cardsPerPlayer }
        let commFull = communityCards.count == gameType.communityCardsCount
        return allPlayersFull && commFull && !players.isEmpty
    }
    
    // Calculate Winner & Results
    public func calculateResults(announceAudio: Bool = true) {
        guard isReadyToCalculate else { return }
        
        switch gameType {
        case .chan19:
            calculateChan19()
        case .samLoc10:
            calculateSamLoc()
        case .phom9:
            calculatePhom()
        case .lieng3:
            calculateLieng()
        case .binh9:
            calculateBinh9()
        case .binh6Poker:
            calculateBinh6Poker()
        case .xiDach2:
            calculateXiDach()
        case .texasHoldem:
            calculateTexasHoldem()
        case .xiTo2:
            // Xì Tố 2 lá: Chỉ hiện 2 lá và các tụ, không tính kết quả hay hiện bảng kết quả
            hasCalculatedResults = false
            isShowResultModal = false
            showdownSummary = ""
            for i in 0..<players.count {
                players[i].rankOrder = nil
                players[i].score = 0
                players[i].resultTitle = ""
                players[i].resultDetail = ""
            }
            return
        }
        
        hasCalculatedResults = true
        
        // Ghi lại lịch sử ván đấu (Match History)
        recordMatchToHistory()
        
        // Đồng bộ Top 3 nhà cao nhất lên Web Server1 tức thì
        syncTopThreeResultsToServer()
        
        let leadingCard = pendingLeadingCardForResult
        pendingLeadingCardForResult = nil
        let wasRecording = isAnyVoiceRecording
        
        // Đọc to xoay vòng 2 lượt qua 2 nhà lớn nhất + lý do thắng ngay khi ra bảng kết quả
        // Lưu ý: gọi announceTopTwoResults TRƯỚC isShowResultModal = true / stopAllVoiceRecording() để gắn cờ isSpeakingOrPending = true,
        // ngăn AVAudioSession.setActive(false) làm tắt tiếng giữa chừng!
        if announceAudio && announceResultsEnabled {
            let delay: TimeInterval = (voiceFeedbackMode == .ting) ? 0.30 : 0.18
            VoiceFeedbackAudioService.shared.announceTopTwoResults(
                players: players,
                gameType: gameType,
                leadingCard: (voiceFeedbackMode == .speakCard) ? leadingCard : nil,
                delaySec: delay,
                isMicActiveProvider: { [weak self] in self?.isAnyVoiceRecording ?? false }
            )
        }
        
        // Bật bảng kết quả -> tự động dừng mic vô điều kiện (kể cả khi announceAudio == false)
        isShowResultModal = true
        if wasRecording || isAnyVoiceRecording {
            stopAllVoiceRecording()
            self.voiceBannerText = "✅ Đã hiện bảng kết quả - Đã dừng mic"
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                if self?.isAnyVoiceRecording == false {
                    self?.voiceBannerText = nil
                }
            }
        }
    }
    
    private func recordMatchToHistory() {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let timeStr = formatter.string(from: Date())
        
        let winner = players.min(by: { ($0.rankOrder ?? 99) < ($1.rankOrder ?? 99) })
        let scores = players.map {
            PlayerScoreHistory(name: $0.name, rank: $0.rankOrder ?? 0, score: $0.score, hand: $0.resultTitle)
        }
        let record = MatchHistoryRecord(
            id: UUID(),
            time: timeStr,
            gameName: gameType.rawValue,
            winnerName: winner?.name ?? "—",
            winnerDetail: winner?.resultTitle ?? "",
            playerScores: scores
        )
        history.insert(record, at: 0)
        if history.count > 50 {
            history.removeLast()
        }
    }

    /// Gửi Top 3 nhà cao nhất sau khi tính bài lên Server1 để hiển thị trực tiếp trên Web
    private func syncTopThreeResultsToServer() {
        guard AppAuthManager.shared.isAuthenticated,
              (isLiveSyncEnabled || isOnlineRemoteMode || useServerVoiceAI) else { return }
        let sorted = players.sorted { lhs, rhs in
            let lRank = lhs.rankOrder ?? 99
            let rRank = rhs.rankOrder ?? 99
            if lRank != rRank { return lRank < rRank }
            return lhs.score > rhs.score
        }
        let topThreePayload: [[String: Any]] = sorted.prefix(3).enumerated().map { idx, player in
            let cardLabels: [String] = player.cards.map { card in
                if card.isHidden { return "0" }
                if card.isRankOnly { return card.rank.displaySymbol }
                return "\(card.rank.displaySymbol)\(card.suit.rawValue)"
            }
            return [
                "rank": player.rankOrder ?? (idx + 1),
                "name": player.name,
                "resultTitle": player.resultTitle,
                "resultDetail": player.resultDetail,
                "score": player.score,
                "cards": cardLabels,
                "isLung": player.isLung
            ]
        }
        LiveRemoteSocketService.shared.sendRoundResult(
            gameType: gameType.rawValue,
            showdownSummary: showdownSummary,
            topPlayers: topThreePayload,
            totalPlayers: players.count
        )
    }

    
    // MARK: - Game Calculation Logic
    
    private func calculateChan19() {
        var currentRank = 1
        for i in 0..<players.count {
            if players[i].cards.contains(where: { $0.isHidden }) {
                players[i].rankOrder = nil
                players[i].score = -1
                players[i].resultTitle = "???"
                players[i].resultDetail = "Chưa rõ quân bài (Không thấy) • Loại khỏi BXH"
            } else {
                players[i].rankOrder = currentRank
                players[i].score = 0
                players[i].resultTitle = "\(players[i].cards.count) lá"
                players[i].resultDetail = "Chắn Trung Quốc (19 lá)"
                currentRank += 1
            }
        }
        let rank1Players = players.filter { $0.rankOrder == 1 }
        if let winner = rank1Players.first {
            showdownSummary = "🏆 \(winner.name) Thắng Chắn với \(winner.resultTitle)!"
        } else {
            showdownSummary = "⚠️ Không thể xác định người thắng (Có quân bài ẩn)"
        }
    }
    
    private func calculateSamLoc() {
        var validPlayers = [(index: Int, name: String, cards: [Card])]()
        for (i, p) in players.enumerated() {
            if p.cards.contains(where: { $0.isHidden }) {
                players[i].rankOrder = nil
                players[i].score = -1
                players[i].resultTitle = "???"
                players[i].resultDetail = "Chưa rõ quân bài (Không thấy) • Loại khỏi BXH"
            } else {
                validPlayers.append((index: i, name: p.name, cards: p.cards))
            }
        }
        
        if !validPlayers.isEmpty {
            let ranked = SamLocEvaluator.rankPlayers(players: validPlayers)
            for item in ranked {
                let idx = item.index
                players[idx].rankOrder = item.rank
                players[idx].score = item.scoreDelta
                if let instant = item.result.instantWin {
                    players[idx].resultTitle = instant.rawValue
                } else if item.result.trashCount == 0 {
                    players[idx].resultTitle = "🎉 Hết Rác (Bài Vào Bộ Hết)"
                } else {
                    players[idx].resultTitle = "Còn \(item.result.trashCount) lá rác"
                }
                players[idx].resultDetail = item.result.summary
            }
        }
        
        let rank1Players = players.filter { $0.rankOrder == 1 }
        if rank1Players.count > 1 {
            let names = rank1Players.map { $0.name }.joined(separator: ", ")
            showdownSummary = "👑 Đồng Hạng 1: \(names) (Hòa ván Sâm với \(rank1Players[0].resultTitle))!"
        } else if let winner = rank1Players.first {
            showdownSummary = "🏆 \(winner.name) Thắng ván Sâm với \(winner.resultTitle)!"
        } else {
            showdownSummary = "⚠️ Không thể xác định người thắng (Có quân bài ẩn)"
        }
    }
    
    private func calculatePhom() {
        var validPlayers = [(index: Int, name: String, cards: [Card])]()
        for (i, p) in players.enumerated() {
            if p.cards.contains(where: { $0.isHidden }) {
                players[i].rankOrder = nil
                players[i].score = -1
                players[i].resultTitle = "???"
                players[i].resultDetail = "Chưa rõ quân bài (Không thấy) • Loại khỏi BXH"
            } else {
                validPlayers.append((index: i, name: p.name, cards: p.cards))
            }
        }
        
        if !validPlayers.isEmpty {
            let ranked = PhomEvaluator.rankPlayers(players: validPlayers)
            for item in ranked {
                let idx = item.index
                players[idx].rankOrder = item.rank
                players[idx].score = item.scoreDelta
                if item.result.isUTron {
                    players[idx].resultTitle = "🎉 Ù Tròn (0 điểm)"
                } else if item.result.isUKhan {
                    players[idx].resultTitle = "🎉 Ù Khan (Không cạ)"
                } else if item.result.isU {
                    players[idx].resultTitle = "🎉 Ù (0 điểm)"
                } else if item.result.isMom {
                    players[idx].resultTitle = "💀 Móm / Cháy (\(item.result.deadwoodScore)đ)"
                } else {
                    players[idx].resultTitle = "\(item.result.deadwoodScore) điểm rác (\(item.result.phoms.count) phỏm)"
                }
                players[idx].resultDetail = item.result.summary
            }
        }
        
        let rank1Players = players.filter { $0.rankOrder == 1 }
        if rank1Players.count > 1 {
            let names = rank1Players.map { $0.name }.joined(separator: ", ")
            showdownSummary = "👑 Đồng Hạng 1: \(names) (Hòa ván Phỏm với \(rank1Players[0].resultTitle))!"
        } else if let winner = rank1Players.first {
            showdownSummary = "🏆 \(winner.name) Thắng ván Phỏm với \(winner.resultTitle)!"
        } else {
            showdownSummary = "⚠️ Không thể xác định người thắng (Có quân bài ẩn)"
        }
    }
    
    private func calculateLieng() {
        let hasAnySuitedCard = players.contains { p in
            p.cards.contains { !$0.isRankOnly && !$0.isHidden }
        }
        let rule: SuitRulePreset = (isRankOnlyActive && !hasAnySuitedCard) ? .international : suitPreset
        var scores = [(index: Int, score: LiengHandScore)]()
        for (i, p) in players.enumerated() {
            if p.cards.contains(where: { $0.isHidden }) {
                players[i].rankOrder = nil
                players[i].score = -1
                players[i].resultTitle = "???"
                players[i].resultDetail = "Chưa rõ quân bài (Không thấy) • Loại khỏi BXH"
            } else {
                let score = LiengEvaluator.evaluate(cards: p.cards, suitRule: rule)
                scores.append((index: i, score: score))
                players[i].resultTitle = score.descriptionVN
                players[i].resultDetail = "Loại: \(score.handType.nameVN)"
            }
        }
        
        scores.sort { $0.score > $1.score }
        
        var currentRank = 1
        for i in 0..<scores.count {
            if i > 0 && scores[i].score < scores[i - 1].score {
                currentRank = i + 1
            }
            players[scores[i].index].rankOrder = currentRank
        }
        
        let rank1Players = players.filter { $0.rankOrder == 1 }
        if rank1Players.count > 1 {
            let names = rank1Players.map { $0.name }.joined(separator: ", ")
            showdownSummary = "👑 Đồng Hạng 1: \(names) (Cùng \(rank1Players[0].resultTitle))!"
        } else if let winner = rank1Players.first {
            showdownSummary = "🏆 \(winner.name) Thắng cuộc với \(winner.resultTitle)!"
        } else {
            showdownSummary = "⚠️ Không thể xác định người thắng (Có quân bài ẩn)"
        }
    }
    
    private func calculateXiDach() {
        var scores = [(index: Int, score: XiDachScore)]()
        for (i, p) in players.enumerated() {
            if p.cards.contains(where: { $0.isHidden }) {
                players[i].rankOrder = nil
                players[i].score = -1
                players[i].resultTitle = "???"
                players[i].resultDetail = "Chưa rõ quân bài (Không thấy) • Loại khỏi BXH"
            } else {
                let score = XiDachEvaluator.evaluate(cards: p.cards)
                scores.append((index: i, score: score))
                players[i].resultTitle = score.title
                players[i].resultDetail = score.detail
            }
        }
        
        scores.sort { $0.score > $1.score }
        
        var currentRank = 1
        for i in 0..<scores.count {
            if i > 0 && scores[i].score < scores[i - 1].score {
                currentRank = i + 1
            }
            players[scores[i].index].rankOrder = currentRank
        }
        
        let rank1Players = players.filter { $0.rankOrder == 1 }
        if rank1Players.count > 1 {
            let names = rank1Players.map { $0.name }.joined(separator: ", ")
            showdownSummary = "👑 Đồng Hạng 1: \(names) (Cùng \(rank1Players[0].resultTitle))!"
        } else if let winner = rank1Players.first {
            showdownSummary = "🏆 \(winner.name) Thắng cuộc với \(winner.resultTitle)!"
        } else {
            showdownSummary = "⚠️ Không thể xác định người thắng (Có quân bài ẩn)"
        }
    }
    
    private func calculateTexasHoldem() {
        var scores = [(index: Int, score: PokerHandScore)]()
        let commHasHidden = communityCards.contains(where: { $0.isHidden })
        for (i, p) in players.enumerated() {
            let playerHasHidden = p.cards.contains(where: { $0.isHidden })
            if commHasHidden || playerHasHidden {
                players[i].rankOrder = nil
                players[i].score = -1
                players[i].resultTitle = "???"
                players[i].resultDetail = "Chưa rõ quân bài (Không thấy) • Loại khỏi BXH"
            } else {
                let allCards = p.cards + communityCards
                let score = PokerEvaluator.evaluate7Cards(allCards)
                scores.append((index: i, score: score))
                players[i].resultTitle = score.descriptionVN
                players[i].resultDetail = "Bộ bài 5 lá tốt nhất: \(score.cards.map { $0.displayName }.joined(separator: " "))"
            }
        }
        
        scores.sort { $0.score > $1.score }
        var currentRank = 1
        for i in 0..<scores.count {
            if i > 0 && scores[i].score < scores[i - 1].score {
                currentRank = i + 1
            }
            players[scores[i].index].rankOrder = currentRank
        }
        
        let rank1Players = players.filter { $0.rankOrder == 1 }
        if rank1Players.count > 1 {
            let names = rank1Players.map { $0.name }.joined(separator: ", ")
            showdownSummary = "👑 Đồng Hạng 1 (Split Pot): \(names) với \(rank1Players[0].resultTitle)!"
        } else if let winner = rank1Players.first {
            showdownSummary = "🏆 \(winner.name) Thắng Pot với \(winner.resultTitle)!"
        } else {
            showdownSummary = "⚠️ Không thể xác định người thắng (Có quân bài ẩn)"
        }
    }
    
    private func calculateBinh9() {
        var validIndices = [Int]()
        var arrangements = [Int: Binh9Arrangement]()
        for i in 0..<players.count {
            if players[i].cards.contains(where: { $0.isHidden }) {
                players[i].rankOrder = nil
                players[i].score = -1
                players[i].resultTitle = "???"
                players[i].resultDetail = "Chưa rõ quân bài (Không thấy) • Loại khỏi BXH"
            } else {
                let arr = Binh9Evaluator.autoArrange(cards: players[i].cards)
                arrangements[i] = arr
                players[i].cards = arr.chi1 + arr.chi2 + arr.chi3
                players[i].isLung = arr.isLung
                players[i].score = 0
                validIndices.append(i)
            }
        }
        
        // So chéo giữa các nhà hợp lệ
        for a in 0..<validIndices.count {
            let i = validIndices[a]
            guard let arrI = arrangements[i] else { continue }
            for b in (a + 1)..<validIndices.count {
                let j = validIndices[b]
                guard let arrJ = arrangements[j] else { continue }
                let res = Binh9Evaluator.compareMatch(a: arrI, b: arrJ)
                if res.scoreA > 0 {
                    players[i].score += 1
                } else if res.scoreA < 0 {
                    players[j].score += 1
                }
            }
        }
        
        let opponentCount = max(0, validIndices.count - 1)
        for i in validIndices {
            guard let arr = arrangements[i] else { continue }
            if let win = arr.instantWin {
                players[i].resultTitle = win
                players[i].resultDetail = "Thắng trắng toàn bàn!"
            } else if arr.isLung {
                players[i].resultTitle = "⚠️ BỊ LỦNG"
                players[i].resultDetail = "Chi trước yếu hơn chi sau (Xử thua)!"
            } else {
                if opponentCount == 0 {
                    players[i].resultTitle = "✅ Xếp bài 3 chi hợp lệ"
                } else if opponentCount == 1 {
                    let otherIdx = validIndices.first(where: { $0 != i }) ?? i
                    let otherArr = arrangements[otherIdx]
                    let isTie = otherArr != nil && arr.score1 == otherArr!.score1 && arr.score2 == otherArr!.score2 && arr.score3 == otherArr!.score3
                    players[i].resultTitle = players[i].score > 0 ? "🏆 THẮNG ĐỐI ĐẦU" : (isTie ? "HÒA ĐỐI ĐẦU" : "THUA ĐỐI ĐẦU")
                } else {
                    players[i].resultTitle = "Thắng \(players[i].score)/\(opponentCount) nhà"
                }
                players[i].resultDetail = "Chi 1: \(arr.score1.descriptionVN) | Chi 2: \(arr.score2.descriptionVN) | Chi 3: \(arr.score3.descriptionVN)"
            }
        }
        
        var sortedIndices = validIndices
        sortedIndices.sort { players[$0].score > players[$1].score }
        var currentRank = 1
        for i in 0..<sortedIndices.count {
            let idx = sortedIndices[i]
            if i > 0 {
                let prevIdx = sortedIndices[i - 1]
                if players[idx].score < players[prevIdx].score {
                    currentRank = i + 1
                }
            }
            players[idx].rankOrder = currentRank
        }
        
        let rank1Players = players.filter { $0.rankOrder == 1 }
        if rank1Players.count > 1 {
            let names = rank1Players.map { $0.name }.joined(separator: ", ")
            showdownSummary = "👑 Đồng Hạng 1: \(names) (Cùng thắng \(rank1Players[0].score) nhà)!"
        } else if let winner = rank1Players.first {
            if opponentCount == 0 {
                showdownSummary = "✅ \(winner.name) — \(winner.resultTitle)"
            } else if opponentCount == 1 {
                showdownSummary = "🏆 \(winner.name) Thắng ván đấu (Ăn ít nhất 2 chi)!"
            } else {
                showdownSummary = "🏆 \(winner.name) Về Nhất Binh 9 lá (Thắng \(winner.score)/\(opponentCount) nhà)!"
            }
        } else {
            showdownSummary = "⚠️ Không thể xác định người thắng (Có quân bài ẩn)"
        }
    }
    
    private func calculateBinh6Poker() {
        var scores = [(index: Int, score: PokerHandScore)]()
        for (i, p) in players.enumerated() {
            if p.cards.contains(where: { $0.isHidden }) {
                players[i].rankOrder = nil
                players[i].score = -1
                players[i].resultTitle = "???"
                players[i].resultDetail = "Chưa rõ quân bài (Không thấy) • Loại khỏi BXH"
            } else {
                let s = Binh6Evaluator.evaluatePoker6(p.cards)
                scores.append((index: i, score: s))
                players[i].resultTitle = s.descriptionVN
                players[i].resultDetail = "Bộ 5 lá tốt nhất từ 6 lá: \(s.cards.map { $0.displayName }.joined(separator: " "))"
            }
        }
        scores.sort { $0.score > $1.score }
        var currentRank = 1
        for i in 0..<scores.count {
            if i > 0 && scores[i].score < scores[i - 1].score {
                currentRank = i + 1
            }
            players[scores[i].index].rankOrder = currentRank
        }
        
        let rank1Players = players.filter { $0.rankOrder == 1 }
        if rank1Players.count > 1 {
            let names = rank1Players.map { $0.name }.joined(separator: ", ")
            showdownSummary = "👑 Đồng Hạng 1: \(names) với \(rank1Players[0].resultTitle)!"
        } else if let winner = rank1Players.first {
            showdownSummary = "🏆 \(winner.name) Thắng Binh 6 lá với \(winner.resultTitle)!"
        } else {
            showdownSummary = "⚠️ Không thể xác định người thắng (Có quân bài ẩn)"
        }
    }
}
