import SwiftUI
import UniformTypeIdentifiers

// MARK: - モデル（Web版と共通のJSON形式）
//
// {"app":"temporary-lab","kind":"gacha","version":1,"exportedAt":"...",
//  "records":[{"id","date":"yyyy-MM-dd","game":"genshin|starrail|zzz",
//              "banner":"char|weapon|standard","name","rarity":"top|second",
//              "pulls","lost","memo","sample","createdAt"}],
//  "counters":{"genshin:char":0, ...}}  // 作品×バナーの9キー

struct GachaRecord: Identifiable, Codable, Sendable {
    var id: String = UUID().uuidString
    var date: String           // yyyy-MM-dd
    var game: String           // genshin / starrail / zzz
    var banner: String         // char / weapon / standard
    var name: String
    var rarity: String         // top / second
    var pulls: Int             // そのレアリティが出るまでの連数
    var lost: Bool             // すり抜け（限定・最高レアのみ）
    var memo: String = ""
    var sample: Bool = false
    var createdAt: Double = Date().timeIntervalSince1970 * 1000

    var dateValue: Date {
        Format.dayKey.date(from: date) ?? .distantPast
    }
}

extension GachaRecord {
    private enum CodingKeys: String, CodingKey {
        case id, date, game, banner, name, rarity, pulls, lost, memo, sample, createdAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        date = try c.decode(String.self, forKey: .date)
        game = try c.decode(String.self, forKey: .game)
        banner = try c.decode(String.self, forKey: .banner)
        name = try c.decode(String.self, forKey: .name)
        rarity = try c.decode(String.self, forKey: .rarity)
        pulls = try c.decode(Int.self, forKey: .pulls)
        lost = try c.decodeIfPresent(Bool.self, forKey: .lost) ?? false
        memo = try c.decodeIfPresent(String.self, forKey: .memo) ?? ""
        sample = try c.decodeIfPresent(Bool.self, forKey: .sample) ?? false
        createdAt = try c.decodeIfPresent(Double.self, forKey: .createdAt) ?? 0
    }
}

struct GachaData: Codable, Sendable {
    var app: String = "temporary-lab"
    var kind: String = "gacha"
    var version: Int = 1
    var exportedAt: String? = nil
    var records: [GachaRecord] = []
    var counters: [String: Int] = GachaData.emptyCounters

    static var emptyCounters: [String: Int] {
        var result: [String: Int] = [:]
        for game in GachaGame.allCases {
            for banner in GachaBanner.allCases {
                result["\(game.rawValue):\(banner.rawValue)"] = 0
            }
        }
        return result
    }
}

extension GachaData {
    private enum CodingKeys: String, CodingKey {
        case app, kind, version, exportedAt, records, counters
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = try c.decodeIfPresent(String.self, forKey: .app) ?? "temporary-lab"
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "gacha"
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        exportedAt = try c.decodeIfPresent(String.self, forKey: .exportedAt)
        records = try c.decodeIfPresent([GachaRecord].self, forKey: .records) ?? []
        // 欠けたキーは0で補い、範囲外の値は丸める（Web版の読み込みと同じ扱い）
        var merged = GachaData.emptyCounters
        if let raw = try c.decodeIfPresent([String: Int].self, forKey: .counters) {
            for key in merged.keys {
                if let value = raw[key] {
                    merged[key] = min(999, max(0, value))
                }
            }
        }
        counters = merged
    }
}

enum GachaGame: String, CaseIterable {
    case genshin, starrail, zzz

    var label: String {
        switch self {
        case .genshin: return "原神"
        case .starrail: return "崩壊：スターレイル"
        case .zzz: return "ゼンレスゾーンゼロ"
        }
    }

    var shortLabel: String {
        switch self {
        case .genshin: return "原神"
        case .starrail: return "スターレイル"
        case .zzz: return "ゼンゼロ"
        }
    }

