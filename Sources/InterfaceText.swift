// The catalogue contains interface copy only. It is never applied to dialogue,
// file paths, user notes, save keys, script choices or executable identifiers.
import Foundation

extension SubtitleLanguage {
    /// Pass one reviewed interface label, or a complete status from the engine.
    func ui(_ label: String) -> String {
        guard self != .zh, !label.isEmpty, let ja = InterfaceText.japanese(label) else { return label }
        return ui(label, ja)
    }

    /// Format each language separately. Two copies of the format in one call
    /// would consume twice the supplied arguments.
    func uiFormat(_ template: String, _ values: CVarArg...) -> String {
        let zh = String(format: template, arguments: values)
        guard self != .zh, let ja = InterfaceText.japanese(template) else { return zh }
        return ui(zh, String(format: ja, arguments: values))
    }

    /// SwiftUI toolbars and system navigation bars expose a single baseline.
    func compactUI(_ label: String) -> String {
        ui(label).replacingOccurrences(of: "\n", with: " / ")
    }

    func paired(_ render: (SubtitleLanguage) -> String) -> String {
        switch self {
        case .zh, .ja: return render(self)
        case .both: return ui(render(.zh), render(.ja))
        }
    }

    /// The title is already localized and may include a user-defined voice
    /// name. Keep both name variants intact without translating them again.
    func auditionLabel(_ title: String, original: Bool = false) -> String {
        let names = title.components(separatedBy: "\n")
        return paired { locale in
            let name = self == .both && names.count == 2 ? names[locale == .ja ? 1 : 0] : title
            if locale == .ja { return name + (original ? "のオリジナル音声" : "") + "を試聴" }
            return "试听" + name + (original ? "原版样音" : "")
        }
    }

    func slotName(_ name: String, automatic: Bool) -> String {
        paired { ($0.ui(automatic ? "自动 · " : "")) + $0.notice(name) }
    }

    func slotAction(_ verb: String, target: String) -> String {
        let jp = SubtitleLanguage.ja
        return ui(verb + target + "？", jp.notice(target) + "を" + jp.ui(verb) + "しますか？")
    }

    func noticeLines(_ source: String) -> String {
        guard self != .zh else { return source }
        let lines = source.components(separatedBy: "\n")
        return ui(source, lines.map { SubtitleLanguage.ja.notice($0) }.joined(separator: "\n"))
    }

    /// Archive card identifiers and their zero-padded sequence stay unchanged.
    func archiveLabel(_ label: String) -> String {
        guard self != .zh, let ja = InterfaceText.archiveName(label) else { return ui(label) }
        return ui(label, ja)
    }

    /// Localize engine notices at presentation time so switching languages
    /// also refreshes a notice that was already on screen.
    func notice(_ source: String) -> String {
        guard self != .zh, !source.isEmpty else { return source }
        let ja = InterfaceText.japanese(source) ?? InterfaceText.notice(source)
        return ui(source, ja ?? source)
    }
}

private enum InterfaceText {
    static func japanese(_ source: String) -> String? { ja[source] }

    static func archiveName(_ label: String) -> String? {
        guard let space = label.lastIndex(of: " ") else { return nil }
        let suffix = label[label.index(after: space)...]
        guard let rule = archives[String(label[..<space])],
              suffix.utf8.count == rule.digits, suffix.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(suffix), rule.numbers.contains(value) else { return nil }
        return rule.stem + " " + suffix
    }

    private static let archives: [String: (stem: String, digits: Int, numbers: ClosedRange<Int>)] = [
        "事件图层": ("イベントレイヤー", 4, 1...63),
        "原版指示图": ("原版の案内図", 2, 11...11),
        "原版控件": ("原版の操作部品", 4, 1...40),
        "原版菜单": ("原版メニュー", 4, 1...20),
        "原稿预留": ("予備原稿", 4, 1...8),
        "开屏图": ("起動画面", 1, 1...2),
        "插图图层": ("イラストレイヤー", 4, 1...35),
        "立绘图层": ("立ち絵レイヤー", 4, 1...2651),
        "配乐": ("BGM", 2, 9...10),
        "鉴赏界面": ("鑑賞画面", 4, 1...66),
        "预留构图": ("予備の構図", 2, 1...1),
    ]

    /// Only engine-produced status strings come here. Fields are positional.
    /// Preserve embedded numbers, identifiers and paths verbatim. The optional
    /// translated field is reserved for typed enum labels, never arbitrary text.
    struct Message {
        let zh: [String]
        let translation: [String]
        let term: Int?

        init(_ zh: [String], _ translation: [String], term: Int? = nil) {
            self.zh = zh
            self.translation = translation
            self.term = term
        }

        func render(_ value: String) -> String? {
            guard value.hasPrefix(zh[0]), value.hasSuffix(zh[zh.count - 1]) else { return nil }
            var rest = value.dropFirst(zh[0].count)
            var text = translation[0]
            for index in 1..<zh.count {
                let field: Substring
                if index == zh.count - 1 {
                    guard rest.count > zh[index].count else { return nil }
                    field = rest.dropLast(zh[index].count)
                } else {
                    guard let end = rest.range(of: zh[index]), end.lowerBound != rest.startIndex else { return nil }
                    field = rest[..<end.lowerBound]
                    rest = rest[end.upperBound...]
                }
                if term == index, let label = InterfaceText.japanese(String(field)) {
                    text += label
                } else {
                    text.append(contentsOf: field)
                }
                text += translation[index]
            }
            return text
        }
    }

    static func notice(_ text: String) -> String? {
        for prefix in ["已核验已有", "已安装并核验"] where text.hasPrefix(prefix) {
            let scope = String(text.dropFirst(prefix.count))
            guard scope == "共享语音模型" || scope == "本机语音模型" else { break }
            return (japanese(prefix) ?? prefix) + (japanese(scope) ?? scope)
        }
        for action in ["核验已有语音模型", "导入并核验语音模型"] where text.hasPrefix(action + "  ") {
            let suffix = text.dropFirst(action.count + 2)
            guard suffix.last == "%", let value = Int(suffix.dropLast()), (0...100).contains(value) else { break }
            return (japanese(action) ?? action) + "  " + suffix
        }
        for prefix in ["正在播放 · ", "重播最近配音 · "] where text.hasPrefix(prefix) {
            let rest = String(text.dropFirst(prefix.count))
            return (japanese(prefix) ?? prefix) + (playbackDetail(rest))
        }
        return text.hasSuffix(" · 日语样音") ? playbackDetail(text) : renderStatus(text)
    }

    private static func playbackDetail(_ text: String) -> String {
        if text.hasSuffix(" · 日语样音") {
            let suffix = " · 日语样音"
            return String(text.dropLast(suffix.count)) + (japanese(suffix) ?? suffix)
        }
        return japanese(text) ?? renderStatus(text) ?? text
    }

    private static func renderStatus(_ text: String) -> String? {
        for entry in messages {
            if let result = entry.render(text) { return result }
        }
        return nil
    }

    private static let messages: [Message] = [
        Message(["第 ", " 页备注"], ["", "ページ目のメモ"]),
        Message(["存档 ", " · 留空恢复日期和时间"], ["セーブ ", " · 空欄にすると日時表示に戻ります"]),
        Message(["第 ", " 幅"], ["", "枚目"]),
        Message(["有 ", " 项暂时无法校验或写入，原档已保留，将自动重试。"], ["", " 件を検証または書き込みできません。元のデータを保持し、自動で再試行します。"]),
        Message(["还有 ", " 项等待下载或本机写入，将自动重试。"], ["あと ", " 件がダウンロードまたは端末への書き込み待ちです。自動で再試行します。"]),
        Message(["已交给 iCloud ", " 项，本机已接收 ", " 项。"], ["iCloudに ", " 件を渡し、この端末で ", " 件を受信しました。"]),
        Message(["已存入相册 · ", " × ", " PNG"], ["写真に保存しました · ", " × ", " PNG"]),
        Message(["内存 ", " MiB"], ["メモリ ", " MiB"]),
        Message(["开放全部", "？"], ["", "をすべて開放しますか？"], term: 1),
        Message(["本作的", "将全部开放。存档和阅读进度会保留。"], ["この作品の", "をすべて開放します。セーブデータと読書の進行状況は残ります。"], term: 1),
        Message(["重置", "？"], ["", "をリセットしますか？"], term: 1),
        Message(["重置后需要重新收集本作的", "。"], ["リセットすると、この作品の", "を最初から集め直す必要があります。"], term: 1),
        Message(["确定重置", "？"], ["本当に", "をリセットしますか？"], term: 1),
        Message(["将清除本作", "的全部登记。存档和阅读进度会保留。"], ["この作品の", "の登録をすべて消去します。セーブデータと読書の進行状況は残ります。"], term: 1),
        Message(["第 ", " 组"], ["グループ ", ""]),
        Message(["资源包包含无效的文件或路径（", "）。"], ["リソースパックに無効なファイルまたはパスがあります（", "）。"]),
        Message(["文件未通过完整性校验（", "）。请重新传输资源包。"], ["ファイルの整合性を確認できません（", "）。リソースパックを再転送してください。"]),
        Message(["核对文件  ", " / ", ""], ["ファイルを確認中  ", " / ", ""]),
        Message(["存档 ", ""], ["セーブ ", ""]),
        Message(["“", "”已损坏、无法读取或与本作不兼容。未导出不完整的备份，原存档已保留。"], ["「", "」が破損しているか、読み込めないか、この作品に対応していません。不完全なバックアップは書き出さず、元のセーブデータを保持しました。"]),
        Message(["", " 毫秒"], ["", "ミリ秒"]),
        Message(["原声对白 ", " 条"], ["オリジナル音声 ", "件"]),
        Message(["同角色补配 ", " 条"], ["同一キャラクターの追加音声 ", "件"]),
        Message(["独立声线 ", " 条"], ["独自ボイス ", "件"]),
        Message(["旁白 ", " 条"], ["ナレーション ", "件"]),
        Message(["中文录音共 ", " 条\n"], ["中国語音声 計", "件\n"]),
        Message(["日语旁白录音 ", " 条。"], ["日本語のナレーション音声は", "件です。"]),
        Message(["已新增 ", " 个存档"], ["セーブデータを ", " 件追加しました"]),
        Message(["已导出至游戏数据／", "／存档／", ""], ["書き出し先：游戏数据／", "／存档／", ""]),
        Message(["已导入 ", " 个章节"], ["", " 章を読み込みました"]),
        Message(["已写入存档 ", ""], ["スロット ", " にセーブしました"]),
        Message(["", "  ·  ", " 半音"], ["", "  ·  ", " 半音"], term: 1),
        Message(["还有 ", " 个副本未释放，稍后可重新请求清理。"], ["コピーがあと", "件残っています。しばらくしてから、もう一度削除をお試しください。"]),
        Message(["已清理 ", "。"], ["", "の空き容量を確保しました。"]),
        Message(["编号 ", " 在故事中重复出现。"], ["作品内で番号 ", " が重複しています。"]),
        Message(["找不到这个故事分支的目标位置（", "）。"], ["この分岐の移動先（", "）が見つかりません。"]),
        Message(["缺少台词 ", "。请检查故事文件版本。"], ["台詞 ", " が見つかりません。シナリオファイルのバージョンを確認してください。"]),
        Message(["故事指令 ", " 无效（", "）。"], ["シナリオ命令 ", " が無効です（", "）。"], term: 2),
        Message(["故事指令 ", " 无法识别。请检查故事文件版本。"], ["シナリオ命令 ", " を認識できません。シナリオファイルのバージョンを確認してください。"]),
        Message(["语言更新包含无效的台词或章节（", "）。请检查包版本。"], ["言語更新データに無効な台詞または章（", "）があります。パックのバージョンを確認してください。"]),
    ]

    private static let ja: [String: String] = {
        var table = [String: String]()
        table.reserveCapacity(1041)
        addAdaptiveLayout(&table)
        addAudioRack(&table)
        addAutomaticMeter(&table)
        addClassicCover(&table)
        addClassicFiles(&table)
        addClassicReader(&table)
        addClassicSkin(&table)
        addCloudSaves(&table)
        addFairiesApp(&table)
        addFilmPlayer(&table)
        addIllustratedPage(&table)
        addLibrary(&table)
        addMediaPaths(&table)
        addMetalStage(&table)
        addOriginalControls(&table)
        addOriginalExtras(&table)
        addOriginalPanels1(&table)
        addOriginalPanels2(&table)
        addOriginalSettings1(&table)
        addOriginalSettings2(&table)
        addOutsideControls(&table)
        addPackInstaller(&table)
        addPortraitRoom(&table)
        addPreferences(&table)
        addProfileDocuments(&table)
        addReaderCore(&table)
        addReading(&table)
        addRenderCore(&table)
        addSaveBank(&table)
        addSaveTransfer(&table)
        addSceneExport(&table)
        addSettings1(&table)
        addSettings2(&table)
        addShelf(&table)
        addSpeechQueue(&table)
        addStage(&table)
        addStorageActions(&table)
        addStorageRequests(&table)
        addStory(&table)
        addStoryCollection(&table)
        addStoryProgram(&table)
        addSubtitlePages(&table)
        addSystemSound(&table)
        addVSModelImport(&table)
        addVSTrial(&table)
        addScheme1(&table)
        addScheme2(&table)
        addScheme3(&table)
        addScheme4(&table)
        addScheme5(&table)
        addShared1(&table)
        addShared2(&table)
        return table
    }()

