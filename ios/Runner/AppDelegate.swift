import ActivityKit
import Flutter
import EventKit
import Security
import UIKit
import WebKit
import UserNotifications
import WidgetKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
    var navigation: FlutterMethodChannel?
    var initialDestination: String?
    private let reminderDelegate = ReminderNotificationDelegate()
    private let calendar = CalendarSync()
    private let haptics = ChargeHaptics()
    private let watch = WatchGatt()

    func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
        GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
        UNUserNotificationCenter.current().delegate = reminderDelegate
        reminderDelegate.openTimetable = { [weak self] in
            self?.navigation?.invokeMethod("timetable", arguments: nil)
        }
        guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "GugaTimetable") else { return }
        let messenger = registrar.messenger()
        navigation = FlutterMethodChannel(name: "guga/navigation", binaryMessenger: messenger)
        navigation?.setMethodCallHandler { [weak self] call, result in
            guard call.method == "initialDestination" else {
                result(FlutterMethodNotImplemented)
                return
            }
            result(self?.initialDestination)
            self?.initialDestination = nil
        }
        registrar.register(HtmlPreviewFactory(messenger), withId: "guga/html_preview")
        registrar.register(SchoolViewFactory(messenger), withId: "guga/school")
        FlutterMethodChannel(name: "guga/platform", binaryMessenger: messenger)
            .setMethodCallHandler { [calendar = self.calendar, haptics = self.haptics, watch = self.watch] call, result in
                let center = UNUserNotificationCenter.current()
                func finish(_ value: Any?) { DispatchQueue.main.async { result(value) } }
                switch call.method {
                case "calendarSync":
                    calendar.handle(call.arguments as? [String: Any] ?? [:], finish)
                case "permission":
                    center.getNotificationSettings { finish([.authorized, .provisional].contains($0.authorizationStatus)) }
                case "requestPermission":
                    center.requestAuthorization(options: [.alert, .sound]) { allowed, _ in finish(allowed) }
                case "sendToWrist", "testReminder":
                    let args = call.arguments as? [String: Any]
                    let content = UNMutableNotificationContent()
                    content.title = args?["title"] as? String ?? "咕嘎课前提醒"
                    content.body = args?["body"] as? String ?? "收到这条消息，说明手机通知正常。"
                    content.sound = .default
                    let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
                    let request = UNNotificationRequest(identifier: "wrist.\(call.method)", content: content, trigger: trigger)
                    center.add(request) { error in finish(error == nil) }
                case "notificationSettings":
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    result(nil)
                case "openUrl":
                    // 关于页的 GitHub 链接：交给系统浏览器打开。
                    if let text = call.arguments as? String, let url = URL(string: text) {
                        UIApplication.shared.open(url) { finish($0) }
                    } else { result(false) }
                case "forgetProfile":
                    if #available(iOS 17.0, *), let text = call.arguments as? String, let id = UUID(uuidString: text) {
                        WKWebsiteDataStore.remove(forIdentifier: id) { error in
                            finish(error == nil ? nil : FlutterError(code:"profile",message:"学校会话清理失败",details:nil))
                        }
                    } else { result(nil) }
                case "project":
                    guard let json = call.arguments as? String, let data = json.data(using: .utf8),
                          let snapshot = try? JSONDecoder().decode(WidgetSnapshot.self, from:data),
                          let defaults = UserDefaults(suiteName: WidgetSnapshot.group) else {
                        result(FlutterError(code:"snapshot",message:"课表投影无效",details:nil)); return
                    }
                    defaults.set(data, forKey:"schedule")
                    if #available(iOS 14.0, *) { WidgetCenter.shared.reloadAllTimelines() }
                    if #available(iOS 16.2, *) { ClassActivity.sync(snapshot) }
                    center.getPendingNotificationRequests { existing in
                        center.removePendingNotificationRequests(withIdentifiers:existing.map(\.identifier).filter { $0.hasPrefix("guga.") })
                        let group = DispatchGroup()
                        let lock = NSLock()
                        var failed = false
                        for (index, reminder) in snapshot.reminders.prefix(64).enumerated() {
                            let delay = Date(timeIntervalSince1970:reminder.time / 1000).timeIntervalSinceNow
                            guard delay > 0 else { continue }
                            let content = UNMutableNotificationContent()
                            content.title=reminder.title; content.body=reminder.body; content.sound = .default
                            let trigger = UNTimeIntervalNotificationTrigger(timeInterval:max(1,delay),repeats:false)
                            group.enter()
                            center.add(UNNotificationRequest(identifier:"guga.\(index)",content:content,trigger:trigger)) { error in
                                if error != nil { lock.lock(); failed=true; lock.unlock() }
                                group.leave()
                            }
                        }
                        group.notify(queue:.main) {
                            result(failed ? FlutterError(code:"schedule",message:"系统未接受部分提醒",details:nil) : nil)
                        }
                    }
                case "liveActivity":
                    if #available(iOS 16.2, *) { result(ActivityAuthorizationInfo().areActivitiesEnabled) } else { result(false) }
                case "chargeHaptic":
                    let args = call.arguments as? [String: Any] ?? [:]
                    result(haptics.handle(phase: args["phase"] as? String ?? "", tune: args["tune"] as? [String: Any]))
                case "exact": result(true)
                case "pinWidget": result(false)
                default: if !watch.handle(call, result) { result(FlutterMethodNotImplemented) }
                }
            }
    }
}

