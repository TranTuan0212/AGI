import SwiftUI

public struct ContentView: View {
    @StateObject private var viewModel = GameViewModel()
    @ObservedObject private var authManager = AppAuthManager.shared
    @ObservedObject private var licenseService = LicenseService.shared
    @ObservedObject private var remoteSocket = LiveRemoteSocketService.shared
    @State private var isShowingSettings: Bool = false
    @AppStorage("server2_player_scale") private var playerScale: Double = 1.0
    
    public init() {}
    
    public var body: some View {
        ZStack {
            // Dark Casino Slate Background
            Color(red: 0.06, green: 0.08, blue: 0.12)
                .ignoresSafeArea()
            
            VStack(spacing: 0) {
                // 0. User Status Bar (Tài khoản, Đồng bộ Web S2, Mic/Key, Cài đặt & Đăng xuất)
                HStack(spacing: 6) {
                    if let user = authManager.currentUsername {
                        Button(action: {
                            if viewModel.isLiveSyncEnabled {
                                viewModel.reconnectLiveSync()
                            }
                        }) {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(remoteSocket.isConnected ? Color.green : (viewModel.isLiveSyncEnabled ? Color.orange : Color.gray))
                                    .frame(width: 6, height: 6)
                                Text(user)
                                    .font(.system(size: 11, weight: .bold, design: .rounded))
                                    .foregroundColor(.cyan)
                                    .lineLimit(1)
                                if viewModel.isLiveSyncEnabled {
                                    Text(remoteSocket.isConnected ? "• Web S2" : "• Nối Web")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundColor(remoteSocket.isConnected ? .green : .orange)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .buttonStyle(PlainButtonStyle())
                    } else {
                        Text("AceAnalytics")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.gray)
                    }
                    
                    Spacer()

                    // Nút Bật/Tắt Mic AI v8.0 (hoặc Mở Khóa Key nếu chưa kích hoạt)
                    if licenseService.isVoiceUnlocked {
                        Button(action: {
                            viewModel.toggleVoiceRecognition()
                        }) {
                            HStack(spacing: 3) {
                                Image(systemName: viewModel.isAnyVoiceRecording ? "stop.circle.fill" : "mic.fill")
                                    .font(.system(size: 10, weight: .bold))
                                Text(viewModel.isAnyVoiceRecording ? "Dừng Mic" : "Giọng nói")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .foregroundColor(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(viewModel.isAnyVoiceRecording ? Color.red : Color.green.opacity(0.85))
                            .cornerRadius(6)
                        }
                    } else {
                        Button(action: {
                            viewModel.showVoiceLicenseModal = true
                        }) {
                            HStack(spacing: 3) {
                                Image(systemName: "key.fill")
                                    .font(.system(size: 10, weight: .bold))
                                Text("Mở Giọng")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            .foregroundColor(Color(red: 0.10, green: 0.08, blue: 0.04))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color(red: 1.0, green: 0.82, blue: 0.25))
                            .cornerRadius(6)
                        }
                    }

                    // Nút Cài Đặt (Bản quyền Key, Khóa Giọng Chủ CAM++, Mic Apple, Nhật ký lời nói)
                    Button(action: {
                        isShowingSettings = true
                    }) {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.white.opacity(0.9))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.12))
                            .cornerRadius(6)
                    }
                    
                    Button(action: {
                        authManager.logout()
                    }) {
                        Image(systemName: "power")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.red.opacity(0.9))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.red.opacity(0.14))
                            .cornerRadius(6)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 3)
                .background(Color(red: 0.07, green: 0.09, blue: 0.14))
                
                // 1. TOP HEADER: Menu chọn thể loại Game & Số Tụ & Chế độ chia
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        // Menu Chọn Thể Loại Game (Đủ các loại chơi như Server 1)
                        Menu {
                            ForEach(GameType.allCases) { type in
                                Button(action: {
                                    viewModel.gameType = type
                                }) {
                                    HStack {
                                        Text(type.rawValue)
                                        if viewModel.gameType == type {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "suit.spade.fill")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(.roseAccent)
                                
                                Text(viewModel.gameType.shortName)
                                    .font(.system(size: 13, weight: .black, design: .rounded))
                                    .foregroundColor(.white)
                                    .lineLimit(1)
                                
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundColor(.gray)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.08))
                            .cornerRadius(7)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .stroke(Color.white.opacity(0.15), lineWidth: 1)
                            )
                        }
                        
                        // Thanh keo to/nho cac Tu & la bai o giua
                        HStack(spacing: 4) {
                            Slider(value: $playerScale, in: 0.55...1.25, step: 0.05)
                                .tint(.cyan)
                                .frame(maxWidth: .infinity)
                            Text("\(Int(round(playerScale * 100)))%")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(.cyan)
                                .frame(width: 32, alignment: .trailing)
                        }
                        .padding(.horizontal, 4)
                        
                        // Stepper chọn số Tụ
                        HStack(spacing: 3) {
                            Button(action: {
                                if viewModel.numberOfPlayers > viewModel.gameType.minPlayers {
                                    viewModel.numberOfPlayers -= 1
                                }
                            }) {
                                Image(systemName: "minus")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(viewModel.numberOfPlayers > viewModel.gameType.minPlayers ? .white : .gray)
                                    .frame(width: 24, height: 24)
                                    .background(Color.white.opacity(0.1))
                                    .cornerRadius(5)
                            }
                            .disabled(viewModel.numberOfPlayers <= viewModel.gameType.minPlayers)
                            
                            Text("\(viewModel.numberOfPlayers) Tụ")
                                .font(.system(size: 12, weight: .black, design: .monospaced))
                                .foregroundColor(Color(red: 1.0, green: 0.84, blue: 0.0))
                                .frame(minWidth: 42)
                            
                            Button(action: {
                                if viewModel.numberOfPlayers < viewModel.gameType.maxPlayers {
                                    viewModel.numberOfPlayers += 1
                                }
                            }) {
                                Image(systemName: "plus")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(viewModel.numberOfPlayers < viewModel.gameType.maxPlayers ? .white : .gray)
                                    .frame(width: 24, height: 24)
                                    .background(Color.white.opacity(0.1))
                                    .cornerRadius(5)
                            }
                            .disabled(viewModel.numberOfPlayers >= viewModel.gameType.maxPlayers)
                        }
                        .padding(2)
                        .background(Color(red: 0.12, green: 0.15, blue: 0.22))
                        .cornerRadius(7)
                    }
                    
                    // Chuyển đổi chế độ chia
                    HStack(spacing: 6) {
                        Button(action: {
                            viewModel.inputMode = .roundRobin
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 10, weight: .bold))
                                Text("Chia Tuần Tự")
                                    .font(.system(size: 11, weight: .bold))
                            }
                            .foregroundColor(viewModel.inputMode == .roundRobin ? .slateDark : .gray)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(
                                viewModel.inputMode == .roundRobin
                                    ? Color(red: 1.0, green: 0.84, blue: 0.0)
                                    : Color.white.opacity(0.06)
                            )
                            .cornerRadius(6)
                        }
                        