    private static func addAdaptiveLayout(_ table: inout [String: String]) {
        table["显示排泄场景"] = "排泄シーンを表示"
        table["显示插图叠层"] = "イラストの追加レイヤーを表示"
        table["显示毛发"] = "体毛を表示"
        table["游戏设置"] = "ゲーム設定"
        table["阅读"] = "閲覧"
        table["附加内容"] = "おまけ"
    }

    private static func addAudioRack(_ table: inout [String: String]) {
        table["未取得本句的合成语音，请重试"] = "この台詞の合成音声を取得できません。再試行してください"
        table["等待合成超时，请重试"] = "音声合成がタイムアウトしました。再試行してください"
        table["语音播放中断，请重试"] = "ボイスの再生が中断されました。再試行してください"
        table["语音播放停滞，请重试"] = "ボイスの再生が止まりました。再試行してください"
        table["语音解码失败，请重试"] = "ボイスのデコードに失敗しました。再試行してください"
    }

    private static func addAutomaticMeter(_ table: inout [String: String]) {
        table["中文"] = "中国語"
        table["准备"] = "準備"
        table["剩余 %.1f 秒"] = "残り%.1f秒"
        table["日语"] = "日本語"
        table["正在准备"] = "準備中"
        table["生成配音中"] = "音声を生成中"
        table["等待"] = "待機"
        table["等待翻页"] = "ページ送り待ち"
    }

    private static func addClassicCover(_ table: inout [String: String]) {
        table["上次读到这里"] = "前回の続き"
        table["从头开始？"] = "はじめからプレイしますか？"
        table["保存进度后退出应用，已有存档会保留。"] = "進行状況を保存してアプリを終了します。既存のセーブデータは残ります。"
        table["存档管理"] = "セーブデータ管理"
        table["开始游戏"] = "ゲーム開始"
        table["当前进度会先单独归档，已有存档都会保留。"] = "現在の進行状況を別に保存します。既存のセーブデータはすべて残ります。"
        table["标题"] = "タイトル"
        table["标题画面"] = "タイトル画面"
        table["结束"] = "終了"
        table["结束本次游戏？"] = "ゲームを終了しますか？"
        table["继续上次"] = "続きから"
        table["重新开始"] = "はじめから"
    }

    private static func addClassicFiles(_ table: inout [String: String]) {
        table["保存并留在本页"] = "保存してこのページに残る"
        table["保存并继续"] = "保存して続ける"
        table["修改存档名称"] = "セーブ名の変更"
        table["写入存档 "] = "新規セーブ "
        table["删除快速档"] = "クイックセーブを削除"
        table["前往"] = "移動"
        table["前往存档页"] = "セーブページへ移動"
        table["名称"] = "名前"
        table["填写备注并保存"] = "メモを入力して保存"
        table["存档备注"] = "セーブメモ"
        table["存档备注（可留空）"] = "セーブメモ（任意）"
        table["查看存档备注"] = "セーブメモを見る"
        table["留空即可清除本页备注"] = "空欄にするとこのページのメモが消えます"
        table["空"] = "空き"
        table["空白"] = "空き"
        table["自动档"] = "オートセーブ"
        table["覆盖存档 "] = "上書きセーブ "
        table["覆盖并留在本页"] = "上書きしてこのページに残る"
        table["覆盖并继续"] = "上書きして続ける"
        table["输入页码即可前往空白页或已有存档页"] = "ページ番号を入力すると、空きページにもセーブ済みのページにも移動できます"
        table["长按可填写备注并保存"] = "長押しでメモを入力して保存"
        table["长按查看画面"] = "長押しで画像を表示"
        table["长按查看画面或填写备注"] = "長押しで画像の表示またはメモの入力"
        table["页码"] = "ページ番号"
    }

    private static func addClassicReader(_ table: inout [String: String]) {
        table["快进中"] = "早送り中"
        table["请选择"] = "選択してください"
        table["调节界面"] = "UI調整"
        table["重播配音，"] = "音声を再生、"
        table["，章节目录"] = "、章の目次"
    }

    private static func addClassicSkin(_ table: inout [String: String]) {
        table["游戏设定"] = "ゲーム設定"
    }

    private static func addCloudSaves(_ table: inout [String: String]) {
        table["iCloud 账户已变化或不可用。请确认登录账户及 iCloud 云盘后，在系统设置重新开启。"] = "iCloudアカウントが変更されたか、利用できません。サインイン中のアカウントとiCloud Driveを確認し、システム設定で再度オンにしてください。"
        table["同步已关闭。可在系统设置开启，届时会检查本作的 iCloud 访问权限。"] = "同期はオフです。システム設定でオンにすると、この作品のiCloudアクセス権を確認します。"
        table["当前未发现新变更，传输进度由 iCloud 管理。"] = "新しい変更はありません。転送状況はiCloudが管理します。"
        table["无法访问本作 iCloud 容器，请核对签名中的 iCloud 云盘权限和容器。"] = "この作品のiCloudコンテナにアクセスできません。署名のiCloud Drive権限とコンテナを確認してください。"
        table["暂时无法同步，已保留本机进度，稍后自动重试。"] = "現在同期できません。端末の進行状況を保持し、後ほど自動で再試行します。"
        table["本作的 iCloud 容器与应用标识不匹配，存档仅保存在本机。"] = "この作品のiCloudコンテナとアプリIDが一致しないため、セーブデータは端末内にのみ保存されます。"
        table["正在检查本作的 iCloud 存档…"] = "この作品のiCloudセーブデータを確認中…"
    }

    private static func addFairiesApp(_ table: inout [String: String]) {
        table["取消导入"] = "読み込みをキャンセル"
        table["在「文件」中选择 .ffpack 资源包。中文语音模型已内置。"] = "「ファイル」で .ffpack パッケージを選択してください。中国語音声モデルは内蔵されています。"
        table["在「文件」中选择 .ffpack 资源包或 .ffmodel 语音模型。也可通过电脑把 Content 文件夹复制到本应用。"] = "「ファイル」で .ffpack パッケージまたは .ffmodel 音声モデルを選択してください。パソコンからこのアプリに Content フォルダをコピーすることもできます。"
        table["导入"] = "読み込み"
        table["已复制到本机，重新载入"] = "端末にコピーしたデータを再読み込み"
        table["开始阅读"] = "読み始める"
        table["本地资源"] = "端末内のリソース"
        table["正在处理存档"] = "セーブデータを処理中"
        table["正在导入资源"] = "リソースを読み込み中"
        table["添加故事"] = "物語を追加"
        table["界面示例"] = "画面サンプル"
        table["选择资源包"] = "パッケージを選択"
    }

    private static func addFilmPlayer(_ table: inout [String: String]) {
        table["仅切换额外翻译字幕"] = "追加の翻訳字幕だけを切り替えます"
        table["保存当前原片帧，不含界面与额外翻译字幕"] = "操作画面や追加の翻訳字幕を含めず、元の動画の現在のフレームを保存します"
        table["影片正在载入，请稍后再存图。"] = "動画を読み込んでいます。しばらく待ってから画像を保存してください。"
        table["显示影片控制"] = "動画の操作ボタンを表示"
        table["跳过"] = "スキップ"
        table["隐藏控制与字幕"] = "操作ボタンと字幕を隠す"
    }

    private static func addIllustratedPage(_ table: inout [String: String]) {
        table["原图尚未加载，请稍后重试"] = "原図の読み込みが完了していません。しばらくしてからもう一度お試しください"
        table["底图尺寸无效"] = "背景画像のサイズが無効です"
        table["当前内存不足以按原尺寸保存，请稍后重试"] = "元のサイズで保存するためのメモリが不足しています。しばらく待ってからもう一度お試しください"
    }

    private static func addLibrary(_ table: inout [String: String]) {
        table["仅显示未读完的章节"] = "読み終えていない章のみ表示"
        table["从本章重新开始？"] = "この章を最初から読み直しますか？"
        table["从目录进入将从本章起点开始，分支条件恢复初始值。要延续原选择，请读取存档。"] = "目次から開くと章の冒頭から始まり、分岐条件は初期状態に戻ります。これまでの選択を引き継ぐには、セーブデータをロードしてください。"
        table["保存进度并返回标题"] = "進行状況を保存してタイトルに戻る"
        table["保留页"] = "通常は非表示のページ"
        table["写入"] = "書き込み"
        table["分支"] = "分岐"
        table["原作保留 · 正常流程跳过"] = "原作に収録（通常はスキップ）"
        table["回到此处"] = "ここに戻る"
        table["回到这句对话？"] = "この台詞に戻りますか？"
        table["回到选项"] = "選択肢に戻る"
        table["回放"] = "再生"
        table["场景与触发条件"] = "シーンと出現条件"
        table["存档与读取"] = "セーブ・ロード"
        table["将恢复到当时的分支状态，之后的阅读历史会从此处重写。"] = "分岐は当時の状態に戻り、ここから先の履歴は書き換えられます。"
        table["打开本机 Content 文件夹"] = "端末のContentフォルダを開く"
        table["搜索章节、编号或选项"] = "章・番号・選択肢を検索"
        table["搜索选项"] = "選択肢を検索"
        table["显示范围"] = "表示範囲"
        table["本机作品"] = "端末内の作品"
        table["每部作品单独保存进度、阅读设置和人声音调。完整资源包只替换相同作品 ID 的内容。"] = "進行状況、読書設定、声の高さは作品ごとに保存されます。完全版リソースパックで置き換わるのは、作品 ID が一致する内容だけです。"
        table["没有匹配的场景"] = "該当するシーンはありません"
        table["清除选项搜索"] = "選択肢の検索をクリア"
        table["确认回到这里"] = "ここに戻る"
        table["自动存档将更新到新的位置，手动存档保留。"] = "オートセーブの位置が更新されます。手動セーブは残ります。"
        table["覆盖"] = "上書き"
        table["还没有上一句。"] = "前の台詞はまだありません。"
        table["进入本章"] = "この章を始める"
        table["阅读菜单"] = "読書メニュー"
    }

    private static func addMediaPaths(_ table: inout [String: String]) {
        table["找不到 story.json。请把配套的 Content 文件夹放到此应用的“文件”目录中。"] = "story.json が見つかりません。「ファイル」でこのアプリのフォルダに対応する Content フォルダを置いてください。"
        table["故事文件过大，请检查导入的 story.json。"] = "ストーリーファイルが大きすぎます。読み込んだ story.json を確認してください。"
        table["无法解析 story.json。请检查文件是否完整，或移走刚导入的版本后重试。"] = "story.json を解析できません。ファイルに欠損がないか確認するか、直前に読み込んだバージョンを移動してから再試行してください。"
    }

    private static func addMetalStage(_ table: inout [String: String]) {
        table["按需绘制"] = "必要時のみ描画"
        table["模拟器"] = "シミュレータ"
    }

    private static func addOriginalControls(_ table: inout [String: String]) {
        table["图层设置"] = "レイヤー設定"
        table["本作纯属虚构，与现实中的团体、地名和设施无关。"] = "本作はフィクションです。実在の団体・地名・施設とは関係ありません。"
        table["现实中模仿本作的行为可能触犯法律，请勿模仿。"] = "作中の行為を実際にまねると、法律に触れるおそれがあります。決してまねしないでください。"
    }

    private static func addOriginalExtras(_ table: inout [String: String]) {
        table["上一首"] = "前の曲"
        table["下一首"] = "次の曲"
        table["全部开放"] = "すべて開放"
        table["分层原图"] = "レイヤー別原図"
        table["制作组留言"] = "スタッフメッセージ"
        table["原声库"] = "音声一覧"
        table["原始图层"] = "元のレイヤー"
        table["原版缩略目录"] = "原版のサムネイル目次"
        table["双指或双击缩放"] = "ピンチまたはダブルタップで拡大・縮小"
        table["图鉴和回想"] = "CG 鑑賞と回想"
        table["在「文件」的「游戏数据」中编辑设置.json、备份存档。导入 .vnsave 只会新增存档。"] = "「ファイル」アプリの「游戏数据」フォルダで「设置.json」を編集したり、セーブデータをバックアップしたりできます。拡張子が .vnsave のファイルを読み込むと、既存のセーブデータを上書きせずに新しいセーブデータを追加します。"
        table["场景背景"] = "背景画"
        table["导入存档"] = "セーブデータを読み込む"
        table["导入资源包"] = "素材パックを読み込む"
        table["导出存档"] = "セーブデータを書き出す"
        table["尚未导入音乐。"] = "音楽がまだ読み込まれていません。"
        table["展开所有原画"] = "すべての原画を表示"
        table["已读画面"] = "既読の場面"
        table["攻略提示"] = "攻略ヒント"
        table["正在读取制作组留言"] = "スタッフメッセージを読み込み中"
        table["片头回放"] = "オープニング再生"
        table["确定重置"] = "リセットする"
        table["章节回想"] = "章別回想"
        table["继续"] = "続ける"
        table["背景音乐音量"] = "BGM音量"
        table["读取设置"] = "設定を読み込む"
        table["重置图鉴"] = "CG 鑑賞をリセット"
        table["重置图鉴和回想"] = "CG 鑑賞と回想をリセット"
        table["重置登记"] = "登録をリセット"
        table["阅读后可在这里查看已解锁的画面。"] = "読み進めると、開放された場面をここで確認できます。"
    }

