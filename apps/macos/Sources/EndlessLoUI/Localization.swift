import Foundation

/// Supported first-class UI languages in EndlessLo: Chinese, Japanese, English, and Korean.
public enum AppLanguage: String, CaseIterable, Codable, Identifiable, Sendable {
    case zh = "zh"
    case ja = "ja"
    case en = "en"
    case ko = "ko"

    public var id: String { rawValue }

    public var nativeDisplayName: String {
        switch self {
        case .zh: return "简体中文"
        case .ja: return "日本語"
        case .en: return "English"
        case .ko: return "한국어"
        }
    }

    public var compactPillLabel: String {
        switch self {
        case .zh: return "中文"
        case .ja: return "日本語"
        case .en: return "EN"
        case .ko: return "한국어"
        }
    }

    public var isCJKOrHangulFourCharStation: Bool {
        switch self {
        case .zh, .ja, .ko: return true
        case .en: return false
        }
    }

    public static func detectFromSystem(preferredLanguages: [String] = Locale.preferredLanguages) -> AppLanguage {
        for raw in preferredLanguages {
            let lower = raw.lowercased()
            if lower.hasPrefix("zh") { return .zh }
            if lower.hasPrefix("ja") { return .ja }
            if lower.hasPrefix("ko") { return .ko }
            if lower.hasPrefix("en") { return .en }
        }
        return .en
    }
}

/// User-selectable language preference (`.system` auto-resolves among `zh`, `ja`, `en`, `ko`).
public enum LanguagePreference: String, CaseIterable, Codable, Identifiable, Sendable {
    case system = "system"
    case zh = "zh"
    case ja = "ja"
    case en = "en"
    case ko = "ko"

    public var id: String { rawValue }

    public func resolved(preferredLanguages: [String] = Locale.preferredLanguages) -> AppLanguage {
        switch self {
        case .system:
            return AppLanguage.detectFromSystem(preferredLanguages: preferredLanguages)
        case .zh:
            return .zh
        case .ja:
            return .ja
        case .en:
            return .en
        case .ko:
            return .ko
        }
    }

    public func menuTitle(in current: AppLanguage) -> String {
        switch self {
        case .system:
            switch current {
            case .zh: return "跟随系统"
            case .ja: return "システム設定に従う"
            case .en: return "System Default"
            case .ko: return "시스템 기본값"
            }
        case .zh: return "简体中文"
        case .ja: return "日本語"
        case .en: return "English"
        case .ko: return "한국어"
        }
    }

    public func pillTitle(in current: AppLanguage) -> String {
        switch self {
        case .system:
            return "AUTO"
        case .zh:
            return "中文"
        case .ja:
            return "日本語"
        case .en:
            return "EN"
        case .ko:
            return "한국어"
        }
    }
}

public enum EndlessLoL10n {
    // MARK: - Station Names, Subtitles & Style Tags

    public static func stationName(id: String, lang: AppLanguage) -> String {
        switch id {
        case "study_desk":
            switch lang {
            case .zh: return "深夜自习"
            case .ja: return "深夜自習"
            case .en: return "Late Study"
            case .ko: return "심야자습"
            }
        case "rainy_jazz":
            switch lang {
            case .zh: return "雨夜爵士"
            case .ja: return "雨夜珈琲"
            case .en: return "Rainy Jazz"
            case .ko: return "빗속재즈"
            }
        case "neon_drift":
            switch lang {
            case .zh: return "霓虹漫游"
            case .ja: return "夜間飛行"
            case .en: return "Neon Drift"
            case .ko: return "네온유영"
            }
        case "bamboo_tea":
            switch lang {
            case .zh: return "竹林茶室"
            case .ja: return "竹林茶室"
            case .en: return "Bamboo Tea"
            case .ko: return "죽림다실"
            }
        case "ocean_breeze":
            switch lang {
            case .zh: return "海风午后"
            case .ja: return "海風午後"
            case .en: return "Sea Breeze"
            case .ko: return "해풍오후"
            }
        case "stardust_zen":
            switch lang {
            case .zh: return "星尘冥想"
            case .ja: return "星屑瞑想"
            case .en: return "Stardust"
            case .ko: return "별빛명상"
            }
        case "cabin_folk":
            switch lang {
            case .zh: return "暖炉木屋"
            case .ja: return "暖炉山荘"
            case .en: return "Cabin Folk"
            case .ko: return "통나무집"
            }
        case "chamber_keys":
            switch lang {
            case .zh: return "书房弦音"
            case .ja: return "書斎弦楽"
            case .en: return "Chamber Keys"
            case .ko: return "서재선율"
            }
        case "dream_haze":
            switch lang {
            case .zh: return "梦泡微光"
            case .ja: return "薄明残響"
            case .en: return "Dream Haze"
            case .ko: return "몽환잔향"
            }
        case "cozy_pixel":
            switch lang {
            case .zh: return "像素小镇"
            case .ja: return "ドット町"
            case .en: return "Cozy Pixel"
            case .ko: return "픽셀마을"
            }
        case "meadow_harp":
            switch lang {
            case .zh: return "秘境竖琴"
            case .ja: return "森陰竪琴"
            case .en: return "Meadow Harp"
            case .ko: return "숲속하프"
            }
        case "sleepy_glow":
            switch lang {
            case .zh: return "晚安柔琴"
            case .ja: return "微睡夜琴"
            case .en: return "Sleepy Glow"
            case .ko: return "단잠선율"
            }
        default:
            return id
        }
    }

