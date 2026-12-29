import SwiftUI
import AppKit

struct SourcesView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.luminoPalette) private var palette
    @Environment(\.luminoReduceTransparency) private var reduceTransparency

    @State private var showAddSheet = false
    @State private var editingServer: EmbyServer?
    @State private var removal: EmbyServer?
    @State private var latencyMap: [String: String] = [:]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("媒体源")
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(palette.foreground)
                    Text("管理你的 Emby / Jellyfin 服务器、备用线路以及本地文件")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                Button {
                    let panel = NSOpenPanel()
                    panel.allowsMultipleSelection = true
                    panel.canChooseDirectories = false
                    if panel.runModal() == .OK {
                        store.playLocalFiles(panel.urls)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                        Text("打开本地视频")
                    }
                }
                .buttonStyle(LuminoGlassButtonStyle(compact: true))

                Button {
                    editingServer = nil
                    showAddSheet = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                        Text("添加 Emby 服务器")
                    }
                }
                .buttonStyle(LuminoPrimaryButtonStyle(compact: true))
            }
            .padding(.horizontal, 26)
            .padding(.top, 26)
            .padding(.bottom, 16)

            Divider().overlay(palette.border)

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if store.servers.isEmpty {
                        VStack(spacing: 14) {
                            Image(systemName: "server.rack")
                                .font(.system(size: 40))
                                .foregroundStyle(palette.primary)
                            Text("还没有添加任何 Emby 服务器")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(palette.foreground)
                            Text("支持标准 Emby（含公网域名、内网 NAS、自签名 HTTPS 和多线路备用域名）。")
                                .font(.system(size: 13))
                                .foregroundStyle(palette.secondaryText)
                            Button("立即添加服务器") {
                                editingServer = nil
                                showAddSheet = true
                            }
                            .buttonStyle(LuminoPrimaryButtonStyle())
                            .padding(.top, 4)
                        }
                        .padding(44)
                        .frame(maxWidth: .infinity)
                        .luminoSurfaceCard(radius: 18)
                    } else {
                        ForEach(store.servers) { server in
                            serverCard(server)
                        }
                    }
                }
                .padding(26)
            }
        }
        .alert("移除媒体服务器？", isPresented: Binding(get: { removal != nil },
            set: { if !$0 { removal = nil } }), presenting: removal) { server in
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) {
                store.removeServer(server.id)
                store.showToast("已移除服务器：\(server.name)")
            }
        } message: { server in
            Text("将移除「\(server.name)」的本地连接和登录凭证，保留观看历史。")
        }
        .sheet(isPresented: $showAddSheet) {
            EmbyServerFormSheet(existing: editingServer) { saved in
                store.addOrUpdateServer(saved, makeActive: true, replacing: editingServer?.id)
                store.showToast("已连接服务器：\(saved.name)")
            }
            .environment(\.luminoPalette, palette)
            .environment(\.luminoReduceTransparency, reduceTransparency)
            .preferredColorScheme(palette.isDark ? .dark : .light)
        }
    }

    private func serverCard(_ server: EmbyServer) -> some View {
        let isActive = store.activeServer?.id == server.id
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isActive ? palette.primarySoft : palette.surfaceSecondary)
                        .frame(width: 44, height: 44)
                    Image(systemName: "play.tv.fill")
                        .font(.system(size: 19))
                        .foregroundStyle(isActive ? palette.primary : palette.secondaryText)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(server.name)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(palette.foreground)
                        if isActive {
                            Text("当前使用中")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(palette.onPrimary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(palette.primary, in: Capsule())
                        }
                    }
                    Text("账号：\(server.username)  ·  当前线路：\(server.activeURL)")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                }

                Spacer()

                HStack(spacing: 8) {
                    if !isActive {
                        Button("切换到此源") {
                            store.selectServer(server.id)
                            store.showToast("已切换到 \(server.name)")
                        }
                        .buttonStyle(LuminoPrimaryButtonStyle(compact: true))
                    }

                    Button("测速") {
                        Task { await testAllLines(server) }
                    }
                    .buttonStyle(LuminoGlassButtonStyle(compact: true))

                    Button("编辑") {
                        editingServer = server
                        showAddSheet = true
                    }
                    .buttonStyle(LuminoGlassButtonStyle(compact: true))

                    Button {
                        removal = server
                    } label: {
                        Image(systemName: "trash")
                            .foregroundStyle(palette.danger)
                            .padding(8)
                    }
                    .buttonStyle(.plain)
                }
            }

            // Routes / Backup lines section
            if server.allURLs.count > 1 || server.allURLs.contains(where: { latencyMap[$0] != nil }) {
                Divider().overlay(palette.border)
                VStack(alignment: .leading, spacing: 8) {
                    Text("可用线路（点击一键切换）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 10)], spacing: 10) {
                        ForEach(Array(server.allURLs.enumerated()), id: \.offset) { idx, lineURL in
                            let selected = lineURL == server.activeURL
                            Button {
                                store.switchServerLine(serverId: server.id, urlIndex: idx)
                            } label: {
                                HStack {
                                    Circle()
                                        .fill(selected ? palette.primary : palette.tertiaryText)
                                        .frame(width: 7, height: 7)
                                    Text(lineURL)
                                        .font(.system(size: 12, weight: selected ? .semibold : .regular))
                                        .foregroundStyle(palette.foreground)
                                        .lineLimit(1)
                                    Spacer()
                                    if let lat = latencyMap[lineURL] {
                                        Text(lat)
                                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(lat == "超时" ? palette.danger : palette.success)
                                    }
                                }
                                .padding(.horizontal, 11)
                                .padding(.vertical, 8)
                                .background(selected ? palette.primarySoft : palette.surfaceSecondary, in: RoundedRectangle(cornerRadius: 10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10)
                                        .strokeBorder(selected ? palette.primary.opacity(0.6) : palette.border, lineWidth: 1)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(18)
        .luminoSurfaceCard(radius: 16)
    }

    private func testAllLines(_ server: EmbyServer) async {
        for url in server.allURLs {
            latencyMap[url] = "测速中..."
            if let ms = await EmbyClient.shared.testLatency(baseURL: url, allowInsecureTLS: server.allowInsecureTLS) {
                latencyMap[url] = "\(ms) ms"
            } else {
                latencyMap[url] = "超时"
            }
        }
    }
}

struct EmbyServerFormSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.luminoPalette) private var palette

    let existing: EmbyServer?
    let onSave: (EmbyServer) -> Void

    @State private var name: String = ""
    @State private var baseURL: String = ""
    @State private var acceptsPlainHTTP = false
    private var hasPlainHTTP: Bool {
        ([baseURL] + backupURLsText.components(separatedBy: .newlines)).contains {
            SystemProxyDetector.needsHTTPWarning(URL(string: EmbyServer.normalizeURL($0)))
        }
    }
    @State private var backupURLsText: String = ""
    @State private var username: String = ""
    @State private var password: String = ""
    @State private var confirmPasswordlessLogin = false
    @State private var allowInsecureTLS: Bool = false
    @State private var loginTask: Task<Void, Never>?
    @State private var isTesting: Bool = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(existing == nil ? "添加 Emby 服务器" : "编辑 Emby 服务器")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(palette.foreground)
                Spacer()
                Button("取消") { loginTask?.cancel(); dismiss() }
                    .buttonStyle(.plain)
                    .foregroundStyle(palette.secondaryText)
            }

            VStack(alignment: .leading, spacing: 12) {
                formField("备注名称（选填）", placeholder: "例如：家里 NAS / 主力服", text: $name)
                formField("服务器地址", placeholder: "https://emby.example.com:8920 或 http://192.0.2.10:8096", text: $baseURL)
                formField("用户名", placeholder: "输入 Emby 用户名", text: $username)

                VStack(alignment: .leading, spacing: 5) {
                    Text(existing == nil ? "密码" : "密码（地址与用户名不变时，留空保留登录）")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                    SecureField("输入密码（无密码可留空）", text: $password)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text("备用线路（每行一个），仅填可信地址，切换时会使用当前账号令牌")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(palette.secondaryText)
                    TextEditor(text: $backupURLsText)
                        .font(.system(size: 12.5, design: .monospaced))
                        .frame(height: 68)
                        .padding(6)
                        .background(palette.surfaceSecondary, in: RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(palette.border, lineWidth: 1))
                }

                if hasPlainHTTP {
                    Toggle("主地址或备用地址使用 HTTP，密码或令牌可能被读取。仍允许连接", isOn: $acceptsPlainHTTP)
                        .toggleStyle(.checkbox).foregroundStyle(palette.warning)
                }
                Toggle("允许自签名 HTTPS 证书（仅限可信内网）", isOn: $allowInsecureTLS)
                    .font(.system(size: 13))
                    .toggleStyle(.checkbox)
            }

            .disabled(isTesting)

            if let existing, password.isEmpty,
               EmbyServer.normalizeURL(baseURL) != EmbyServer.normalizeURL(existing.baseURL) || username != existing.username {
                Toggle("新地址或账号无需密码，使用空密码重新登录", isOn: $confirmPasswordlessLogin)
            }
            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.danger)
            }

            HStack {
                Spacer()
                Button("取消") { loginTask?.cancel(); dismiss() }
                    .buttonStyle(LuminoGlassButtonStyle(compact: true))
                Button {
                    guard !isTesting else { return }
                    isTesting = true
                    loginTask = Task { @MainActor in
                        defer { isTesting = false; loginTask = nil }
                        guard !Task.isCancelled else { return }
                        await submit()
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isTesting { ProgressView().controlSize(.small) }
                        Text(isTesting ? "正在登录验证..." : "保存并连接")
                    }
                }
                .buttonStyle(LuminoPrimaryButtonStyle(compact: true))
                .onChange(of: [baseURL, backupURLsText]) { _, _ in acceptsPlainHTTP = false }
                .disabled(isTesting || (hasPlainHTTP && !acceptsPlainHTTP) || baseURL.trimmingCharacters(in: .whitespaces).isEmpty || username.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 480)
        .background(palette.backgroundElevated)
        .onDisappear { loginTask?.cancel() }
        .onAppear {
            if let existing {
                name = existing.name
                baseURL = existing.baseURL
                backupURLsText = existing.backupURLs.joined(separator: "\n")
                username = existing.username
                allowInsecureTLS = existing.allowInsecureTLS
            }
        }
    }

    private func formField(_ title: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(palette.secondaryText)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
        }
    }

    private func submit() async {
        guard !hasPlainHTTP || acceptsPlainHTTP else { return }
        errorMessage = nil
        let backups = backupURLsText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        if let existing, password.isEmpty {
            if let updated = existing.editingWithoutPassword(base: baseURL, login: username, name: name,
                                                               backups: backups, allowSelfSigned: allowInsecureTLS) {
                onSave(updated)
                dismiss()
                return
            }
            guard confirmPasswordlessLogin else {
                errorMessage = "已修改地址或用户名，请重新输入密码。无密码账号可勾选下方选项。"
                return
            }
        }

        do {
            var server = try await EmbyClient.shared.authenticate(
                name: name,
                baseURL: baseURL,
                backupURLs: backups,
                username: username,
                password: password,
                allowInsecureTLS: allowInsecureTLS
            )
            guard !Task.isCancelled else { return }
            if let existing, server.hasSameHistoryOwner(as: existing) {
                server.id = existing.id
            }
            onSave(server)
            dismiss()
        } catch {
            if !Task.isCancelled { errorMessage = error.localizedDescription }
        }
    }
}