    private static func addOriginalPanels1(_ table: inout [String: String]) {
        table["A 前进或暂停，B 收起或恢复"] = "A で進む・一時停止。B で表示／非表示を切り替え："
        table["中文底稿署名与原说明"] = "中国語版原稿のクレジットと元の説明文"
        table["主篇"] = "本編"
        table["优先重播当前台词。当前无声时，最近配音只取本段已读的有声台词。回看按钮始终对应所在行。"] = "現在の台詞の音声を優先します。音声がない場合は、同じ区間の既読の台詞から直近の音声を再生します。バックログの再生ボタンは常にその行の音声を再生します。"
        table["保存到独立的快速档。"] = "専用のクイックセーブ枠に保存します。"
        table["保存当前进度并退出应用。"] = "進行状況を保存してアプリを終了します。"
        table["保存进度"] = "進行状況の保存"
        table["倍速 "] = "再生速度 "
        table["允许跳过未读内容。"] = "未読部分もスキップできます。"
        table["全部角色"] = "全キャラクター"
        table["写入快速档？"] = "クイックセーブしますか？"
        table["动态特写"] = "カットイン演出"
        table["动态特写 "] = "カットイン演出 "
        table["双击画面开关自动阅读。自动翻页会等配音结束，遇到需要选择的分支时暂停。"] = "画面をダブルタップしてオート再生を切り替えます。音声の終了を待ってページをめくり、選択が必要な分岐で一時停止します。"
        table["台词与回看"] = "台詞とバックログ"
        table["向左滑前进一页，向右滑返回上一页。"] = "左にスワイプで次のページへ、右にスワイプで前のページへ戻ります。"
        table["含保留页"] = "通常は非表示のページあり"
        table["回到这组剧情的开头，恢复进入时的分支状态。"] = "この場面の冒頭に戻り、開始時点の分岐状態に戻します。"
        table["回车前进或暂停自动，方向键选中分支后按回车确认。A 自动，F 快进到下句，按住 Control 连续快进。R、Page Up 或 Shift + ↑ 打开回看。回看时上下逐条，左右翻页，回车返回。"] = "Enter で進むかオート再生を一時停止します。方向キーで選び、Enter で決定します。A でオート再生、F で次の台詞まで早送り、Control の長押しで連続早送り。R、Page Up または Shift + ↑ でバックログを開きます。上下で行、左右でページを移動し、Enter で戻ります。"
        table["回退"] = "巻き戻す"
        table["在台词区域上下滑动翻阅长句。轻点台词打开回看，可重播指定的有声台词或回到当时的进度。"] = "長い台詞は表示欄を上下にスワイプして読めます。台詞をタップするとバックログが開き、音声のある行を再生したり、その時点に戻ったりできます。"
        table["在画面上向上滚动打开回看，向下滚动继续或确认选中的分支。右键、空格或 Esc 可收起或恢复"] = "上にスクロールするとバックログを開き、下にスクロールすると先に進むか選択中の分岐を確定します。右クリック、スペース、Esc で表示／非表示を切り替え："
        table["外接手柄"] = "外付けコントローラー"
        table["外接键盘"] = "外付けキーボード"
        table["外框"] = "外枠"
        table["将以新进度进入该章节。要接续已有分支，请读取存档。"] = "この章を新たに開始します。以前の分岐から続けるにはセーブデータをロードしてください。"
        table["已读"] = "既読"
        table["底板"] = "背景パネル"
        table["当前没有更早的台词。"] = "これより前の台詞はありません。"
        table["当前进度会自动归档。"] = "現在の進行状況は自動保存されます。"
        table["当前进度自动保存。快速档独立保存，其他存档可按时间查找、改名或删除。"] = "進行状況は自動保存されます。クイックセーブは別枠です。ほかのセーブデータは日時で探したり、名前を変更したり、削除したりできます。"
        table["快速读取"] = "クイックロード"
        table["按住 Control 可跳过未读内容。"] = "Control キーの長押しで未読部分もスキップできます。"
        table["按钮"] = "ボタン"
        table["按钮快进也能跳过未读。"] = "早送りボタンでも未読部分をスキップできます。"
        table["按钮快进遇到未读会停止。"] = "早送りボタンでは未読部分で止まります。"
        table["搜索章节"] = "章を検索"
        table["搜索章节或选项"] = "章または選択肢を検索"
        table["文字还在显示时，先轻点显示整句，再点一次翻页。"] = "文字の表示中は、タップで全文を表示し、もう一度タップすると次のページへ進みます。"
        table["无"] = "なし"
        table["有"] = "あり"
        table["未解锁"] = "未開放"
        table["正在准备配音"] = "音声を準備中"
        table["正在播放，点按从头重播"] = "再生中。タップで最初から再生"
        table["沿当前路线跳到下一处需要手动选择的分支。没有后续选项时停在结尾。"] = "現在のルートで次に選択が必要な分岐まで進みます。選択肢がなければ最後で止まります。"
        table["清除搜索"] = "検索をクリア"
        table["游戏菜单"] = "ゲームメニュー"
        table["特写 "] = "カットイン "
        table["用自动按钮连续阅读。双击自动阅读已关闭。"] = "オートボタンで読み進められます。ダブルタップによる切り替えは無効です。"
        table["画内调节"] = "画面内調整"
        table["界面"] = "画面表示"
        table["移到底部"] = "下端へ移動"
        table["移到顶部"] = "上端へ移動"
        table["继续游戏"] = "ゲームを続ける"
        table["翻页手势"] = "ページをめくる"
        table["覆盖快速档？"] = "クイックセーブを上書きしますか？"
        table["角色调音"] = "キャラ別音量"
        table["读取快速档？"] = "クイックロードしますか？"
        table["跳至下一个重要节点。遇到需要你选择的分支时停下。"] = "次の重要な地点まで進みます。選択が必要な分岐で止まります。"
        table["跳至下一处需要选择的分支或剧情停顿。"] = "次の選択肢または物語の区切りまで進みます。"
        table["跳至下一段。遇到需要你选择的分支时停下。"] = "次の区間へ進みます。選択が必要な分岐で止まります。"
        table["跳至下一章开头。遇到需要手动选择的分支时停下。"] = "次の章の冒頭へ進みます。選択が必要な分岐で止まります。"
        table["轻点前进一页。快进中轻点会停在当前台词。"] = "タップで次のページへ進みます。早送り中にタップすると、その台詞で止まります。"
        table["轻点画面"] = "画面をタップ"
    }

    private static func addOriginalPanels2(_ table: inout [String: String]) {
        table["边栏调节"] = "サイドバー調整"
        table["返回场景列表，保留原有存档和阅读进度。"] = "場面一覧に戻ります。セーブデータと読書の進行状況は残ります。"
        table["返回菜单"] = "メニューに戻る"
        table["进入"] = "開始"
        table["退出回想，返回场景列表"] = "回想を終了して場面一覧に戻る"
        table["遇到未读内容会停止。"] = "未読部分で止まります。"
        table["遇到选项时停下，略过的台词保留未读状态。"] = "選択肢で止まります。読み飛ばした台詞は未読のままです。"
        table["重播最近配音"] = "直前の音声を再生"
        table["重播这句配音"] = "この台詞の音声を再生"
        table["长按快进已关闭。"] = "長押しによる早送りは無効です。"
        table["长按画面快进，松手停止。"] = "画面を長押しすると早送りし、離すと止まります。"
        table["长按画面或按住 Control 可跳过未读内容。"] = "画面の長押しまたは Control キーの長押しで未読部分もスキップできます。"
        table["隐字只收起对白。隐藏全部后可双指缩放，轻点恢复。存图按原始尺寸保存场景，不含台词和按钮。"] = "文字を隠すと台詞だけが消えます。すべて隠した状態ではピンチで拡大・縮小し、タップで元に戻せます。画像は台詞とボタンを除き、元のサイズで保存します。"
        table["隐藏与存图"] = "非表示と画像保存"
        table["隐藏全部"] = "すべて隠す"
        table["隐藏台词"] = "台詞を隠す"
        table["默认"] = "初期設定"
        table["鼠标与隐藏"] = "マウスと非表示"
        table["，X 打开或关闭回看。方向键可选中分支，A 确认。回看时上下逐条，左右翻页。确认框里先用左右键选择再按 A，B 取消。"] = "。X でバックログを開閉します。方向キーで選び、A で決定します。バックログでは上下で行、左右でページを移動します。確認画面では左右で選び、A で決定、B でキャンセルします。"
        table["，含原作保留页"] = "、通常は非表示の原作ページあり"
        table["，场景"] = "、シーン"
    }

    private static func addOriginalSettings1(_ table: inout [String: String]) {
        table["\n部分配音由 AI 合成。优先播放导入录音。中文未就绪时，有同句日语原声才会回退。调速保留音高。"] = "\n一部の音声はAIで生成しています。読み込んだ音声を優先します。中国語の音声が用意できないときは、同じ台詞の日本語原音がある場合に限り再生します。速度を変えても音程は変わりません。"
        table["10 档 · 立即"] = "レベル10 · 即時表示"
        table["下一帧"] = "次のコマ"
        table["中文音高"] = "中国語の音程"
        table["仅用于原作允许预设的二选一。其他选项和结局始终由你决定。上页可回到刚才的选项。"] = "原作で事前設定できる二択にのみ適用されます。それ以外の選択肢や結末はご自身で決められます。前のページに戻ると直前の選択肢を選び直せます。"
        table["优先使用画面外的留白。长台词上下滑动，轻点查看全文，点人名可重播。"] = "画面外の余白を優先します。長い台詞は上下にスワイプし、タップで全文を表示します。名前をタップすると音声を再生します。"
        table["允许跳过未读"] = "未読スキップを許可"
        table["全屏优先利用屏幕长边。关闭后会在画面四周留出边框，两种方式都保留完整构图。"] = "全画面では画面の長辺を優先して表示します。オフにすると周囲に枠が付きます。どちらも画像全体を表示します。"
        table["全屏显示"] = "全画面表示"
        table["全幅预览特写"] = "カットインを全画面でプレビュー"
        table["全部关闭"] = "すべてオフ"
        table["全部开启"] = "すべてオン"
        table["全部恢复每次询问"] = "すべて「毎回選択」に戻す"
        table["关闭单击直接翻页后，逐字显示中第一次轻点会显示整句。操作栏可固定，也可以在边缘收起。"] = "「タップですぐページ送り」をオフにすると、文字表示中の最初のタップで台詞を全文表示します。操作バーは固定するか、画面端に収納できます。"
        table["关闭后从下一段动画生效，正在播放的动画会继续。"] = "オフにすると次のアニメーションから適用され、再生中のものはそのまま続きます。"
        table["其他"] = "その他"
        table["其他角色"] = "その他のキャラクター"
        table["分辨率、帧率、MetalFX、HDR 和性能显示位于系统「设置」的 App 页面。"] = "解像度、フレームレート、MetalFX、HDR、パフォーマンス表示は、システムの「設定」でこのアプリを選んで変更できます。"
        table["单击直接翻页"] = "タップですぐページ送り"
        table["单独角色"] = "キャラクター別"
        table["原作档位  ·  1 慢  /  10 快  ·  滑杆可自定"] = "原作の設定  ·  1 遅い / 10 速い  ·  スライダーで調整可"
        table["原版对照"] = "原版と比較"
        table["原调"] = "元の音程"
        table["双击自动阅读"] = "ダブルタップでオート再生"
        table["同组选项的内容可能不同。「第一项」和「第二项」按每次出现时的排列顺序选择。"] = "同じグループでも選択肢の内容が変わることがあります。「一つ目」「二つ目」はその都度、表示順に従って選びます。"
        table["固定操作栏"] = "操作バーを固定"
        table["外框不透明度"] = "枠の不透明度"
        table["对白横排叠在画面下方。点「隐字」收起，点「显字」恢复。"] = "台詞を画面下部に横書きで重ねます。「台詞を隠す」で非表示にし、「台詞を表示」で戻します。"
        table["导入含有角色语音的资源后即可调音。"] = "キャラクター音声を含む素材を取り込むと、音声を調整できます。"
        table["已展开"] = "展開中"
        table["已收起"] = "折りたたみ中"
        table["底板不透明度"] = "背景の不透明度"
        table["归零"] = "0に戻す"
        table["当前作品没有可预设的选项。"] = "この作品には事前設定できる選択肢がありません。"
        table["当前没有可调节的角色录音。"] = "調整できるキャラクター音声はありません。"
        table["快速存读和普通存读分别设置。快速覆盖沿用快速存档确认。自动保存不受影响。"] = "クイックセーブ・ロードと通常のセーブ・ロードは別々に設定します。クイックセーブの上書きにも同じ確認設定を使います。自動保存には影響しません。"
        table["快速存读默认一步完成。手动设置写入、覆盖或读取确认后，快速档也会跟随。关闭删除或覆盖确认后，点击存档即生效。自动保存不受影响。"] = "初期設定ではクイックセーブ・ロードはワンタッチで実行されます。書き込み、上書き、ロードの確認を手動で設定するとクイック操作にも反映されます。削除や上書きの確認をオフにすると、セーブ枠のタップですぐに実行されます。自動保存には影響しません。"
        table["恢复打开设置时的所有数值"] = "設定を開いた時点の値にすべて戻します"
        table["恢复本作的默认设定"] = "この作品の初期設定に戻します"
        table["打开全幅预览和存图"] = "全画面プレビューを開きます。プレビュー画面で画像を保存できます。"
        table["按住 Control 可跳过未读内容。松开即停，遇到选项也会停。"] = "Controlキーを押し続けると未読もスキップします。キーを離すか、選択肢が表示されると停止します。"
        table["按住 Control 或长按画面时可跳过未读内容。松开即停，遇到选项也会停。"] = "Controlキーまたは画面を長押しすると未読もスキップします。指を離すか、選択肢が表示されると停止します。"
        table["按当前间隔预览"] = "現在の間隔でプレビュー"
        table["按钮不透明度"] = "ボタンの不透明度"
        table["按钮快进可跳未读"] = "早送りボタンで未読もスキップ"
        table["播放倍速"] = "再生速度"
        table["播放动画"] = "アニメーション再生"
        table["播放配音时隐字"] = "ボイス再生中は台詞を隠す"
        table["收起原图"] = "原図を隠す"
        table["文字大小"] = "文字サイズ"
        table["文字第10档，立即显示"] = "文字速度レベル10、即時表示"
        table["文字速度"] = "文字表示速度"
        table["日语音高"] = "日本語の音程"
        table["暂不可用"] = "現在利用できません"
        table["暂无录音"] = "音声なし"
        table["每次询问"] = "毎回選択"
        table["每种语言都可以单独调节 ±4 半音，每步 0.1 半音。调音不会改变语速，也不会生成中文配音。"] = "言語ごとに±4半音の範囲で0.1半音ずつ調整できます。再生速度は変わらず、中国語音声も生成されません。"
        table["滑动翻页和回看"] = "スワイプでページ送り・戻し"
        table["点画面或左滑翻到下页，右滑返回上页。点台词全屏回看，上下滑动翻阅长台词。「自动」连续播放，遇到选项暂停。「隐字」只收起对白，「隐藏」收起全部界面。全部隐藏后可双指缩放，轻点恢复，长按边栏存图。"] = "画面をタップするか左にスワイプすると次のページ、右にスワイプすると前のページに移ります。台詞をタップすると全画面で読み返せます。長い台詞は上下にスワイプします。「オート再生」は選択肢で一時停止します。「台詞を隠す」は台詞だけ、「すべて隠す」は操作部も隠します。すべて隠すと、ピンチで拡大縮小、タップで再表示、サイドバーの長押しで画像を保存できます。"
        table["特写间隔"] = "カットインの間隔"
        table["特写预览"] = "カットイン"
        table["确认"] = "確認"
        table["确认与存档"] = "確認とセーブ"
        table["立即"] = "即時表示"
    }

