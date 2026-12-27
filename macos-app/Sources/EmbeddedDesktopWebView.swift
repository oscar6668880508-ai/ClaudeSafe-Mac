import AppKit
import SwiftUI
import WebKit

// MARK: - Connection State for Embedded Desktop

enum DesktopConnectionState: Equatable {
    case connecting
    case connected
    case failed(String)
}

// MARK: - Auto-Fit WKWebView Subclass (Dynamic Viewport Resize without Forcing Fullscreen)

final class AutoFitDesktopWKWebView: WKWebView {
    private var resizeWorkItem: DispatchWorkItem?
    private var lastDispatchedSize: CGSize = .zero

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        scheduleViewportSync(force: false)
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        scheduleViewportSync(force: true)
    }

    func scheduleViewportSync(force: Bool) {
        let size = bounds.size
        guard size.width > 80, size.height > 80 else { return }
        if !force,
           abs(size.width - lastDispatchedSize.width) < 2,
           abs(size.height - lastDispatchedSize.height) < 2 {
            return
        }
        lastDispatchedSize = size
        resizeWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.evaluateJavaScript(
                "try{localStorage.setItem('resize_remote','true');localStorage.setItem('manual_resolution','false');window.dispatchEvent(new Event('resize'));}catch(e){}",
                completionHandler: nil
            )
        }
        resizeWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: item)
    }
}

// MARK: - Zero-Popup Native Embedded Isolated Desktop (WKWebView with Automatic Basic Auth)

struct EmbeddedDesktopWebView: NSViewRepresentable {
    let url: URL?
    let mockHTML: String?
    let username: String
    let password: String
    let reloadToken: UUID
    var viewportSyncToken: UUID = UUID()
    var onConnectionStateChange: ((DesktopConnectionState) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(
            username: username,
            password: password,
            onConnectionStateChange: onConnectionStateChange
        )
    }