    public static func stationSubtitle(id: String, lang: AppLanguage) -> String {
        switch id {
        case "study_desk":
            switch lang {
            case .zh: return "暖调电钢 · 复古松弛节拍"
            case .ja: return "ウォームローズ · ローファイビート"
            case .en: return "Warm Rhodes · Laid-back Boom-Bap"
            case .ko: return "따뜻한 로즈 피아노 · 로파이 비트"
            }
        case "rainy_jazz":
            switch lang {
            case .zh: return "丝绒爵士和弦 · 轻柔刷鼓"
            case .ja: return "ベルベットコード · ブラシグルーヴ"
            case .en: return "Velvet Jazz Chords · Brushed Groove"
            case .ko: return "벨벳 재즈 코드 · 브러시 그루브"
            }
        case "neon_drift":
            switch lang {
            case .zh: return "模拟合成音色 · 夜航心流"
            case .ja: return "アナログシンセ · ナイトフロー"
            case .en: return "Analog Synth Pads · Nocturnal Flow"
            case .ko: return "아날로그 신스 · 야간 플로우"
            }
        case "bamboo_tea":
            switch lang {
            case .zh: return "东方清雅拨弦 · 禅意茶烟"
            case .ja: return "東洋の撥弦 · 静寂の茶室"
            case .en: return "Plucked Strings · Zen Acoustic Air"
            case .ko: return "동양 어쿠스틱 현악 · 고요한 다실"
            }
        case "ocean_breeze":
            switch lang {
            case .zh: return "尼龙波萨木吉 · 暖阳微风"
            case .ja: return "ナイロンボッサ · 陽だまりの風"
            case .en: return "Nylon Bossa Guitar · Sunlit Chill"
            case .ko: return "나일론 보사 기타 · 따스한 오후"
            }
        case "stardust_zen":
            switch lang {
            case .zh: return "漂浮铺底 · 失重毛毡琴"
            case .ja: return "浮遊するパッド · 無重力フェルトピアノ"
            case .en: return "Floating Pads · Weightless Felt Piano"
            case .ko: return "몽환적인 패드 · 무중력 펠트 피아노"
            }
        case "cabin_folk":
            switch lang {
            case .zh: return "原声民谣吉他 · 壁炉微温"
            case .ja: return "アコースティック · 暖炉の温もり"
            case .en: return "Acoustic Folk Guitar · Hearth Warmth"
            case .ko: return "어쿠스틱 포크 기타 · 벽난로 온기"
            }
        case "chamber_keys":
            switch lang {
            case .zh: return "毛毡旧钢琴 · 室内弱音弦乐"
            case .ja: return "フェルトピアノ · 室内弦楽"
            case .en: return "Felt Piano · Chamber Strings"
            case .ko: return "펠트 피아노 · 실내 현악"
            }
        case "dream_haze":
            switch lang {
            case .zh: return "清澈混响电吉 · 柔雾梦泡"
            case .ja: return "リバーブギター · 柔らかな残響"
            case .en: return "Clean Reverb Guitar · Soft Haze"
            case .ko: return "리버브 일렉 기타 · 부드러운 잔향"
            }
        case "cozy_pixel":
            switch lang {
            case .zh: return "柔和 16-bit 琴音 · 复古暖调"
            case .ja: return "穏やかな16-bit音色 · レトロの余韻"
            case .en: return "Cozy 16-Bit Keys · Retro Calm"
            case .ko: return "포근한 16비트 음색 · 레트로 감성"
            }
        case "meadow_harp":
            switch lang {
            case .zh: return "凯尔特竖琴 · 林间微风"
            case .ja: return "ケルトハープ · 森のそよ風"
            case .en: return "Celtic Harp · Woodland Breeze"
            case .ko: return "켈틱 하프 · 숲속의 산들바람"
            }
        case "sleepy_glow":
            switch lang {
            case .zh: return "床头暖调电钢 · 极缓助眠拍"
            case .ja: return "ベッドサイド電鋼 · 眠りのビート"
            case .en: return "Warm Night Keys · Sleepy Pulse"
            case .ko: return "따뜻한 밤의 건반 · 나른한 비트"
            }
        default:
            return ""
        }
    }