    private static func addOriginalSettings2(_ table: inout [String: String]) {
        table["第一项"] = "一つ目"
        table["第二项"] = "二つ目"
        table["系统"] = "システム"
        table["翻页停止配音"] = "ページ送りでボイス停止"
        table["自动等待"] = "オート待ち時間"
        table["触控"] = "タッチ操作"
        table["触控反馈"] = "触覚フィードバック"
        table["设置说明"] = "設定の説明"
        table["试听音乐"] = "BGMを試聴"
        table["试听音效"] = "効果音を試聴"
        table["说明"] = "説明"
        table["调节声道会影响使用该声道的所有角色。在「角色调音」里可以单独微调。"] = "チャンネルの音量は、そのチャンネルを使う全キャラクターに反映されます。「音声調整」で個別に微調整できます。"
        table["调音"] = "音声調整"
        table["返回设置"] = "設定に戻る"
        table["选项"] = "選択肢"
        table["逐字间隔"] = "1文字ごとの間隔"
        table["配音音量"] = "ボイス音量"
        table["重播预览"] = "もう一度再生"
        table["长按快进"] = "長押しで早送り"
        table["闪光与震动"] = "フラッシュと画面揺れ"
        table["音乐音量"] = "BGM音量"
        table["音效音量"] = "効果音の音量"
    }

    private static func addOutsideControls(_ table: inout [String: String]) {
        table["保存原图"] = "原図を保存"
        table["倍速"] = "再生速度"
        table["台词回看"] = "バックログ"
        table["展开"] = "展開"
        table["显示控制栏，长按存图"] = "操作バーを表示。長押しで画像を保存"
        table["调节"] = "調整"
        table["调节界面不透明度"] = "操作パネルの不透明度を調整"
    }

    private static func addPackInstaller(_ table: inout [String: String]) {
        table["导入完成"] = "読み込み完了"
        table["已取消导入，原有内容保持不变。"] = "読み込みをキャンセルしました。既存の内容に変更はありません。"
        table["文件清单"] = "ファイル一覧"
        table["无法识别资源包。请选择未压缩的 .ffpack 文件。"] = "リソースパックを認識できません。圧縮されていない .ffpack ファイルを選択してください。"
        table["检查章节和选择分支"] = "章と選択肢の分岐を確認中"
        table["设备剩余空间不足，导入时需为新文件保留足够的空间。"] = "端末の空き容量が不足しています。新しいファイルを読み込めるだけの容量を確保してください。"
        table["资源包中的故事文件不完整。请先导入完整包，再导入更新。"] = "リソースパックのストーリーファイルが不完全です。完全版を読み込んでから更新パックを読み込んでください。"
        table["资源包存在重复文件名，已取消安装。"] = "リソースパックに同名のファイルがあるため、インストールをキャンセルしました。"
        table["资源包长度"] = "リソースパックのサイズ"
    }

    private static func addPortraitRoom(_ table: inout [String: String]) {
        table[" · 关"] = " · オフ"
        table[" · 开"] = " · オン"
        table["上一步"] = "前の手順"
        table["上一项"] = "前の"
        table["下一步"] = "次の手順"
        table["下一项"] = "次の"
        table["中位在前"] = "中央を前面に"
        table["中位在后"] = "中央を背面に"
        table["中间"] = "中央"
        table["体毛关"] = "体毛オフ"
        table["体毛开"] = "体毛オン"
        table["分步布置"] = "順番に配置"
        table["原版操作手册"] = "オリジナル操作ガイド"
        table["原稿保留"] = "原画の差分"
        table["双指缩放，放大后可拖动查看"] = "2本指で拡大・縮小できます。拡大後はドラッグで移動できます"
        table["右侧"] = "右側"
        table["姿态 A"] = "ポーズ A"
        table["姿态 B"] = "ポーズ B"
        table["左侧"] = "左側"
        table["普通"] = "通常"
        table["更换背景"] = "背景を変更"
        table["未放置"] = "未配置"
        table["查看立绘"] = "立ち絵を見る"
        table["清空"] = "クリア"
        table["确认布置"] = "配置を確認"
        table["空位"] = "空き"
        table["组合预览"] = "組み合わせプレビュー"
        table["近景"] = "アップ"
        table["退出"] = "終了"
        table["选择"] = "選択："
        table["选择姿态"] = "ポーズを選択"
        table["选择背景"] = "背景を選択"
        table["选择表情"] = "表情を選択"
        table["预览"] = "プレビュー"
    }

    private static func addPreferences(_ table: inout [String: String]) {
        table["一般操作"] = "基本操作"
        table["下一段"] = "次のパートへ"
        table["下一章"] = "次の章へ"
        table["下一选项"] = "次の選択肢へ"
        table["中文配音"] = "中国語吹き替え"
        table["双语"] = "日中併記"
        table["回到开头"] = "冒頭に戻る"
        table["圆体"] = "丸ゴシック体"
        table["宋体"] = "明朝体"
        table["日文"] = "日本語"
        table["日语原声"] = "日本語音声"
        table["重要节点"] = "重要な場面へ"
        table["黑体"] = "ゴシック体"
    }

    private static func addProfileDocuments(_ table: inout [String: String]) {
        table["单条记录超过读取上限。"] = "1件のデータが読み込み上限を超えています。"
        table["原位置已有文件，未覆盖任何存档。"] = "保存先に既存のファイルがあります。セーブデータは上書きしていません。"
        table["备份中存在重复的存档位置。"] = "バックアップに同じセーブ先が複数あります。"
        table["文件尚未写完或已损坏，请重新选取完整的文件。"] = "ファイルの書き込みが完了していないか、破損しています。完全なファイルを選び直してください。"
        table["文件格式或数值有误，原文件和当前进度均已保留。"] = "ファイル形式または値が正しくありません。元のファイルと現在の進行状況は保持されています。"
        table["此文件的格式版本暂不受支持。"] = "このファイルの形式バージョンには対応していません。"
        table["设置文件已在别处修改。重新载入设置后再试。"] = "設定ファイルが別の場所で変更されました。設定を再読み込みしてから再試行してください。"
        table["这份文件属于另一部作品。"] = "このファイルは別の作品のものです。"
    }

    private static func addReaderCore(_ table: inout [String: String]) {
        table["终章"] = "最終章"
        table["路线选择"] = "ルート選択"
    }

    private static func addReading(_ table: inout [String: String]) {
        table["上下滑动查看更多按钮"] = "上下にスワイプすると他のボタンを表示できます"
        table["下一句"] = "次の台詞"
        table["中文缺失 · 日语"] = "中国語音声なし・日本語で再生"
        table["分支选择"] = "分岐選択"
        table["切换字幕语言"] = "字幕言語を切り替える"
        table["存档和读取"] = "セーブとロード"
        table["已选过"] = "選択済み"
        table["暂停自动阅读"] = "オート再生を一時停止"
        table["本章进度"] = "この章の進み具合"
        table["缺少语音"] = "音声なし"
        table["选择章节"] = "章を選択"
        table["重播语音"] = "音声をもう一度再生"
        table["阅读工具栏"] = "読書ツールバー"
        table["阅读设置"] = "読書設定"
        table["隐藏对话框"] = "メッセージウインドウを隠す"
    }

    private static func addRenderCore(_ table: inout [String: String]) {
        table["人物"] = "キャラクター"
        table["服装"] = "衣装"
    }

    private static func addSaveBank(_ table: inout [String: String]) {
        table["存档页备注无法完整读取。操作未完成，原存档已保留。"] = "セーブページのメモをすべて読み込めません。処理を中止し、元のセーブデータを保持しました。"
        table["自动进度"] = "オートセーブ"
    }

    private static func addSaveTransfer(_ table: inout [String: String]) {
        table["备份中有单条记录达到或超过 32 MiB，无法重新导入。未生成备份，原存档已保留。"] = "バックアップに32 MiB以上のデータがあり、再読み込みできません。バックアップは作成せず、元のセーブデータを保持しました。"
        table["存档目录有无效编号或内容已变化。操作未完成，原存档已保留。"] = "セーブ一覧に無効な番号があるか、内容が変更されました。処理を中止し、元のセーブデータを保持しました。"
        table["本作还没有可导出的存档。"] = "この作品にはまだ書き出せるセーブデータがありません。"
    }

    private static func addSceneExport(_ table: inout [String: String]) {
        table["动画正在载入，请稍后再保存。"] = "アニメーションを読み込み中です。しばらくしてから保存してください。"
        table["场景图层没有完整载入，未保存图片。"] = "シーンのレイヤーをすべて読み込めなかったため、画像を保存しませんでした。"
        table["当前没有可保存的场景图。"] = "現在、保存できるシーン画像はありません。"
        table["整图尺寸或预计内存占用超出安全范围，未降采样或保存。"] = "画像全体のサイズまたは推定メモリ使用量が安全な範囲を超えたため、縮小も保存もしていません。"
        table["请在系统设置中允许本应用仅添加照片，再点「存图」。"] = "システム設定でこのアプリに写真の追加のみを許可してから、「画像を保存」をタップしてください。"
    }