                        Button(action: {
                            viewModel.inputMode = .manual
                        }) {
                            HStack(spacing: 4) {
                                Image(systemName: "hand.tap.fill")
                                    .font(.system(size: 10, weight: .bold))
                                Text("Chọn Từng Tụ")
                                    .font(.system(size: 11, weight: .bold))
                            }
                            .foregroundColor(viewModel.inputMode == .manual ? .white : .gray)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(
                                viewModel.inputMode == .manual
                                    ? Color.cyan
                                    : Color.white.opacity(0.06)
                            )
                            .cornerRadius(6)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 6)
                .background(Color(red: 0.09, green: 0.12, blue: 0.18))

                // 1.5. DẢI TRẠNG THÁI GIỌNG NÓI AI v8.0 (Chỉ hiện khi đang bật Mic hoặc có thông báo Voice)
                if licenseService.isVoiceUnlocked && (viewModel.isAnyVoiceRecording || viewModel.voiceBannerText != nil) {
                    VStack(spacing: 4) {
                        HStack(spacing: 6) {
                            Text(viewModel.voiceBannerText ?? "🚀 AI 6000h đang nghe... Hãy đọc bài")
                                .font(.system(size: 11, weight: .bold, design: .rounded))
                                .foregroundColor(viewModel.isAnyVoiceRecording ? .green : .yellow)
                                .lineLimit(1)

                            Spacer()

                            if viewModel.isAnyVoiceRecording {
                                Text(viewModel.personalVoiceAI.clarityStatus)
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(.white.opacity(0.9))
                                    .lineLimit(1)
                            }
                        }

                        if viewModel.isAnyVoiceRecording {
                            HStack(spacing: 6) {
                                if viewModel.personalVoiceAI.hasOwnerVoiceprint {
                                    Button(action: {
                                        viewModel.personalVoiceAI.isOwnerVoiceLockEnabled.toggle()
                                    }) {
                                        HStack(spacing: 3) {
                                            Image(systemName: viewModel.personalVoiceAI.isOwnerVoiceLockEnabled ? "lock.fill" : "lock.open.fill")
                                                .font(.system(size: 9, weight: .bold))
                                            Text(viewModel.personalVoiceAI.isOwnerVoiceLockEnabled ? "Giọng chủ: BẬT" : "Giọng chủ: TẮT")
                                                .font(.system(size: 10, weight: .bold))
                                        }
                                        .foregroundColor(viewModel.personalVoiceAI.isOwnerVoiceLockEnabled ? .green : .gray)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(viewModel.personalVoiceAI.isOwnerVoiceLockEnabled ? Color.green.opacity(0.18) : Color.white.opacity(0.08))
                                        .cornerRadius(6)
                                    }
                                }

                                Button(action: {
                                    viewModel.isVoiceMode.toggle()
                                }) {
                                    HStack(spacing: 3) {
                                        Image(systemName: viewModel.isVoiceMode ? "keyboard" : "mic.fill")
                                            .font(.system(size: 9, weight: .bold))
                                        Text(viewModel.isVoiceMode ? "Hiện Bàn Phím" : "Ẩn Bàn Phím")
                                            .font(.system(size: 10, weight: .bold))
                                    }
                                    .foregroundColor(.cyan)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.cyan.opacity(0.15))
                                    .cornerRadius(6)
                                }

                                Spacer()

                                Text(viewModel.personalVoiceAI.useAppleVoiceProcessing ? "Mic Apple" : "AI 6000h")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundColor(.purple)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.purple.opacity(0.18))
                                    .cornerRadius(5)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color(red: 0.08, green: 0.14, blue: 0.14))
                    .overlay(
                        Rectangle()
                            .frame(height: 1)
                            .foregroundColor(Color.green.opacity(0.25)),
                        alignment: .bottom
                    )
                }
                