/// 锁屏实时活动：只在 App 前台时开始和更新（App 每次回到前台或课表变化都会调用 project）。
/// 同一时间只保留一个活动，换到下一节课时原地更新，灵动岛和锁屏会带过渡动画。
@available(iOS 16.2, *)
private enum ClassActivity {
    static func sync(_ snapshot: WidgetSnapshot) {
        let now = Date()
        let live = Activity<ClassActivityAttributes>.activities.filter {
            $0.activityState == .active || $0.activityState == .stale
        }
        guard snapshot.keepAlive, let state = snapshot.activityState(at: now) else {
            Task { for activity in live { await activity.end(nil, dismissalPolicy: .immediate) } }
            return
        }
        // 系统在 staleDate 重新渲染一次：还没上课时定在上课时刻，上课中定在下课时刻。
        let content = ActivityContent(state: state, staleDate: now < state.start ? state.start : state.end)
        Task {
            guard let current = live.first else {
                // 后台调用或用户在系统设置里关了实时活动时系统会拒绝，等下次回到前台再试。
                _ = try? Activity.request(attributes: ClassActivityAttributes(), content: content, pushType: nil)
                return
            }
            for extra in live.dropFirst() { await extra.end(nil, dismissalPolicy: .immediate) }
            if current.content.state != state || current.content.staleDate != content.staleDate {
                await current.update(content)
            }
        }
    }
}

private final class CalendarSync {
    private struct Registry: Codable {
        let calendar: String
        var events: [String: String]
    }