    private static func addSettings1(_ table: inout [String: String]) {
        table["A 原调"] = "A 元の声の高さ"
        table["B 调整后"] = "B 調整後"
        table["iCloud 存档 · 前往系统设置"] = "iCloudセーブ · システム設定を開く"
        table["上滑查阅历史，下滑隐藏文字"] = "上にスワイプで履歴、下にスワイプで文字を隠す"
        table["中 %+.1f   日 %+.1f"] = "中国語 %+.1f 日本語 %+.1f"
        table["部分配音由 AI 合成。优先播放导入录音。中文未就绪时，有同句日语原声才会回退，并使用日语音高设置。"] = "一部の音声はAIで生成しています。読み込んだ音声を優先します。中国語の音声が用意できないときは、同じ台詞の日本語原音がある場合に限り、日本語の音程設定で再生します。"
        table["中文阅读"] = "中国語表示"
        table["云存档"] = "クラウドセーブ"
        table["从头开始或从目录进入章节时生效。读取存档会恢复存档中的设置。"] = "最初から始めるときや目次から章を開くときに適用されます。ロード時はセーブ時の設定に戻ります。"
        table["允许跳过未读台词"] = "未読の台詞もスキップする"
        table["内置字体"] = "内蔵フォント"
        table["剧情设置"] = "シナリオ設定"
        table["升高 0.1 半音"] = "0.1半音上げる"
        table["单击画面或文字继续阅读。隐藏文字后可以双指缩放和拖动画面，轻点恢复。外接键盘支持空格前进、A 自动、H 历史、R 重听。"] = "画面または文字をタップすると先に進みます。文字を隠すと、2本指で画面を拡大・縮小したり、移動したりできます。タップすると文字が再び表示されます。外付けキーボードでは、スペースで次へ進み、Aでオート再生、Hで履歴の表示、Rで音声の再生ができます。"
        table["双击画面切换自动阅读"] = "画面をダブルタップしてオート再生を切り替える"
        table["可试听中文"] = "中国語で試聴可能"
        table["同一声道的角色会一起调整。角色音量可在角色调音中独立设置。"] = "同じチャンネルのキャラクターは一括で調整されます。音量はキャラクター別の音声設定で個別に調整できます。"
        table["在系统设置中调整本作的 iCloud 存档同步"] = "システム設定でこの作品のiCloudセーブの同期を設定します"
        table["字体列表位置"] = "フォント一覧の表示位置"
        table["存读档确认"] = "セーブ・ロード時の確認"
        table["已关闭旁白。"] = "ナレーションはオフです。"
        table["快"] = "速い"
        table["快速存档和覆盖"] = "クイックセーブと上書き"
        table["恢复"] = "元に戻す："
        table["恢复内置"] = "内蔵フォントに戻す"
        table["恢复默认设定"] = "初期設定に戻す"
        table["恢复默认设定？"] = "初期設定に戻しますか？"
        table["慢"] = "遅い"
        table["所有设置将恢复到本次打开面板时的值。存档不受影响。"] = "すべての設定をこの画面を開いた時点に戻します。セーブデータには影響しません。"
        table["按住 Control 可跳过未读，松开即停。"] = "Controlキーを押し続けると、未読もスキップします。離すと止まります。"
        table["按住 Control 或长按画面可跳过未读，松开即停。"] = "Controlキーを押し続けるか画面を長押しすると、未読もスキップします。離すと止まります。"
        table["按钮快进可跳过未读"] = "早送りボタンで未読もスキップ"
        table["播放动画（下一段生效）"] = "アニメーションを再生（次の区間から適用）"
        table["文字与阅读"] = "文字と読み進め方"
        table["旁白可跟随语音语言或单独设置。"] = "ナレーションの言語は、ボイスと同じ言語にするか、個別に設定できます。"
        table["旁白语言"] = "ナレーションの言語"
        table["最快"] = "最速"
        table["最慢"] = "最低速"
        table["月光穿过林间，落在铠甲上。"] = "木々の間から差し込む月の光が、鎧を照らす。"
        table["未检测到中文字体"] = "中国語フォントが見つかりません"
        table["未检测到支持中文的本机字体"] = "中国語に対応したフォントが端末に見つかりません"
        table["本机中文字体"] = "端末の中国語フォント"
        table["查找角色"] = "キャラクターを検索"
        table["检测本机字体…"] = "端末のフォントを確認中…"
        table["横屏对话框不透明度"] = "横画面のメッセージ枠の不透明度"
        table["此语言的旁白录音或端侧语音暂不可用。"] = "この言語のナレーション音声または端末の音声合成は現在利用できません。"
        table["沿用"] = "使用中："
        table["背景音乐"] = "BGM"
        table["自动阅读会等当前语音结束，并在需要选择时暂停。"] = "オート再生では、ボイスが終わってから次に進み、選択肢が出ると一時停止します。"
        table["角色语言与音调"] = "キャラクターごとの言語と声の高さ"
        table["试听台词"] = "試聴用の台詞"
        table["语音与自动播放倍速  "] = "音声とオート再生の速度  "
        table["调整范围为 −4 到 +4 半音，步进 0.1 半音。语速保持不变。设置仅影响所选角色和语言，下一次播放时生效。"] = "−4～+4半音の範囲で0.1半音ずつ調整できます。話す速さは変わりません。選んだキャラクターと言語だけに適用され、次回の再生から反映されます。"
        table["轻触反馈"] = "タップ時の触覚フィードバック"
        table["还原本次改动"] = "今回の変更を元に戻す"
        table["还原本次改动？"] = "今回の変更を元に戻しますか？"
        table["选择角色，分别调整中、日语音高。没有日语原声的角色台词，须有日文稿和匹配的同角色录音才可在本机补配日语。"] = "キャラクターごとに中国語と日本語の音程を調整できます。日本語の原音がない台詞を端末で日本語に吹き替えるには、日本語の原文と同じキャラクターの対応音声が必要です。"
        table["重新检测"] = "再確認"
        table["重新检测本机字体"] = "端末のフォントを再確認"
        table["长按画面快进"] = "画面を長押しして早送り"
        table["阅读字号"] = "本文の文字サイズ"
        table["降低 0.1 半音"] = "0.1半音下げる"
        table["音量、角色音高、触控与字幕等将恢复默认值。存档不受影响。"] = "音量、キャラクターの声の高さ、タッチ操作、字幕などを初期設定に戻します。セーブデータには影響しません。"
        table["预览显示对白叠在画面上的效果。对白单独排在画面下方时，底板始终不透明。"] = "プレビューでは画面に台詞を重ねて表示します。台詞を画面の下に分けて表示する場合、背景は常に不透明です。"
    }

    private static func addSettings2(_ table: inout [String: String]) {
        table["默认配音"] = "標準のボイス"
    }

    private static func addShelf(_ table: inout [String: String]) {
        table[" · 日语样音"] = " · 日本語のサンプル"
        table["上次进度尚未另存。请检查本机储存空间后重试。"] = "前回の進行状況をまだ別途保存できていません。端末の空き容量を確認してから再試行してください。"
        table["写入「文件」"] = "「ファイル」に書き込み中"
        table["准备播放…"] = "再生準備中…"
        table["原存档暂时无法读取，已保留原文件。请改用其他存档位。"] = "元のセーブデータを読み込めません。元のファイルは保管しました。別のスロットを使用してください。"
        table["可用内存不足，已播放日语原声"] = "空きメモリが足りないため、日本語音声を再生しました"
        table["备份文件未生成"] = "バックアップファイルを作成できませんでした"
        table["存档已写入，最新标记暂未保存"] = "セーブしましたが、最新マークはまだ保存されていません"
        table["存档已导出"] = "セーブデータを書き出しました"
        table["已停止"] = "停止中"
        table["已停止播放"] = "再生を停止しました"
        table["已取消模型导入"] = "モデルの読み込みをキャンセルしました"
        table["已快速存档"] = "クイックセーブしました"
        table["已读取「文件」中的设置"] = "「ファイル」から設定を読み込みました"
        table["应用在后台，配音已暂停"] = "バックグラウンドのためボイスを一時停止中"
        table["当前声道或角色的音量为零"] = "現在のチャンネルまたはキャラクターの音量はゼロです"
        table["当前配音音量为零"] = "現在のボイス音量はゼロです"
        table["当前音频输出暂不支持调音，已使用原调"] = "現在の音声出力では音程を調整できないため、元の音程で再生しました"
        table["播放完毕 · 点击可重播"] = "再生終了 · タップでもう一度再生"
        table["无法打开这份存档，当前进度已保留。"] = "このセーブデータを開けません。現在の進行状況は保持されています。"
        table["无法播放这段录音"] = "この録音を再生できません"
        table["无法播放这段样音"] = "このサンプルを再生できません"
        table["无法播放配音样音"] = "ボイスサンプルを再生できません"
        table["暂无可用音频输出，已停止播放"] = "使用できる音声出力がないため、再生を停止しました"
        table["未找到端侧语音模型，已播放日语原声"] = "端末に音声モデルがないため、日本語音声を再生しました"
        table["未能保存当前进度，已取消退出。请检查设备可用空间后重试。"] = "進行状況を保存できなかったため、終了を取り消しました。端末の空き容量を確認してから再試行してください。"
        table["本句暂无中文配音，已回退日语原声"] = "この台詞に中国語ボイスがないため、日本語音声を再生しました"
        table["本句没有可播放的语音文件"] = "この台詞に再生可能な音声ファイルがありません"
        table["本句没有配音"] = "この台詞にはボイスがありません"
        table["本段还没有可重播的配音"] = "この区間にはまだ再生できるボイスがありません"
        table["检查作品和存档"] = "作品とセーブデータを確認中"
        table["正在准备端侧模型，已播放日语原声"] = "端末のモデルを準備中のため、日本語音声を再生しました"
        table["正在播放 · "] = "再生中 · "
        table["此存档正在更新，请核对刷新后的档位再操作"] = "セーブデータを更新中です。更新後のスロットを確認してから操作してください"
        table["演示模式使用独立本机存档。"] = "デモモードでは端末内の専用セーブデータを使用します。"
        table["点击有声台词或重播按钮试听"] = "ボイス付きの台詞か再生ボタンをタップして試聴"
        table["画廊登记未写入，请检查可用空间"] = "ギャラリーに登録できません。空き容量を確認してください"
        table["空间不足，已播放日语原声"] = "空き容量が足りないため、日本語音声を再生しました"
        table["端侧合成需要 iOS 18 或更新系统，已播放日语原声"] = "端末での音声合成にはiOS 18以降が必要なため、日本語音声を再生しました"
        table["端侧模型校验或载入失败，已播放日语原声"] = "端末のモデルの検証または読み込みに失敗したため、日本語音声を再生しました"
        table["端侧语音暂时不可用，已播放日语原声"] = "端末の音声合成を利用できないため、日本語音声を再生しました"
        table["自动存档失败，请检查可用空间"] = "オートセーブに失敗しました。空き容量を確認してください"
        table["自动进度无法读取，原文件已另行保留"] = "オートセーブを読み込めません。元のファイルは別に保管しました"
        table["设备发热或处于低电量模式，已播放日语原声"] = "端末の発熱または低電力モードのため、日本語音声を再生しました"
        table["设置.json 未生效，请检查文件"] = "设置.json を適用できません。ファイルを確認してください"
        table["设置.json 未载入，沿用上次有效设置"] = "设置.json を読み込めないため、前回の有効な設定を使用します"
        table["设置已是最新版本"] = "設定は最新です"
        table["语音目录尚未就绪"] = "音声フォルダの準備ができていません"
        table["请先打开本作的存档目录。"] = "先にこの作品のセーブ一覧を開いてください。"
        table["读取本机语音模型"] = "端末の音声モデルを読み込み中"
        table["读取资源包"] = "リソースパックを読み込み中"
        table["资源包 .ffpack　内置中文语音模型"] = "リソースパック .ffpack　中国語音声モデル内蔵"
        table["资源包 .ffpack　语音模型 .ffmodel"] = "リソースパック .ffpack　音声モデル .ffmodel"
        table["配音已暂停"] = "ボイスを一時停止中"
        table["配音音量为零"] = "ボイス音量はゼロです"
        table["重播最近配音 · "] = "直前の音声を再生 · "
        table["音乐播放失败，请检查音频输出后重试"] = "BGMを再生できません。音声出力を確認してから再試行してください"
        table["音乐试听失败，请检查音频输出后重试"] = "BGMを試聴できません。音声出力を確認してから再試行してください"
        table["音乐音量为零"] = "BGM音量はゼロです"
        table["音效试听失败，请检查音频输出后重试"] = "効果音を試聴できません。音声出力を確認してから再試行してください"
        table["音效音量为零"] = "効果音の音量はゼロです"
        table["音频中断后已停止，请点按重播"] = "音声の中断により停止しました。タップして再生してください"
        table["音频设备已断开，已停止播放"] = "音声機器の接続が切れたため、再生を停止しました"
        table["音频输出暂不可用，请稍后重试"] = "音声出力を利用できません。しばらくしてから再試行してください"
    }

    private static func addSpeechQueue(_ table: inout [String: String]) {
        table["关闭旁白"] = "ナレーションをオフ"
        table["推理 %.1f ms"] = "推論 %.1f ms"
        table["推理 %.2f s"] = "推論 %.2f s"
        table["语音缓存 "] = "音声キャッシュ "
    }

    private static func addStage(_ table: inout [String: String]) {
        table["显示对话框"] = "会話ウィンドウを表示"
    }