                // 2. BẢNG ĐỐI CHIẾU THỨ HẠNG REALTIME (Cross-Check Leaderboard)
                if !viewModel.server2LeaderboardChain.isEmpty || !viewModel.server2WinnerTitle.isEmpty {
                    VStack(spacing: 2) {
                        if !viewModel.server2WinnerTitle.isEmpty {
                            Text(viewModel.server2WinnerTitle)
                                .font(.system(size: 12, weight: .black, design: .rounded))
                                .foregroundColor(Color(red: 1.0, green: 0.88, blue: 0.3))
                                .lineLimit(1)
                        }
                        
                        if !viewModel.server2LeaderboardChain.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 5) {
                                    Text("BXH:")
                                        .font(.system(size: 10, weight: .black))
                                        .foregroundColor(.gray)
                                    
                                    ForEach(Array(viewModel.server2LeaderboardChain.components(separatedBy: " ").enumerated()), id: \.offset) { idx, token in
                                        if token == ">" || token == "=" {
                                            Text(token)
                                                .font(.system(size: 12, weight: .black))
                                                .foregroundColor(token == "=" ? Color.orange : Color.gray)
                                        } else {
                                            Text(token)
                                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                                .foregroundColor(.white)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1.5)
                                                .background(Color.white.opacity(0.12))
                                                .cornerRadius(4)
                                        }
                                    }
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color(red: 0.14, green: 0.17, blue: 0.25))
                    .overlay(
                        Rectangle()
                            .frame(height: 1)
                            .foregroundColor(Color.white.opacity(0.1)),
                        alignment: .bottom
                    )
                }
                
                // 3. DANH SÁCH BÀI: BÀI CHUNG (POKER) & BÀI CÁC TỤ
                ScrollView {
                    LazyVStack(spacing: max(3, 8 * CGFloat(playerScale))) {
                        // KHU VỰC BÀI CHUNG (Dành cho Poker Texas Hold'em 5 lá chung)
                        if viewModel.gameType.communityCardsCount > 0 {
                            Button(action: {
                                viewModel.isSelectingCommunity.toggle()
                            }) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text("BÀI CHUNG (COMMUNITY CARDS)")
                                            .font(.system(size: 11, weight: .black, design: .rounded))
                                            .foregroundColor(viewModel.isSelectingCommunity ? .yellow : .white)
                                        
                                        if viewModel.isSelectingCommunity {
                                            Text("● ĐANG CHỌN")
                                                .font(.system(size: 8, weight: .black))
                                                .foregroundColor(.yellow)
                                        }
                                        
                                        Spacer()
                                        
                                        Text("\(viewModel.communityCards.count)/5 lá")
                                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                                            .foregroundColor(.yellow)
                                    }
                                    
                                    HStack(spacing: 6) {
                                        ForEach(0..<5) { cIdx in
                                            if cIdx < viewModel.communityCards.count {
                                                Server2CardItemView(card: viewModel.communityCards[cIdx])
                                            } else {
                                                RoundedRectangle(cornerRadius: 6)
                                                    .stroke(Color.yellow.opacity(0.3), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                                                    .frame(height: 44)
                                                    .overlay(
                                                        Text(cIdx < 3 ? "Flop" : (cIdx == 3 ? "Turn" : "River"))
                                                            .font(.system(size: 9, weight: .bold))
                                                            .foregroundColor(Color.yellow.opacity(0.4))
                                                    )
                                            }
                                        }
                                    }
                                }
                                .padding(8)
                                .background(
                                    viewModel.isSelectingCommunity
                                        ? Color(red: 0.22, green: 0.18, blue: 0.08)
                                        : Color(red: 0.12, green: 0.15, blue: 0.20)
                                )
                                .cornerRadius(10)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .stroke(viewModel.isSelectingCommunity ? Color.yellow : Color.yellow.opacity(0.25), lineWidth: viewModel.isSelectingCommunity ? 2 : 1)
                                )
                            }
                            .buttonStyle(PlainButtonStyle())
                        }
                        
                        // LƯỚI TỤ BÀI
                        ForEach(0..<viewModel.players.count, id: \.self) { pIdx in
                            let targetCount = viewModel.targetCards(for: pIdx)
                            Server2PlayerRowView(
                                player: viewModel.players[pIdx],
                                playerIndex: pIdx,
                                targetCardsCount: targetCount,
                                isSelected: !viewModel.isSelectingCommunity && viewModel.selectedPlayerIndex == pIdx,
                                handResult: viewModel.server2HandResults.indices.contains(pIdx) ? viewModel.server2HandResults[pIdx] : nil,
                                gameType: viewModel.gameType,
                                scale: CGFloat(playerScale)
                            ) {
                                viewModel.isSelectingCommunity = false
                                viewModel.selectedPlayerIndex = pIdx
                                viewModel.roundRobinPointer = pIdx
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
                
                Divider()
                    .background(Color.white.opacity(0.15))
                
                // 4. BÀN PHÍM SERVER 2 HOẶC KHUNG CHUYÊN GIỌNG NÓI
                if licenseService.isVoiceUnlocked && viewModel.isVoiceMode {
                    VStack(spacing: 8) {
                        Button(action: {
                            viewModel.toggleVoiceRecognition()
                        }) {
                            HStack(spacing: 10) {
                                Image(systemName: viewModel.isAnyVoiceRecording ? "stop.circle.fill" : "mic.fill")
                                    .font(.system(size: 24, weight: .bold))
                                Text(viewModel.isAnyVoiceRecording ? "ĐANG NGHE — BẤM ĐỂ DỪNG" : "BẤM ĐỂ ĐỌC BÀI (AI 6000h)")
                                    .font(.system(size: 14, weight: .black, design: .rounded))
                            }
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(viewModel.isAnyVoiceRecording ? Color.red : Color.green.opacity(0.9))
                            .cornerRadius(12)
                        }

                        HStack(spacing: 8) {
                            Button(action: {
                                viewModel.undoServer2Action()
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.uturn.backward")
                                    Text("Xóa 1 lá")
                                }
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(viewModel.canUndoServer2 ? .white : .gray)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.white.opacity(0.10))
                                .cornerRadius(9)
                            }
                            .disabled(!viewModel.canUndoServer2)

                            Button(action: {
                                viewModel.resetServer2Table()
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.counterclockwise")
                                    Text("Ván Mới")
                                }
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.red.opacity(0.8))
                                .cornerRadius(9)
                            }

                            Button(action: {
                                viewModel.isVoiceMode = false
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "keyboard")
                                    Text("Bàn Phím")
                                }
                                .font(.system(size: 12, weight: .bold))
                                .foregroundColor(.cyan)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                                .background(Color.cyan.opacity(0.15))
                                .cornerRadius(9)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color(red: 0.08, green: 0.10, blue: 0.15))
                } else {
                    Server2KeypadView(viewModel: viewModel)
                }
            }
        }
        .sheet(isPresented: $isShowingSettings) {
            SettingsView(viewModel: viewModel)
        }
        .sheet(isPresented: $viewModel.showVoiceLicenseModal) {
            VoiceLicenseModalView()
        }
    }
}

