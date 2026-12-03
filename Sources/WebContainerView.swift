import SwiftUI
import WebKit

/// 页面虚拟主机：WKWebView 里 index.html 从 apphost:// 加载，
/// 这样页面里的相对路径 /api/* 会变成 apphost://.../api/*，
/// 由 AppSchemeHandler 转发到真实 MI9 地址。
private let kVirtualScheme = "apphost"
private let kVirtualHost   = "local"

struct WebContainerView: View {
    let baseURL: String
    let onExit: () -> Void

    var body: some View {
        WebView(baseURL: baseURL)
            .ignoresSafeArea(edges: .bottom)
            .overlay(alignment: .topTrailing) {
                Menu {
                    Button("切换连接", systemImage: "arrow.triangle.2.circlepath") { onExit() }
                    Button("重新加载", systemImage: "arrow.clockwise") {
                        NotificationCenter.default.post(name: .mi9Reload, object: nil)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle.fill")
                        .font(.title2)
                        .padding(10)
                        .background(.ultraThinMaterial, in: Circle())
                }
                .padding(.trailing, 12)
                .padding(.top, 4)
            }
    }
}

extension Notification.Name {
    static let mi9Reload = Notification.Name("mi9Reload")
}

struct WebView: UIViewRepresentable {
    let baseURL: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()

        // 注册自定义 scheme handler
        config.setURLSchemeHandler(AppSchemeHandler(baseURL: baseURL),
                                   forURLScheme: kVirtualScheme)

        // 允许 localStorage 等使用（内嵌文件持久化）
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true

        // 让页面感知到真实 MI9 主机名（index.html 的 normalizeCfgHost 会读 location.hostname
        // 来拼接 aria2/删文件/AList 地址的主机，否则会拼成虚拟域 apphost）
        if let realHost = URL(string: baseURL)?.host {
            let js = """
            (function(){
              try {
                var realHost = "\(realHost)";
                Object.defineProperty(window.location, 'hostname', {
                  get: function(){ return realHost; }
                });
              } catch(e) {}
            })();
            """
            let script = WKUserScript(source: js, injectionTime: .atDocumentStart, forMainFrameOnly: true)
            config.userContentController.addUserScript(script)
        }

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        webView.scrollView.backgroundColor = .systemBackground

        context.coordinator.webView = webView
        context.coordinator.load()

        NotificationCenter.default.addObserver(forName: .mi9Reload, object: nil, queue: .main) { _ in
            context.coordinator.load()
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        weak var webView: WKWebView?
        func load() {
            guard let webView else { return }
            let url = URL(string: "\(kVirtualScheme)://\(kVirtualHost)/index.html")!
            webView.load(URLRequest(url: url))
        }
    }
}

/// 处理 apphost:// 请求：
/// - 路径以 /api/ 开头 → 转发到真实 MI9 baseURL
/// - 其余（index.html, icon）→ 从 App 内嵌资源返回
final class AppSchemeHandler: NSObject, WKURLSchemeHandler {
    private let baseURL: String
    private var tasks: [ObjectIdentifier: URLSessionDataTask] = [:]
    private let lock = NSLock()

    init(baseURL: String) {
        self.baseURL = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else { return }
        let path = url.path

        // 1) API 转发
        if path.hasPrefix("/api/") {
            proxy(urlSchemeTask, url: url)
            return
        }

        // 2) 内嵌静态资源
        var name = String(path.dropFirst())            // 去掉开头 /
        if name.isEmpty { name = "index.html" }
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        guard let fileURL = Bundle.main.url(forResource: base, withExtension: ext) else {
            respond404(urlSchemeTask)
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let mime = AppSchemeHandler.mimeType(for: ext)
            let resp = URLResponse(url: url, mimeType: mime,
                                   expectedContentLength: data.count, textEncodingName: "utf-8")
            urlSchemeTask.didReceive(resp)
            urlSchemeTask.didReceive(data)
            urlSchemeTask.didFinish()
        } catch {
            respond404(urlSchemeTask)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask)
        lock.lock(); let t = tasks.removeValue(forKey: key); lock.unlock()
        t?.cancel()
    }

    // MARK: - 转发到 MI9
    private func proxy(_ task: WKURLSchemeTask, url: URL) {
        var comps = URLComponents(string: baseURL)!
        comps.path = url.path
        comps.query = url.query
        guard let target = comps.url else { respond404(task); return }

        var req = URLRequest(url: target)
        req.httpMethod = task.request.httpMethod
        req.httpBody = task.request.httpBody
        // 复制头
        for (k, v) in task.request.allHTTPHeaderFields ?? [:] {
            if k.lowercased() == "host" { continue }
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.timeoutInterval = 30

        let key = ObjectIdentifier(task)
        let dataTask = URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            guard let self else { return }
            self.lock.lock(); self.tasks.removeValue(forKey: key); self.lock.unlock()
            if let err {
                task.didFailWithError(err)
                return
            }
            guard let http = resp as? HTTPURLResponse, let data else {
                self.respond404(task); return
            }
            let headers = http.allHeaderFields.reduce(into: [String: String]()) { acc, kv in
                if let k = kv.key as? String { acc[k] = "\(kv.value)" }
            }
            let newResp = HTTPURLResponse(url: url, statusCode: http.statusCode,
                                          httpVersion: "HTTP/1.1", headerFields: headers)!
            task.didReceive(newResp)
            task.didReceive(data)
            task.didFinish()
        }
        lock.lock(); tasks[key] = dataTask; lock.unlock()
        dataTask.resume()
    }

    private func respond404(_ task: WKURLSchemeTask) {
        let r = URLResponse(url: task.request.url!, mimeType: "text/plain",
                            expectedContentLength: 0, textEncodingName: nil)
        task.didReceive(r)
        task.didFinish()
    }

    static func mimeType(for ext: String) -> String {
        switch ext.lowercased() {
        case "html": return "text/html"
        case "js":   return "text/javascript"
        case "css":  return "text/css"
        case "png":  return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "svg":  return "image/svg+xml"
        case "json": return "application/json"
        default:     return "application/octet-stream"
        }
    }
}