    private static func addStorageActions(_ table: inout [String: String]) {
        table["之前卸载后残留的副本"] = "アンインストール後に残ったコピー"
        table["其他作品的导入副本"] = "他の作品のインポート済みコピー"
        table["勾选的作品需再次导入才能使用。保留当前作品、原包和所有存档。"] = "選択した作品を再び使うには再インポートが必要です。現在の作品、元のパッケージ、すべてのセーブデータは残ります。"
        table["只导出存档和命名。上方为本机占用，导出文件大小可能不同。"] = "セーブデータとその名前のみを書き出します。上記は端末での使用容量です。書き出すファイルのサイズとは異なる場合があります。"
        table["存储管理"] = "ストレージ管理"
        table["存档已导出到所选位置。"] = "選択した場所にセーブデータを書き出しました。"
        table["应用已离开前台。未导出或清理任何项目。"] = "アプリがバックグラウンドに移ったため、書き出しも削除も行っていません。"
        table["应用已离开前台，保留语音文件。"] = "アプリがバックグラウンドに移ったため、音声ファイルは残しました。"
        table["应用已离开前台，未开始清理。"] = "アプリがバックグラウンドに移ったため、削除を開始しませんでした。"
        table["本应用的本机语音模型"] = "このアプリの端末内音声モデル"
        table["正在导出存档"] = "セーブデータを書き出し中"
        table["正在检查占用"] = "使用容量を確認中"
        table["正在清理"] = "削除中"
        table["没有可移除的其他作品。"] = "削除できる他の作品はありません。"
        table["清理已选项"] = "選択した項目を削除"
        table["只移除本应用另装的模型副本。内置模型、原包和共享模型均会保留。"] = "削除するのは、このアプリに追加でインストールしたモデルのコピーだけです。内蔵モデル、元のパッケージ、共有モデルは残ります。"
        table["移除后可重新安装。手动导入的模型原包和应用间共享的模型会保留。"] = "削除後も再インストールできます。手動で読み込んだモデルの元パッケージや、複数のアプリで共有するモデルは残ります。"
        table["语音、安装暂存和目录缓存"] = "音声、インストール用一時ファイル、目次のキャッシュ"
        table["选择保存位置"] = "保存先を選択"
        table["部分语音文件仍在使用或无法访问，已保留。"] = "使用中またはアクセスできない音声ファイルは残しました。"
        table["部分语音文件正在使用或无法统计，请稍后再检查。"] = "使用中または容量を確認できない音声ファイルがあります。後でもう一度確認してください。"
    }

    private static func addStorageRequests(_ table: inout [String: String]) {
        table["无法安全确认这些文件的归属，已保留相关文件。"] = "帰属先を安全に確認できないため、該当するファイルは残しました。"
        table["本机的作品目录或文件已变化，请重新检查。"] = "端末内の作品一覧またはファイルが変更されました。もう一度確認してください。"
    }

    private static func addStory(_ table: inout [String: String]) {
        table["作品 ID 无效。请使用小写字母、数字、句点、下划线和短横线。"] = "作品 ID が無効です。英小文字、数字、ピリオド、アンダースコア、ハイフンを使用してください。"
        table["作品画布或图层尺寸不受支持。"] = "この作品のキャンバスまたはレイヤーのサイズには対応していません。"
        table["当前故事没有可读的章节。"] = "この作品には読める章がありません。"
        table["更新包与作品 ID 不一致。未更改现有内容，请确认已导入对应作品的完整包。"] = "更新パックの作品 ID が一致しません。現在の内容は変更していません。該当作品の完全版パックが読み込まれているか確認してください。"
        table["这个存档所在的段落已经变动，请从目录重新选择章节。"] = "セーブした箇所が変更されています。目次から章を選び直してください。"
        table["这个选项目前不可用。"] = "この選択肢は現在選べません。"
        table["连续执行的故事指令过多。已暂停，请从章节目录重新进入。"] = "連続して実行されたシナリオ命令が多すぎるため、一時停止しました。章の目次から再開してください。"
    }

    private static func addStoryCollection(_ table: inout [String: String]) {
        table["其他录音"] = "その他の録音"
        table["开场语音"] = "オープニングボイス"
        table["角色试听"] = "キャラクターボイス試聴"
    }

    private static func addStoryProgram(_ table: inout [String: String]) {
        table["参数缺失或类型错误"] = "引数がないか、型が正しくありません"
        table["存档定位键重复或无效"] = "セーブ位置の識別子が重複しているか無効です"
        table["无效或保留的状态变量"] = "無効な変数または予約済みの状態変数です"
        table["未知的条件运算符"] = "不明な条件演算子です"
        table["跳转目标超出范围"] = "移動先が範囲外です"
        table["选项列表、预设或标签无效"] = "選択肢、プリセット、またはラベルが無効です"
        table["需要一个操作和对应参数"] = "操作と対応する引数が必要です"
    }

    private static func addSubtitlePages(_ table: inout [String: String]) {
        table["轻点查看全屏台词"] = "タップして台詞を全画面で表示"
    }

    private static func addSystemSound(_ table: inout [String: String]) {
        table["  ·  首音 "] = "  ·  最初の音まで "
        table["Core ML · 中文旁白"] = "Core ML · 中国語ナレーション"
        table["与音量键同步。若无声，请检查静音模式和当前输出设备。"] = "音量ボタンと連動します。音が出ない場合は消音モードと出力先を確認してください。"
        table["取消试听"] = "試聴をキャンセル"
        table["合成 "] = "合成時間 "
        table["本机生成试听"] = "端末で生成して試聴"
        table["正在恢复音频输出"] = "音声出力を復旧中"
        table["系统音量"] = "システム音量"
        table["系统音量为零。请用音量键或上方滑块调高音量。"] = "システム音量がゼロです。音量ボタンか上のスライダで音量を上げてください。"
    }

    private static func addVSModelImport(_ table: inout [String: String]) {
        table["共享语音模型"] = "共有音声モデル"
        table["可用内存不足，稍后自动重试。"] = "空きメモリが不足しています。後ほど自動で再試行します。"
        table["可用空间不足。清理后重试，未完成的模型可继续导入。"] = "空き容量が不足しています。容量を確保してから再試行してください。モデルの読み込みは途中から再開できます。"
        table["在系统设置中开启「本地中文语音」。旁白语言可单独选择，缺少录音时也能生成日语旁白。"] = "システム設定で「中国語音声を端末で生成」をオンにしてください。ナレーションの言語は個別に選べます。録音がない場合は日本語のナレーションも生成できます。"
        table["在系统设置中开启「本地中文试配」，再在游戏中选择中文配音。"] = "システム設定で「端末で中国語ボイスを試す」をオンにしてから、ゲーム内で中国語ボイスを選択してください。"
        table["导入并核验语音模型"] = "音声モデルを読み込んで検証中"
        table["已取消模型导入，原有资源已保留。"] = "モデルの読み込みをキャンセルしました。既存のリソースは保持されています。"
        table["已安装并核验"] = "インストール・検証済み："
        table["已找到语音模型。首次试配时会核验文件。"] = "音声モデルが見つかりました。初めて中国語ボイスを試すときにファイルを検証します。"
        table["已核验已有"] = "既存モデルを検証済み："
        table["已核验本应用的内置语音模型，无需另存副本。"] = "内蔵の音声モデルを検証しました。別途コピーを保存する必要はありません。"
        table["应用内的语音模型不完整，仍可播放已有录音。"] = "内蔵の音声モデルが不完全です。既存の録音は引き続き再生できます。"
        table["应用内的语音模型未通过核验，仍可播放已有录音。"] = "内蔵の音声モデルを検証できません。既存の録音は引き続き再生できます。"
        table["暂时无法访问本地语音模型目录。原有资源已保留。"] = "端末の音声モデルフォルダにアクセスできません。既存のリソースは保持されています。"
        table["未找到本地语音模型。中文录音仍可直接使用。"] = "端末に音声モデルが見つかりません。中国語の録音はそのまま使用できます。"
        table["本地试配暂时不可用，已有录音仍可使用。"] = "現在、端末で中国語ボイスを試すことはできません。既存の録音は引き続き使えます。"
        table["本地试配需要 iOS 18 或更新系统。仍可导入中文录音。"] = "端末で中国語ボイスを試すにはiOS 18以降が必要です。中国語の録音は引き続き取り込めます。"
        table["本地语音模型已就绪。导入的中文录音优先。"] = "端末の音声モデルの準備ができました。読み込んだ中国語の録音を優先します。"
        table["本机空间不足。请留出约 2 GB 空间，再次选择同一模型可继续导入。"] = "端末の空き容量が不足しています。約2 GBを確保し、同じモデルを選び直すと読み込みを再開できます。"
        table["本机语音模型"] = "端末内の音声モデル"
        table["核验已有语音模型"] = "既存の音声モデルを検証中"
        table["模型文件未通过完整性检查。原有资源已保留。"] = "モデルファイルの整合性を確認できません。既存のリソースは保持されています。"
        table["模型未通过校验，请重新导入完整文件。"] = "モデルを検証できません。完全なファイルを読み込み直してください。"
        table["正在准备本地语音模型。"] = "端末の音声モデルを準備中です。"
        table["设备过热或处于低电量模式，暂缓试配。"] = "端末の過熱または低電力モードのため、中国語ボイスの生成を一時見合わせます。"
        table["请先在「文件」中将模型下载到本机，再导入 .ffmodel 文件。"] = "「ファイル」でモデルを端末にダウンロードしてから、.ffmodel ファイルを読み込んでください。"
        table["这份 .ffmodel 与当前语音引擎版本不匹配。已有模型和录音已保留。"] = "この .ffmodel は現在の音声エンジンに対応していません。既存のモデルと録音は保持されています。"
    }

    private static func addVSTrial(_ table: inout [String: String]) {
        table["已取消试听。"] = "試聴をキャンセルしました。"
        table["应用内的试听参考音缺失或未通过核验。"] = "内蔵の試聴用参照音声がないか、検証に失敗しました。"
        table["应用内的语音模型不完整，请检查安装文件。"] = "内蔵の音声モデルが不完全です。インストールファイルを確認してください。"
        table["应用内的语音模型未通过核验，请检查安装文件。"] = "内蔵の音声モデルを検証できません。インストールファイルを確認してください。"
        table["当前设备过热或处于低电量模式，稍后重试。"] = "端末が高温か低電力モードです。しばらくしてから再試行してください。"
        table["未能播放生成的试听，请检查音频输出。"] = "生成した試聴用音声を再生できません。音声出力を確認してください。"
        table["本地生成需要 iOS 18 或更新系统。"] = "端末での生成にはiOS 18以降が必要です。"
        table["本地语音模型未能完成生成。"] = "端末の音声モデルが生成を完了できませんでした。"
        table["本机生成试听已结束"] = "端末で生成した音声の試聴が終了しました"
        table["本次试听等待超时，请稍后重试。"] = "試聴がタイムアウトしました。しばらくしてから再試行してください。"
        table["正在准备播放"] = "再生を準備中"
        table["正在播放本次生成的旁白"] = "今回生成したナレーションを再生中"
        table["正在本机生成旁白"] = "端末でナレーションを生成中"
        table["正在核验并准备本地模型"] = "端末のモデルを検証して準備中"
        table["生成结果未能完成编码或解码。"] = "生成した音声のエンコードまたはデコードに失敗しました。"
        table["生成结果未通过语音检查，请重试。"] = "生成した音声が検査に合格しませんでした。再試行してください。"
        table["用本机模型生成一段新的普通话旁白。"] = "端末のモデルで標準中国語のナレーションを新たに生成します。"
        table["空间不足，清理后可重试。"] = "空き容量が不足しています。容量を確保してから再試行してください。"
        table["设备可用内存不足，稍后重试。"] = "端末の空きメモリが不足しています。しばらくしてから再試行してください。"
        table["试听已排队"] = "試聴は順番待ちです"
        table["语音模型未通过核验，请重新导入。"] = "音声モデルを検証できません。読み込み直してください。"
        table["请先在系统设置中开启「本地中文语音」。"] = "先にシステム設定で「中国語音声を端末で生成」をオンにしてください。"
        table["请先在系统设置中开启本地中文试配。"] = "先にシステム設定で「端末で中国語ボイスを試す」をオンにしてください。"
        table["请先导入本地语音模型。"] = "先に端末に音声モデルを読み込んでください。"
        table["配音音量为零，请先调高音量。"] = "ボイス音量がゼロです。音量を上げてください。"
    }