    private let store = EKEventStore()
    private var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("guga-calendar-events.json")
    }

    private var allowed: Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        if #available(iOS 17.0, *) { return status == .fullAccess }
        return status == .authorized
    }

    func handle(_ args: [String: Any], _ finish: @escaping (Any?) -> Void) {
        let action = args["action"] as? String
        if action == "permission" {
            if allowed { finish(true); return }
            if #available(iOS 17.0, *) {
                store.requestFullAccessToEvents { granted, _ in finish(granted) }
            } else {
                store.requestAccess(to: .event) { granted, _ in finish(granted) }
            }
            return
        }
        guard allowed else {
            finish(FlutterError(code: "calendar_permission", message: "日历权限已关闭", details: nil))
            return
        }
        do {
            let reg = FileManager.default.fileExists(atPath: file.path)
                ? try JSONDecoder().decode(Registry.self, from: Data(contentsOf: file))
                : nil
            let id = args["id"] as? String
            let owned = reg?.calendar == id ? id.flatMap { store.calendar(withIdentifier: $0) } : nil
            switch action {
            case "snapshot":
                let fields = owned.map { calendar in
                    (reg?.events ?? [:]).compactMapValues { identifier -> [String: Any]? in
                        guard let event = store.event(withIdentifier: identifier),
                              event.calendar.calendarIdentifier == calendar.calendarIdentifier else { return nil }
                        return [
                            "title": event.title ?? "",
                            "location": event.location ?? "",
                            "teacher": event.notes ?? "",
                            "start": Int64((event.startDate.timeIntervalSince1970 * 1000).rounded()),
                            "end": Int64((event.endDate.timeIntervalSince1970 * 1000).rounded()),
                            "hasAlarm": event.hasAlarms,
                        ]
                    }
                } ?? [:]
                finish(["id": owned?.calendarIdentifier as Any? ?? NSNull(), "events": fields])
            case "apply":
                guard let calendar = try (owned ?? createCalendar()) else {
                    let permitted = allowed
                    finish(FlutterError(
                        code: permitted ? "calendar_source" : "calendar_permission",
                        message: permitted ? "系统没有可创建课表日历的账户" : "日历权限已关闭",
                        details: nil
                    ))
                    return
                }
                do {
                    try apply(args, to: calendar, known: owned == nil ? [:] : reg?.events ?? [:])
                } catch {
                    let createdId = owned == nil ? calendar.calendarIdentifier : nil
                    store.reset()
                    if let createdId = createdId, let created = store.calendar(withIdentifier: createdId) {
                        try? store.removeCalendar(created, commit: true)
                    }
                    throw error
                }
                finish(calendar.calendarIdentifier)
            case "remove":
                if let owned = owned { try store.removeCalendar(owned, commit: true) }
                if let reg = reg, reg.calendar == id { try FileManager.default.removeItem(at: file) }
                finish(nil)
            default: finish(FlutterMethodNotImplemented)
            }
        } catch {
            finish(FlutterError(
                code: allowed ? "calendar" : "calendar_permission", message: "系统日历同步失败", details: nil
            ))
        }
    }

    private func createCalendar() throws -> EKCalendar? {
        let sources = store.sources
        var candidates = sources.filter { $0.sourceType == .local }
        candidates += sources.filter { $0.sourceType == .calDAV && $0.title == "iCloud" }
        if let fallback = store.defaultCalendarForNewEvents?.source {
            candidates.append(fallback)
        }

        // 保存失败后重置 EventKit，下一次用标识重新取得来源。
        let identifiers = candidates.map(\.sourceIdentifier)
        var tried = Set<String>()
        for identifier in identifiers {
            guard tried.insert(identifier).inserted,
                  let source = store.source(withIdentifier: identifier) else { continue }
            let calendar = EKCalendar(for: .event, eventStore: store)
            calendar.title = "咕嘎课程表"
            calendar.source = source
            calendar.cgColor = UIColor.systemBlue.cgColor
            do {
                try store.saveCalendar(calendar, commit: true)
            } catch {
                store.reset()
                continue
            }
            if calendar.allowsContentModifications { return calendar }
            try store.removeCalendar(calendar, commit: true)
        }
        return nil
    }

    private func apply(_ args: [String: Any], to calendar: EKCalendar, known: [String: String]) throws {
        var registry = Registry(calendar: calendar.calendarIdentifier, events: known)
        func event(_ key: String) -> EKEvent? {
            guard let identifier = known[key], let event = store.event(withIdentifier: identifier),
                  event.calendar.calendarIdentifier == calendar.calendarIdentifier else { return nil }
            return event
        }
        for key in args["delete"] as? [String] ?? [] {
            if let old = event(key) { try store.remove(old, span: .thisEvent, commit: false) }
            registry.events.removeValue(forKey: key)
        }
        var updated: [String: EKEvent] = [:]
        for (key, data) in args["upsert"] as? [String: [String: Any]] ?? [:] {
            guard let start = data["start"] as? NSNumber, let end = data["end"] as? NSNumber else { continue }
            let item = event(key) ?? EKEvent(eventStore: store)
            item.calendar = calendar
            item.title = data["title"] as? String
            item.location = data["location"] as? String
            item.notes = data["teacher"] as? String
            item.timeZone = TimeZone(identifier: "Asia/Shanghai")
            item.startDate = Date(timeIntervalSince1970: start.doubleValue / 1000)
            item.endDate = Date(timeIntervalSince1970: end.doubleValue / 1000)
            item.alarms = nil
            try store.save(item, span: .thisEvent, commit: false)
            updated[key] = item
        }
        try store.commit()
        for (key, item) in updated { registry.events[key] = item.eventIdentifier }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(registry).write(to: file, options: .atomic)
    }
}