// MARK: - Row hiển thị từng Tụ bài
struct Server2PlayerRowView: View {
    let player: Player
    let playerIndex: Int
    let targetCardsCount: Int
    let isSelected: Bool
    let handResult: Server2HandResult?
    let gameType: GameType
    var scale: CGFloat = 1.0
    let onTap: () -> Void
    
    var body: some View {
        let cardHeight = 44 * scale
        let fontScale = max(0.75, scale)
        Button(action: onTap) {
            VStack(spacing: max(2, 5 * scale)) {
                // Header của tụ: Tên tụ + Thứ hạng + Kết quả điểm
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Text("Tụ \(playerIndex + 1)")
                            .font(.system(size: 13 * fontScale, weight: .black, design: .rounded))
                            .foregroundColor(isSelected ? .cyan : .white)
                        
                        if isSelected {
                            Text("● ĐANG CHỌN")
                                .font(.system(size: 8, weight: .black))
                                .foregroundColor(.cyan)
                        }
                    }
                    
                    Spacer()
                    
                    // Kết quả tính điểm
                    if !player.resultTitle.isEmpty {
                        Text(player.resultTitle)
                            .font(.system(size: 11, weight: .black, design: .rounded))
                            .foregroundColor(player.resultTitle.contains("♦") ? .roseAccent : .green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.10))
                            .cornerRadius(5)
                            .lineLimit(1)
                    }
                    
                    // Huy hiệu thứ hạng (Hạng 1, 2, 3...)
                    if let rank = player.rankOrder {
                        let rankInfo = Server2ThreeCardEvaluator.getRankTheme(rank: rank, isComplete: true)
                        Text(rankInfo.badgeText)
                            .font(.system(size: 9, weight: .black))
                            .foregroundColor(rankInfo.primaryColor)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(rankInfo.backgroundColor)
                            .cornerRadius(5)
                            .overlay(
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(rankInfo.primaryColor.opacity(0.5), lineWidth: 1)
                            )
                    }
                }
                