    var weaponLabel: String {
        switch self {
        case .genshin: return "限定武器"
        case .starrail: return "限定光円錐"
        case .zzz: return "限定音動機"
        }
    }

    var topLabel: String { self == .zzz ? "S級" : "★5" }
    var secondLabel: String { self == .zzz ? "A級" : "★4" }
}

enum GachaBanner: String, CaseIterable {
    case char, weapon, standard

    func label(for game: GachaGame) -> String {
        switch self {
        case .char: return "限定キャラ"
        case .weapon: return game.weaponLabel
        case .standard: return "恒常"
        }
    }
}

@MainActor
final class GachaStore: ObservableObject {
    @Published var data: GachaData {
        didSet { DocStore.save(data, to: "gacha.json") }
    }

    init() {
        data = DocStore.load(GachaData.self, from: "gacha.json") ?? GachaData()
        sortRecords()
    }

    private func sortRecords() {
        data.records.sort {
            $0.date != $1.date ? $0.date > $1.date : $0.createdAt > $1.createdAt
        }
    }

    func counter(game: GachaGame, banner: GachaBanner) -> Int {
        data.counters["\(game.rawValue):\(banner.rawValue)"] ?? 0
    }

    func setCounter(_ value: Int, game: GachaGame, banner: GachaBanner) {
        data.counters["\(game.rawValue):\(banner.rawValue)"] = min(999, max(0, value))
    }

    /// 記録を追加し、Web版と同じ規則でカウンタを更新する。
    /// 最高レアで0に戻し、それ以外は引いた連数を足す。
    func add(_ record: GachaRecord) {
        data.records.append(record)
        sortRecords()
        guard let game = GachaGame(rawValue: record.game),
              let banner = GachaBanner(rawValue: record.banner) else { return }
        if record.rarity == "top" {
            setCounter(0, game: game, banner: banner)
        } else {
            setCounter(counter(game: game, banner: banner) + record.pulls,
                       game: game, banner: banner)
        }
    }

    /// 編集ではカウンタを自動変更しない（Web版と同じ）。
    func update(_ record: GachaRecord) {
        guard let index = data.records.firstIndex(where: { $0.id == record.id }) else { return }
        data.records[index] = record
        sortRecords()
    }

    func delete(ids: Set<String>) {
        data.records.removeAll { ids.contains($0.id) }
    }

    /// 読み込みはWeb版と同じく現在の記録と置き換える。
    func replace(with other: GachaData) {
        data = other
        sortRecords()
    }

    /// 直近の最高レアがすり抜けなら、次は確定。
    func isGuaranteedNext(game: GachaGame, banner: GachaBanner) -> Bool {
        guard banner != .standard else { return false }
        let tops = data.records
            .filter { $0.game == game.rawValue && $0.banner == banner.rawValue && $0.rarity == "top" }
            .sorted { $0.date != $1.date ? $0.date < $1.date : $0.createdAt < $1.createdAt }
        return tops.last?.lost == true
    }
}

// MARK: - 画面

struct GachaView: View {
    @EnvironmentObject private var store: GachaStore
    @State private var filter: GachaGame? = nil
    @State private var showingAdd = false
    @State private var editing: GachaRecord? = nil
    @State private var shareItem: ShareItem? = nil
    @State private var showingImporter = false
    @State private var pendingImport: GachaData? = nil
    @State private var message: String? = nil

    private var visibleRecords: [GachaRecord] {
        guard let filter else { return store.data.records }
        return store.data.records.filter { $0.game == filter.rawValue }
    }

