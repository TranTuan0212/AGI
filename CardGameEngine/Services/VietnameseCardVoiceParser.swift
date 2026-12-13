import Foundation

public struct ParsedVoiceCard: Equatable {
    public let rank: Rank
    public let suit: Suit?
    public let isHidden: Bool
    public let wasMultiplied: Bool
    public let tokenIndex: Int
    public let isCompoundTensLead: Bool
    
    public init(
        rank: Rank = .two,
        suit: Suit? = nil,
        isHidden: Bool = false,
        wasMultiplied: Bool = false,
        tokenIndex: Int = 0,
        isCompoundTensLead: Bool = false
    ) {
        self.rank = rank
        self.suit = suit
        self.isHidden = isHidden
        self.wasMultiplied = wasMultiplied
        self.tokenIndex = tokenIndex
        self.isCompoundTensLead = isCompoundTensLead
    }
}

public struct VietnameseCardVoiceParser {
    
    // Normalized synonym mapping for ranks
    private static let rankMap: [String: Rank] = [
        // Ace
        "át": .ace, "at": .ace, "ách": .ace, "ach": .ace, "xì": .ace, "xi": .ace,
        "sì": .ace, "si": .ace, "mốt": .ace, "mot": .ace, "a": .ace, "ace": .ace,
        "à": .ace, "á": .ace, "ây": .ace, "ay": .ace, "dách": .ace, "dach": .ace, "một": .ace, "1": .ace,
        
        // 2
        "hai": .two, "hài": .two, "nhị": .two, "nhi": .two, "heo": .two, "2": .two,
        
        // 3
        "ba": .three, "tam": .three, "bà": .three, "bá": .three, "3": .three,
        
        // 4
        "bốn": .four, "bon": .four, "bố": .four, "tư": .four, "tu": .four, "bóng": .four, "bón": .four, "4": .four,
        
        // 5
        "năm": .five, "nam": .five, "nắm": .five, "nằm": .five, "lăm": .five, "lam": .five, "ngăm": .five, "ngũ": .five, "ngu": .five, "5": .five,
        
        // 6
        "sáu": .six, "sau": .six, "sấu": .six, "xấu": .six, "xáu": .six, "cháu": .six, "lục": .six, "luc": .six, "6": .six,
        
        // 7
        "bảy": .seven, "bay": .seven, "bẩy": .seven, "bey": .seven, "bẫy": .seven, "bãi": .seven, "thất": .seven, "that": .seven, "7": .seven,
        
        // 8
        "tám": .eight, "tắm": .eight, "tam8": .eight, "bát": .eight, "bat": .eight, "tấm": .eight, "tán": .eight, "8": .eight,
        
        // 9
        "chín": .nine, "chin": .nine, "chiến": .nine, "cửu": .nine, "cuu": .nine, "chính": .nine, "chinh": .nine, "9": .nine,
        
        // 10
        "mười": .ten, "muoi": .ten, "chục": .ten, "chuc": .ten, "mời": .ten, "mươi": .ten, "10": .ten,
        
        // J
        "bồi": .jack, "boi": .jack, "bôi": .jack, "bồ": .jack, "bội": .jack, "bổi": .jack, "bời": .jack, "bòi": .jack,
        "bồn": .jack, "bôn": .jack,
        "bùi": .jack, "bui": .jack, "bụi": .jack, "bủi": .jack,
        "ri": .jack, "gi": .jack, "di": .jack, "zi": .jack, "gì": .jack, "ghi": .jack,
        "dê": .jack, "de": .jack, "dây": .jack, "day": .jack, "chây": .jack, "chay": .jack,
        "giây": .jack, "giay": .jack, "duy": .jack,
        "j": .jack, "jack": .jack,
        
        // Q
        "đầm": .queen, "dam": .queen, "đâm": .queen, "đậm": .queen, "đẫm": .queen, "đằm": .queen, "trầm": .queen,
        "quy": .queen, "qui": .queen, "quê": .queen, "que": .queen,
        "kiu": .queen, "kêu": .queen, "cui": .queen,
        "huy": .queen, "húy": .queen, "hui": .queen,
        "nữ": .queen, "nu": .queen,
        "q": .queen, "queen": .queen,
        
        // K
        "già": .king, "gia": .king, "dà": .king, "da": .king, "dạ": .king,
        "k": .king, "ka": .king, "ca": .king, "cả": .king, "cá": .king, "cà": .king,
        "cây": .king, "cay": .king, "gà": .king, "ga": .king, "vua": .king, "king": .king
    ]
    