    public static func stationStyleTag(id: String, lang: AppLanguage) -> String {
        switch id {
        case "study_desk":
            switch lang {
            case .zh: return "经典自习低保真"
            case .ja: return "スタディ・ローファイ"
            case .en: return "Classic Study Lo-Fi"
            case .ko: return "클래식 스터디 로파이"
            }
        case "rainy_jazz":
            switch lang {
            case .zh: return "雨夜爵士嘻哈"
            case .ja: return "レイニー・ジャズホップ"
            case .en: return "Rainy Jazzhop"
            case .ko: return "레이니 재즈합"
            }
        case "neon_drift":
            switch lang {
            case .zh: return "合成器松弛电波"
            case .ja: return "シンセ・チルウェーブ"
            case .en: return "Synth-Chill Lo-Fi"
            case .ko: return "신스 칠 로파이"
            }
        case "bamboo_tea":
            switch lang {
            case .zh: return "东方禅意原声"
            case .ja: return "オリエンタル・ゼン"
            case .en: return "Oriental Zen Lo-Fi"
            case .ko: return "오리엔탈 젠 로파이"
            }
        case "ocean_breeze":
            switch lang {
            case .zh: return "海岸波萨木吉"
            case .ja: return "ボッサ・ギターチル"
            case .en: return "Bossa Guitar Lo-Fi"
            case .ko: return "보사 기타 로파이"
            }
        case "stardust_zen":
            switch lang {
            case .zh: return "深空氛围"
            case .ja: return "アンビエント・ローファイ"
            case .en: return "Ambient Lo-Fi"
            case .ko: return "앰비언트 로파이"
            }
        case "cabin_folk":
            switch lang {
            case .zh: return "壁炉原声民谣"
            case .ja: return "キャビン・フォーク"
            case .en: return "Cabin Folk Lo-Fi"
            case .ko: return "캐빈 포크 로파이"
            }
        case "chamber_keys":
            switch lang {
            case .zh: return "新古典室内琴弦"
            case .ja: return "ネオクラシカル"
            case .en: return "Neoclassical Lo-Fi"
            case .ko: return "네오클래식 로파이"
            }
        case "dream_haze":
            switch lang {
            case .zh: return "柔和梦泡吉他"
            case .ja: return "ドリームポップ"
            case .en: return "Dream-Pop Lo-Fi"
            case .ko: return "드림팝 로파이"
            }
        case "cozy_pixel":
            switch lang {
            case .zh: return "柔和像素怀旧"
            case .ja: return "レトロ・コージー"
            case .en: return "Cozy Retro Lo-Fi"
            case .ko: return "코지 레트로 로파이"
            }
        case "meadow_harp":
            switch lang {
            case .zh: return "轻奇幻原声竖琴"
            case .ja: return "ファンタジー・ハープ"
            case .en: return "Fantasy Acoustic Lo-Fi"
            case .ko: return "판타지 어쿠스틱 로파이"
            }
        case "sleepy_glow":
            switch lang {
            case .zh: return "极缓助眠低保真"
            case .ja: return "スリーピー・ローファイ"
            case .en: return "Sleepy Lo-Fi"
            case .ko: return "슬리피 로파이"
            }
        default:
            return id
        }
    }

    // MARK: - Playback Mode, Badges & Dynamic Status Text

