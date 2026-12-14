import SwiftUI

struct MenuView: View {
    @ObservedObject var model: AppModel

    @State private var editingPassword = false
    @State private var passwordDraft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            pairingCard
            passwordCard
            accessibilityCard
            if model.localNetworkBlocked { localNetworkCard }
            Divider()
            serviceRow
            Divider()
            activitySection
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 340)
    }

    // MARK: - 头部

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.open.fill")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(model.isListening ? Color.accentColor : Color.secondary)
            Text("UnLan")
                .font(.system(size: 16, weight: .semibold))
            Spacer()
            Toggle("", isOn: $model.isEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .help(model.isEnabled ? "暂停解锁服务" : "启用解锁服务")
        }
    }

    // MARK: - 配对码

    private var pairingCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("配对码")
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                Button(model.copied ? "已复制" : "复制") { model.copyCode() }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12))
                Button("换一个") { model.rotateCode() }
                    .buttonStyle(.borderless)
                    .font(.system(size: 12))
            }
            Text(model.pairingCode)
                .font(.system(size: 28, weight: .semibold, design: .rounded))
                .textSelection(.enabled)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - 登录密码

    private var passwordCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("登录密码")
                    .font(.system(size: 13, weight: .medium))
                Spacer()
                Label(model.hasPassword ? "已保存" : "未设置",
                      systemImage: model.hasPassword ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: 12))
                    .foregroundStyle(model.hasPassword ? Color.green : Color.orange)
            }

            if editingPassword {
                SecureField("登录密码", text: $passwordDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
                    .onSubmit { commitPassword() }
                HStack(spacing: 8) {
                    Button("保存") { commitPassword() }
                        .controlSize(.small)
                        .keyboardShortcut(.defaultAction)
                    Button("取消") {
                        editingPassword = false
                        passwordDraft = ""
                    }
                    .controlSize(.small)
                    Spacer()
                    if model.hasPassword {
                        Button("清除") { model.clearPassword() }
                            .controlSize(.small)
                            .foregroundStyle(.red)
                    }
                }
            } else {
                HStack {
                    Spacer()
                    Button(model.hasPassword ? "更换" : "设置…") {
                        passwordDraft = ""
                        editingPassword = true
                    }
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    private func commitPassword() {
        if model.savePassword(passwordDraft) {
            editingPassword = false
            passwordDraft = ""
        }
    }

    // MARK: - 辅助功能

    private var accessibilityCard: some View {
        HStack(spacing: 8) {
            Image(systemName: model.accessibilityGranted ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 14))
                .foregroundStyle(model.accessibilityGranted ? Color.green : Color.orange)
            Text("辅助功能权限")
                .font(.system(size: 13, weight: .medium))
            Spacer()
            if model.accessibilityGranted {
                Text("已授权")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                Button("去授权") { model.requestAccessibility() }
                    .controlSize(.small)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - 本地网络

    private var localNetworkCard: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 14))
                .foregroundStyle(Color.orange)
            Text("本地网络权限")
                .font(.system(size: 13, weight: .medium))
            Spacer()
            Button("去授权") { model.openLocalNetworkPane() }
                .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - 服务与活动

    private var serviceRow: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(model.isListening ? Color.green : Color.secondary.opacity(0.5))
                .frame(width: 7, height: 7)
            Text(model.isListening ? "正在监听" : "未监听")
                .font(.system(size: 12))
            Spacer()
            Text("tcp/\(LanServer.defaultPort)")
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 2)
    }

    private var activitySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("最近活动")
                .font(.system(size: 13, weight: .medium))
            if !model.activities.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(model.activities.enumerated()), id: \.offset) { _, activity in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(activity.ok ? Color.green : Color.orange)
                                .frame(width: 5, height: 5)
                            Text(activity.text)
                                .font(.system(size: 12))
                                .lineLimit(1)
                            Spacer()
                            Text(Self.timeFormatter.string(from: activity.date))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let error = model.lastError {
                Text(error)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 2)
    }

    private var footer: some View {
        HStack {
            Text("v\(model.version)")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer()
            Button("退出") { model.quit() }
                .controlSize(.small)
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()
}
