import AppKit
import SwiftUI

struct AppRootView: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        Group {
            if state.needsPermissionSetup {
                PermissionSetupContent(snapshot: state.permissions, requirements: state.permissionRequirements,
                                       requesting: state.requestingSystemPermission, message: state.permissionMessage,
                                       grant: { state.requestSystemPermission($0) },
                                       refresh: { state.refreshPermissions() },
                                       enter: { state.completePermissionSetup() })
            } else {
                MainView()
            }
        }
        .frame(minWidth: 760, minHeight: 600)
        .onAppear { state.refreshPermissions() }
    }
}

struct PermissionSetupContent: View {
    let snapshot: PermissionSnapshot
    let requirements: PermissionRequirements
    var requesting: SystemPermission?
    var message = ""
    var grant: (SystemPermission) -> Void = { _ in }
    var refresh: () -> Void = {}
    var enter: () -> Void = {}

    private var ready: Bool { snapshot.satisfies(requirements) }
    private var verified: Int { snapshot.verifiedCount(for: requirements) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                VStack(spacing: 0) {
                    ForEach(SystemPermission.allCases) { permission in
                        permissionRow(permission)
                        if permission != SystemPermission.allCases.last {
                            Divider().padding(.leading, 72)
                        }
                    }
                }
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.primary.opacity(0.08)))

                VStack(alignment: .leading, spacing: 14) {
                    if !message.isEmpty {
                        Text(message).font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 12) {
                        Button(ready ? "验证并进入随言" : "完成授权后继续") { enter() }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                            .keyboardShortcut(.defaultAction)
                            .disabled(!ready || requesting != nil)
                        Button("重新检查") { refresh() }
                            .buttonStyle(.borderless).disabled(requesting != nil)
                        Spacer()
                        Text(ready ? "所需权限已通过" : "还需开启 \(requirements.required.count - verified) 项")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Text("权限由 macOS 管理。返回随言后会自动复查，授权本身不会开始录音。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    DisclosureGroup("已开启，但仍未通过？") {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("请确认系统设置中授权的是当前安装的随言。若 macOS 提示重新打开应用，请退出后再启动随言。")
                                .fixedSize(horizontal: false, vertical: true)
                            Button("在 Finder 中显示当前 App") {
                                NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                            }.buttonStyle(.borderless)
                        }.font(.system(size: 12)).foregroundStyle(.secondary).padding(.top, 8)
                    }.font(.system(size: 11)).foregroundStyle(.secondary)
                }
                HStack {
                    Text("随言 · 系统权限设置").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Button("退出随言") { NSApplication.shared.terminate(nil) }
                        .buttonStyle(.borderless).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 610, alignment: .leading)
            .padding(.horizontal, 44).padding(.vertical, 32)
            .frame(maxWidth: .infinity, minHeight: 600, alignment: .center)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                if let icon = AppArtwork.icon {
                    Image(nsImage: icon).resizable().interpolation(.high).frame(width: 42, height: 42)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("让随言准备就绪").font(.system(size: 25, weight: .semibold))
                    Text("开启所需权限，在任意输入框里说话、输入。")
                        .font(.system(size: 13)).foregroundStyle(.secondary)
                }
                Spacer()
            }
            HStack {
                Text("权限检查").font(.system(size: 12, weight: .medium))
                Spacer()
                Text("\(verified) / \(requirements.required.count) 已通过")
                    .font(.system(size: 12)).monospacedDigit().foregroundStyle(.secondary)
            }.padding(.top, 8)
        }
    }

    private func permissionRow(_ permission: SystemPermission) -> some View {
        let required = requirements.contains(permission)
        let access = snapshot.status(for: permission)
        return HStack(spacing: 16) {
            Image(systemName: permission.symbol)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(required ? Color.primary.opacity(0.8) : Color.secondary)
                .frame(width: 36, height: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(permission.title).font(.system(size: 14, weight: .medium))
                    Text(required ? "必需" : "按需使用")
                        .font(.system(size: 10)).foregroundStyle(.secondary)
                }
                Text(detail(for: permission, required: required))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Group {
                if requesting == permission {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("等待确认").font(.system(size: 12))
                    }
                } else if access == .granted {
                    Label("已验证", systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.green)
                } else if !required {
                    Text("当前无需开启").font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .trailing, spacing: 5) {
                        Button(access == .notDetermined ? "允许访问" : "前往开启") { grant(permission) }
                            .disabled(requesting != nil || access == .restricted)
                        Text(access.label).font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                }
            }.frame(width: 112, alignment: .trailing)
        }
        .padding(.horizontal, 20).padding(.vertical, 17)
        .accessibilityElement(children: .contain)
    }

    private func detail(for permission: SystemPermission, required: Bool) -> String {
        if !required {
            return permission == .inputMonitoring ? "使用 Fn 或右侧单键时再开启。" : "当前语音处理方案不使用系统识别。"
        }
        if snapshot.status(for: permission) == .restricted { return "此权限受系统限制，请检查系统管理设置。" }
        return permission.detail
    }
}

#if SPEAKORALLY_DEVELOPMENT
@MainActor
enum PermissionSetupPreview {
    static func write(to path: String) throws {
        let snapshot = PermissionSnapshot(microphone: .granted, speechRecognition: .granted,
                                          accessibility: .granted, inputMonitoring: .denied)
        let view = PermissionSetupContent(snapshot: snapshot,
                                          requirements: PermissionRequirements(usesSystemSpeech: true, usesSingleModifier: true))
            .environment(\.colorScheme, .light)
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: .aqua)
        host.frame = NSRect(x: 0, y: 0, width: 860, height: 680)
        host.layoutSubtreeIfNeeded()
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw CocoaError(.fileWriteUnknown)
        }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try data.write(to: URL(fileURLWithPath: path))
    }
}
#endif