private final class ReminderNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    var openTimetable: (() -> Void)?

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        if #available(iOS 14.0, *) {
            completion([.banner, .list, .sound])
        } else {
            completion([.alert, .sound])
        }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completion: @escaping () -> Void) {
        DispatchQueue.main.async {
            self.openTimetable?()
            completion()
        }
    }
}

final class SchoolViewFactory: NSObject, FlutterPlatformViewFactory {
    let messenger: FlutterBinaryMessenger
    init(_ messenger: FlutterBinaryMessenger) { self.messenger = messenger }
    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }
    func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
        SchoolBrowser(frame:frame, id:viewId, args:args as? [String:Any] ?? [:], messenger:messenger)
    }
}

final class SchoolBrowser: NSObject, FlutterPlatformView, WKNavigationDelegate, WKUIDelegate {
    let web: WKWebView
    let channel: FlutterMethodChannel
    var origins: Set<String>
    let capture: Set<String>
    let askOrigins: Bool
    var pendingOrigin: URL?
    let redirect, target, prepare: String?
    let entry: URL?
    var progressWatch: NSKeyValueObservation?
    init(frame:CGRect,id:Int64,args:[String:Any],messenger:FlutterBinaryMessenger) {
        origins = Set(args["origins"] as? [String] ?? [])
        capture = Set(args["captureOrigins"] as? [String] ?? [])
        askOrigins = args["askOrigins"] as? Bool == true
        redirect = args["redirectUrl"] as? String
        target = args["targetUrl"] as? String
        prepare = args["prepareUrl"] as? String
        entry = URL(string:args["url"] as? String ?? "")
        let config = WKWebViewConfiguration()
        // WKWebView 默认标识没有 Safari 和 Version，青果等教务按标识认浏览器时会判成「未知类型浏览器」拦下；
        // 补成和 iPhone Safari 相同的结尾。
        let os = UIDevice.current.systemVersion.split(separator: ".").prefix(2).joined(separator: ".")
        config.applicationNameForUserAgent = "Version/\(os) Mobile/15E148 Safari/604.1"
        if #available(iOS 17.0, *), let id = UUID(uuidString:args["profile"] as? String ?? "") {
            config.websiteDataStore = WKWebsiteDataStore(forIdentifier:id)
        } else { config.websiteDataStore = .nonPersistent() }
        web = WKWebView(frame:frame, configuration:config)
        channel = FlutterMethodChannel(name:"guga/school/\(id)",binaryMessenger:messenger)
        super.init()
        web.navigationDelegate=self
        web.uiDelegate=self
        progressWatch = web.observe(\.estimatedProgress) { [weak self] web, _ in
            self?.channel.invokeMethod("progress", arguments: Int(web.estimatedProgress * 100))
        }
        channel.setMethodCallHandler { [weak self] call,result in
            guard let self = self else { result(nil); return }
            switch call.method {
            case "origin": result(self.origin(self.web.url))
            case "start": if self.askOrigins { self.load() }; result(nil)
            case "allowOrigin":
                guard self.askOrigins, let url = self.pendingOrigin, let approved = self.origin(url),
                      approved == call.arguments as? String else { result(false); return }
                self.pendingOrigin = nil
                self.origins.insert(approved)
                self.web.load(URLRequest(url: url))
                result(true)
            case "back": let can = self.web.canGoBack; if can { self.web.goBack() }; result(can)
            case "reload": self.load(); result(nil)
            case "stop": self.web.stopLoading(); result(nil)
            case "evaluate":
                guard let current = self.origin(self.web.url), self.capture.contains(current), let script = call.arguments as? String else {
                    result(FlutterError(code:"origin",message:"请先进入学校课表页面",details:nil)); return
                }
                self.web.evaluateJavaScript(script) { value,error in
                    if error != nil { result(FlutterError(code:"page",message:"学校页面已变化",details:nil)) }
                    else if let value = value as? String { result(value) }
                    else if let value = value as? NSNumber { result(value.stringValue) }
                    else { result(nil) }
                }
            default: result(FlutterMethodNotImplemented)
            }
        }
        if !askOrigins { load() }
    }
    func view() -> UIView { web }
    func origin(_ url:URL?) -> String? {
        guard let url = url, let scheme = url.scheme?.lowercased(), ["http","https"].contains(scheme),
              let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        let port = url.port.flatMap { $0 == (scheme == "https" ? 443 : 80) ? nil : String($0) }
        return scheme + "://" + host + (port.map { ":" + $0 } ?? "")
    }
    func allowed(_ url:URL?) -> Bool { origin(url).map { origins.contains($0) } ?? false }
    func load() { if allowed(entry), let url = entry { web.load(URLRequest(url:url)) } }
    // 和 Android 关掉多窗口一致：window.open 和 target=_blank 在当前页打开，不另开页面。
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        webView.load(action.request)
        return nil
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url
        let inlineFrame = action.targetFrame?.isMainFrame == false &&
            (url?.absoluteString == "about:blank" || url?.absoluteString == "about:srcdoc")
        let ok = inlineFrame || allowed(url)
        decisionHandler(ok ? .allow : .cancel)
        // 没有目标框架的是要开新窗口的链接，会在当前页打开，按主框架处理。
        if !ok && action.targetFrame?.isMainFrame != false {
            guard askOrigins else {
                channel.invokeMethod("error", arguments: "当前链接超出此学校登记的认证域名")
                return
            }
            guard let url = url, let target = origin(url), target.hasPrefix("https://") else {
                channel.invokeMethod("error", arguments: "教务认证跳转只支持 HTTPS 链接")
                return
            }
            guard action.request.httpMethod == "GET" else {
                channel.invokeMethod("error", arguments: "无法打开跨域教务认证请求，请返回学校登录页重试")
                return
            }
            guard pendingOrigin == nil else { return }
            pendingOrigin = url
            channel.invokeMethod("askOrigin", arguments: ["origin": target, "url": url.absoluteString]) { [weak self] _ in
                if self?.pendingOrigin == url { self?.pendingOrigin = nil }
            }
        }
    }
    func webView(_ webView:WKWebView,didStartProvisionalNavigation navigation:WKNavigation!) {
        pendingOrigin = nil
        channel.invokeMethod("loading",arguments:nil)
    }
    func webView(_ webView:WKWebView,didFinish navigation:WKNavigation!) { let current = webView.url?.absoluteString ?? ""
        var next: String?
        if let redirect = redirect, current.hasPrefix(redirect), current != target { next = target }
        else if let target = target, current.hasPrefix(target) { next = prepare }
        if let next = next, let url = URL(string:next), allowed(url) { webView.load(URLRequest(url:url)) }
        else { channel.invokeMethod("page",arguments:origin(webView.url)) }
    }
    func webView(_ webView:WKWebView,didFailProvisionalNavigation navigation:WKNavigation!,withError error:Error) {
        reportPageLoadFailure(error)
    }
    func webView(_ webView:WKWebView,didFail navigation:WKNavigation!,withError error:Error) {
        reportPageLoadFailure(error)
    }
    // 沈阳理工教务只下发叶证书，链要靠系统按 AIA 联网补，补不到就建不出通向受信任根的链。只对这个域
    // 补上沈理校园同款的中间证书，仍由系统根证书、有效期和主机名校验；不通过照旧交给系统默认处理。
    // 它只支持无前向保密的套件，另在 Info.plist 给 sylu.edu.cn 放宽了 ATS 的前向保密要求。
    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
                 completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace, host = space.host.lowercased()
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              host == "sylu.edu.cn" || host.hasSuffix(".sylu.edu.cn"),
              let trust = space.serverTrust, let leaf = SecTrustGetCertificateAtIndex(trust, 0) else {
            completionHandler(.performDefaultHandling, nil); return
        }
        // iOS 没有往已有信任对象里加证书的接口，用叶证书加补链证书新建一份，按同一主机名的 SSL 策略校验。
        var fixed: SecTrust?
        let chain = ([leaf] + SyluTrustChain.certificates) as CFArray
        if SecTrustCreateWithCertificates(chain, SecPolicyCreateSSL(true, space.host as CFString), &fixed) == errSecSuccess,
           let fixed = fixed, SecTrustEvaluateWithError(fixed, nil) {
            completionHandler(.useCredential, URLCredential(trust: fixed))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
    private func reportPageLoadFailure(_ error: Error) {
        let failure = error as NSError
        if failure.domain == NSURLErrorDomain && failure.code == NSURLErrorCancelled { return }
        var kind = "failed", detail: String? = nil
        if failure.domain == NSURLErrorDomain {
            switch failure.code {
            case NSURLErrorTimedOut, NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed,
                 NSURLErrorCannotConnectToHost, NSURLErrorNotConnectedToInternet:
                kind = "offline"
            case NSURLErrorServerCertificateHasBadDate:
                kind = "certificate"; detail = "expired"
            case NSURLErrorServerCertificateNotYetValid:
                kind = "certificate"; detail = "date"
            case NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasUnknownRoot:
                kind = "certificate"; detail = "untrusted"
            case NSURLErrorSecureConnectionFailed, NSURLErrorClientCertificateRejected:
                kind = "certificate"; detail = "handshake"
            default: break
            }
        }
        channel.invokeMethod("pageLoadError", arguments: ["kind": kind, "detail": detail.map { $0 as Any } ?? NSNull()])
    }
    deinit { progressWatch?.invalidate(); channel.setMethodCallHandler(nil); web.stopLoading() }
}

