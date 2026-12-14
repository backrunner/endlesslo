import AppKit
import SwiftUI

enum GenerationLabel {
    case settings, model, download, license, pause, resume, retry, space, busy, failed, ready
    case signIn, signingIn, credits, loginFailed, disconnect, cancel, once, continuous
    case confirm, details, local, working, active, fallback, outOfCredits

    func text(_ language: AppLanguage) -> String {
        func localized(_ zh: String, _ en: String, _ ja: String, _ ko: String) -> String {
            switch language {
            case .zh: return zh
            case .en: return en
            case .ja: return ja
            case .ko: return ko
            }
        }
        switch self {
        case .settings: return localized("设置", "Settings", "設定", "설정")
        case .model: return localized("本地模型", "Local model", "ローカルモデル", "로컬 모델")
        case .download: return localized("下载", "Download", "ダウンロード", "다운로드")
        case .license: return localized("许可", "License", "ライセンス", "라이선스")
        case .pause: return localized("暂停", "Pause", "一時停止", "일시 정지")
        case .resume: return localized("继续下载", "Resume", "再開", "재개")
        case .retry: return localized("重试", "Retry", "再試行", "다시 시도")
        case .space: return localized("磁盘空间不足", "Not enough disk space", "空き容量不足", "저장 공간 부족")
        case .busy: return localized("模型下载中", "Another download is running", "他のウインドウで取得中", "다른 창에서 다운로드 중")
        case .failed: return localized("模型下载或校验失败", "Model download or verification failed", "取得または検証に失敗", "모델 다운로드 또는 검증 실패")
        case .ready: return localized("已安装", "Installed", "インストール済み", "설치됨")
        case .signIn: return localized("连接…", "Connect…", "接続…", "연결…")
        case .signingIn: return localized("等待浏览器授权", "Waiting for browser sign-in", "ブラウザでログイン", "브라우저 로그인 대기 중")
        case .credits: return localized("生成音乐会消耗 Suno 点数", "Uses Suno credits per generation", "生成時にクレジットを消費します", "생성 시 Suno 크레딧 사용")
        case .loginFailed: return localized("授权失败，已切回本地", "Sign-in failed. Using local generation.", "認証失敗。ローカルに切替", "인증 실패 · 로컬 사용 중")
        case .disconnect: return localized("断开连接", "Disconnect", "接続を解除", "연결 해제")
        case .cancel: return localized("取消", "Cancel", "キャンセル", "취소")
        case .once: return localized("生成一次", "Generate once", "1回生成", "한 번 생성")
        case .continuous: return localized("连续生成…", "Continuous…", "連続生成…", "연속 생성…")
        case .confirm: return localized("开启连续生成", "Start continuous generation", "連続生成を開始", "연속 생성 시작")
        case .details: return localized(
            "本次运行期间，开始播放、自动续播、切歌及切台都会向 Suno 发送电台提示词并消耗生成点数。已提交的请求可能扣点。点数不足时自动切回本地。曲目保存在 Suno 曲库，不消耗下载额度。",
            "Starting now, each new track, skip or station change sends the station prompt to Suno and uses credits until you switch back or quit. Submitted requests may still cost credits. Low balance switches playback to local generation. Tracks stay in Suno without using download credits.",
            "開始時、次の曲、スキップ、選局のたびに Suno にプロンプトを送り、クレジットを消費します。送信済みの分は取り消せません。残高不足でローカルに戻ります。曲は Suno に保存され、ダウンロード枠は使いません。終了時に解除されます。",
            "앱을 종료하거나 로컬로 전환할 때까지 시작, 다음 곡, 건너뛰기 및 채널 변경 시 Suno에 프롬프트를 보내고 크레딧을 사용합니다. 제출된 요청은 취소해도 청구될 수 있습니다. 잔액이 부족하면 로컬로 전환합니다. 곡은 Suno에 저장되며 다운로드 크레딧은 사용하지 않습니다.")
        case .local: return localized("切回本地", "Use local", "ローカルに戻す", "로컬로 전환")
        case .working: return localized("生成中…", "Generating…", "生成中…", "생성 중…")
        case .active: return localized("已开启连续生成", "Continuous generation on", "連続生成中", "연속 생성 중")
        case .fallback: return localized("服务不可用，已切回本地", "Unavailable. Using local generation.", "利用不可。ローカルに切替", "사용 불가 · 로컬 사용 중")
        case .outOfCredits: return localized("点数不足，已切回本地", "Low credits. Using local generation.", "残高不足。ローカルに切替", "크레딧 부족 · 로컬 사용 중")
        }
    }
}

/// Shares the library's veiled fluid background and compact, borderless controls.
struct SettingsSheet: View {
    @ObservedObject var viewModel: RadioViewModel
    @ObservedObject var controller: GenerationController
    let metrics: SurfaceMetrics
    let onClose: () -> Void