    private static func addScheme1(_ table: inout [String: String]) {
        table["不执行"] = "実行しない"
        table["中文录音按台词逐条匹配。没有匹配录音时，播放本句日语原声。"] = "セリフごとに対応する中国語音声を探します。見つからない場合はそのセリフの日本語音声を再生します。"
        table["事件图层"] = "イベントレイヤー"
        table["仅已读"] = "既読のみ"
        table["倍速会同时改变配音速度、逐字显示速度和自动翻页的等待时长，配音保持设定音高。阅读时也可以点倍速按钮切换。"] = "再生速度を変えると音声の速さ、文字の表示速度、自動でページをめくるまでの待ち時間が連動して変わります。声の高さは設定どおりに保たれます。読書中も速度ボタンで切り替えられます。"
        table["全屏"] = "全画面"
        table["全部确认"] = "すべて確認"
        table["关闭后快进遇到未读台词就会停下。开启后也会跳过未读台词。"] = "オフにすると未読のセリフで早送りが止まります。オンにすると未読のセリフもスキップします。"
        table["其他 1"] = "その他 1"
        table["其他 2"] = "その他 2"
        table["其他设置"] = "その他の設定"
        table["内外选择"] = "内外の選択"
        table["写入空白存档前询问。手动调整后，首次使用快速存档也会遵循此项。"] = "空きスロットにセーブする前に確認します。手動で設定を変更すると、初回のクイックセーブにも適用されます。"
        table["刀剑交锋 1"] = "剣戟 1"
        table["刀剑交锋 2"] = "剣戟 2"
        table["刀剑交锋 3"] = "剣戟 3"
        table["初版片尾"] = "初版のエンディング"
        table["初版表情"] = "初版の表情"
        table["主线"] = "本編"
        table["支线"] = "サブシナリオ"
        table["结局"] = "エンディング"
        table["删除指定存档前询问。关闭后，点选删除目标即生效。"] = "指定したセーブデータを削除する前に確認します。オフにすると削除対象をタップした時点で削除されます。"
        table["加粗台词文字。可配合字号调整阅读效果。"] = "セリフを太字にします。文字サイズと合わせて読みやすさを調整できます。"
        table["原作音效 01"] = "原作効果音 01"
        table["原作音效 02"] = "原作効果音 02"
        table["原作音效 03"] = "原作効果音 03"
        table["原作音效 04"] = "原作効果音 04"
        table["原作音效 05"] = "原作効果音 05"
        table["原作音效 06"] = "原作効果音 06"
        table["原作音效 07"] = "原作効果音 07"
        table["原作音效 08"] = "原作効果音 08"
        table["原作音效 09"] = "原作効果音 09"
        table["原作音效 10"] = "原作効果音 10"
        table["原作音效 11"] = "原作効果音 11"
        table["原作音效 12"] = "原作効果音 12"
        table["原作音效 13"] = "原作効果音 13"
        table["原作音效 14"] = "原作効果音 14"
        table["原作音效 15"] = "原作効果音 15"
        table["原作音效 16"] = "原作効果音 16"
        table["原作音效 17"] = "原作効果音 17"
        table["原作音效 18"] = "原作効果音 18"
        table["原作音效 19"] = "原作効果音 19"
        table["原作音效 20"] = "原作効果音 20"
        table["原作音效 21"] = "原作効果音 21"
        table["原作音效 22"] = "原作効果音 22"
        table["原作音效 23"] = "原作効果音 23"
        table["原作音效 24"] = "原作効果音 24"
        table["原作音效 25"] = "原作効果音 25"
        table["原作音效 26"] = "原作効果音 26"
        table["原作音效 27"] = "原作効果音 27"
        table["原作音效 28"] = "原作効果音 28"
        table["原作音效 29"] = "原作効果音 29"
        table["原作音效 30"] = "原作効果音 30"
        table["原作音效 31"] = "原作効果音 31"
        table["原作音效 32"] = "原作効果音 32"
        table["原作音效 33"] = "原作効果音 33"
        table["原作音效 34"] = "原作効果音 34"
        table["原作音效 35"] = "原作効果音 35"
        table["原作音效 36"] = "原作効果音 36"
        table["原作音效 37"] = "原作効果音 37"
        table["原作音效 38"] = "原作効果音 38"
        table["原作音效 39"] = "原作効果音 39"
        table["原作音效 40"] = "原作効果音 40"
        table["原作音效 41"] = "原作効果音 41"
        table["原作音效 42"] = "原作効果音 42"
        table["原作音效 43"] = "原作効果音 43"
        table["原作音效 44"] = "原作効果音 44"
        table["原作音效 45"] = "原作効果音 45"
    }

    private static func addScheme2(_ table: inout [String: String]) {
        table["原作音效 46"] = "原作効果音 46"
        table["原作音效 47"] = "原作効果音 47"
        table["原作音效 48"] = "原作効果音 48"
        table["原作音效 49"] = "原作効果音 49"
        table["原作音效 50"] = "原作効果音 50"
        table["原作音效 51"] = "原作効果音 51"
        table["原作音效 52"] = "原作効果音 52"
        table["原作音效 53"] = "原作効果音 53"
        table["原作音效 54"] = "原作効果音 54"
        table["原作音效 55"] = "原作効果音 55"
        table["原作音效 56"] = "原作効果音 56"
        table["原作音效 57"] = "原作効果音 57"
        table["原作音效 58"] = "原作効果音 58"
        table["原作音效 59"] = "原作効果音 59"
        table["原作音效 60"] = "原作効果音 60"
        table["原作音效 61"] = "原作効果音 61"
        table["原作音效 62"] = "原作効果音 62"
        table["原作音效 63"] = "原作効果音 63"
        table["原作音效 64"] = "原作効果音 64"
        table["原作音效 65"] = "原作効果音 65"
        table["原作音效 66"] = "原作効果音 66"
        table["原作音效 67"] = "原作効果音 67"
        table["原作音效 68"] = "原作効果音 68"
        table["原作音效 69"] = "原作効果音 69"
        table["原作音效 70"] = "原作効果音 70"
        table["原作音效 71"] = "原作効果音 71"
        table["原作音效 72"] = "原作効果音 72"
        table["原作音效 73"] = "原作効果音 73"
        table["原作音效 74"] = "原作効果音 74"
        table["原作音效 75"] = "原作効果音 75"
        table["原版控件"] = "原版の操作部品"
        table["原版菜单"] = "原版メニュー"
        table["原稿组合"] = "原稿の組み合わせ"
        table["原稿预留"] = "予備原稿"
        table["参与方式"] = "参加方法"
        table["口部选择"] = "口の選択"
        table["只影响原作设有此开关的内容。可在「画面」中调整。"] = "原作でこの切り替えに対応している内容にのみ適用されます。「画面」で調整できます。"
        table["可一次开启或关闭所有确认提示，再逐项调整。自动保存不受影响。"] = "すべての確認メッセージを一括でオンまたはオフにした後、個別に調整できます。自動保存には影響しません。"
        table["可以选用内置字体或本机可用字体。右侧可预览显示效果。"] = "内蔵フォントまたは端末で使えるフォントを選べます。右側で表示を確認できます。"
        table["可分别切换两类角色的原画细节。仅对带有对应差分的画面生效。"] = "2種類のキャラクターについて原画の細部を個別に切り替えます。対応する差分がある画面にのみ適用されます。"
        table["台词字体"] = "セリフのフォント"
        table["台词布局"] = "セリフの配置"
        table["台词底板透明度"] = "セリフ欄の背景の透明度"
        table["合声分轨 01"] = "コーラス別トラック 01"
        table["合声分轨 05"] = "コーラス別トラック 05"
        table["合声分轨 07"] = "コーラス別トラック 07"
        table["合声分轨 19"] = "コーラス別トラック 19"
        table["合声分轨 23"] = "コーラス別トラック 23"
        table["合声分轨 28"] = "コーラス別トラック 28"
        table["向右调可加快文字显示。设为 0 毫秒时，整页文字立即显示。"] = "右に動かすと文字の表示が速くなります。0ミリ秒にするとページ全体が一度に表示されます。"
        table["含未读"] = "未読を含む"
        table["启用"] = "有効"
        table["品牌播报 01"] = "ブランドコール 01"
        table["品牌播报 02"] = "ブランドコール 02"
        table["品牌播报 03"] = "ブランドコール 03"
        table["品牌播报 04"] = "ブランドコール 04"
        table["品牌播报 05"] = "ブランドコール 05"
        table["回到当前分组开头前询问。返回时一并恢复进入这组剧情时的选择状态。"] = "現在のグループの冒頭に戻る前に確認します。戻ると、このグループに入った時点の選択状態も復元されます。"
        table["在原作设有特写的画面中播放分步变化。关闭后跳过特写。"] = "原作にカットイン演出がある場面で段階的な変化を再生します。オフにすると演出をスキップします。"
        table["在这里查看特写的播放节奏。调整间隔可比较效果，不会推进游戏。"] = "カットイン演出のテンポを確認できます。間隔を変えて比較してもゲームは進みません。"
        table["场景返回"] = "場面一覧に戻る"
        table["声音设置说明"] = "サウンド設定の説明"
        table["声音说明"] = "サウンドの説明"
        table["备用开屏"] = "予備の起動画面"
    }

    private static func addScheme3(_ table: inout [String: String]) {
        table["备用背景缩略图"] = "予備の背景サムネイル"
        table["备用表情"] = "予備の表情"
        table["字幕设置说明"] = "字幕設定の説明"
        table["字幕说明"] = "字幕の説明"
        table["存档位置"] = "セーブ先"
        table["开启后尽量放大画面，关闭后四周留边。两种显示方式都保留完整构图。"] = "オンでは画面をできるだけ大きく表示し、オフでは周囲に余白を残します。どちらでも構図全体が表示されます。"
        table["开启后操作栏保持展开。关闭后可以收起，在画面边缘重新展开。"] = "オンにすると操作バーを常に表示します。オフにすると折りたたむことができ、画面の端から再び開けます。"
        table["开启后翻页会停止当前配音。关闭时，如果下一页没有配音，上一句可以继续播放。"] = "オンではページをめくると音声が止まります。オフでは次のページに音声がない場合、直前のセリフの音声が続きます。"
        table["开启后轻点即可翻页。关闭时，逐字显示过程中第一次轻点会先显示整句。"] = "オンにするとタップですぐにページをめくれます。オフの場合、文字の表示中に一度タップするとセリフの全文が表示されます。"
        table["开场语音 0001"] = "起動ボイス 0001"
        table["开场语音 0002"] = "起動ボイス 0002"
        table["开场语音 0003"] = "起動ボイス 0003"
        table["开场语音 0004"] = "起動ボイス 0004"
        table["开场语音 0005"] = "起動ボイス 0005"
        table["开场语音 0006"] = "起動ボイス 0006"
        table["开场语音 0007"] = "起動ボイス 0007"
        table["弹开 2"] = "弾き返し 2"
        table["弹开 3"] = "弾き返し 3"
        table["恢复本作的默认设置。原有存档会保留。"] = "この作品の設定を初期値に戻します。セーブデータは残ります。"
        table["手势翻页"] = "スワイプでページをめくる"
        table["打击 2"] = "打撃 2"
        table["执行"] = "実行する"
        table["控制特写各步之间的停留时间。向右调可缩短间隔。"] = "カットイン演出の各段階の表示時間を調整します。右に動かすと間隔が短くなります。"
        table["控制画面的闪光和晃动。关闭后仍会保留普通转场。"] = "画面の点滅や揺れを切り替えます。オフでも通常の画面切り替えは行われます。"
        table["控制设置页是否显示特写预览。游戏中的播放由「动态特写」控制。"] = "設定画面でのカットイン演出のプレビューを切り替えます。ゲーム中の再生は「カットイン演出」で設定します。"
        table["插图叠层"] = "イラストの重ね表示"
        table["插图图层"] = "イラストレイヤー"
        table["撞击 4"] = "衝突 4"
        table["撤销本次打开设置后的更改，恢复刚进入时的数值。"] = "今回設定画面を開いてからの変更を取り消し、開いた時点の値に戻します。"
        table["播放配音时暂时收起台词，播放结束后恢复显示。"] = "音声の再生中はセリフを一時的に隠し、再生が終わると再び表示します。"
        table["文字与演出"] = "文字と演出"
        table["文字显示完毕后，等待设定的时长再翻页。向右调可缩短等待。到了本句最后一页，如果本句配音仍在播放，播完就翻页。"] = "文字の表示が終わってから設定した時間が経つとページがめくられます。右に動かすと待ち時間が短くなります。セリフの最終ページで音声が再生中の場合は、再生が終わると次へ進みます。"
        table["斩击 2"] = "斬撃 2"
        table["显示排泄描写"] = "排泄描写を表示"
        table["更换字体"] = "フォント変更"
        table["替换已有存档前询问。手动调整后，覆盖快速档也会遵循此项。"] = "セーブデータを上書きする前に確認します。手動で設定を変更すると、クイックセーブの上書きにも適用されます。"
        table["有自动进度时，从目录改选章节前会先询问。"] = "自動保存された進行状況がある場合、目次から別の章を選ぶ前に確認します。"
        table["每次选择"] = "毎回選択"
        table["毛发显示"] = "体毛を表示"
        table["炮击 2"] = "砲撃 2"
        table["点名称试听原声。滑块调节整个声道，单个角色可在「调音」单独调整。"] = "名前をタップすると原音を試聴できます。スライダーはチャンネル全体に適用されます。キャラクターごとの調整は「音声調整」で行えます。"
        table["点画面或向左滑读下一页，向右滑回上一页。上下滑动台词区域可查看上下文。"] = "タップまたは左スワイプで次のページへ、右スワイプで前のページへ戻ります。セリフ欄を上下にスワイプすると前後の文を確認できます。"
        table["片头曲 · 完整版"] = "オープニング曲 · フル版"
        table["特殊方式"] = "特殊な方法"
        table["独立录音 01"] = "個別録音 01"
        table["瓦尔特手枪 2"] = "ワルサー拳銃 2"
        table["用不同颜色标出曾选过的选项，便于重玩时辨认。"] = "一度選んだ選択肢を別の色で表示し、再プレイ時に見分けやすくします。"
        table["男性体毛、女性体毛"] = "男性の体毛・女性の体毛"
        table["画面设置说明"] = "画面設定の説明"
        table["画面说明"] = "画面の説明"
        table["确认设置说明"] = "確認設定の説明"
        table["确认说明"] = "確認の説明"
        table["禁用"] = "無効"
        table["窗口"] = "ウィンドウ"
        table["立绘图层"] = "立ち絵レイヤー"
        table["第 1 页"] = "1ページ目"
        table["第 2 页"] = "2ページ目"
        table["第 3 页"] = "3ページ目"
        table["第 4 页"] = "4ページ目"
        table["第 5 页"] = "5ページ目"
        table["第 6 页"] = "6ページ目"
        table["第 7 页"] = "7ページ目"
        table["第10页"] = "10ページ目"
        table["第1页"] = "1ページ目"
    }