    // Normalized synonym mapping for suits
    private static let suitMap: [String: Suit] = [
        "cơ": .hearts, "co": .hearts, "tim": .hearts, "đỏ": .hearts, "do": .hearts, "heart": .hearts,
        "rô": .diamonds, "ro": .diamonds, "vuông": .diamonds, "vuong": .diamonds, "diamond": .diamonds,
        "tép": .clubs, "tep": .clubs, "chuồn": .clubs, "chuon": .clubs, "nhép": .clubs, "nhep": .clubs, "chùy": .clubs, "club": .clubs,
        "bích": .spades, "bich": .spades, "đen": .spades, "den": .spades, "spade": .spades
    ]
    
    // Quantity prefixes
    private static let quantityMap: [String: Int] = [
        "đôi": 2, "doi": 2,
        "sám": 3, "sam": 3, "xám": 3, "xam": 3,
        "tứ quý": 4, "tu quy": 4, "tứ": 4, "tu": 4
    ]
    
    // Filler words to ignore safely
    private static let fillerWords: Set<String> = [
        "cho", "tôi", "toi", "tao", "mình", "minh",
        "con", "lá", "la", "quân", "quan",
        "nhà", "nha", "tụ", "tu",
        "và", "va", "với", "voi", "vài", "vai", "dài", "dai",
        "thì", "thi", "là", "la", "mà", "ma",
        "nhập", "nhap", "thêm", "them", "lấy", "lay",
        "nữa", "nua", "nhé", "nhe", "rồi", "roi", "ơi", "oi", "vâng", "vang", "dạ",
        "__pause__"
    ]
    
    /// Tách các chuỗi số dính nhau thành các số bài riêng biệt có khoảng cách
    /// Bảo tồn 10, 11 (J), 12 (Q), 13 (K); các số khác hoặc chuỗi dài được tách thông minh
    /// Ví dụ: "123456789 10 11 23" -> "1 2 3 4 5 6 7 8 9 10 11 2 3"
    public static func separateDigits(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        
        var result = ""
        var currentDigits = ""
        
        func flushDigits() {
            guard !currentDigits.isEmpty else { return }
            let chars = currentDigits.map { String($0) }
            if currentDigits == "10" {
                result.append("10")
            } else if chars.count == 2 {
                let first = chars[0]
                let second = chars[1]
                if let fVal = Int(first), fVal >= 2 && fVal <= 9 && second == "0" {
                    result.append("\(first) 10")
                } else {
                    result.append("\(first) \(second)")
                }
            } else if chars.count == 3 {
                let prefix2 = chars[0] + chars[1]
                let suffix2 = chars[1] + chars[2]
                if prefix2 == "10" {
                    result.append("10 \(chars[2])")
                } else if suffix2 == "10" {
                    result.append("\(chars[0]) 10")
                } else if let fVal = Int(chars[0]), fVal >= 2 && fVal <= 9 && chars[1] == "0" {
                    result.append("\(chars[0]) 10 \(chars[2])")
                } else if let mVal = Int(chars[1]), mVal >= 2 && mVal <= 9 && chars[2] == "0" {
                    result.append("\(chars[0]) \(chars[1]) 10")
                } else {
                    result.append(chars.joined(separator: " "))
                }
            } else {
                var res: [String] = []
                var idx = 0
                while idx < chars.count {
                    if chars[idx] == "1" && idx + 1 < chars.count && chars[idx + 1] == "0" {
                        res.append("10")
                        idx += 2
                        continue
                    }
                    if let v = Int(chars[idx]), v >= 2 && v <= 9 && idx + 1 < chars.count && chars[idx + 1] == "0" {
                        res.append(chars[idx])
                        res.append("10")
                        idx += 2
                        continue
                    }
                    res.append(chars[idx])
                    idx += 1
                }
                result.append(res.joined(separator: " "))
            }
            currentDigits = ""
        }
        
        for ch in text {
            if ch.isNumber {
                currentDigits.append(ch)
            } else {
                flushDigits()
                result.append(ch)
            }
        }
        flushDigits()
        
        return result
            .split(separator: " ")
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Tách một câu nói dài thành các từ khóa riêng biệt để người dùng dễ bấm lưu (1 chạm)
    public static func extractTrainingWords(_ text: String) -> [String] {
        let unglued = separateDigits(text)
        let separators = CharacterSet(charactersIn: ",.:;?!/\\-—_~|\n\r\t\"'()[]{}")
        let cleaned = unglued.lowercased()
            .components(separatedBy: separators)
            .joined(separator: " ")
            .split(separator: " ")
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "__pause__" && $0.count >= 1 }
        
        var seen = Set<String>()
        var uniqueWords: [String] = []
        for word in cleaned {
            if !seen.contains(word) {
                seen.insert(word)
                uniqueWords.append(word)
            }
        }
        return uniqueWords
    }

