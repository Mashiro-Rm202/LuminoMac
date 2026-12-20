import SwiftUI
import AppKit

struct OpenStreamSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.luminoPalette) private var palette
    @Environment(\.dismiss) private var dismiss

    @State private var urlText: String = ""
    @State private var quality: StreamQualityPreference = .best
    @State private var resolverMode: StreamResolverMode = .auto
    @State private var customReferer: String = ""
    @State private var customUserAgent: String = ""
    @State private var showAdvanced: Bool = false

    @State private var isResolving: Bool = false
    @State private var errorText: String? = nil
    @State private var resolveTask: Task<Void, Never>? = nil

    @State private var hasYtDlp: Bool = false
    @State private var detectedProxy: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Header
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "globe")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(palette.primary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("打开网络链接 / 直播流")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(palette.foreground)
                    Text("支持 YouTube、B站等网页链接，以及 .m3u8 / .mp4 / RTMP / RTSP 直链")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer()
                Button {
                    cancelAndDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(palette.secondaryText)
                        .frame(width: 26, height: 26)
                        .background(palette.surfaceSecondary, in: Circle())
                }
                .buttonStyle(.plain)
            }

            // URL Input Row
            VStack(alignment: .leading, spacing: 8) {
                Text("视频或直播流地址")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)

                HStack(spacing: 8) {
                    TextField("https://www.youtube.com/watch?v=... 或 .m3u8 / .mp4 直链", text: $urlText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.foreground)
                        .disabled(isResolving)
                        .onSubmit {
                            startResolve()
                        }

                    if !urlText.isEmpty && !isResolving {
                        Button {
                            urlText = ""
                            errorText = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(palette.tertiaryText)
                        }
                        .buttonStyle(.plain)
                    }

                    Button("粘贴") {
                        if let clip = NSPasteboard.general.string(forType: .string) {
                            urlText = StreamResolver.extractShareURL(from: clip)
                                ?? clip.trimmingCharacters(in: .whitespacesAndNewlines)
                            errorText = nil
                        }
                    }
                    .buttonStyle(LuminoGlassButtonStyle(compact: true))
                    .disabled(isResolving)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(palette.surfaceSecondary, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 1)
                )
            }

            // Quality Preference (applies to yt-dlp webpage parsing)
            HStack(spacing: 10) {
                Text("画质偏好")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(palette.secondaryText)

                Spacer()

                HStack(spacing: 6) {
                    ForEach(StreamQualityPreference.allCases) { opt in
                        let selected = quality == opt
                        Button {
                            quality = opt
                        } label: {
                            Text(opt.label)
                                .font(.system(size: 12, weight: selected ? .bold : .medium))
                                .foregroundStyle(selected ? palette.onPrimary : palette.foreground)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                                .background(
                                    Capsule().fill(selected ? palette.primary : palette.surfaceSecondary)
                                )
                                .overlay(
                                    Capsule().strokeBorder(selected ? Color.clear : palette.border, lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(isResolving)
                    }
                }
            }

            // Environment status pills (yt-dlp + system proxy)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: hasYtDlp ? "checkmark.circle.fill" : "info.circle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(hasYtDlp ? palette.success : palette.secondaryText)
                    Text(hasYtDlp
                         ? "已检测到本机 yt-dlp，可直接粘贴 YouTube / B站等网页链接"
                         : "未检测到 yt-dlp（可播直链 / .m3u8；安装 yt-dlp 后可解析网页链接）")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.secondaryText)
                }

                if let detectedProxy {
                    HStack(spacing: 6) {
                        Image(systemName: "network")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.secondaryText)
                        Text("已自动识别系统代理：\(detectedProxy)")
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(palette.tertiaryText)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surfaceSecondary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Collapsible Advanced Options
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        showAdvanced.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showAdvanced ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("高级选项（解析方式 / 防盗链 Referer）")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(palette.secondaryText)
                }
                .buttonStyle(.plain)

                if showAdvanced {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("解析方式")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.secondaryText)
                            Spacer()
                            Picker("", selection: $resolverMode) {
                                ForEach(StreamResolverMode.allCases) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 170)
                            .disabled(isResolving)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("自定义 Referer（可选）")
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.secondaryText)
                            TextField("例如 https://www.bilibili.com/", text: $customReferer)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12.5))
                                .disabled(isResolving)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("自定义 User-Agent（可选）")
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.secondaryText)
                            TextField("留空则使用默认 UA", text: $customUserAgent)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12.5))
                                .disabled(isResolving)
                        }
                    }
                    .padding(12)
                    .background(palette.surfaceSecondary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }

            if let errorText {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.danger)
                        .padding(.top, 1)
                    Text(errorText)
                        .font(.system(size: 12))
                        .foregroundStyle(palette.danger)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.danger.opacity(0.10), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // Action Footer
            HStack(spacing: 10) {
                if isResolving {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在解析流地址...")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.secondaryText)
                }

                Spacer()

                Button("取消") {
                    cancelAndDismiss()
                }
                .buttonStyle(LuminoGlassButtonStyle(compact: true))
                .keyboardShortcut(.cancelAction)

                Button {
                    startResolve()
                } label: {
                    Text(isResolving ? "解析中..." : "开始播放")
                }
                .buttonStyle(LuminoPrimaryButtonStyle(compact: true))
                .disabled(isResolving || urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 520)
        .background(palette.backgroundElevated)
        .onAppear {
            hasYtDlp = StreamResolver.locateYtDlp() != nil
            detectedProxy = SystemProxyDetector.currentProxyURL()
            // Convenience: if clipboard already holds a valid stream/share URL and input is empty, prefill it
            if urlText.isEmpty,
               let clip = NSPasteboard.general.string(forType: .string),
               let extracted = StreamResolver.extractShareURL(from: clip) {
                urlText = extracted
            }
        }
        .onDisappear {
            resolveTask?.cancel()
            resolveTask = nil
        }
    }

    private func cancelAndDismiss() {
        resolveTask?.cancel()
        resolveTask = nil
        isResolving = false
        dismiss()
    }

    private func startResolve() {
        let trimmedInput = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = StreamResolver.extractShareURL(from: trimmedInput) ?? trimmedInput
        guard !raw.isEmpty, !isResolving else { return }
        if raw != urlText {
            urlText = raw
        }

        errorText = nil
        isResolving = true
        resolveTask?.cancel()

        let chosenQuality = quality
        let chosenMode = resolverMode
        let referer = customReferer
        let userAgent = customUserAgent

        resolveTask = Task {
            do {
                let resolved = try await StreamResolver.resolve(
                    rawURL: raw,
                    quality: chosenQuality,
                    mode: chosenMode,
                    customReferer: referer,
                    customUserAgent: userAgent
                )
                guard !Task.isCancelled else { return }
                isResolving = false
                store.playRemoteStream(
                    resolved,
                    sourceURL: raw,
                    quality: chosenQuality,
                    resolverMode: chosenMode,
                    customReferer: referer.isEmpty ? nil : referer,
                    customUserAgent: userAgent.isEmpty ? nil : userAgent
                )
                dismiss()
            } catch is CancellationError {
                isResolving = false
            } catch {
                guard !Task.isCancelled else { return }
                isResolving = false
                errorText = error.localizedDescription
            }
        }
    }
}
