import Foundation
import UIKit

/// LiveRemoteSocketService: Kết nối Realtime 2 chiều với Server (Socket.IO v4 over WebSocket)
/// Lắng nghe số được bấm trực tiếp trên Bảng Nhập Nổi khi phóng to Màn hình Live trên Web
/// và đồng bộ ngược số đọc giọng nói từ App điện thoại lên Web với tự động kết nối lại.
public class LiveRemoteSocketService: NSObject, ObservableObject {
    public static let shared = LiveRemoteSocketService()

    @Published public var isConnected: Bool = false {
        didSet {
            onConnectionStatusChanged?(isConnected)
        }
    }
    @Published public var connectionStatus: String = "Chưa kết nối"
    @Published public var lastReceivedCard: String? = nil

    private var webSocketTask: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var pingTimer: Timer?
    private var reconnectWorkItem: DispatchWorkItem?
    private var reconnectAttempt: Int = 0
    private var isIntentionalDisconnect: Bool = false
    private var isConnecting: Bool = false

    private var lastServerURL: String? = nil
    private var lastToken: String? = nil
    private var activeRoomId: String? = nil

    // Hàng đợi tạm các gói gửi lên Web khi socket đang kết nối lại (tối đa 30 gói, hết hạn sau 8s)
    private var pendingOutgoingPackets: [(packet: String, createdAt: Date)] = []

    /// Callback khi nhận số từ Web Live hoặc Server Voice AI: cardValue ("1"..."13", "0", "__hidden__"), action ("ADD", "DELETE", "CLEAR")
    public var onRemoteCardReceived: ((_ cardValue: String?, _ action: String) -> Void)?
    /// Callback chi tiết khi nhận số trực tiếp từ Server1 Voice AI (có kèm seq/voiceSessionId/rawWord/confidence chống trùng & hiển thị log)
    public var onServerVoiceCardReceived: ((_ cardValue: String, _ rawWord: String?, _ confidence: Int?, _ seq: Int?, _ sourceTag: String?, _ voiceSessionId: String?) -> Void)?
    /// Callback khi vừa nối lại Socket.IO và Server1 gửi danh sách số đang có sẵn trong phòng (chống hụt lá đầu ở chế độ 2 máy)
    public var onInitialStateCardsReceived: ((_ cards: [String], _ updatedAtMs: Double) -> Void)?
    /// Callback khi từ đồng âm của phòng vừa được cập nhật trên Server1
    public var onVoiceAliasesUpdated: ((_ aliases: [String: [String]]) -> Void)?
    /// Callback khi bảng kết quả Top 3 vừa hiện lên trong phòng (dùng để dừng mic ngay kể cả ở chế độ 2 máy Mic rời)
    public var onRoundResultReceived: (() -> Void)?
    /// Callback khi trạng thái kết nối thay đổi
    public var onConnectionStatusChanged: ((Bool) -> Void)?

