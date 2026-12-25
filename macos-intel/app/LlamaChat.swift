import Cocoa
import WebKit

// Llama Chat: a native window around llama.cpp's own chat interface.
//
// On launch it runs the kit's launcher (llama.sh, bundled in Resources) so that
// llama-server serves every model in the workspace's models folder, waits for
// it to answer, and shows its WebUI. Quitting the app stops the engine.
//
// Build it with ../build-app.sh. Run the program with --selftest to have it
// report what the page rendered, save a picture of its window, and quit.

let fm = FileManager.default

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation,
                         WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
    private let workspace: String
    private let port: Int
    private let selfTest = CommandLine.arguments.contains("--selftest")
    private var window: NSWindow!
    private var webView: WKWebView!
    private var engine: Process?
    private var healthTimer: Timer?
    private var healthChecks = 0
    private var probing = false
    private var uiLoaded = false
    private var lastDownload: URL?

    private var backend: String {
        get { UserDefaults.standard.string(forKey: "backend") ?? "vulkan" }
        set { UserDefaults.standard.set(newValue, forKey: "backend") }
    }
    private var backendName: String { backend == "metal" ? "Metal" : "Vulkan" }
    private var baseURL: URL { URL(string: "http://127.0.0.1:\(port)/")! }
    private var logsDir: String { workspace + "/logs" }
    private var engineLog: String { logsDir + "/app-engine.log" }

    override init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let configured = (info["LlamaWorkspace"] as? String) ?? ""
        workspace = configured.isEmpty ? NSHomeDirectory() + "/llama-macos-intel" : configured
        port = (info["LlamaPort"] as? Int) ?? 8080
        super.init()
    }

    private func log(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        try? fm.createDirectory(atPath: logsDir, withIntermediateDirectories: true)
        let path = logsDir + "/app.log"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(line.data(using: .utf8)!)
            handle.closeFile()
        } else {
            try? line.write(toFile: path, atomically: true, encoding: .utf8)
        }
        if selfTest { print(message) }
    }

    // MARK: - App lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenus()
        let configuration = WKWebViewConfiguration()
        // The self-test sends a message; keep it out of the real chat history.
        if selfTest { configuration.websiteDataStore = .nonPersistent() }
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 820),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Llama Chat"
        window.contentView = webView
        window.center()
        window.setFrameAutosaveName("LlamaChatMain")
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(webView)   // typing goes to the page straight away
        NSApp.activate(ignoringOtherApps: true)
        log("launched (workspace: \(workspace), port: \(port), self-test: \(selfTest))")
        startEngine()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        stopEngine()
        log("quit")
    }

    // MARK: - Engine

    private func startEngine() {
        window.title = "Llama Chat (\(backendName))"
        showStatus("Starting the \(backendName) engine…")
        probe { [weak self] alreadyRunning in
            guard let self = self else { return }
            if alreadyRunning {
                // Started from Terminal or the switcher panel: use it, and leave
                // it running on quit since this app did not start it.
                self.log("a server is already answering on port \(self.port); using it")
                self.window.title = "Llama Chat (server already running)"
                self.loadUI()
            } else {
                self.launchEngine()
            }
        }
    }

    private func launchEngine() {
        let binary = "\(workspace)/src-\(backend)/build/bin/llama-server"
        guard fm.isExecutableFile(atPath: binary) else {
            log("no \(backend) build at \(binary)")
            showStatus("The \(backendName) engine has not been built yet",
                       "In Terminal, from the kit's macos-intel folder, run:\n./build-\(backend).sh\n\nThen choose Engine > Restart Engine.")
            return
        }
        guard let launcher = Bundle.main.path(forResource: "llama", ofType: "sh") else {
            showStatus("The app is incomplete", "llama.sh is missing from the app. Rebuild it with ./build-app.sh.")
            return
        }
        try? fm.createDirectory(atPath: logsDir, withIntermediateDirectories: true)
        fm.createFile(atPath: engineLog, contents: nil)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [launcher, backend, "--port", String(port)]
        var environment = ProcessInfo.processInfo.environment
        environment["LLAMA_WORKSPACE"] = workspace
        process.environment = environment
        if let handle = FileHandle(forWritingAtPath: engineLog) {
            process.standardOutput = handle
            process.standardError = handle
        }
        process.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async { self?.engineExited(finished) }
        }
        do {
            try process.run()
        } catch {
            showStatus("Could not start the engine", error.localizedDescription)
            return
        }
        engine = process
        log("started the \(backend) engine (pid \(process.processIdentifier))")
        healthChecks = 0
        healthTimer?.invalidate()
        healthTimer = Timer.scheduledTimer(timeInterval: 0.5, target: self,
                                           selector: #selector(checkHealth),
                                           userInfo: nil, repeats: true)
    }

    private func probe(_ done: @escaping (Bool) -> Void) {
        var request = URLRequest(url: baseURL.appendingPathComponent("health"))
        request.timeoutInterval = 1
        URLSession.shared.dataTask(with: request) { _, response, _ in
            let healthy = (response as? HTTPURLResponse)?.statusCode == 200
            DispatchQueue.main.async { done(healthy) }
        }.resume()
    }

    @objc private func checkHealth() {
        guard !probing else { return }
        healthChecks += 1
        if healthChecks > 120 {
            healthTimer?.invalidate()
            healthTimer = nil
            log("the engine did not answer within 60 seconds")
            showStatus("The engine did not start", "Choose Engine > Show Engine Log to see why.")
            return
        }
        probing = true
        probe { [weak self] healthy in
            guard let self = self else { return }
            self.probing = false
            if healthy, self.healthTimer != nil {
                self.healthTimer?.invalidate()
                self.healthTimer = nil
                self.log("engine is answering")
                self.loadUI()
            }
        }
    }

    private func engineExited(_ finished: Process) {
        guard finished === engine else { return }   // stopped on purpose, or replaced
        engine = nil
        healthTimer?.invalidate()
        healthTimer = nil
        log("engine exited unexpectedly (status \(finished.terminationStatus))")
        showStatus("The engine stopped",
                   "Choose Engine > Show Engine Log to see why, or Engine > Restart Engine.")
    }

    private func stopEngine() {
        healthTimer?.invalidate()
        healthTimer = nil
        guard let process = engine else { return }
        engine = nil
        guard process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(8)
        while process.isRunning && Date() < deadline { usleep(100_000) }
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        log("engine stopped")
    }

    // MARK: - Pages

    private func loadUI() {
        webView.load(URLRequest(url: baseURL))
    }

    private func showStatus(_ title: String, _ detail: String = "") {
        uiLoaded = false
        func escape(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        }
        let html = """
        <html><head><meta charset="utf-8"><style>
        :root { color-scheme: light dark; }
        body { font: 15px -apple-system, sans-serif; display: flex; flex-direction: column;
               align-items: center; justify-content: center; height: 100vh; margin: 0; }
        h1 { font-size: 20px; font-weight: 600; }
        p { opacity: .7; max-width: 520px; text-align: center; white-space: pre-line; }
        </style></head><body><h1>\(escape(title))</h1><p>\(escape(detail))</p></body></html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }

    // MARK: - Menus

    private func buildMenus() {
        let mainMenu = NSMenu()
        func item(_ title: String, _ action: Selector?, _ key: String = "", mine: Bool = false) -> NSMenuItem {
            let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: key)
            if mine { menuItem.target = self }
            return menuItem
        }
        func add(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title)
            items.forEach { menu.addItem($0) }
            let holder = NSMenuItem()
            holder.submenu = menu
            mainMenu.addItem(holder)
        }
        add("Llama Chat", [
            item("About Llama Chat", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            NSMenuItem.separator(),
            item("Hide Llama Chat", #selector(NSApplication.hide(_:)), "h"),
            NSMenuItem.separator(),
            item("Quit Llama Chat", #selector(NSApplication.terminate(_:)), "q"),
        ])
        add("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "Z"),
            NSMenuItem.separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
        ])
        add("View", [
            item("Reload", #selector(reloadPage), "r", mine: true),
            NSMenuItem.separator(),
            item("Zoom In", #selector(zoomIn), "+", mine: true),
            item("Zoom Out", #selector(zoomOut), "-", mine: true),
            item("Actual Size", #selector(zoomReset), "0", mine: true),
        ])
        add("Engine", [
            item("Vulkan (fastest on AMD)", #selector(useVulkan), mine: true),
            item("Metal", #selector(useMetal), mine: true),
            NSMenuItem.separator(),
            item("Restart Engine", #selector(restartEngine), mine: true),
            item("Open Models Folder", #selector(openModels), mine: true),
            item("Show Engine Log", #selector(showLog), mine: true),
        ])
        add("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("Zoom", #selector(NSWindow.performZoom(_:))),
        ])
        NSApp.mainMenu = mainMenu
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(useVulkan) { menuItem.state = backend == "vulkan" ? .on : .off }
        if menuItem.action == #selector(useMetal) { menuItem.state = backend == "metal" ? .on : .off }
        return true
    }

    @objc private func useVulkan() { switchBackend("vulkan") }
    @objc private func useMetal() { switchBackend("metal") }

    private func switchBackend(_ newBackend: String) {
        if newBackend == backend && engine != nil { return }
        backend = newBackend
        restartEngine()
    }

    @objc private func restartEngine() {
        log("restarting the engine (\(backend))")
        stopEngine()
        startEngine()
    }

    @objc private func reloadPage() {
        if uiLoaded { webView.reload() } else { restartEngine() }
    }

    @objc private func zoomIn() { webView.pageZoom = min(webView.pageZoom + 0.1, 3) }
    @objc private func zoomOut() { webView.pageZoom = max(webView.pageZoom - 0.1, 0.5) }
    @objc private func zoomReset() { webView.pageZoom = 1 }

    @objc private func openModels() {
        let path = workspace + "/models"
        try? fm.createDirectory(atPath: path, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc private func showLog() {
        NSWorkspace.shared.open(URL(fileURLWithPath: engineLog))
    }

    // MARK: - Navigation, links and downloads

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView.url?.host == "127.0.0.1", !uiLoaded else { return }
        uiLoaded = true
        log("chat interface loaded")
        if selfTest {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { self.runSelfTest() }
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        log("page failed to load: \(error.localizedDescription)")
        if selfTest { exit(1) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.shouldPerformDownload {
            decisionHandler(.download)
            return
        }
        // Links to other sites open in the default browser, not in this window.
        if navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url, let host = url.host,
           url.scheme == "http" || url.scheme == "https",
           host != "127.0.0.1", host != "localhost" {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let folder = fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let name = suggestedFilename as NSString
        var destination = folder.appendingPathComponent(suggestedFilename)
        var counter = 1
        while fm.fileExists(atPath: destination.path) {
            counter += 1
            let stem = name.deletingPathExtension, ext = name.pathExtension
            destination = folder.appendingPathComponent(ext.isEmpty ? "\(stem) \(counter)" : "\(stem) \(counter).\(ext)")
        }
        lastDownload = destination
        completionHandler(destination)
    }

    func downloadDidFinish(_ download: WKDownload) {
        if let saved = lastDownload { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
    }

    // A link that asks for a new window opens in the default browser.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { NSWorkspace.shared.open(url) }
        return nil
    }

    // MARK: - Dialogs the page asks for

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.beginSheetModal(for: window) { response in
            completionHandler(response == .OK ? panel.urls : nil)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            completionHandler(response == .alertFirstButtonReturn)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = prompt
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.beginSheetModal(for: window) { response in
            completionHandler(response == .alertFirstButtonReturn ? field.stringValue : nil)
        }
    }

    // MARK: - Self-test
    //
    // Three steps: describe and photograph the freshly loaded page, type a
    // message and press Send the way a person would, then photograph the reply.

    private func runSelfTest() {
        let describe = """
        JSON.stringify({title: document.title,
                        buttons: document.querySelectorAll('button').length,
                        text: document.body.innerText.slice(0, 300)})
        """
        runScript(describe) { summary in
            self.log("self-test page: \(summary)")
            self.snapshot("app-snapshot.png") { self.selfTestSend() }
        }
    }

    private func selfTestSend() {
        let type = """
        (function () {
          const box = document.querySelector('textarea, [contenteditable="true"], [role="textbox"]');
          if (!box) return 'no message box found';
          box.focus();
          const typed = document.execCommand('insertText', false,
                                             'Reply with exactly these words: the engine works');
          const holds = (box.value !== undefined ? box.value : box.innerText).slice(0, 40);
          return 'typed into <' + box.tagName.toLowerCase() + '> (accepted: ' + typed +
                 ', it now holds: ' + JSON.stringify(holds) + ')';
        })()
        """
        let send = """
        (function () {
          const button = [...document.querySelectorAll('button')].find(b =>
            /send/i.test((b.getAttribute('aria-label') || '') + ' ' + b.innerText));
          if (!button) return 'no send button found';
          if (button.disabled) return 'the send button is disabled';
          button.click();
          return 'message sent';
        })()
        """
        runScript(type) { typed in
            self.log("self-test chat: \(typed)")
            // Give the page a moment to react to the text before pressing Send.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                self.runScript(send) { outcome in
                    self.log("self-test chat: \(outcome)")
                    guard outcome == "message sent" else {
                        self.snapshot("app-snapshot-chat.png") { NSApp.terminate(nil) }
                        return
                    }
                    // Allow for the model to load and answer.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                        self.runScript("document.body.innerText.slice(-500)") { tail in
                            self.log("self-test conversation: \(tail.replacingOccurrences(of: "\n", with: " | "))")
                            self.snapshot("app-snapshot-chat.png") { NSApp.terminate(nil) }
                        }
                    }
                }
            }
        }
    }

    private func runScript(_ script: String, then: @escaping (String) -> Void) {
        webView.evaluateJavaScript(script) { result, error in
            DispatchQueue.main.async {
                then(result as? String ?? "script failed (\(String(describing: error)))")
            }
        }
    }

    private func snapshot(_ name: String, then: @escaping () -> Void) {
        webView.takeSnapshot(with: nil) { image, _ in
            DispatchQueue.main.async {
                let path = self.logsDir + "/" + name
                if let tiff = image?.tiffRepresentation,
                   let bitmap = NSBitmapImageRep(data: tiff),
                   let png = bitmap.representation(using: .png, properties: [:]),
                   (try? png.write(to: URL(fileURLWithPath: path))) != nil {
                    self.log("self-test snapshot: \(path)")
                } else {
                    self.log("self-test snapshot failed: \(name)")
                }
                then()
            }
        }
    }
}

// Stop the engine when the app is asked to end from outside (kill, logout).
signal(SIGTERM, SIG_IGN)
let terminationSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
terminationSignal.setEventHandler { DispatchQueue.main.async { NSApp.terminate(nil) } }
terminationSignal.resume()

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