    private var visibleGames: [GachaGame] {
        filter.map { [$0] } ?? GachaGame.allCases
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("作品", selection: $filter) {
                        Text("すべて").tag(GachaGame?.none)
                        ForEach(GachaGame.allCases, id: \.self) { game in
                            Text(game.shortLabel).tag(GachaGame?.some(game))
                        }
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                Section("天井カウンタ") {
                    ForEach(visibleGames, id: \.self) { game in
                        ForEach(GachaBanner.allCases, id: \.self) { banner in
                            counterRow(game: game, banner: banner)
                        }
                    }
                }

                if visibleRecords.contains(where: { $0.rarity == "top" }) {
                    Section("集計") {
                        statsRows
                    }
                }

                Section("履歴") {
                    if visibleRecords.isEmpty {
                        Text("まだ記録がありません。下の「記録する」から追加できます。")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(visibleRecords) { record in
                        Button {
                            editing = record
                        } label: {
                            recordRow(record)
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { offsets in
                        let ids = Set(offsets.map { visibleRecords[$0].id })
                        store.delete(ids: ids)
                    }
                }

                Section {
                    Text("非公式の個人メモです。各作品の権利者とは関係ありません。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.pageBackground)
            .navigationTitle("ガチャ履歴メモ")
            .toolbar {
                ToolbarItem(placement: .secondaryAction) {
                    Menu {
                        Button {
                            exportJSON()
                        } label: {
                            Label("JSON書き出し", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            showingImporter = true
                        } label: {
                            Label("JSON読み込み", systemImage: "square.and.arrow.down")
                        }
                    } label: {
                        Label("入出力", systemImage: "ellipsis.circle")
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    showingAdd = true
                } label: {
                    Label("記録する", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .primaryButton()
                .padding(.horizontal, Theme.spaceL)
                .padding(.bottom, Theme.spaceS)
            }
            .sheet(isPresented: $showingAdd) {
                GachaEditView(record: nil, store: store) { record in
                    store.add(record)
                }
            }
            .sheet(item: $editing) { record in
                GachaEditView(record: record, store: store) { updated in
                    store.update(updated)
                }
            }
            .sheet(item: $shareItem) { item in
                ShareSheet(items: [item.url])
            }
            .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
                importJSON(result)
            }
            .alert("読み込みの確認", isPresented: Binding(
                get: { pendingImport != nil },
                set: { if !$0 { pendingImport = nil } }
            )) {
                Button("置き換える", role: .destructive) {
                    if let pendingImport {
                        store.replace(with: pendingImport)
                        message = "\(pendingImport.records.count)件を取り込みました。"
                    }
                    pendingImport = nil
                }
                Button("キャンセル", role: .cancel) { pendingImport = nil }
            } message: {
                Text("現在の記録とカウンタを、読み込むJSONの内容で置き換えます。")
            }
            .alert("お知らせ", isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(message ?? "")
            }
        }
    }

    private func counterRow(game: GachaGame, banner: GachaBanner) -> some View {
        let value = store.counter(game: game, banner: banner)
        let guaranteed = store.isGuaranteedNext(game: game, banner: banner)
        return HStack(spacing: Theme.spaceM) {
            VStack(alignment: .leading, spacing: 2) {
                Text(filter == nil ? "\(game.shortLabel)・\(banner.label(for: game))"
                                    : banner.label(for: game))
                    .font(.subheadline.weight(.medium))
                if guaranteed {
                    Text("次は確定")
                        .font(.caption)
                        .foregroundStyle(Theme.accent)
                }
            }
            Spacer()
            Text("\(value)連目")
                .font(.subheadline)
                .monospacedDigit()
            Button("+1") {
                store.setCounter(value + 1, game: game, banner: banner)
            }
            .buttonStyle(.bordered)
            Button("+10") {
                store.setCounter(value + 10, game: game, banner: banner)
            }
            .buttonStyle(.bordered)
            Menu {
                Button("0に戻す", role: .destructive) {
                    store.setCounter(0, game: game, banner: banner)
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("カウンタの操作")
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var statsRows: some View {
        let tops = visibleRecords.filter { $0.rarity == "top" }
        let limited = tops.filter { $0.banner != GachaBanner.standard.rawValue }
        let pulls = tops.map(\.pulls)
        let average = pulls.isEmpty ? 0
            : Double(pulls.reduce(0, +)) / Double(pulls.count)
        let lostCount = limited.filter(\.lost).count
        InfoRow(label: "最高レアの記録", value: "\(tops.count)件")
        InfoRow(label: "平均連数", value: String(format: "%.1f連", average))
        if let minPulls = pulls.min(), let maxPulls = pulls.max() {
            InfoRow(label: "最速 / 最遅", value: "\(minPulls)連 / \(maxPulls)連")
        }
        if !limited.isEmpty {
            InfoRow(label: "すり抜け",
                    value: "\(lostCount)回（\(Format.percent(Double(lostCount) / Double(limited.count)))）")
        }
    }

    private func recordRow(_ record: GachaRecord) -> some View {
        let game = GachaGame(rawValue: record.game)
        let banner = GachaBanner(rawValue: record.banner)
        let rarityLabel = record.rarity == "top" ? game?.topLabel : game?.secondLabel
        return VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(record.name).font(.subheadline.weight(.medium))
                if let rarityLabel {
                    Text(rarityLabel)
                        .font(.caption)
                        .foregroundStyle(record.rarity == "top" ? Theme.accent : .secondary)
                }
                if record.lost {
                    Text("すり抜け")
                        .font(.caption2)
                        .foregroundStyle(Theme.accent)
                }
                Spacer()
                Text("\(record.pulls)連")
                    .font(.subheadline)
                    .monospacedDigit()
            }
            Text("\(Format.dateOnly.string(from: record.dateValue)) ・ \(game?.shortLabel ?? record.game)"
                 + " ・ \(banner?.label(for: game ?? .genshin) ?? record.banner)"
                 + (record.memo.isEmpty ? "" : " ・ \(record.memo)"))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private func exportJSON() {
        var out = store.data
        out.exportedAt = ISO8601DateFormatter().string(from: Date())
        guard let data = DocStore.encodeJSON(out),
              let url = DocStore.tempFile(name: "gacha-history.json", data: data) else { return }
        shareItem = ShareItem(url: url)
    }

    private func importJSON(_ result: Result<URL, Error>) {
        switch result {
        case .success(let url):
            do {
                let data = try readScopedData(url)
                pendingImport = try GachaImport.decode(data)
            } catch {
                message = "読み込めませんでした: \(error.localizedDescription)"
            }
        case .failure(let error):
            message = error.localizedDescription
        }
    }
}

// MARK: - 読み込み（Web版形式＋統合版の旧形式フォールバック）

enum GachaImport {
    static func decode(_ data: Data) throws -> GachaData {
        if let decoded = try? JSONDecoder().decode(GachaData.self, from: data),
           decoded.kind == "gacha" {
            return decoded
        }
        // 統合版（仮設工房）で書き出した旧形式も取り込めるようにする
        let legacy = try JSONDecoder().decode(LegacyGachaData.self, from: data)
        return legacy.converted()
    }

    private struct LegacyGachaData: Decodable {
        struct LegacyRecord: Decodable {
            var id: String?
            var date: String
            var game: String
            var bannerType: String
            var name: String
            var pulls: Int
            var lostFiftyFifty: Bool
            var note: String
        }
        struct LegacyCounter: Decodable {
            var pity: Int
            var guaranteed: Bool
        }
        var records: [LegacyRecord]
        var counters: [String: LegacyCounter]

        func converted() -> GachaData {
            var result = GachaData()
            result.records = records.map { old in
                let game = old.game == "hsr" ? "starrail" : old.game
                let banner: String
                if old.bannerType.contains("武器") || old.bannerType.contains("光円錐")
                    || old.bannerType.contains("音動機") {
                    banner = "weapon"
                } else if old.bannerType.contains("常設") || old.bannerType.contains("恒常") {
                    banner = "standard"
                } else {
                    banner = "char"
                }
                let day: String
                if let date = ISO8601DateFormatter().date(from: old.date) {
                    day = Format.dayKey.string(from: date)
                } else {
                    day = String(old.date.prefix(10))
                }
                return GachaRecord(
                    id: old.id ?? UUID().uuidString,
                    date: day,
                    game: game,
                    banner: banner,
                    name: old.name,
                    rarity: "top",
                    pulls: old.pulls,
                    lost: banner == "standard" ? false : old.lostFiftyFifty,
                    memo: old.note,
                    sample: false,
                    createdAt: 0
                )
            }
            for (key, counter) in counters {
                let game = key == "hsr" ? "starrail" : key
                result.counters["\(game):char"] = min(999, max(0, counter.pity))
            }
            return result
        }
    }
}

// MARK: - 追加・編集フォーム

struct GachaEditView: View {
    @Environment(\.dismiss) private var dismiss
    let record: GachaRecord?
    let store: GachaStore
    let onSave: (GachaRecord) -> Void

    @State private var game: GachaGame
    @State private var banner: GachaBanner
    @State private var rarityTop: Bool
    @State private var date: Date
    @State private var name: String
    @State private var pulls: Int
    @State private var lost: Bool
    @State private var memo: String

    init(record: GachaRecord?, store: GachaStore, onSave: @escaping (GachaRecord) -> Void) {
        self.record = record
        self.store = store
        self.onSave = onSave
        let game = record.flatMap { GachaGame(rawValue: $0.game) } ?? .genshin
        _game = State(initialValue: game)
        _banner = State(initialValue: record.flatMap { GachaBanner(rawValue: $0.banner) } ?? .char)
        _rarityTop = State(initialValue: record?.rarity != "second")
        _date = State(initialValue: record?.dateValue ?? Date())
        _name = State(initialValue: record?.name ?? "")
        _pulls = State(initialValue: record?.pulls
                       ?? max(1, store.counter(game: game, banner: .char)))
        _lost = State(initialValue: record?.lost ?? false)
        _memo = State(initialValue: record?.memo ?? "")
    }

    private var canLose: Bool {
        rarityTop && banner != .standard
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("作品", selection: $game) {
                        ForEach(GachaGame.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    Picker("バナー種別", selection: $banner) {
                        ForEach(GachaBanner.allCases, id: \.self) {
                            Text($0.label(for: game)).tag($0)
                        }
                    }
                    Picker("レアリティ", selection: $rarityTop) {
                        Text(game.topLabel).tag(true)
                        Text(game.secondLabel).tag(false)
                    }
                    .pickerStyle(.segmented)
                    DatePicker("日付", selection: $date, displayedComponents: .date)
                }
                Section {
                    TextField("名前（キャラ・武器など）", text: $name)
                    Stepper(value: $pulls, in: 1...999) {
                        HStack {
                            Text("出るまでの連数")
                            Spacer()
                            Text("\(pulls)連").monospacedDigit()
                        }
                    }
                    if record == nil {
                        Button("現在のカウンタから入れる") {
                            pulls = max(1, store.counter(game: game, banner: banner))
                        }
                        .font(.subheadline)
                    }
                    Toggle("すり抜けた", isOn: $lost)
                        .tint(Theme.accent)
                        .disabled(!canLose)
                    TextField("メモ", text: $memo)
                }
                if record != nil {
                    Section {
                        Text("編集しても天井カウンタは自動で変わりません。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(record == nil ? "記録する" : "記録を編集")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("キャンセル") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        onSave(GachaRecord(
                            id: record?.id ?? UUID().uuidString,
                            date: Format.dayKey.string(from: date),
                            game: game.rawValue,
                            banner: banner.rawValue,
                            name: name.trimmingCharacters(in: .whitespaces),
                            rarity: rarityTop ? "top" : "second",
                            pulls: pulls,
                            lost: canLose ? lost : false,
                            memo: memo.trimmingCharacters(in: .whitespaces),
                            sample: record?.sample ?? false,
                            createdAt: record?.createdAt
                                ?? Date().timeIntervalSince1970 * 1000
                        ))
                        dismiss()
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