    func makeNSView(context: Context) -> AutoFitDesktopWKWebView {
        let config = WKWebViewConfiguration()
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let ucc = config.userContentController
        ucc.addUserScript(WKUserScript(
            source: Self.documentStartScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        ucc.addUserScript(WKUserScript(
            source: Self.documentEndScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        ))

        let webView = AutoFitDesktopWKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        // Light porcelain background matching ClaudeSafe desktop wallpaper — eliminates black bars/flashes
        webView.underPageBackgroundColor = NSColor(srgbRed: 0.933, green: 0.949, blue: 0.969, alpha: 1.0)
        context.coordinator.observeWindowActivation(for: webView)
        context.coordinator.loadTarget(in: webView, url: url, mockHTML: mockHTML, token: reloadToken)
        return webView
    }

    func updateNSView(_ webView: AutoFitDesktopWKWebView, context: Context) {
        context.coordinator.username = username
        context.coordinator.password = password
        context.coordinator.onConnectionStateChange = onConnectionStateChange
        context.coordinator.loadTarget(in: webView, url: url, mockHTML: mockHTML, token: reloadToken)
        context.coordinator.syncViewportIfNeeded(in: webView, token: viewportSyncToken)
    }

    // Injected before Selkies initializes: lock Retina DPR & enforce dynamic remote resize
    private static let documentStartScript = """
    (function(){
      try {
        Object.defineProperty(window, 'devicePixelRatio', { get: function(){ return 2; }, configurable: true });
      } catch(e) {}
      try {
        localStorage.setItem('resize_remote', 'true');
        localStorage.setItem('manual_resolution', 'false');
        localStorage.removeItem('manual_width');
        localStorage.removeItem('manual_height');
      } catch(e) {}
    })();
    """

    // Injected after DOM ready: light porcelain surface, subtle macOS sidebar handle, ClaudeSafe branding, auto-fit observer
    private static let documentEndScript = """
    (function(){
      try {
        document.title = 'ClaudeSafe 隔离桌面';
        var style = document.getElementById('claudesafe-selkies-light');
        if (!style) {
          style = document.createElement('style');
          style.id = 'claudesafe-selkies-light';
          style.textContent = [
            'html, body, #app, #root { background-color: #eef2f7 !important; overflow: hidden !important; }',
            'video, canvas { background-color: transparent !important; }',
            '.toggle-handle { width: 12px !important; height: 52px !important; }',
            '.toggle-indicator { background-color: rgba(60, 60, 67, 0.14) !important; width: 3px !important; height: 36px !important; opacity: 0.65 !important; border-radius: 999px !important; transition: opacity .15s ease, width .15s ease, background-color .15s ease !important; }',
            '.toggle-handle:hover .toggle-indicator { background-color: rgba(60, 60, 67, 0.45) !important; opacity: 1 !important; width: 4px !important; }'
          ].join('\n');
          (document.head || document.documentElement).appendChild(style);
        }
        var timer = null, lastW = 0, lastH = 0;
        function fireResize(force) {
          var w = window.innerWidth, h = window.innerHeight;
          if (!force && w === lastW && h === lastH) return;
          lastW = w; lastH = h;
          clearTimeout(timer);
          timer = setTimeout(function(){
            try { window.dispatchEvent(new Event('resize')); } catch(e) {}
          }, 120);
        }
        if (typeof ResizeObserver !== 'undefined') {
          new ResizeObserver(function(){ fireResize(false); }).observe(document.documentElement);
        }
        window.addEventListener('focus', function(){ fireResize(true); });
        document.addEventListener('visibilitychange', function(){ if (!document.hidden) fireResize(true); });
        setTimeout(function(){ fireResize(true); }, 450);
        setTimeout(function(){ fireResize(true); }, 1350);
      } catch(e) {}
    })();
    """

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        var username: String
        var password: String
        var onConnectionStateChange: ((DesktopConnectionState) -> Void)?
        private var lastLoadedKey: String = ""
        private var lastViewportSyncToken: UUID?
        private var activeObserver: NSObjectProtocol?

        init(
            username: String,
            password: String,
            onConnectionStateChange: ((DesktopConnectionState) -> Void)?
        ) {
            self.username = username
            self.password = password
            self.onConnectionStateChange = onConnectionStateChange
        }

        deinit {
            if let obs = activeObserver {
                NotificationCenter.default.removeObserver(obs)
            }
        }

        func observeWindowActivation(for webView: AutoFitDesktopWKWebView) {
            if let obs = activeObserver {
                NotificationCenter.default.removeObserver(obs)
            }
            activeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: nil,
                queue: .main
            ) { [weak webView] note in
                guard let webView, let win = webView.window, note.object as? NSWindow === win else { return }
                webView.scheduleViewportSync(force: true)
            }
        }

        func loadTarget(in webView: AutoFitDesktopWKWebView, url: URL?, mockHTML: String?, token: UUID) {
            if let html = mockHTML {
                let key = "mock:\(token.uuidString)"
                guard key != lastLoadedKey else { return }
                lastLoadedKey = key
                onConnectionStateChange?(.connecting)
                webView.loadHTMLString(html, baseURL: URL(string: "http://127.0.0.1:3000"))
                return
            }
            guard let url = url else { return }
            let key = "\(url.absoluteString)|\(token.uuidString)"
            guard key != lastLoadedKey else { return }
            lastLoadedKey = key
            onConnectionStateChange?(.connecting)
            let req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            webView.load(req)
        }

        func syncViewportIfNeeded(in webView: AutoFitDesktopWKWebView, token: UUID) {
            if lastViewportSyncToken == nil {
                lastViewportSyncToken = token
                return
            }
            guard lastViewportSyncToken != token else { return }
            lastViewportSyncToken = token
            webView.scheduleViewportSync(force: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak webView] in
                webView?.scheduleViewportSync(force: true)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            onConnectionStateChange?(.connected)
            if let autoFit = webView as? AutoFitDesktopWKWebView {
                autoFit.scheduleViewportSync(force: true)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if nsErr.code == NSURLErrorCancelled { return }
            onConnectionStateChange?(.failed("隔离桌面画面加载中断，请确认容器运行正常后点击重试。"))
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            let nsErr = error as NSError
            if nsErr.code == NSURLErrorCancelled { return }
            onConnectionStateChange?(.failed("无法连接到隔离桌面服务（127.0.0.1），请检查 OrbStack 与容器是否已启动。"))
        }

        // 核心体验优化：自动在底层响应 Selkies HTTP Basic Auth 质询（严格限定本机回环 + 匹配当前实例端口）
        func webView(
            _ webView: WKWebView,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            let method = challenge.protectionSpace.authenticationMethod
            let host = challenge.protectionSpace.host
            let expectedPort = webView.url?.port ?? 3000
            let challengePort = challenge.protectionSpace.port
            if method == NSURLAuthenticationMethodHTTPBasic,
               (host == "127.0.0.1" || host == "localhost"),
               challengePort == expectedPort,
               challenge.previousFailureCount < 2 {
                let cred = URLCredential(user: username, password: password, persistence: .forSession)
                completionHandler(.useCredential, cred)
                return
            }
            completionHandler(.performDefaultHandling, nil)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if navigationAction.targetFrame == nil, let targetURL = navigationAction.request.url {
                webView.load(URLRequest(url: targetURL))
            }
            return nil
        }
    }
}