                // Ô các lá bài
                if targetCardsCount <= 5 {
                    HStack(spacing: 6) {
                        ForEach(0..<targetCardsCount, id: \.self) { slotIdx in
                            if slotIdx < player.cards.count {
                                Server2CardItemView(card: player.cards[slotIdx], scale: scale)
                            } else {
                                RoundedRectangle(cornerRadius: 6)
                                    .stroke(Color.white.opacity(0.15), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                                    .frame(height: cardHeight)
                                    .overlay(
                                        Text("\(slotIdx + 1)")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundColor(Color.white.opacity(0.2))
                                    )
                            }
                        }
                    }
                } else {
                    // Nếu là Binh 9 lá (hoặc Binh 9 không liên): Cố định hiển thị trọn 9 ô trên 1 hàng, tự co giãn vừa khít không bị cuộn
                    if gameType == .binh9 || gameType == .binh9NoStraight {
                        HStack(spacing: 2) {
                            ForEach(0..<targetCardsCount, id: \.self) { slotIdx in
                                if slotIdx == 3 || slotIdx == 6 {
                                    Rectangle()
                                        .fill(Color.yellow.opacity(0.65))
                                        .frame(width: 1.5, height: 38 * scale)
                                        .padding(.horizontal, 1)
                                }
                                if slotIdx < player.cards.count {
                                    Server2CardItemView(card: player.cards[slotIdx], scale: scale)
                                        .frame(maxWidth: .infinity)
                                } else {
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(Color.white.opacity(0.18), style: StrokeStyle(lineWidth: 1.2, dash: [3, 2]))
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 42 * scale)
                                        .overlay(
                                            Text("\(slotIdx + 1)")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundColor(Color.white.opacity(0.25))
                                        )
                                }
                            }
                        }
                    } else {
                        // Nếu game nhiều bài khác (Phỏm, Sâm...): cuộn ngang
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                ForEach(0..<targetCardsCount, id: \.self) { slotIdx in
                                    if slotIdx < player.cards.count {
                                        Server2CardItemView(card: player.cards[slotIdx], scale: scale)
                                            .frame(width: 36 * scale)
                                    } else {
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(Color.white.opacity(0.15), style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                                            .frame(width: 36 * scale, height: cardHeight)
                                            .overlay(
                                                Text("\(slotIdx + 1)")
                                                    .font(.system(size: 10, weight: .bold))
                                                    .foregroundColor(Color.white.opacity(0.2))
                                            )
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(max(4, 8 * scale))
            .background(
                isSelected
                    ? Color(red: 0.10, green: 0.16, blue: 0.24)
                    : Color(red: 0.10, green: 0.12, blue: 0.17)
            )
            .cornerRadius(10)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(
                        isSelected ? Color.cyan : Color.white.opacity(0.08),
                        lineWidth: isSelected ? 2 : 1
                    )
            )
            .shadow(color: isSelected ? Color.cyan.opacity(0.25) : Color.clear, radius: 3, x: 0, y: 1)
        }
        .buttonStyle(PlainButtonStyle())
    }
}

// MARK: - Hiển thị 1 lá bài riêng lẻ
struct Server2CardItemView: View {
    let card: Card
    var scale: CGFloat = 1.0
    
    var body: some View {
        ZStack {
            if card.isHidden {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(red: 0.28, green: 0.22, blue: 0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.yellow.opacity(0.6), lineWidth: 1.5)
                    )
                Text("?")
                    .font(.system(size: 18 * scale, weight: .black, design: .rounded))
                    .foregroundColor(Color.yellow)
            } else if card.isRankOnly {
                if card.isRo {
                    // Liêng 3 lá Rô ưu tiên
                    RoundedRectangle(cornerRadius: 6)
                        .fill(
                            LinearGradient(
                                colors: [Color.roseAccent, Color(red: 0.80, green: 0.10, blue: 0.22)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.white.opacity(0.35), lineWidth: 1)
                        )
                    
                    HStack(spacing: 1) {
                        Text(card.rank.displaySymbol)
                            .font(.system(size: 16 * scale, weight: .black, design: .rounded))
                            .foregroundColor(.white)
                        Text("♦")
                            .font(.system(size: 11 * scale, weight: .black))
                            .foregroundColor(.white)
                    }
                } else {
                    // Số thường / Nhập chay A->K
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color(red: 0.18, green: 0.22, blue: 0.30))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.white.opacity(0.18), lineWidth: 1)
                        )
                    
                    Text(card.rank.displaySymbol)
                        .font(.system(size: 16 * scale, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                }
            } else {
                // Đủ 4 chất: Cơ ♥, Rô ♦, Chuồn ♣, Bích ♠
                let (fillGradient, symbolColor): (LinearGradient, Color) = {
                    switch card.suit {
                    case .hearts:
                        return (
                            LinearGradient(colors: [Color(red: 0.90, green: 0.15, blue: 0.25), Color(red: 0.72, green: 0.08, blue: 0.18)], startPoint: .topLeading, endPoint: .bottomTrailing),
                            .white
                        )
                    case .diamonds:
                        return (
                            LinearGradient(colors: [Color(red: 0.95, green: 0.38, blue: 0.12), Color(red: 0.80, green: 0.22, blue: 0.05)], startPoint: .topLeading, endPoint: .bottomTrailing),
                            .white
                        )
                    case .clubs:
                        return (
                            LinearGradient(colors: [Color(red: 0.15, green: 0.55, blue: 0.38), Color(red: 0.08, green: 0.40, blue: 0.25)], startPoint: .topLeading, endPoint: .bottomTrailing),
                            .white
                        )
                    case .spades:
                        return (
                            LinearGradient(colors: [Color(red: 0.20, green: 0.26, blue: 0.42), Color(red: 0.12, green: 0.16, blue: 0.28)], startPoint: .topLeading, endPoint: .bottomTrailing),
                            .white
                        )
                    }
                }()
                
                RoundedRectangle(cornerRadius: 6)
                    .fill(fillGradient)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .stroke(Color.white.opacity(0.35), lineWidth: 1)
                    )
                
                HStack(spacing: 1) {
                    Text(card.rank.displaySymbol)
                        .font(.system(size: 15 * scale, weight: .black, design: .rounded))
                        .foregroundColor(symbolColor)
                    Text(card.suit.rawValue)
                        .font(.system(size: 11 * scale, weight: .black))
                        .foregroundColor(symbolColor)
                }
            }
        }
        .frame(height: 44 * scale)
        .frame(maxWidth: .infinity)
    }
}

extension Color {
    static let slateDark = Color(red: 0.08, green: 0.10, blue: 0.15)
}