    private override init() {
        super.init()
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.reconnectIfNeeded()
        }
    }

    /// Bắt đầu kết nối Socket.IO tới Server
    public func connect(serverURL: String, token: String?, roomId: String?) {
        let resolvedRoom = roomId ?? AppAuthManager.shared.currentUserId ?? AppAuthManager.shared.currentUsername
        self.lastServerURL = serverURL
        self.lastToken = token ?? AppAuthManager.shared.authToken
        self.activeRoomId = resolvedRoom

        teardownSocketOnly()
        isIntentionalDisconnect = false
        reconnectAttempt = 0
        openSocketConnection()
    }

    /// Tự động kết nối lại nếu bị mất kết nối (khi mở lại app hoặc gửi số lúc socket vừa rớt)
    public func reconnectIfNeeded() {
        guard !isIntentionalDisconnect else { return }
        guard !isConnected && !isConnecting else { return }
        if lastServerURL == nil {
            let auth = AppAuthManager.shared
            guard auth.isAuthenticated, let token = auth.authToken, !token.isEmpty else { return }
            lastServerURL = auth.serverURL
            lastToken = token
            activeRoomId = auth.currentUserId ?? auth.currentUsername
        }
        // Cập nhật token/roomId mới nhất nếu Auth vừa làm mới từ /api/auth/me
        if let latestToken = AppAuthManager.shared.authToken, !latestToken.isEmpty {
            lastToken = latestToken
        }
        if let latestUid = AppAuthManager.shared.currentUserId, !latestUid.isEmpty {
            activeRoomId = latestUid
        }
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        openSocketConnection()
    }

    /// Chủ động nối lại ngay (khi người dùng bấm vào đèn trạng thái Server1 trên thanh công cụ)
    public func forceReconnect() {
        let auth = AppAuthManager.shared
        guard auth.isAuthenticated else { return }
        connect(
            serverURL: auth.serverURL,
            token: auth.authToken,
            roomId: auth.currentUserId ?? auth.currentUsername
        )
    }

    private func openSocketConnection() {
        guard let serverURL = lastServerURL, !serverURL.isEmpty else { return }
        let token = lastToken ?? AppAuthManager.shared.authToken

        var wsBase = AppAuthManager.normalizeURL(serverURL)
        if wsBase.hasPrefix("https://") {
            wsBase = "wss://" + wsBase.dropFirst("https://".count)
        } else if wsBase.hasPrefix("http://") {
            wsBase = "ws://" + wsBase.dropFirst("http://".count)
        }

        var fullUrlStr = "\(wsBase)/socket.io/?EIO=4&transport=websocket"
        if let t = token, !t.isEmpty {
            fullUrlStr += "&token=\(t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? t)"
        }

        guard let url = URL(string: fullUrlStr) else {
            DispatchQueue.main.async {
                self.connectionStatus = "URL không hợp lệ"
            }
            return
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10.0
        if let t = token, !t.isEmpty {
            request.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
        }

        isConnecting = true
        let session = URLSession(configuration: .default, delegate: nil, delegateQueue: OperationQueue.main)
        self.urlSession = session
        let task = session.webSocketTask(with: request)
        self.webSocketTask = task
        DispatchQueue.main.async {
            self.connectionStatus = "Đang kết nối tới Live Server..."
        }
        task.resume()
        listenForMessages(task: task)
    }

    private func teardownSocketOnly() {
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        pingTimer?.invalidate()
        pingTimer = nil
        isConnecting = false
        webSocketTask?.cancel(with: .normalClosure, reason: nil)
        webSocketTask = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
    }

    /// Đóng kết nối chủ động (không tự kết nối lại)
    public func disconnect() {
        isIntentionalDisconnect = true
        pendingOutgoingPackets.removeAll()
        teardownSocketOnly()
        DispatchQueue.main.async {
            self.isConnected = false
            self.connectionStatus = "Đã ngắt kết nối"
        }
    }

    private func scheduleReconnect() {
        if !Thread.isMainThread {
            DispatchQueue.main.async { [weak self] in self?.scheduleReconnect() }
            return
        }
        guard !isIntentionalDisconnect else { return }
        reconnectWorkItem?.cancel()
        teardownSocketOnly()

        let delay = min(10.0, pow(2.0, Double(min(reconnectAttempt, 4))))
        reconnectAttempt += 1

        DispatchQueue.main.async {
            self.isConnected = false
            self.connectionStatus = "🟡 Mất nối, thử lại sau \(Int(delay))s..."
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !self.isIntentionalDisconnect, !self.isConnected else { return }
            self.openSocketConnection()
        }
        reconnectWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func listenForMessages(task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self = self, !self.isIntentionalDisconnect, self.webSocketTask === task else { return }

            switch result {
            case .failure(let error):
                print("[LiveRemoteSocketService] Socket nhận lỗi: \(error.localizedDescription)")
                self.scheduleReconnect()
            case .success(let message):
                switch message {
                case .string(let text):
                    self.handleSocketIOPacket(text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        self.handleSocketIOPacket(text)
                    }
                @unknown default:
                    break
                }
                // Tiếp tục lắng nghe tin nhắn tiếp theo
                self.listenForMessages(task: task)
            }
        }
    }

    /// Phân giải các gói tin theo giao thức chuẩn Socket.IO v4 Engine.IO
    private func handleSocketIOPacket(_ packet: String) {
        guard !packet.isEmpty else { return }

        // Gói tin bắt đầu bằng '0': Server Engine.IO Handshake -> gửi Socket.IO CONNECT kèm auth.token chuẩn v4
        if packet.hasPrefix("0") {
            let tok = lastToken ?? AppAuthManager.shared.authToken ?? ""
            if !tok.isEmpty,
               let authData = try? JSONSerialization.data(withJSONObject: ["token": tok]),
               let authJson = String(data: authData, encoding: .utf8) {
                sendRaw("40\(authJson)")
            } else {
                sendRaw("40")
            }
            startHeartbeat()
        }
        // Gói tin '2': Ping từ Server -> Phản hồi '3' (Pong)
        else if packet.hasPrefix("2") {
            sendRaw("3")
        }
        // Gói tin '44': Socket.IO CONNECT_ERROR (Token lỗi/hết hạn) -> hiển thị rõ & thử nối lại với token mới
        else if packet.hasPrefix("44") {
            isConnecting = false
            let errBody = String(packet.dropFirst(2))
            print("[LiveRemoteSocketService] CONNECT_ERROR:", errBody)
            if let latestToken = AppAuthManager.shared.authToken, !latestToken.isEmpty {
                self.lastToken = latestToken
            }
            DispatchQueue.main.async {
                self.isConnected = false
                self.connectionStatus = "🔴 Lỗi xác thực Socket — đang thử nối lại..."
            }
            scheduleReconnect()
        }
        // Gói tin '40': Socket.IO Connected thành công
        else if packet.hasPrefix("40") {
            isConnecting = false
            reconnectAttempt = 0
            reconnectWorkItem?.cancel()
            reconnectWorkItem = nil

            let targetRoom = AppAuthManager.shared.currentUserId ?? self.activeRoomId ?? AppAuthManager.shared.currentUsername ?? "viewer"
            self.activeRoomId = targetRoom
            let joinPacket = "42[\"join_room\",{\"roomId\":\"\(targetRoom)\"}]"
            sendRaw(joinPacket)

            DispatchQueue.main.async {
                self.isConnected = true
                self.connectionStatus = "🟢 Đã kết nối Server1"
                self.flushPendingOutgoingPackets()
            }
        }
        // Gói tin '41' hoặc '1': Server đóng namespace / engine -> tự kết nối lại
        else if packet == "41" || packet == "1" {
            scheduleReconnect()
        }
        // Gói tin '42': Socket.IO Event chứa JSON Array: ["event_name", payload]
        else if packet.hasPrefix("42") {
            let jsonPayload = String(packet.dropFirst(2))
            guard let data = jsonPayload.data(using: .utf8),
                  let array = try? JSONSerialization.jsonObject(with: data) as? [Any],
                  let eventName = array.first as? String else {
                return
            }

            if eventName == "remote_card_received", array.count > 1, let payload = array[1] as? [String: Any] {
                // Chống lặp tiếng vọng (Echo loopback): Bỏ qua nếu gói tin do chính App gửi lên
                let source = payload["source"] as? String
                if source == "APP" {
                    return
                }

                let cardValue: String?
                if let s = payload["cardValue"] as? String {
                    cardValue = s
                } else if let n = payload["cardValue"] as? Int {
                    cardValue = "\(n)"
                } else {
                    cardValue = nil
                }
                let action = (payload["action"] as? String) ?? "ADD"
                let rawWord = payload["rawWord"] as? String
                let confidence = payload["confidence"] as? Int
                let seq = payload["seq"] as? Int
                let sourceTag = payload["sourceTag"] as? String
                let voiceSessionId = payload["voiceSessionId"] as? String

                DispatchQueue.main.async {
                    self.lastReceivedCard = cardValue
                    if source == "SERVER_VOICE", action == "ADD", let cv = cardValue, let voiceHandler = self.onServerVoiceCardReceived {
                        voiceHandler(cv, rawWord, confidence, seq, sourceTag, voiceSessionId)
                    } else {
                        self.onRemoteCardReceived?(cardValue, action)
                    }
                }
            } else if eventName == "initial_state", array.count > 1, let payload = array[1] as? [String: Any] {
                let liveCards = (payload["liveCards"] as? [Any])?.map { "\($0)" } ?? []
                let updatedAtMs = (payload["liveCardsUpdatedAt"] as? Double) ?? Double((payload["liveCardsUpdatedAt"] as? Int) ?? 0)
                if !liveCards.isEmpty {
                    DispatchQueue.main.async {
                        self.onInitialStateCardsReceived?(liveCards, updatedAtMs)
                    }
                }
            } else if eventName == "voice_aliases_updated", array.count > 1, let payload = array[1] as? [String: Any] {
                if let rawMap = payload["aliases"] as? [String: [String]] {
                    DispatchQueue.main.async {
                        self.onVoiceAliasesUpdated?(rawMap)
                    }
                }
            } else if eventName == "round_result_updated", array.count > 1, let payload = array[1] as? [String: Any] {
                if let topPlayers = payload["topPlayers"] as? [Any], !topPlayers.isEmpty {
                    DispatchQueue.main.async {
                        self.onRoundResultReceived?()
                    }
                }
            } else if eventName == "viewer_limit_reached", array.count > 1, let payload = array[1] as? [String: Any] {
                let msg = (payload["message"] as? String) ?? "Phòng đang đầy giới hạn kết nối"
                DispatchQueue.main.async {
                    self.connectionStatus = "⚠️ \(msg)"
                }
            }
        }
    }

    private func sendRaw(_ text: String) {
        guard let task = webSocketTask else { return }
        let msg = URLSessionWebSocketTask.Message.string(text)
        task.send(msg) { [weak self] error in
            if let err = error {
                print("[LiveRemoteSocketService] Lỗi gửi socket:", err)
                self?.scheduleReconnect()
            }
        }
    }

    private func flushPendingOutgoingPackets() {
        let now = Date()
        let valid = pendingOutgoingPackets.filter { now.timeIntervalSince($0.createdAt) <= 8.0 }
        pendingOutgoingPackets.removeAll()
        for item in valid {
            sendRaw(item.packet)
        }
    }

    private func startHeartbeat() {
        pingTimer?.invalidate()
        // Kiểm tra kết nối sống bằng WebSocket protocol ping mỗi 20s để phát hiện sớm rớt mạng/khóa máy
        pingTimer = Timer.scheduledTimer(withTimeInterval: 20.0, repeats: true) { [weak self] _ in
            guard let self = self, let task = self.webSocketTask else { return }
            task.sendPing { [weak self] error in
                if let error = error {
                    print("[LiveRemoteSocketService] Ping lỗi: \(error.localizedDescription)")
                    self?.scheduleReconnect()
                }
            }
        }
    }

    /// Gửi một lá bài vừa đọc bằng giọng nói hoặc thao tác lên Server để đồng bộ sang Web
    public func sendRemoteCard(cardValue: String?, action: String = "ADD", roomId: String? = nil) {
        let targetRoom = roomId ?? AppAuthManager.shared.currentUserId ?? self.activeRoomId ?? AppAuthManager.shared.currentUsername ?? "viewer"
        var dict: [String: Any] = [
            "action": action,
            "roomId": targetRoom,
            "source": "APP"
        ]
        if let cv = cardValue {
            dict["cardValue"] = cv
        }
        guard let jsonData = try? JSONSerialization.data(withJSONObject: dict),
              let jsonStr = String(data: jsonData, encoding: .utf8) else {
            return
        }
        let packet = "42[\"live_remote_card\",\(jsonStr)]"
        enqueueOrSend(packet)
    }

    /// Gửi Top 3 nhà cao nhất sau khi tính bài lên Server1 để hiển thị tức thì trên Web
    /// Gửi song song cả Socket.IO (nhanh ~20ms) và HTTP POST fallback (đảm bảo 100% tới Web dù socket đang reconnect)
    public func sendRoundResult(
        gameType: String,
        showdownSummary: String,
        topPlayers: [[String: Any]],
        totalPlayers: Int,
        roomId: String? = nil
    ) {
        let targetRoom = roomId ?? AppAuthManager.shared.currentUserId ?? self.activeRoomId ?? AppAuthManager.shared.currentUsername ?? "viewer"
        let dict: [String: Any] = [
            "roomId": targetRoom,
            "gameType": gameType,
            "showdownSummary": showdownSummary,
            "topPlayers": Array(topPlayers.prefix(3)),
            "totalPlayers": totalPlayers,
            "timestamp": Int(Date().timeIntervalSince1970 * 1000)
        ]
        if let jsonData = try? JSONSerialization.data(withJSONObject: dict),
           let jsonStr = String(data: jsonData, encoding: .utf8) {
            let packet = "42[\"live_round_result\",\(jsonStr)]"
            enqueueOrSend(packet)
        }
        postVoiceHTTP(path: "/api/voice/round-result", body: dict)
    }

    /// Xóa bảng kết quả Top 3 (và tùy chọn xóa luôn dãy số trên Web khi bấm Làm mới trên điện thoại)
    public func sendClearRoundResult(roomId: String? = nil, clearCards: Bool = false) {
        let targetRoom = roomId ?? AppAuthManager.shared.currentUserId ?? self.activeRoomId ?? AppAuthManager.shared.currentUsername ?? "viewer"
        var dict: [String: Any] = ["roomId": targetRoom]
        if clearCards {
            dict["clearCards"] = true
        }
        if let jsonData = try? JSONSerialization.data(withJSONObject: dict),
           let jsonStr = String(data: jsonData, encoding: .utf8) {
            let packet = "42[\"live_round_result_clear\",\(jsonStr)]"
            enqueueOrSend(packet)
        }
        postVoiceHTTP(path: "/api/voice/round-result/clear", body: dict)
    }

    /// HTTP POST dự phòng cho Top 3 kết quả ván -> đảm bảo Server1 + Web luôn nhận ngay lập tức
    private func postVoiceHTTP(path: String, body: [String: Any]) {
        let auth = AppAuthManager.shared
        let rawBase = lastServerURL ?? auth.serverURL
        let base = AppAuthManager.normalizeURL(rawBase)
        guard !base.isEmpty,
              let token = lastToken ?? auth.authToken,
              !token.isEmpty,
              let url = URL(string: "\(base)\(path)"),
              let bodyData = try? JSONSerialization.data(withJSONObject: body) else {
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 6.0
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.httpBody = bodyData
        URLSession.shared.dataTask(with: request) { _, _, _ in }.resume()
    }

    private func enqueueOrSend(_ packet: String) {
        if isConnected && webSocketTask != nil {
            sendRaw(packet)
        } else {
            // Lưu vào hàng đợi tạm và kích hoạt kết nối lại để không rơi gói trên Web
            pendingOutgoingPackets.append((packet: packet, createdAt: Date()))
            if pendingOutgoingPackets.count > 30 {
                pendingOutgoingPackets.removeFirst(pendingOutgoingPackets.count - 30)
            }
            if isIntentionalDisconnect {
                isIntentionalDisconnect = false
            }
            reconnectIfNeeded()
        }
    }
}