    // MARK: - Custom Voice Keywords for ALL 14 Cards (A..K + Hidden)
    private static func customKeywordStorageKey(for rank: Rank) -> String {
        switch rank {
        case .jack: return "custom_voice_keywords_jack"
        case .queen: return "custom_voice_keywords_queen"
        case .king: return "custom_voice_keywords_king"
        default: return "custom_voice_keywords_rank_\(rank.rawValue)"
        }
    }

    private static let customHiddenKeywordStorageKey = "custom_voice_keywords_hidden"

    public static func getCustomKeywords(for rank: Rank) -> [String] {
        return UserDefaults.standard.stringArray(forKey: customKeywordStorageKey(for: rank)) ?? []
    }
    
    public static func addCustomKeyword(_ keyword: String, for rank: Rank) {
        let clean = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return }
        let key = customKeywordStorageKey(for: rank)
        var current = UserDefaults.standard.stringArray(forKey: key) ?? []
        if !current.contains(clean) {
            current.append(clean)
            UserDefaults.standard.set(current, forKey: key)
        }
    }
    
    public static func removeCustomKeyword(_ keyword: String, for rank: Rank) {
        let clean = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let key = customKeywordStorageKey(for: rank)
        var current = UserDefaults.standard.stringArray(forKey: key) ?? []
        current.removeAll { $0 == clean }
        UserDefaults.standard.set(current, forKey: key)
    }

    public static func getCustomHiddenKeywords() -> [String] {
        return UserDefaults.standard.stringArray(forKey: customHiddenKeywordStorageKey) ?? []
    }

    public static func addCustomHiddenKeyword(_ keyword: String) {
        let clean = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return }
        var current = UserDefaults.standard.stringArray(forKey: customHiddenKeywordStorageKey) ?? []
        if !current.contains(clean) {
            current.append(clean)
            UserDefaults.standard.set(current, forKey: customHiddenKeywordStorageKey)
        }
    }

    public static func removeCustomHiddenKeyword(_ keyword: String) {
        let clean = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var current = UserDefaults.standard.stringArray(forKey: customHiddenKeywordStorageKey) ?? []
        current.removeAll { $0 == clean }
        UserDefaults.standard.set(current, forKey: customHiddenKeywordStorageKey)
    }
    
    public static func getAllCustomKeywords() -> [String] {
        var all: [String] = []
        for rank in Rank.allCases {
            all.append(contentsOf: getCustomKeywords(for: rank))
        }
        all.append(contentsOf: getCustomHiddenKeywords())
        return all
    }

    /// Tách số chuyên dụng cho parser:
    /// - Số tròn chục 20..90 ("50", "70") tách thành "5 10", "7 10" (không tạo số "0" / Ẩn giả!)
    /// - Số ghép 21..99 ("57", "38") gắn cờ `__tens__` vào chữ số hàng chục ("5__tens__ 7") để GameViewModel hấp thụ [5, 10] và ra 7 tức thì!
    private static func separateDigitsForParsing(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        
        var result = ""
        var currentDigits = ""
        
        func flushDigits() {
            guard !currentDigits.isEmpty else { return }
            let chars = currentDigits.map { String($0) }
            if currentDigits == "10" {
                result.append("10")
            } else if chars.count == 2 {
                let first = chars[0]
                let second = chars[1]
                if let fVal = Int(first), fVal >= 2 && fVal <= 9 {
                    if second == "0" {
                        result.append("\(first) 10")
                    } else {
                        result.append("\(first)__tens__ \(second)")
                    }
                } else {
                    result.append("\(first) \(second)")
                }
            } else if chars.count == 3 {
                let prefix2 = chars[0] + chars[1]
                let suffix2 = chars[1] + chars[2]
                if prefix2 == "10" {
                    result.append("10 \(chars[2])")
                } else if suffix2 == "10" {
                    result.append("\(chars[0]) 10")
                } else if let fVal = Int(chars[0]), fVal >= 2 && fVal <= 9 && chars[1] == "0" {
                    result.append("\(chars[0]) 10 \(chars[2])")
                } else if let mVal = Int(chars[1]), mVal >= 2 && mVal <= 9 && chars[2] == "0" {
                    result.append("\(chars[0]) \(chars[1]) 10")
                } else if let fVal = Int(chars[0]), fVal >= 2 && fVal <= 9 {
                    result.append("\(chars[0])__tens__ \(chars[1]) \(chars[2])")
                } else {
                    result.append(chars.joined(separator: " "))
                }
            } else {
                var res: [String] = []
                var idx = 0
                while idx < chars.count {
                    if chars[idx] == "1" && idx + 1 < chars.count && chars[idx + 1] == "0" {
                        res.append("10")
                        idx += 2
                        continue
                    }
                    if let v = Int(chars[idx]), v >= 2 && v <= 9 && idx + 1 < chars.count && chars[idx + 1] == "0" {
                        res.append(chars[idx])
                        res.append("10")
                        idx += 2
                        continue
                    }
                    if idx == 0, let v = Int(chars[idx]), v >= 2 && v <= 9 {
                        res.append("\(chars[idx])__tens__")
                        idx += 1
                        continue
                    }
                    res.append(chars[idx])
                    idx += 1
                }
                result.append(res.joined(separator: " "))
            }
            currentDigits = ""
        }
        
        for ch in text {
            if ch.isNumber {
                currentDigits.append(ch)
            } else {
                flushDigits()
                result.append(ch)
            }
        }
        flushDigits()
        
        return result
            .split(separator: " ")
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Phân tích một chuỗi giọng nói tiếng Việt thành danh sách quân bài
    public static func parse(_ text: String, isTenLocked: Bool = false) -> [ParsedVoiceCard] {
        let unglued = separateDigitsForParsing(text)
        let separators = CharacterSet(charactersIn: ",.:;?!/\\-—~|\n\r\t\"'")
        let cleaned = unglued.lowercased()
            .components(separatedBy: separators)
            .joined(separator: " __pause__ ")
            .split(separator: " ")
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        
        guard !cleaned.isEmpty else { return [] }
        
        // Handle multi-word quantity phrases and card phrases
        var normalized = cleaned
            .replacingOccurrences(of: "tứ quý", with: "tu_quy")
            .replacingOccurrences(of: "tu quy", with: "tu_quy")
            .replacingOccurrences(of: "tứ __pause__ quý", with: "tu_quy")
            .replacingOccurrences(of: "tu __pause__ quy", with: "tu_quy")
            .replacingOccurrences(of: "hai con", with: "đôi")
            .replacingOccurrences(of: "hai lá", with: "đôi")
            .replacingOccurrences(of: "ba con", with: "sám")
            .replacingOccurrences(of: "ba lá", with: "sám")
            .replacingOccurrences(of: "bốn con", with: "tu_quy")
            .replacingOccurrences(of: "bốn lá", with: "tu_quy")
            .replacingOccurrences(of: "hắt xì", with: "xì")
            .replacingOccurrences(of: "ách xì", with: "xì")
            .replacingOccurrences(of: "xì dách", with: "xì")
            .replacingOccurrences(of: "sì dách", with: "xì")
        
        normalized = normalized
            .replacingOccurrences(of: "\\b(mười|muoi)\\s+(một|mot|mốt|1)\\b", with: "10 1", options: .regularExpression)
            .replacingOccurrences(of: "\\b(mười|muoi)\\s+(hai|2)\\b", with: "10 2", options: .regularExpression)
            .replacingOccurrences(of: "\\b(mười|muoi)\\s+(ba|3)\\b", with: "10 3", options: .regularExpression)
            .replacingOccurrences(of: "\\b10\\s+(?:__pause__\\s+)?mươi\\b", with: "10", options: .regularExpression)
        
        normalized = normalized
            .replacingOccurrences(of: "bỏ bài", with: "__hidden__")
            .replacingOccurrences(of: "bo bai", with: "__hidden__")
            .replacingOccurrences(of: "bỏ qua", with: "__hidden__")
            .replacingOccurrences(of: "bo qua", with: "__hidden__")
            .replacingOccurrences(of: "bài ẩn", with: "__hidden__")
            .replacingOccurrences(of: "bai an", with: "__hidden__")
            .replacingOccurrences(of: "ốp bài", with: "__hidden__")
            .replacingOccurrences(of: "op bai", with: "__hidden__")
            .replacingOccurrences(of: "lá ốp", with: "__hidden__")
            .replacingOccurrences(of: "la op", with: "__hidden__")
            .replacingOccurrences(of: "cây ốp", with: "__hidden__")
            .replacingOccurrences(of: "cay op", with: "__hidden__")
            .replacingOccurrences(of: "lá 0", with: "__hidden__")
            .replacingOccurrences(of: "la 0", with: "__hidden__")
            .replacingOccurrences(of: "con 0", with: "__hidden__")
            .replacingOccurrences(of: "cây 0", with: "__hidden__")
            .replacingOccurrences(of: "cay 0", with: "__hidden__")
            .replacingOccurrences(of: "úp bài", with: "__hidden__")
            .replacingOccurrences(of: "up bai", with: "__hidden__")
            .replacingOccurrences(of: "lá úp", with: "__hidden__")
            .replacingOccurrences(of: "la up", with: "__hidden__")
            .replacingOccurrences(of: "cây úp", with: "__hidden__")
            .replacingOccurrences(of: "cay up", with: "__hidden__")
            .replacingOccurrences(of: "ấp bài", with: "__hidden__")
            .replacingOccurrences(of: "ap bai", with: "__hidden__")
            .replacingOccurrences(of: "lá ấp", with: "__hidden__")
            .replacingOccurrences(of: "la ap", with: "__hidden__")
            .replacingOccurrences(of: "cây ấp", with: "__hidden__")
            .replacingOccurrences(of: "cay ap", with: "__hidden__")
            .replacingOccurrences(of: "không thấy", with: "__hidden__")
            .replacingOccurrences(of: "khong thay", with: "__hidden__")
            .replacingOccurrences(of: "lá không", with: "__hidden__")
            .replacingOccurrences(of: "la khong", with: "__hidden__")
            .replacingOccurrences(of: "con không", with: "__hidden__")
            .replacingOccurrences(of: "con khong", with: "__hidden__")
            .replacingOccurrences(of: "cây không", with: "__hidden__")
            .replacingOccurrences(of: "cay khong", with: "__hidden__")
            .replacingOccurrences(of: "bài không", with: "__hidden__")
            .replacingOccurrences(of: "bai khong", with: "__hidden__")

        
        var activeRankMap = rankMap
        var customRankWords = Set<String>()
        for rank in Rank.allCases {
            for word in getCustomKeywords(for: rank) {
                activeRankMap[word] = rank
                customRankWords.insert(word)
            }
        }
        let customHiddenSet = Set(getCustomHiddenKeywords())
        
        let tokens = normalized.split(separator: " ").map { String($0) }
        var result: [ParsedVoiceCard] = []
        var i = 0
        var wordTokenIndex = 0
        var multiplier = 1
        var consecutivePauses = 0
        
        func isHiddenToken(_ t: String) -> Bool {
            return t == "__hidden__" || t == "bỏ" || t == "bo" ||
                   t == "ốp" || t == "op" || t == "ộp" ||
                   t == "úp" || t == "up" || t == "ụp" ||
                   t == "ấp" || t == "ap" || t == "ập" ||
                   t == "không" || t == "khong" || t == "hông" || t == "hong" ||
                   t == "0" || customHiddenSet.contains(t)
        }
        
        while i < tokens.count {
            let token = tokens[i]
            
            if token == "__pause__" {
                consecutivePauses += 1
                if consecutivePauses >= 2 {
                    multiplier = 1
                }
                i += 1
                continue
            }
            
            consecutivePauses = 0
            let currentWordIndex = wordTokenIndex
            
            // Check hidden card ("bỏ", "úp", "ốp", "ấp", "0", "không")
            if isHiddenToken(token) {
                let countToAppend = multiplier
                multiplier = 1
                for _ in 0..<countToAppend {
                    result.append(ParsedVoiceCard(isHidden: true, wasMultiplied: countToAppend > 1, tokenIndex: currentWordIndex))
                }
                wordTokenIndex += 1
                i += 1
                continue
            }
            
            // Check quantity
            if token == "tu_quy" {
                multiplier = 4
                wordTokenIndex += 1
                i += 1
                continue
            } else if token == "đôi" || token == "doi" {
                multiplier = 2
                wordTokenIndex += 1
                i += 1
                continue
            } else if token == "sám" || token == "sam" || token == "xám" || token == "xam" {
                multiplier = 3
                wordTokenIndex += 1
                i += 1
                continue
            }
            
            // Skip filler words (không chặn từ khóa do người dùng tự huấn luyện)
            if !customRankWords.contains(token) && fillerWords.contains(token) {
                wordTokenIndex += 1
                i += 1
                continue
            }
            
            // If token is "cây" and the next non-pause token is another rank or hidden, treat "cây" as classifier
            if token == "cây" || token == "cay" {
                var peekIdx = i + 1
                if peekIdx < tokens.count && tokens[peekIdx] == "__pause__" {
                    peekIdx += 1
                }
                if peekIdx < tokens.count && (activeRankMap[tokens[peekIdx]] != nil || isHiddenToken(tokens[peekIdx])) {
                    wordTokenIndex += 1
                    i += 1
                    continue
                }
            }
            
            // Check if token matches a rank (strip compound tens marker if present)
            let isCompoundTensLead = token.hasSuffix("__tens__")
            let baseToken = isCompoundTensLead ? String(token.dropLast("__tens__".count)) : token
            if let rank = activeRankMap[baseToken] {
                var detectedSuit: Suit? = nil
                
                // Lookahead for suit (bỏ qua 1 dấu phẩy "__pause__" nếu Apple vừa chèn giữa số và chất)
                if i + 1 < tokens.count {
                    let nextToken = tokens[i + 1]
                    if let suit = suitMap[nextToken] {
                        detectedSuit = suit
                        wordTokenIndex += 1
                        i += 1 // consume suit token
                    } else if nextToken == "__pause__", i + 2 < tokens.count, let suit = suitMap[tokens[i + 2]] {
                        detectedSuit = suit
                        wordTokenIndex += 1
                        i += 2 // consume pause + suit token
                    }
                }
                
                let countToAppend = multiplier
                multiplier = 1
                for _ in 0..<countToAppend {
                    result.append(ParsedVoiceCard(
                        rank: rank,
                        suit: detectedSuit,
                        wasMultiplied: countToAppend > 1,
                        tokenIndex: currentWordIndex,
                        isCompoundTensLead: isCompoundTensLead
                    ))
                }
            }
            
            wordTokenIndex += 1
            i += 1
        }
        
        return result
    }
}
