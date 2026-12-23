import SwiftUI
import UniformTypeIdentifiers

struct PriceEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var library: PriceLibrary
    let models: [String]
    @State var overrides: [String: ModelRate]
    @State var mappings: [String: String]
    let save: ([String: ModelRate], [String: String]) -> Void

    private enum Mode: String, CaseIterable {
        case automatic = "自动匹配"
        case mapped = "价格库映射"
        case manual = "自定义单价"
    }

    private struct TierDraft: Identifiable, Equatable {
        let id = UUID()
        var threshold = ""
        var fields = ["", "", "", ""]

        var tier: ModelRate.Tier? {
            let values = fields.compactMap { BillingSettings.parseRate($0, allowZero: true) }
            guard let above = Int(threshold), (1...1_000_000_000).contains(above), values.count == 4 else {
                return nil
            }
            let rate = ModelRate(input: values[0], read: values[1], write: values[2], output: values[3])
            return .init(above: above, rate: rate)
        }
    }

    @State private var drafts: [TierDraft] = []
    @State private var initialDrafts: [TierDraft] = []
    @State private var name = ""
    @State private var fields = ["", "", "", ""]
    @State private var original = ["", "", "", ""]
    @State private var mode: Mode = .automatic
    @State private var target: String?
    @State private var showCatalog = false
    @State private var saved = false
    private let labels = ["普通输入", "缓存读取", "缓存写入", "输出"]

    private var numbers: [Double] {
        fields.compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { $0.isFinite && $0 >= 0 && $0 <= 1_000_000 }
    }

    private var tiers: [ModelRate.Tier] {
        drafts.compactMap(\.tier).sorted { $0.above < $1.above }
    }

    private var validTiers: Bool {
        Set(tiers.map(\.above)).count == drafts.count
    }

    private var reference: (name: String, rate: ModelRate)? { library.catalog.match(name) }

    private var displayedRate: ModelRate? {
        switch mode {
        case .automatic: return reference?.rate
        case .mapped: return target.flatMap { library.catalog.rates[$0] }
        case .manual: return overrides[name] ?? library.catalog.rate(for: name, mappings: mappings)
        }
    }

    private var canSave: Bool {
        guard !library.isUpdating, !name.isEmpty else { return false }
        switch mode {
        case .automatic:
            return overrides[name] != nil || mappings[name] != nil
        case .mapped:
            return displayedRate != nil && (mappings[name] != target || overrides[name] != nil)
        case .manual:
            return numbers.count == 4 && validTiers
                && (overrides[name] == nil || fields != original || drafts != initialDrafts)
        }
    }

    private func needsPrice(_ model: String) -> Bool {
        overrides[model] == nil && library.catalog.rate(for: model, mappings: mappings) == nil
    }

    private var sourceDescription: String {
        let catalog = library.catalog
        guard !catalog.rates.isEmpty else { return "未找到离线价格库，请更新或导入。" }
        let stamp = catalog.updatedAt.formatted(date: .abbreviated, time: .shortened)
        switch catalog.source {
        case .bundled: return "随应用附带 · 快照日期 \(stamp)"
        case .github: return "GitHub · 上次更新 \(stamp)"
        case .imported: return "本地 JSON · 上次导入 \(stamp)"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("模型单价").font(.system(size: 21, weight: .bold))
            libraryCard
            if models.isEmpty {
                Text("暂无本机会话用量。可先更新价格库，有用量后再编辑单个模型。")
                    .foregroundStyle(LibraryStyle.muted)
            } else {
                ViewThatFits(in: .vertical) {
                    editor.fixedSize(horizontal: false, vertical: true)
                    ScrollView { editor }
                }
            }
            Divider()
            HStack {
                if saved {
                    Label("已保存", systemImage: "checkmark.circle")
                        .foregroundStyle(LibraryStyle.accent)
                }
                Spacer()
                Button(canSave ? "取消" : "完成") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if !models.isEmpty {
                    Button(mode == .mapped ? "保存映射" : mode == .manual ? "保存自定义价" : "恢复自动匹配") {
                        saveChanges()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
                }
            }
        }
        .padding(24)
        .frame(width: 554)
        .frame(maxHeight: min(730, (NSScreen.main?.visibleFrame.height ?? 850) - 100))
        .background(LibraryStyle.list)
        .foregroundStyle(LibraryStyle.ink)
        .tint(LibraryStyle.accent)
        .onAppear {
            name = models.first(where: needsPrice) ?? models.first ?? ""
            load()
        }
        .onChange(of: models) {
            if !models.contains(name) {
                name = models.first(where: needsPrice) ?? models.first ?? ""
            }
        }
        .onChange(of: name) { load() }
        .onChange(of: mode) {
            saved = false
            if mode == .manual { fill(displayedRate) }
        }
        .onChange(of: target) { saved = false }
        .onChange(of: fields) { saved = false }
        .onChange(of: drafts) { saved = false }
        .onChange(of: library.catalog.updatedAt) {
            if mode == .manual && fields == original && drafts == initialDrafts { fill(displayedRate) }
        }
    }

    private var libraryCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Link("LiteLLM 价格库 ↗", destination: URL(string: "https://github.com/BerriAI/litellm/blob/main/model_prices_and_context_window.json")!)
                            .font(.headline)
                        Text("\(library.catalog.rates.count.formatted()) 条")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(LibraryStyle.muted)
                    }
                    Text(sourceDescription)
                        .font(.caption)
                        .foregroundStyle(LibraryStyle.muted)
                }
                Spacer()
                if library.isUpdating {
                    ProgressView().controlSize(.small)
                    Text("更新中…").font(.callout)
                } else {
                    Button {
                        Task { await library.update() }
                    } label: {
                        Label("从 GitHub 更新", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(ActionStyle(primary: true))
                }
                Menu {
                    Button("导入 LiteLLM JSON…") { importJSON() }
                    Button("恢复随附价格库") { library.restoreBundled() }
                        .disabled(library.catalog.source == .bundled)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }
                .menuIndicator(.hidden)
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(library.isUpdating)
                .help("本地导入或恢复价格库")
            }
            if let message = library.message {
                Label(message, systemImage: library.failed ? "exclamationmark.triangle" : "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(library.failed ? LibraryStyle.gold : LibraryStyle.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("仅在点击更新时下载公开价格表，不上传会话。更新不会覆盖自定义单价或日志费用。")
                .font(.system(size: 11))
                .foregroundStyle(LibraryStyle.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LibraryStyle.paper, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(LibraryStyle.line) }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("本机模型").font(.headline)
                Picker("本机模型", selection: $name) {
                    ForEach(models, id: \.self) { model in
                        let status = needsPrice(model) ? " · 未匹配" : mappings[model] != nil ? " · 已映射" : ""
                        Text(model + status).tag(model)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)
            }
            Picker("计价方式", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if mode == .mapped {
                mappingButton
            } else if mode == .manual {
                Label("手动单价只用于同名模型的历史估算。", systemImage: "pencil")
                    .foregroundStyle(LibraryStyle.muted)
            } else if let reference {
                Label("匹配到 LiteLLM · \(reference.name)", systemImage: "checkmark.circle")
                    .foregroundStyle(LibraryStyle.accent)
                    .lineLimit(2)
            } else {
                Label("未匹配到单价，请在「价格库映射」中选择对应模型。", systemImage: "info.circle")
                    .foregroundStyle(LibraryStyle.gold)
            }
            HStack {
                Text("美元 / 百万 Token").font(.callout.weight(.medium))
                Spacer()
                if mode != .manual {
                    Text("随价格库更新").foregroundStyle(LibraryStyle.muted).font(.caption)
                }
            }
            Grid(horizontalSpacing: 22, verticalSpacing: 12) {
                ForEach(0..<2, id: \.self) { row in
                    GridRow {
                        ForEach(0..<2, id: \.self) { column in
                            let index = row * 2 + column
                            HStack {
                                Text(labels[index]).frame(width: 60, alignment: .leading)
                                if mode == .manual {
                                    TextField("未设置", text: $fields[index])
                                        .textFieldStyle(.roundedBorder)
                                        .monospacedDigit()
                                } else {
                                    Text(formatted(displayedRate)[index])
                                        .monospacedDigit()
                                        .frame(maxWidth: .infinity, alignment: .trailing)
                                        .padding(.horizontal, 10)
                                        .frame(height: 26)
                                        .background(LibraryStyle.paper, in: RoundedRectangle(cornerRadius: 6))
                                }
                            }
                        }
                    }
                }
            }
            tierEditor
            Text("切换方式并保存后会替换之前的规则。仅调整费用估算，不改动模型名和日志金额。")
                .foregroundStyle(LibraryStyle.muted)
                .font(.callout)
        }
    }

    @ViewBuilder
    private var tierEditor: some View {
        let manual = mode == .manual
        let rates = displayedRate?.tiers ?? []
        let count = manual ? drafts.count : rates.count
        if manual || count > 0 {
            HStack {
                Text("长上下文阶梯").font(.callout.weight(.medium))
                Spacer()
                if manual {
                    Button("添加档位") {
                        drafts.append(TierDraft(fields: fields))
                    }
                }
            }
            if count > 0 {
                Text("单次输入（含缓存）超过阈值时，整次按对应档计价。")
                    .font(.caption)
                    .foregroundStyle(LibraryStyle.muted)
                HStack {
                    Text("超过 Token").frame(width: 94, alignment: .leading)
                    ForEach(labels, id: \.self) { label in
                        Text(label).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    if manual { Spacer().frame(width: 22) }
                }
                .font(.caption)
                .foregroundStyle(LibraryStyle.muted)
                ScrollView {
                    VStack(spacing: 6) {
                        if manual {
                            ForEach($drafts) { $draft in
                                HStack {
                                    TextField("如 272000", text: $draft.threshold).frame(width: 94)
                                    ForEach(0..<4, id: \.self) { index in
                                        TextField(labels[index], text: $draft.fields[index])
                                            .multilineTextAlignment(.trailing)
                                    }
                                    Button {
                                        drafts.removeAll { $0.id == draft.id }
                                    } label: {
                                        Image(systemName: "minus.circle")
                                    }
                                    .buttonStyle(.plain)
                                    .frame(width: 22)
                                    .help("移除档位")
                                }
                            }
                        } else {
                            ForEach(rates, id: \.above) { tier in
                                HStack {
                                    Text(tier.above.formatted()).frame(width: 94, alignment: .leading)
                                    let values = formatted(tier.rate)
                                    ForEach(0..<4, id: \.self) { index in
                                        Text(values[index]).frame(maxWidth: .infinity, alignment: .trailing)
                                    }
                                }
                            }
                        }
                    }
                    .monospacedDigit()
                }
                .frame(height: CGFloat(min(3, count)) * (manual ? 30 : 22))
                if manual && !validTiers {
                    Text("阈值须为不重复的正整数，四项单价均须为非负数。")
                        .font(.caption)
                        .foregroundStyle(LibraryStyle.gold)
                }
            }
        }
    }

    private var mappingButton: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { showCatalog = true } label: {
                HStack {
                    Image(systemName: "magnifyingglass")
                    Text(target ?? "搜索并选择价格库模型…")
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Image(systemName: "chevron.down").font(.caption)
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .foregroundStyle(LibraryStyle.accent)
                .background(LibraryStyle.selection, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .disabled(library.isUpdating)
            .popover(isPresented: $showCatalog) {
                CatalogPicker(catalog: library.catalog, model: name, selection: target) { selected in
                    target = selected
                    showCatalog = false
                }
            }
            if name == "未知模型" {
                Text("此名称汇集了未记录型号的请求。映射会影响所有同名记录，建议保留未计价。")
                    .foregroundStyle(LibraryStyle.gold)
                    .font(.callout)
            }
            if target != nil && displayedRate == nil {
                Text("当前价格库已不含该目标，请重新映射或切换为自动匹配。")
                    .foregroundStyle(LibraryStyle.gold)
                    .font(.callout)
            }
        }
    }

    private func importJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.prompt = "导入价格库"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await library.update(from: url) }
    }

    private func saveChanges() {
        guard canSave else { return }
        // 只保存映射目标 ID，不复制目标的数值；更新库后会自动使用新单价。
        overrides[name] = nil
        mappings[name] = nil
        switch mode {
        case .automatic:
            break
        case .mapped:
            mappings[name] = target
        case .manual:
            let values = numbers
            overrides[name] = ModelRate(
                input: values[0], read: values[1], write: values[2], output: values[3],
                tiers: tiers.isEmpty ? nil : tiers
            )
        }
        save(overrides, mappings)
        original = fields
        initialDrafts = drafts
        saved = true
    }

    private func load() {
        saved = false
        target = mappings[name]
        if overrides[name] != nil {
            mode = .manual
        } else if target != nil || reference == nil {
            mode = .mapped
        } else {
            mode = .automatic
        }
        fill(displayedRate)
    }

    private func formatted(_ rate: ModelRate?) -> [String] {
        guard let rate else { return Array(repeating: "—", count: 4) }
        return [rate.input, rate.read, rate.write, rate.output].map { String(format: "%.12g", $0) }
    }

    private func fill(_ rate: ModelRate?) {
        fields = rate == nil ? Array(repeating: "", count: 4) : formatted(rate)
        original = fields
        drafts = (rate?.tiers ?? []).map { TierDraft(threshold: String($0.above), fields: formatted($0.rate)) }
        initialDrafts = drafts
    }
}

private struct CatalogPicker: View {
    let catalog: PriceCatalog
    let model: String
    let selection: String?
    let choose: (String) -> Void
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        let names = catalog.candidates(for: model, query: query)
        VStack(spacing: 10) {
            HStack {
                Image(systemName: "magnifyingglass")
                TextField("搜索型号或服务商，例如 gpt、zai、deepseek", text: $query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit {
                        if let first = names.first { choose(first) }
                    }
                Text("\(names.count)").font(.caption.monospacedDigit())
            }
            .padding(10)
            .background(LibraryStyle.surface, in: RoundedRectangle(cornerRadius: 8))
            HStack {
                Text("价格库模型")
                Spacer()
                Text("输入 / 输出（美元 / 百万 Token）")
            }
            .font(.caption)
            .foregroundStyle(LibraryStyle.muted)
            if names.isEmpty {
                Text("没有找到匹配的模型").frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(names, id: \.self) { key in
                            if let rate = catalog.rates[key] {
                                Button { choose(key) } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "checkmark")
                                            .opacity(selection == key ? 1 : 0)
                                        Text(key).lineLimit(1).truncationMode(.middle)
                                        Spacer()
                                        Text(String(format: "%.6g / %.6g", rate.input, rate.output))
                                            .font(.caption.monospacedDigit())
                                            .fixedSize()
                                    }
                                    .padding(.horizontal, 8)
                                    .frame(height: 32)
                                    .contentShape(Rectangle())
                                    .background(selection == key ? LibraryStyle.selection : .clear, in: RoundedRectangle(cornerRadius: 6))
                                }
                                .buttonStyle(QuietButtonStyle())
                                .help(key)
                            }
                        }
                    }
                }
                .id(query)
            }
        }
        .padding(14)
        .frame(width: 478, height: 358)
        .onAppear { focused = true }
    }
}