    public static func playbackModeBadge(_ mode: PlaybackModeState, lang: AppLanguage) -> String {
        switch (mode, lang) {
        case (.paused, .zh): return "已暂停"
        case (.paused, .ja): return "一時停止"
        case (.paused, .en): return "Paused"
        case (.paused, .ko): return "일시정지"

        case (.playingCached, .zh): return "无损缓存"
        case (.playingCached, .ja): return "ロスレス"
        case (.playingCached, .en): return "Lossless"
        case (.playingCached, .ko): return "무손실 캐시"

        case (.ambientBridge, .zh): return "氛围预热"
        case (.ambientBridge, .ja): return "環境音"
        case (.ambientBridge, .en): return "Ambient"
        case (.ambientBridge, .ko): return "앰비언트"

        case (.streamingLive, .zh): return "实时流式"
        case (.streamingLive, .ja): return "ライブ生成"
        case (.streamingLive, .en): return "Live Stream"
        case (.streamingLive, .ko): return "실시간 스트림"
        }
    }

    public static func rediscoveryBadge(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "跨日重现"
        case .ja: return "日跨ぎ再会"
        case .en: return "Rediscovered"
        case .ko: return "기억의 재회"
        }
    }

    public static func crossfadeBadge(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "淡入淡出"
        case .ja: return "クロスフェード"
        case .en: return "Crossfade"
        case .ko: return "크로스페이드"
        }
    }

    public static func statusLine(
        stationId: String,
        mode: PlaybackModeState,
        isRediscovery: Bool,
        isGenerating: Bool,
        lang: AppLanguage
    ) -> String {
        let st = stationName(id: stationId, lang: lang)
        if mode == .paused {
            switch lang {
            case .zh: return "\(st) · 已暂停"
            case .ja: return "\(st) · 一時停止中"
            case .en: return "\(st) · Paused"
            case .ko: return "\(st) · 일시정지됨"
            }
        }
        if mode == .ambientBridge {
            switch lang {
            case .zh: return "\(st) · 氛围预热 · 实时谱曲中"
            case .ja: return "\(st) · 環境音ブリッジ · リアルタイム作曲中"
            case .en: return "\(st) · Ambient Bridge · Composing Live"
            case .ko: return "\(st) · 앰비언트 예열 · 실시간 작곡 중"
            }
        }
        if mode == .streamingLive {
            switch lang {
            case .zh: return "\(st) · 实时流式播放"
            case .ja: return "\(st) · ライブストリーミング再生"
            case .en: return "\(st) · Live Streaming"
            case .ko: return "\(st) · 실시간 스트리밍 재생"
            }
        }
        if isRediscovery {
            switch lang {
            case .zh: return "\(st) · 跨日重现"
            case .ja: return "\(st) · 日跨ぎ再会トラック"
            case .en: return "\(st) · Cross-Day Rediscovery"
            case .ko: return "\(st) · 날을 넘어 다시 만난 곡"
            }
        }
        if isGenerating {
            switch lang {
            case .zh: return "\(st) · 正在播放 · 后台预热中"
            case .ja: return "\(st) · 再生中 · 裏で新曲生成中"
            case .en: return "\(st) · Playing · Pre-warming"
            case .ko: return "\(st) · 재생 중 · 백그라운드 예열 중"
            }
        }
        switch lang {
        case .zh: return "\(st) · 正在播放"
        case .ja: return "\(st) · 再生中"
        case .en: return "\(st) · Now Playing"
        case .ko: return "\(st) · 재생 중"
        }
    }

    // MARK: - Chrome, Tooltips, Menus & Drawers

    public static func pinTooltip(pinned: Bool, lang: AppLanguage) -> String {
        switch (pinned, lang) {
        case (true, .zh): return "取消窗口置顶"
        case (false, .zh): return "置顶独立窗口"
        case (true, .ja): return "最前面固定を解除"
        case (false, .ja): return "ウィンドウを最前面に固定"
        case (true, .en): return "Unpin Window from Top"
        case (false, .en): return "Pin Window on Top"
        case (true, .ko): return "항상 위 고정 해제"
        case (false, .ko): return "독립 창 항상 위에 고정"
        }
    }

    public static func switchModeTitle(fromTray: Bool, lang: AppLanguage) -> String {
        switch (fromTray, lang) {
        case (true, .zh): return "打开桌面独立窗口"
        case (false, .zh): return "收纳回菜单栏托盘"
        case (true, .ja): return "独立ウィンドウで開く"
        case (false, .ja): return "メニューバーに格納"
        case (true, .en): return "Open Standalone Window"
        case (false, .en): return "Dock to Menu Bar"
        case (true, .ko): return "독립 데스크톱 창으로 열기"
        case (false, .ko): return "메뉴 막대 트레이로 접기"
        }
    }

    public static func moreOptionsTooltip(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "更多选项"
        case .ja: return "その他のオプション"
        case .en: return "More Options"
        case .ko: return "더보기"
        }
    }

    public static func hideWindowMenuTitle(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "隐藏窗口（后台继续播放）"
        case .ja: return "ウィンドウを隠す（再生を継続）"
        case .en: return "Hide Window (Keep Playing)"
        case .ko: return "창 숨기기 (백그라운드 재생 유지)"
        }
    }

    public static func quitAppTitle(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "退出 EndlessLo"
        case .ja: return "EndlessLo を終了"
        case .en: return "Quit EndlessLo"
        case .ko: return "EndlessLo 종료"
        }
    }

    public static func languageMenuTitle(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "界面语言"
        case .ja: return "表示言語"
        case .en: return "Language"
        case .ko: return "인터페이스 언어"
        }
    }

    public static func playbackPosition(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "播放进度"
        case .en: return "Playback position"
        case .ja: return "再生位置"
        case .ko: return "재생 위치"
        }
    }

    public static func stationsMenuTitle(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "电台"
        case .ja: return "ラジオ局"
        case .en: return "Stations"
        case .ko: return "채널"
        }
    }

    public static func openStationsTooltip(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "选择电台 (⌘K)"
        case .ja: return "ラジオ局を選ぶ (⌘K)"
        case .en: return "Choose Station (⌘K)"
        case .ko: return "채널 선택 (⌘K)"
        }
    }

    public static func previousStationTooltip(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "上一个电台 (←)"
        case .ja: return "前のラジオ局 (←)"
        case .en: return "Previous Station (←)"
        case .ko: return "이전 채널 (←)"
        }
    }

    public static func nextStationTooltip(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "下一个电台 (→)"
        case .ja: return "次のラジオ局 (→)"
        case .en: return "Next Station (→)"
        case .ko: return "다음 채널 (→)"
        }
    }

    public static func likeTooltip(liked: Bool, lang: AppLanguage) -> String {
        switch (liked, lang) {
        case (true, .zh): return "已收藏（支持跨日随机重现）"
        case (false, .zh): return "标记喜欢并无损留存 (⌘L)"
        case (true, .ja): return "お気に入り登録済み（日跨ぎ再会対象）"
        case (false, .ja): return "お気に入りに無劣化保存 (⌘L)"
        case (true, .en): return "Favorited (Cross-Day Rediscovery Active)"
        case (false, .en): return "Favorite & Retain Losslessly (⌘L)"
        case (true, .ko): return "즐겨찾기 저장됨 (날을 넘어 자동 재회)"
        case (false, .ko): return "좋아요 표시 및 무손실 보관 (⌘L)"
        }
    }

    public static func playPauseTooltip(isPlaying: Bool, lang: AppLanguage) -> String {
        switch (isPlaying, lang) {
        case (true, .zh): return "暂停（平滑淡出 · Space）"
        case (false, .zh): return "播放（平滑淡入 · Space）"
        case (true, .ja): return "一時停止（フェードアウト · Space）"
        case (false, .ja): return "再生（フェードイン · Space）"
        case (true, .en): return "Pause (Smooth Fade · Space)"
        case (false, .en): return "Play (Smooth Fade · Space)"
        case (true, .ko): return "일시정지 (부드러운 페이드 · Space)"
        case (false, .ko): return "재생 (부드러운 페이드 · Space)"
        }
    }

    public static func nextTrackTooltip(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "平滑淡入淡出切至下一首 (⌘→)"
        case .ja: return "クロスフェードで次の曲へ (⌘→)"
        case .en: return "Crossfade to Next Track (⌘→)"
        case .ko: return "크로스페이드로 다음 곡 재생 (⌘→)"
        }
    }

    public static func muteTooltip(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "静音 / 恢复音量"
        case .ja: return "ミュート切替"
        case .en: return "Mute / Unmute"
        case .ko: return "음소거 / 해제"
        }
    }

    // MARK: - Tray Status Bar Menu

    public static func trayIconTooltip(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "EndlessLo · 无尽低保真电台（左键面板，右键菜单）"
        case .ja: return "EndlessLo · 無限ローファイラジオ（左クリックで表示、右クリックでメニュー）"
        case .en: return "EndlessLo · Infinite Lo-Fi Radio (Left-click player, Right-click menu)"
        case .ko: return "EndlessLo · 무한 로파이 라디오 (좌클릭 플레이어, 우클릭 메뉴)"
        }
    }

    public static func trayPlayPauseItem(isPlaying: Bool, stationName: String, lang: AppLanguage) -> String {
        switch (isPlaying, lang) {
        case (true, .zh): return "暂停播放  (\(stationName))"
        case (false, .zh): return "继续播放  (\(stationName))"
        case (true, .ja): return "一時停止  (\(stationName))"
        case (false, .ja): return "再生を再開  (\(stationName))"
        case (true, .en): return "Pause  (\(stationName))"
        case (false, .en): return "Resume  (\(stationName))"
        case (true, .ko): return "일시정지  (\(stationName))"
        case (false, .ko): return "재생 재개  (\(stationName))"
        }
    }

    public static func trayNextItem(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "下一首（平滑淡入淡出）"
        case .ja: return "次の曲へ（クロスフェード）"
        case .en: return "Next Track (Crossfade)"
        case .ko: return "다음 곡 (크로스페이드)"
        }
    }

    public static func trayLikeItem(liked: Bool, lang: AppLanguage) -> String {
        switch (liked, lang) {
        case (true, .zh): return "♥ 已收藏当前曲目"
        case (false, .zh): return "♡ 收藏当前曲目"
        case (true, .ja): return "♥ 現在の曲はお気に入り済み"
        case (false, .ja): return "♡ 現在の曲をお気に入りに追加"
        case (true, .en): return "♥ Current Track Favorited"
        case (false, .en): return "♡ Favorite Current Track"
        case (true, .ko): return "♥ 현재 곡 즐겨찾기됨"
        case (false, .ko): return "♡ 현재 곡 즐겨찾기에 추가"
        }
    }

    // MARK: - Drawer: Favorites & QuaAudio Cache

    public static func libraryMenuTitle(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "曲库"
        case .ja: return "ライブラリ"
        case .en: return "Library"
        case .ko: return "라이브러리"
        }
    }

    public static func clearCacheTitle(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "清理"
        case .ja: return "整理"
        case .en: return "Clear"
        case .ko: return "정리"
        }
    }

    public static func closeDrawerTooltip(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "返回播放主界面"
        case .ja: return "プレーヤーに戻る"
        case .en: return "Back to Player"
        case .ko: return "플레이어로 돌아가기"
        }
    }

    public static func favoritesEmptyTitle(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "尚无收藏曲目"
        case .ja: return "お気に入りはまだありません"
        case .en: return "No Favorites Yet"
        case .ko: return "아직 즐겨찾기한 곡이 없습니다"
        }
    }

    public static func playFavoriteTooltip(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "立即平滑淡入此收藏曲目"
        case .ja: return "クロスフェードでこの曲を再生"
        case .en: return "Crossfade into This Favorite"
        case .ko: return "크로스페이드로 즉시 재생"
        }
    }

    public static func removeFavoriteTooltip(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "取消收藏"
        case .ja: return "お気に入りを解除"
        case .en: return "Remove from Favorites"
        case .ko: return "즐겨찾기 해제"
        }
    }

    public static func cacheBudgetTitle(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "缓存区容量上限"
        case .ja: return "キャッシュ容量上限"
        case .en: return "Cache Storage Limit"
        case .ko: return "캐시 용량 상한"
        }
    }

    public static func pruneCacheButtonTitle(_ lang: AppLanguage) -> String {
        switch lang {
        case .zh: return "立即推陈出新（清理非收藏临时缓存）"
        case .ja: return "ライブラリ更新（お気に入り以外を整理）"
        case .en: return "Refresh Ephemeral Cache (Keep Favorites)"
        case .ko: return "임시 캐시 새로고침 (즐겨찾기 유지)"
        }
    }
}