/// 沈阳理工教务的补链证书，与沈理校园 python-edu-service/certs/sylu-academic-chain.pem 同一组，学校换证书时两边同步更新：
/// TrustAsia OV TLS RSA CA 2024（DER SHA-256 d0b626c8…5b0f，2034-05-15 到期）、
/// Certum Trusted Network CA 交叉签名的 TrustAsia TLS RSA Root CA（ce0df856…5887，2029-01-14 到期）。
/// 只作中间证书参与建链，不含自签名根。
private enum SyluTrustChain {
    static let certificates: [SecCertificate] = [
        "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",
    ].compactMap { Data(base64Encoded: $0).flatMap { SecCertificateCreateWithData(nil, $0 as CFData) } }
}

final class HtmlPreviewFactory: NSObject, FlutterPlatformViewFactory {
    private let messenger: FlutterBinaryMessenger
    init(_ messenger: FlutterBinaryMessenger) { self.messenger = messenger; super.init() }
    func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }
    func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments args: Any?) -> FlutterPlatformView {
        HtmlPreview(frame: frame, html: args as? String ?? "",
                    channel: FlutterMethodChannel(name: "guga/html_preview/\(viewId)", binaryMessenger: messenger))
    }
}

final class HtmlPreview: NSObject, FlutterPlatformView, WKNavigationDelegate {
    private let web: WKWebView
    private var titleWatch: NSKeyValueObservation?
    init(frame: CGRect, html: String, channel: FlutterMethodChannel) {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        web = WKWebView(frame: frame, configuration: config)
        super.init()
        web.navigationDelegate = self
        web.allowsLinkPreview = false
        // 外层页面用标题传出内容高度，网页本身接触不到任何原生接口。
        titleWatch = web.observe(\.title, options: [.new]) { view, _ in
            guard let title = view.title, title.hasPrefix("guga-height:"),
                  let height = Int(title.dropFirst("guga-height:".count)),
                  (160...520).contains(height) else { return }
            channel.invokeMethod("height", arguments: height)
        }
        let filters = ["^https?:", "^wss?:", "^ftp:", "^file:"].map { pattern in
            ["trigger": ["url-filter": pattern], "action": ["type": "block"]]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: filters),
              let rules = String(data: data, encoding: .utf8) else { return }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "GugaOffline", encodedContentRuleList: rules) { [weak self] list, _ in
            guard let self = self, let list = list else { return }
            self.web.configuration.userContentController.add(list)
            self.web.loadHTMLString(html, baseURL: nil)
        }
    }
    func view() -> UIView { web }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let url = action.request.url?.absoluteString ?? ""
        decisionHandler(action.navigationType == .other && (url == "about:blank" || url == "about:srcdoc") ? .allow : .cancel)
    }
    deinit {
        titleWatch?.invalidate()
        web.stopLoading()
    }
}
