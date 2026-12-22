import AppKit
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var state

    var body: some View {
        TabView(selection: Bindable(state).settingsTab) {
            GeneralSettingsTab()
                .tabItem { Label("通用", systemImage: "gear") }
                .tag(SettingsTab.general)
            ShortcutsSettingsTab()
                .tabItem { Label("快捷键", systemImage: "keyboard") }
                .tag(SettingsTab.shortcuts)
            ModelsSettingsTab()
                .tabItem { Label("模型", systemImage: "cpu") }
                .tag(SettingsTab.models)
            AccountsSettingsTab()
                .tabItem { Label("账号", systemImage: "person.crop.circle") }
                .tag(SettingsTab.accounts)
            PrivacySettingsTab()
                .tabItem { Label("权限", systemImage: "lock.shield") }
                .tag(SettingsTab.privacy)
        }
        .frame(minWidth: 520, idealWidth: 580, minHeight: 380, idealHeight: 460)
    }
}

private struct GeneralSettingsTab: View {
    @Environment(AppState.self) private var state
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            if state.daemonConnected, state.models.isEmpty, state.modelName.isEmpty {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "person.crop.circle.badge.exclamationmark")
                            .foregroundStyle(.orange)
                        Text("尚未登录模型供应商，翻译与 OCR 精修需先配置账号。")
                            .font(.callout)
                        Spacer()
                        Button("前往「账号」登录…") {
                            state.settingsTab = .accounts
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }
            Section("翻译与外观") {
                Picker("目标语言", selection: Bindable(state).targetLang) {
                    ForEach(TargetLang.allCases) { lang in
                        Text(lang.title).tag(lang)
                    }
                }
                .onChange(of: state.targetLang) { _, _ in
                    state.persist()
                }
                Picker("面板字号", selection: Bindable(state).panelFontScale) {
                    ForEach(PanelFontScale.allCases) { scale in
                        Text(scale.title).tag(scale)
                    }
                }
                .onChange(of: state.panelFontScale) { _, _ in
                    state.persist()
                }
                Toggle("智能词典双向高亮与悬停释义", isOn: Bindable(state).enableDictionaryHighlight)
                    .onChange(of: state.enableDictionaryHighlight) { _, _ in
                        state.persist()
                    }
                Toggle("阅读上下文感知（应用 / 窗口标题 / 选区前后文）", isOn: Bindable(state).enableContextAwareness)
                    .onChange(of: state.enableContextAwareness) { _, _ in
                        state.persist()
                    }
                Toggle("静默 OCR 用模型精修", isOn: Bindable(state).enhanceSilentOCR)
                    .onChange(of: state.enhanceSilentOCR) { _, _ in
                        state.persist()
                    }
            }
            Section("剪贴板") {
                Toggle("记录复制历史", isOn: Binding(get: { state.clipboardHistory.enabled }, set: { state.clipboardHistory.setEnabled($0) }))
                Toggle("选中记录后直接粘贴到原窗口（⇧↵ 仅复制）", isOn: Binding(get: { state.clipboardHistory.autoPaste }, set: { state.clipboardHistory.setAutoPaste($0) }))
                Picker("保留记录", selection: Binding(get: { state.clipboardHistory.limit }, set: { state.clipboardHistory.setLimit($0) })) {
                    Text("100 条").tag(100); Text("500 条").tag(500); Text("1000 条").tag(1000)
                }
                Text(state.clipboardHistory.status + " · " + state.chord(for: .clipboardHistory).display + " 唤起")
                    .font(.caption).foregroundStyle(.secondary)
                Text("文字、富文本和图片仅加密保存在本机。终端与密码框会自动降级为仅复制。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("清空剪贴板历史") { Task { await state.clipboardHistory.clear() } }
                    Spacer()
                    Button("打开剪贴板历史") { state.showClipboardHistory() }
                }
            }
            Section("知识库（llm-wiki）") {
                if state.activeWikiRoots.isEmpty {
                    Text("尚未挂载本地 llm-wiki 或 Markdown 笔记目录。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.activeWikiRoots, id: \.self) { root in
                        let isDefault = root == state.effectiveDefaultWikiRoot
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text((root as NSString).lastPathComponent)
                                        .font(.system(size: 12.5, weight: .medium))
                                    if isDefault {
                                        Text("默认写入库")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(Color.accentColor)
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1.5)
                                            .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                                    }
                                }
                                Text(root)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            if !isDefault {
                                Button("设为默认") {
                                    state.setDefaultWiki(root)
                                }
                                .controlSize(.small)
                            }
                            Button(role: .destructive) {
                                state.removeWikiRoot(root)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .help("移除此目录")
                        }
                    }
                }
                HStack {
                    Button("添加 Wiki / 笔记目录…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.allowsMultipleSelection = true
                        panel.title = "选择 llm-wiki 或 Markdown 笔记目录"
                        if panel.runModal() == .OK {
                            for url in panel.urls {
                                state.addWikiRoot(url.path)
                            }
                        }
                    }
                    Spacer()
                }
                Text("首轮翻译自动对齐库内术语；追问支持跨库检索与引用溯源；点「记入 Wiki」将自动合并或新建词条到默认写入库并更新 index.md 与 log.md。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("开机自启") {
                Toggle("登录时启动琉璃", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                if SMAppService.mainApp.status == .notFound {
                    Text("把 琉璃.app 放到「应用程序」后再开启开机自启。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("版本与更新") {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("琉璃 Liuli v\(state.updater.currentVersionString)")
                            .font(.system(size: 12.5, weight: .medium))
                        Text(state.updater.statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if state.updater.isBusy {
                        ProgressView().controlSize(.small)
                    }
                    Button("检查更新") {
                        Task { await state.updater.checkForUpdates() }
                    }
                    .disabled(state.updater.isBusy)
                    if state.updater.availableRelease != nil {
                        Button("立即下载并更新") {
                            Task { await state.updater.installUpdate() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(state.updater.isBusy)
                    }
                }
                if state.updater.phase == .downloading {
                    ProgressView(value: min(1.0, max(0.0, state.updater.downloadProgress)))
                        .progressViewStyle(.linear)
                }
                if let release = state.updater.availableRelease, !release.notesSummary.isEmpty {
                    Text(release.notesSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if state.updater.availableRelease != nil {
                    Button("查看 GitHub Release 说明 →") {
                        state.updater.openReleasePage()
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
                Text("升级包将经过 SHA-256 严格校验，并自动使用本机持久化 Liuli Developer 证书重签，跨版本保留辅助功能与屏幕录制权限。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }
}

private struct ShortcutsSettingsTab: View {
    var body: some View {
        Form {
            Section("快捷键") {
                ForEach(HotKeyAction.allCases) { action in
                    HotKeyRecorderRow(action: action)
                }
                LabeledContent("关闭面板") {
                    Text("Esc").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }
}

private struct ModelsSettingsTab: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Form {
            Section("当前模型") {
                HStack {
                    Button("刷新模型列表") {
                        Task { await state.refreshCatalog() }
                    }
                    .disabled(state.isRefreshingModels)
                    if state.isRefreshingModels {
                        ProgressView().controlSize(.small)
                    }
                }
                if !state.modelCatalogMessage.isEmpty {
                    Text(state.modelCatalogMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if state.models.isEmpty {
                    Text("先到「账号」登录一个供应商。")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("模型", selection: Binding(
                        get: { state.selectedModelID },
                        set: { id in Task { await state.applyModel(id) } }
                    )) {
                        ForEach(state.models, id: \.qualifiedID) { model in
                            Text("\(model.provider) / \(model.name)\(model.vision ? " · 视觉" : "")")
                                .tag(model.qualifiedID)
                        }
                    }
                }
                LabeledContent("状态") {
                    Text(state.status)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .formStyle(.grouped)
        .padding(8)
        .task { await state.refreshHealth() }
    }
}

private struct AccountsSettingsTab: View {
    @Environment(AppState.self) private var state
    @State private var loginProviderID: String?
    @State private var keyDraft = ""
    @State private var providerQuery = ""
    @State private var showAllProviders = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if state.isLoggingIn || !state.loginMessage.isEmpty || state.loginPrompt != nil {
                loginBanner
            } else {
                Text("ChatGPT 订阅请登录 OpenAI Codex；Gemini Ultra 订阅请登录 Google AI Ultra plan；API Key 请选对应供应商。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                TextField("搜索供应商", text: $providerQuery)
                    .textFieldStyle(.roundedBorder)
                Toggle("全部", isOn: $showAllProviders)
                    .toggleStyle(.checkbox)
                    .fixedSize()
            }

            List(visibleProviders) { provider in
                providerRow(provider)
                    .listRowInsets(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 8))
            }
            .listStyle(.inset)
            .frame(maxHeight: .infinity)
        }
        .padding(16)
        .task { await state.refreshCatalog() }
        .onChange(of: loginProviderID) { _, _ in keyDraft = "" }
        .onChange(of: state.isLoggingIn) { _, active in
            if active { loginProviderID = nil; keyDraft = "" }
        }
        .onDisappear { loginProviderID = nil; keyDraft = "" }
    }

    @ViewBuilder
    private var loginBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(state.loginMessage.isEmpty ? "正在登录…" : state.loginMessage)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if !state.loginURL.isEmpty, let url = URL(string: state.loginURL) {
                HStack {
                    Button("打开登录页") {
                        NSWorkspace.shared.open(url)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    Text(state.loginURL)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            if !state.loginLinks.isEmpty {
                HStack(spacing: 8) {
                    ForEach(state.loginLinks) { link in
                        if let url = URL(string: link.url) {
                            Button(link.label) {
                                NSWorkspace.shared.open(url)
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                    }
                }
            }
            if let prompt = state.loginPrompt {
                promptRow(prompt)
            }
            if state.isLoggingIn {
                Button("取消登录", action: state.cancelLogin)
                    .controlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    @ViewBuilder
    private func providerRow(_ provider: ProviderInfo) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.name)
                    .lineLimit(1)
                Text(provider.configured ? (provider.source ?? "已登录") : "未登录")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if provider.configured {
                Button("重新登录") { startLogin(provider) }
                    .controlSize(.small)
                Button("退出") {
                    Task { await state.logout(providerId: provider.id) }
                }
                .controlSize(.small)
            } else {
                if provider.authTypes.contains(.apiKey) {
                    Button("API Key") {
                        loginProviderID = provider.id
                    }
                    .controlSize(.small)
                }
                if provider.authTypes.contains(.oauth) {
                    Button(shortLoginLabel(provider)) {
                        state.login(providerId: provider.id, type: .oauth)
                    }
                    .controlSize(.small)
                }
            }
        }
        if loginProviderID == provider.id {
            SecureField("API Key", text: $keyDraft)
            HStack {
                Button("登录") {
                    state.login(providerId: provider.id, type: .apiKey, apiKey: keyDraft)
                    loginProviderID = nil
                }
                .disabled(keyDraft.isEmpty)
                Button("取消") {
                    loginProviderID = nil
                    keyDraft = ""
                }
            }
        }
    }

    @ViewBuilder
    private func promptRow(_ prompt: LoginPrompt) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(prompt.message)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            if prompt.type == "select" {
                ForEach(prompt.options) { option in
                    Button(option.label) {
                        state.answerLogin(option.id)
                    }
                    .controlSize(.small)
                }
            } else if prompt.type == "secret" {
                SecureField(prompt.placeholder ?? "", text: Bindable(state).promptDraft)
                Button("继续") { state.answerLogin(state.promptDraft) }
                    .controlSize(.small)
            } else {
                TextField(prompt.placeholder ?? "授权码或回调 URL", text: Bindable(state).promptDraft)
                Button("继续") { state.answerLogin(state.promptDraft) }
                    .controlSize(.small)
            }
        }
    }

    private func shortLoginLabel(_ provider: ProviderInfo) -> String {
        if provider.id == "openai-codex" { return "浏览器登录" }
        if provider.id == "google-ai-ultra" { return "Google 登录" }
        return provider.loginLabel ?? "浏览器登录"
    }

    private var visibleProviders: [ProviderInfo] {
        let popular = [
            "openai-codex", "google-ai-ultra", "openai", "anthropic", "xai", "google", "openrouter", "deepseek",
        ]
        let query = providerQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = query.isEmpty
            ? state.providers
            : state.providers.filter {
                $0.name.lowercased().contains(query) || $0.id.lowercased().contains(query)
            }
        let narrowed = (showAllProviders || !query.isEmpty)
            ? filtered
            : filtered.filter { $0.configured || popular.contains($0.id) }
        return narrowed.sorted { a, b in
            if a.configured != b.configured { return a.configured }
            let ia = popular.firstIndex(of: a.id) ?? 99
            let ib = popular.firstIndex(of: b.id) ?? 99
            if ia != ib { return ia < ib }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    private func startLogin(_ provider: ProviderInfo) {
        if provider.authTypes.contains(.oauth) {
            state.login(providerId: provider.id, type: .oauth)
            return
        }
        loginProviderID = provider.id
    }
}

private struct PrivacySettingsTab: View {
    @Environment(AppState.self) private var state

    var body: some View {
        Form {
            Section("权限") {
                LabeledContent("辅助功能") {
                    Text(state.accessibilityTrusted ? "已授权" : "未授权")
                        .foregroundStyle(state.accessibilityTrusted ? .green : .orange)
                }
                HStack {
                    Button("打开辅助功能设置…", action: Permissions.openAccessibilitySettings)
                    if !state.accessibilityTrusted {
                        Button("重置并重新申请") {
                            state.resetAndPromptAccessibility()
                        }
                    }
                }
                LabeledContent("屏幕录制") {
                    Text(state.screenRecordingTrusted ? "已授权" : "未授权（授权后需重启）")
                        .foregroundStyle(state.screenRecordingTrusted ? .green : .orange)
                }
                HStack {
                    Button("打开屏幕录制设置…", action: Permissions.openScreenRecordingSettings)
                    if !state.screenRecordingTrusted {
                        Button("重置并重新申请") {
                            state.resetAndOpenScreenRecording()
                        }
                    }
                }
                Button("重启琉璃使权限生效") {
                    state.relaunch()
                }
            }
            Section("说明") {
                Text("当前运行路径：\(Permissions.bundlePath)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text("• macOS 26 / 27 及更新系统：点击「打开辅助功能设置…」后会跳转至「隐私与安全 → 系统与 App 保护覆盖」。若列表为空，请点击左下角「+」→ 在「最近请求」中选择「琉璃 (Liuli)」→ 依次确认权限说明卡片并输入系统密码，此处即会自动变为「已授权」。\n• macOS 14 / 15：在「隐私与安全性 → 辅助功能」列表中开启「琉璃」开关即可。\n• 若更新版本或移动应用路径后仍显示「未授权」，请点击上方「重置并重新申请」，或在系统设置中选中「琉璃」点「-」移除后重新添加。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("历史") {
                Button("清空翻译历史") {
                    state.clearHistory()
                }
            }
        }
        .formStyle(.grouped)
        .padding(8)
        .onAppear { state.refreshPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state.refreshPermissions()
        }
        .task {
            while !Task.isCancelled {
                state.refreshPermissions()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