    private static func addScheme4(_ table: inout [String: String]) {
        table["第2页"] = "2ページ目"
        table["第3页"] = "3ページ目"
        table["第4页"] = "4ページ目"
        table["第5页"] = "5ページ目"
        table["第6页"] = "6ページ目"
        table["第7页"] = "7ページ目"
        table["第8页"] = "8ページ目"
        table["第9页"] = "9ページ目"
        table["箭雨 1"] = "矢の雨 1"
        table["箭雨 2"] = "矢の雨 2"
        table["箭雨 3"] = "矢の雨 3"
        table["箭雨 4"] = "矢の雨 4"
        table["系统音效 01"] = "システム効果音 01"
        table["系统音效 02"] = "システム効果音 02"
        table["系统音效 03"] = "システム効果音 03"
        table["系统音效 04"] = "システム効果音 04"
        table["系统音效 05"] = "システム効果音 05"
        table["系统音效 06"] = "システム効果音 06"
        table["系统音效 07"] = "システム効果音 07"
        table["系统音效 08"] = "システム効果音 08"
        table["系统音效 09"] = "システム効果音 09"
        table["系统音效 10"] = "システム効果音 10"
        table["系统音效 11"] = "システム効果音 11"
        table["系统音效 12"] = "システム効果音 12"
        table["系统音效 13"] = "システム効果音 13"
        table["系统音效 14"] = "システム効果音 14"
        table["系统音效 15"] = "システム効果音 15"
        table["系统音效 16"] = "システム効果音 16"
        table["系统音效 17"] = "システム効果音 17"
        table["系统音效 18"] = "システム効果音 18"
        table["系统音效 19"] = "システム効果音 19"
        table["系统音效 20"] = "システム効果音 20"
        table["系统音效 21"] = "システム効果音 21"
        table["系统音效 22"] = "システム効果音 22"
        table["系统音效 23"] = "システム効果音 23"
        table["结束本次游戏前询问。确认后返回标题并停止声音。"] = "ゲームを終了する前に確認します。決定するとタイトルに戻り、音声が止まります。"
        table["结束本次阅读"] = "読書を終了"
        table["结束游戏"] = "ゲームを終了"
        table["自动推进"] = "オート再生"
        table["角色音量与配音总音量共同生效。角色没有可用样音时，仍可调整音量。"] = "キャラクターごとの音量と音声全体の音量が両方適用されます。試聴用の音声がないキャラクターも音量を調整できます。"
        table["角色音高"] = "キャラクターの声の高さ"
        table["触控设置说明"] = "タッチ操作設定の説明"
        table["触控说明"] = "タッチ操作の説明"
        table["读取位置"] = "ロード元"
        table["读取已有存档前询问。手动调整后，快速读取也会遵循此项。"] = "セーブデータをロードする前に確認します。手動で設定を変更すると、クイックロードにも適用されます。"
        table["调整共用这个声道的角色音量。点名称试听，单个角色可在「调音」单独调整。"] = "このチャンネルを共有するキャラクターの音量を調整します。名前をタップすると試聴できます。個別の調整は「音声調整」で行えます。"
        table["调整所有角色的配音音量。点名称可试听原声。"] = "全キャラクターの音声音量を調整します。名前をタップすると原音を試聴できます。"
        table["调整环境声和游戏音效。松开滑块后可试听。"] = "環境音とゲームの効果音を調整します。スライダーを離すと試聴できます。"
        table["调整背景音乐的音量。点「试听音乐」可以试听。"] = "BGMの音量を調整します。「BGMを試聴」をタップすると試聴できます。"
        table["调音设置说明"] = "音声調整設定の説明"
        table["调音说明"] = "音声調整の説明"
        table["跳到下一段前询问。途中需要你选择时会停下。"] = "次の区間へ進む前に確認します。途中で選択が必要な場合はそこで止まります。"
        table["跳至下一个重要节点前询问。途中需要你选择时会停下。"] = "次の重要な地点へ進む前に確認します。途中で選択が必要な場合はそこで止まります。"
        table["跳至下一处需要你选择的分支或剧情停顿前询问。"] = "次に選択が必要な分岐または物語の区切りへ進む前に確認します。"
        table["边栏模式优先使用画面外的留白。叠加模式把台词放在画面下方。"] = "サイドバーでは画面外の余白を優先して使います。重ねて表示する場合は画面下部にセリフが表示されます。"
        table["返回回看前页面"] = "バックログを開く前の画面に戻る"
        table["返回标题画面前询问，当前进度仍会自动保存。"] = "タイトル画面に戻る前に確認します。現在の進行状況は自動保存されます。"
        table["返回调用处"] = "元の画面に戻る"
        table["退出回想、返回之前的界面前询问。"] = "回想を終了して前の画面に戻る前に確認します。"
        table["选择「每次询问」可在游戏中自行决定。预设后，只会自动处理这一类二选一。"] = "「毎回選択」を選ぶと、ゲーム中に自分で決められます。あらかじめ設定した場合は、この種類の二択だけが自動で処理されます。"
        table["选择分支"] = "分岐を選択"
        table["选择角色后分别调整日语和中文的音高。试听时使用当前音量、音高和倍速。"] = "キャラクターを選ぶと日本語と中国語の声の高さを別々に調整できます。試聴には現在の音量、声の高さ、再生速度が適用されます。"
        table["选项设置说明"] = "選択肢設定の説明"
        table["选项说明"] = "選択肢の説明"
    }

    private static func addScheme5(_ table: inout [String: String]) {
        table["配音语言"] = "音声言語"
        table["重播当前句"] = "現在のセリフを再生"
        table["重播本句"] = "このセリフを再生"
        table["金属相撞 2"] = "金属の衝突 2"
        table["鉴赏界面"] = "鑑賞画面"
        table["面部"] = "顔"
        table["音量与语音"] = "音量と音声"
        table["预留控件"] = "予備の操作部品"
        table["预览区域"] = "プレビュー欄"
        table["饰环"] = "リング"
        table["高射炮 2"] = "高射砲 2"
    }

    private static func addShared1(_ table: inout [String: String]) {
        table["上一页"] = "前のページ"
        table["上页"] = "前のページ"
        table["下一页"] = "次のページ"
        table["下页"] = "次のページ"
        table["下页，"] = "次のページ、"
        table["中文旁白"] = "中国語ナレーション"
        table["从头开始"] = "はじめから"
        table["倒数提示"] = "カウントダウン表示"
        table["停止试听"] = "試聴を停止"
        table["全部"] = "すべて"
        table["关"] = "オフ"
        table["关闭"] = "閉じる"
        table["写入新存档"] = "新規セーブ"
        table["准备中"] = "準備中"
        table["减少动态效果"] = "視差効果を減らす"
        table["切换作品"] = "作品を切り替える"
        table["删除"] = "削除"
        table["删除存档"] = "セーブデータを削除"
        table["制作人员"] = "スタッフ"
        table["加粗字体"] = "太字"
        table["历史记录"] = "バックログ"
        table["原版回想"] = "原版の回想"
        table["原版声道"] = "原作の音声チャンネル"
        table["原版按键"] = "原作のキー操作"
        table["原版样音"] = "原作のサンプル音声"
        table["取消"] = "キャンセル"
        table["另一个窗口正在保存图片，请稍后再试。"] = "別のウインドウで画像を保存中です。しばらくしてからもう一度お試しください。"
        table["台词"] = "台詞"
        table["回到选项 · "] = "選択肢に戻る · "
        table["回看"] = "バックログ"
        table["图鉴"] = "CG 鑑賞"
        table["场景"] = "シーン"
        table["声音"] = "サウンド"
        table["备注"] = "メモ"
        table["女声音量"] = "女性ボイス音量"
        table["字幕语言"] = "字幕の言語"
        table["存图"] = "画像を保存"
        table["存档"] = "セーブ"
        table["已暂停"] = "一時停止中"
        table["已读台词变色"] = "既読の台詞を色分け"
        table["已选"] = "選択済み"
        table["已选分支变色"] = "選択済みの選択肢を色分け"
        table["年代记"] = "年代記"
        table["开"] = "オン"
        table["当前"] = "現在"
        table["快进"] = "早送り"
        table["快速存档"] = "クイックセーブ"
        table["快速档"] = "クイックセーブ"
        table["快速读档"] = "クイックロード"
        table["播放"] = "再生"
        table["操作帮助"] = "操作ガイド"
        table["改名"] = "名前を変更"
        table["旁白"] = "ナレーション"
        table["有日文稿且符合生成条件的旁白，可在本机补配日语。"] = "日本語の原文があり、生成条件を満たすナレーションは、端末で日本語音声を補えます。"
        table["日语配音"] = "日本語ボイス"
        table["日语旁白"] = "日本語ナレーション"
        table["显字"] = "文字を表示"
        table["显示台词"] = "台詞を表示"
        table["暂停"] = "一時停止"
        table["最近配音"] = "直前の音声"
        table["未选"] = "未選択"
        table["本段结束"] = "このパートはここまでです"
        table["本页备注"] = "このページのメモ"
        table["正在播放"] = "再生中"
        table["没有匹配的章节"] = "該当する章がありません"
        table["版本信息"] = "バージョン情報"
    }

    private static func addShared2(_ table: inout [String: String]) {
        table["男声音量"] = "男性ボイス音量"
        table["画面叠加"] = "画面に重ねる"
        table["画面淡入淡出"] = "画面のフェードイン・フェードアウト"
        table["界面调节"] = "画面調整"
        table["确定"] = "決定"
        table["空白存档"] = "空きスロット"
        table["立即同步"] = "今すぐ同期"
        table["立绘鉴赏"] = "立ち絵鑑賞"
        table["章节"] = "章"
        table["章节目录"] = "章の目次"
        table["简体中文"] = "中国語（簡体字）"
        table["系统音量为零"] = "システム音量はゼロです"
        table["结束本次游戏"] = "ゲームを終了"
        table["继续阅读"] = "続きを読む"
        table["自动"] = "オート"
        table["自动 · "] = "オート · "
        table["自动阅读"] = "オート再生"
        table["菜单"] = "メニュー"
        table["覆盖存档"] = "上書きセーブ"
        table["角色配音"] = "キャラクターボイス"
        table["角色音量"] = "キャラクター別音量"
        table["设置"] = "設定"
        table["试听"] = "試聴"
        table["语音与自动播放倍速"] = "音声とオート再生の速度"
        table["读取"] = "ロード"
        table["读取存档"] = "ロード"
        table["读档"] = "ロード"
        table["资源管理"] = "データ管理"
        table["跟随默认"] = "標準設定に従う"
        table["输入页码…"] = "ページ番号を入力…"
        table["边栏台词"] = "余白に台詞を表示"
        table["返回"] = "戻る"
        table["返回标题"] = "タイトルに戻る"
        table["还原"] = "元に戻す"
        table["追加篇"] = "追加編"
        table["退出回想"] = "回想を終了"
        table["选择后继续快进"] = "選択後も早送りを継続"
        table["选择后继续自动"] = "選択後もオート再生を継続"
        table["配音"] = "音声"
        table["重听"] = "もう一度聴く"
        table["重播"] = "再生"
        table["重播最近配音，"] = "直前の音声を再生、"
        table["重播配音"] = "音声を再生"
        table["重新载入"] = "再読み込み"
        table["重置"] = "リセット"
        table["隐字"] = "文字を隠す"
        table["隐藏"] = "非表示"
        table["静音"] = "ミュート"
        table["音乐鉴赏"] = "音楽鑑賞"
        table["音效"] = "効果音"
    }
}