    private var lang: AppLanguage { viewModel.language }
    private static let license = ModelInstaller.repository.appendingPathComponent("blob/\(ModelInstaller.revision)/LICENSE")

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(GenerationLabel.settings.text(lang))
                    .font(Typeface.text(17, .medium))
                Spacer()
                GlyphButton(systemName: "xmark", weight: .medium,
                            help: EndlessLoL10n.closeDrawerTooltip(lang), action: onClose)
                    .padding(.trailing, -6)
            }
            .padding(.top, metrics.margin - 9)

            Spacer(minLength: 6)
            model
            Spacer(minLength: 6)
            Hairline()
            Spacer(minLength: 6)
            suno
            Spacer(minLength: 6)
            Hairline()
            Spacer(minLength: 6)
            language
            Spacer(minLength: 4)
        }
        .font(Typeface.text(13))
        .foregroundStyle(Ink.strong)
        .lineLimit(1)
        .padding(.horizontal, metrics.margin)
        .padding(.bottom, 6)
    }

    private var model: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(GenerationLabel.model.text(lang))
                Spacer()
                switch controller.installation {
                case .ready: caption(GenerationLabel.ready.text(lang))
                case .missing: action(.download, controller.download)
                case .downloading: action(.pause, controller.pauseDownload)
                case .paused: action(.resume, controller.download)
                case .space, .failed, .busy: action(.retry, controller.download)
                }
            }.frame(height: 24)
            switch controller.installation {
            case .downloading(let progress):
                HStack(spacing: 12) {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Hairline()
                            Hairline(color: Ink.strong).frame(width: proxy.size.width * progress)
                        }
                    }.frame(height: 1)
                    caption("\(Int(progress * 100))%").monospacedDigit()
                }.frame(height: 21)
            case .space: caption(GenerationLabel.space.text(lang))
            case .busy: caption(GenerationLabel.busy.text(lang))
            case .failed: caption(GenerationLabel.failed.text(lang))
            default:
                HStack {
                    caption("ACE Music Flash  ·  " + (controller.installation == .ready ? "4-bit" : ModelInstaller.sizeLabel))
                    Spacer()
                    action(.license) { NSWorkspace.shared.open(Self.license) }
                }.frame(height: 21)
            }
        }
    }

    private var suno: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text("Suno MCP")
                Spacer()
                if controller.connecting { action(.cancel, controller.disconnect) }
                else if controller.connected { action(.disconnect, controller.disconnect) }
                else { action(.signIn, controller.connect) }
            }.frame(height: 24)

            if controller.connecting {
                caption(GenerationLabel.signingIn.text(lang))
            } else if controller.mode == .local {
                caption((controller.notice ?? .credits).text(lang))
                if controller.connected {
                    HStack(spacing: 22) {
                        action(.once) { controller.start(.once) }
                        action(.continuous, confirmContinuous)
                    }.padding(.top, 3)
                }
            } else {
                HStack {
                    let working = controller.mode == .once || viewModel.playbackMode == .ambientBridge
                    caption((working ? GenerationLabel.working : .active).text(lang))
                    Spacer()
                    action(.local, controller.useLocal)
                }
            }
        }
    }

    private var language: some View {
        HStack {
            Text(EndlessLoL10n.languageMenuTitle(lang))
            Spacer()
            Button(action: chooseLanguage) {
                HStack(spacing: 6) {
                    Text(viewModel.languagePreference.menuTitle(in: lang))
                    Image(systemName: "chevron.down").font(Typeface.text(9, .medium))
                }
                .font(Typeface.text(12))
                .foregroundStyle(Ink.body)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }.buttonStyle(PressStyle())
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(Typeface.text(11.5)).foregroundStyle(Ink.muted)
            .minimumScaleFactor(0.85).frame(minHeight: 19)
    }

    private func action(_ label: GenerationLabel, _ body: @escaping () -> Void) -> some View {
        TextButton(title: label.text(lang), help: label.text(lang), action: body)
    }

    private func chooseLanguage() {
        let menu = NSMenu()
        for pref in LanguagePreference.allCases {
            let item = ActionMenuItem(title: pref.menuTitle(in: lang)) { [weak viewModel] in
                viewModel?.setLanguagePreference(pref)
            }
            item.state = viewModel.languagePreference == pref ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func confirmContinuous() {
        let alert = NSAlert()
        alert.messageText = GenerationLabel.confirm.text(lang)
        alert.informativeText = GenerationLabel.details.text(lang)
        alert.addButton(withTitle: GenerationLabel.confirm.text(lang))
        alert.addButton(withTitle: GenerationLabel.cancel.text(lang))
        if alert.runModal() == .alertFirstButtonReturn { controller.start(.continuous) }
    }
}
