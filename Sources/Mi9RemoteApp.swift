import SwiftUI

@main
struct Mi9RemoteApp: App {
    // 记住上次选择
    @AppStorage("chosenBase") private var chosenBase: String = ""

    var body: some Scene {
        WindowGroup {
            if chosenBase.isEmpty {
                ServerPickerView { base in
                    chosenBase = base
                }
            } else {
                WebContainerView(baseURL: chosenBase) {
                    chosenBase = ""   // 返回选择页
                }
            }
        }
    }
}

/// 首屏：选择 DDNS / 局域网
struct ServerPickerView: View {
    @AppStorage("ddnsHost") private var ddnsHost: String = "dingzong.qd.je"
    @AppStorage("lanHost")  private var lanHost:  String = "192.168.110.105"
    let onPick: (String) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section("连接方式") {
                    Button {
                        // DDNS：IPv6 走 https 不方便，直接 http
                        onPick("http://\(ddnsHost):6811")
                    } label: {
                        row(icon: "globe", title: "外网 · DDNS",
                            subtitle: "http://\(ddnsHost):6811", color: .blue)
                    }
                    Button {
                        onPick("http://\(lanHost):6811")
                    } label: {
                        row(icon: "wifi", title: "局域网 · 最快",
                            subtitle: "http://\(lanHost):6811", color: .green)
                    }
                }
                Section {
                    TextField("DDNS 域名", text: $ddnsHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("局域网 IP", text: $lanHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.numbersAndPunctuation)
                } header: {
                    Text("地址设置")
                } footer: {
                    Text("端口固定为 6811（MI9 遥控服务）。页面已内嵌在本机，只有 /api 请求会走网络。")
                }
            }
            .navigationTitle("MI9 遥控")
        }
    }

    private func row(icon: String, title: String, subtitle: String, color: Color) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 22))
                .foregroundStyle(color)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(.primary)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
