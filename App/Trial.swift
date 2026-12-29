import AVFoundation
import UIKit
import WebKit
import AVKit

let fixtures = Bundle.main.bundleURL.appendingPathComponent("Fixtures", isDirectory: true)
func allowed(_ u: URL) -> Bool {
    secure(u) || ["video","late","frame","auto","empty","home"].contains {
        u == fixtures.appendingPathComponent($0 + ".html")
    }
}

@MainActor
final class Trial: NSObject, WKNavigationDelegate, WKScriptMessageHandler, AVPictureInPictureControllerDelegate {
    struct Pick {
        let frame: WKFrameInfo
        let token: String
        let index: Int
        let score: Int
        let url: URL?
    }
    let mode: Mode
    let stage: UIView
    let store: WKWebsiteDataStore
    let output: (String,Int) -> Void
    let world = WKContentWorld.world(name: "MediaLab")
    var web: WKWebView?
    var player: AVPlayer?
    var layer: AVPlayerLayer?
    var pip: AVPictureInPictureController?
    var best: Pick?
    var chosen: Pick?
    var stopped = false, requested = false, active = false, audio = false
    var deciding = false, moved = false, rendered = false, possible = false
    var poll: Timer?
    var lastStatus = -1, itemStatus = -1
    var userAgent: String?
    var clock: Double?
    var generation = 0

    init(_ mode: Mode, _ stage: UIView, _ store: WKWebsiteDataStore, _ output: @escaping (String,Int)->Void) {
        self.mode = mode
        self.stage = stage
        self.store = store
        self.output = output
    }
    func log(_ name: String, _ n: Int = 0) { if !stopped { output(name,n) } }
    func later(_ seconds: Double, _ action: @escaping (Trial)->Void) {
        DispatchQueue.main.asyncAfter(deadline: .now()+seconds) { [weak self] in
            if let self, !self.stopped { action(self) }
        }
    }
    func start(_ url: URL) {
        guard allowed(url) else { stop("invalid"); return }
        later(30) { if !$0.active { $0.log("timeout"); $0.stop("deadline") } }
        if mode.av && mode != .agent && secure(url) && ["mp4","hls"].contains(kind(url)) {
            log("direct." + kind(url))
            prepare(url)
            return
        }
        let c = WKWebViewConfiguration()
        c.websiteDataStore = store
        c.allowsInlineMediaPlayback = true
        c.allowsPictureInPictureMediaPlayback = true
        c.mediaTypesRequiringUserActionForPlayback = mode == .relaxed ? [] : .all
        guard let file = Bundle.main.url(forResource:"Probe",withExtension:"js"),
              let script = try? String(contentsOf:file, encoding:.utf8) else { stop("probeMissing"); return }
        c.userContentController.add(self, contentWorld:world, name:"lab")
        c.userContentController.addUserScript(WKUserScript(source:script,injectionTime:.atDocumentStart,
                                                          forMainFrameOnly:false,in:world))
        let w = WKWebView(frame:stage.bounds,configuration:c)
        web = w
        w.navigationDelegate = self
        w.autoresizingMask = [.flexibleWidth,.flexibleHeight]
        w.isHidden = mode == .hidden
        stage.addSubview(w)
        log("mounted",w.window == nil ? 0 : 1)
        log("load")
        if url.isFileURL { w.loadFileURL(url,allowingReadAccessTo:fixtures) }
        else { w.load(URLRequest(url:url)) }
    }
    func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy)->Void) {
        let u = action.request.url
        decisionHandler(u.map(allowed) == true || u?.scheme == "about" ? .allow : .cancel)
    }
    func webView(_ view: WKWebView, didCommit navigation: WKNavigation!) {
        generation += 1
        best = nil
        deciding = false
        if chosen != nil { stop("documentChanged") } else { log("commit") }
    }
    func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) { log("loaded") }
    func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        log("loadError",(error as NSError).code)
    }
    func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        log("provisionalError",(error as NSError).code)
    }
    func webViewWebContentProcessDidTerminate(_ view: WKWebView) { stop("processLost") }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard !stopped, let web, message.webView === web,
              let d = message.body as? [String:Any], let event = d["event"] as? String,
              let value = d["value"] as? Int else { return }
        switch event {
        case "candidate":
            guard chosen == nil, let token = d["token"] as? String,
                  token.range(of:"^[0-9]{1,10}-[0-9]{1,10}$",options:.regularExpression) != nil,
                  let i = d["i"] as? Int else { return }
            let u = (d["url"] as? String).flatMap { URL(string:$0) }
            log("found." + kind(u),value)
            guard d["protected"] as? Bool == false else { log("protected"); return }
            if mode.av {
                guard let u, secure(u) || u == fixtures.appendingPathComponent("sample.mp4"),
                      ["hls","mp4"].contains(kind(u)) else { log("contextRequired"); return }
            }
            if value > (best?.score ?? -1) {
                best = Pick(frame:message.frameInfo,token:token,index:i,score:value,url:u)
            }
            if !deciding {
                deciding = true
                let id = generation
                later(0.8) { if $0.generation == id { $0.select() } }
            }
        case "frame":
            if message.frameInfo.isMainFrame, let ua = d["ua"] as? String, ua.utf8.count <= 512,
               ua.utf8.allSatisfy({ $0 >= 32 && $0 < 127 }) { userAgent = ua }
            log(event,value)
        case "ready","muted","sitePlaying","visibility","playCall","playResolved","playError","pipCall",
             "pipError","webkitReturned","standardResolved","unsupported","pause","waiting","error":
            log(event,value)
        case "advanced","playing":
            log(event,value)
            if !mode.av && mode != .manual && !requested { request() }
        case "entered": active = true; log("pip.active")
        case "left": active = false; log("pip.left"); stop("exit")
        case "encrypted","removed","ended": stop(event)
        default: break
        }
    }
    func select() {
        guard let p = best else { return }
        chosen = p
        log(p.frame.isMainFrame ? "selected.main" : "selected.iframe",p.index)
        log("source." + kind(p.url))
        if mode.av { invoke("check") }
        else if mode != .manual { invoke("play") } else { log("awaitingTap") }
    }
    func invoke(_ step: String) {
        guard !stopped, let p = chosen, let web else { return }
        log("eval." + step)
        let js = "lab('\(p.token)',\(p.index),'\(step)',\(mode == .timer))"
        web.evaluateJavaScript(js,in:p.frame,in:world) { [weak self] result in
            switch result {
            case .success(let ok):
                guard let self, !self.stopped else { return }
                let valid = ok as? Bool == true
                self.log("evalReturned",valid ? 1 : 0)
                if !valid { self.stop("staleCandidate"); return }
                if step == "check", let url = p.url {
                    self.releaseWeb()
                    self.prepare(url)
                }
            case .failure(let e): self?.log("evalError",(e as NSError).code)
            }
        }
    }
    func activate() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback,mode:.moviePlayback)
            try session.setActive(true)
            audio = true
            log("audioOn")
        } catch { log("audioError",(error as NSError).code) }
    }
    func prepare(_ url: URL) {
        log("prepare")
        guard mode == .session || mode == .agent, secure(url) else { install(url,[:]); return }
        web = nil
        store.httpCookieStore.getAllCookies { [weak self] cookies in
            guard let self, !self.stopped else { return }
            let matching = cookies.filter {
                let path = $0.path
                return $0.domain.lowercased() == url.host?.lowercased() &&
                    (url.path == path || url.path.hasPrefix(path.hasSuffix("/") ? path : path+"/")) &&
                    ($0.expiresDate ?? .distantFuture) > Date()
            }
            self.log("cookieCount",matching.count)
            var options: [String:Any] = [AVURLAssetHTTPCookiesKey:matching]
            if self.mode == .agent, let ua = self.userAgent, !ua.isEmpty {
                options[AVURLAssetHTTPUserAgentKey] = ua
                self.log("uaApplied")
            }
            self.install(url,options)
        }
    }
    func install(_ url: URL, _ options: [String:Any]) {
        activate()
        let item = AVPlayerItem(asset:AVURLAsset(url:url,options:options))
        let p = AVPlayer(playerItem:item)
        player = p
        let l = AVPlayerLayer(player:p)
        layer = l
        l.frame = stage.bounds
        stage.layer.addSublayer(l)
        if AVPictureInPictureController.isPictureInPictureSupported() {
            pip = AVPictureInPictureController(playerLayer:l)
            pip?.delegate = self
        }
        log("pip.support",pip == nil ? 0 : 1)
        poll = Timer.scheduledTimer(withTimeInterval:0.25,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        log("play.request")
        p.play()
    }
    func tick() {
        guard !stopped, let p = player, let item = p.currentItem else { return }
        if item.status.rawValue != itemStatus {
            itemStatus = item.status.rawValue
            log("itemStatus",itemStatus)
        }
        if item.status == .failed {
            if let code = item.errorLog()?.events.last?.errorStatusCode { log("transport",code) }
            log("itemError",(item.error as NSError?)?.code ?? 0)
            stop("failed")
            return
        }
        if item.status == .readyToPlay && !moved && item.asset.hasProtectedContent { stop("protected"); return }
        let status = p.timeControlStatus.rawValue
        if status != lastStatus { log("timeControl",status); lastStatus = status }
        if !rendered && layer?.isReadyForDisplay == true { rendered = true; log("firstFrame") }
        let time = p.currentTime().seconds
        if clock == nil && time.isFinite { clock = time; log("clock") }
        if !moved, let clock, time > clock + 0.15, p.timeControlStatus == .playing {
            moved = true
            log("advanced")
        }
        if possible != (pip?.isPictureInPicturePossible == true) {
            possible.toggle()
            log("pip.possible",possible ? 1 : 0)
        }
        if mode != .tap && !requested && possible && moved && rendered { request() }
        if item.duration.seconds.isFinite && time >= item.duration.seconds && p.rate == 0 { stop("ended") }
    }
    func request() {
        guard !stopped, !active else { return }
        requested = true
        if mode.av {
            guard let pip, pip.isPictureInPicturePossible else { log("pip.unavailable"); requested = false; return }
            log("pip.request")
            pip.startPictureInPicture()
        } else { invoke("pip") }
        later(6) { if !$0.active { $0.log("pip.unconfirmed") } }
    }
    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        active = true
        log("pip.active",controller.isPictureInPictureActive ? 1 : 0)
    }
    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    failedToStartPictureInPictureWithError error: Error) {
        log("pip.failure",(error as NSError).code)
    }
    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        active = false
        log("pip.left")
        stop("exit")
    }
    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool)->Void) {
        log("restore")
        completionHandler(false)
    }
    func releaseWeb() {
        guard let w = web else { return }
        w.configuration.userContentController.removeScriptMessageHandler(forName:"lab",contentWorld:world)
        w.navigationDelegate = nil
        w.pauseAllMediaPlayback(completionHandler:nil)
        w.stopLoading()
        w.removeFromSuperview()
        web = nil
        chosen = nil
        best = nil
        log("webReleased")
    }
    func stop(_ reason: String) {
        guard !stopped else { return }
        log("stop." + reason)
        stopped = true
        poll?.invalidate()
        pip?.delegate = nil
        pip?.stopPictureInPicture()
        player?.pause()
        player?.replaceCurrentItem(with:nil)
        layer?.removeFromSuperlayer()
        player = nil
        layer = nil
        pip = nil
        releaseWeb()
        if audio {
            do { try AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation) }
            catch { output("audioOffError",(error as NSError).code) }
        }
        output("cleanup",0)
    }
}
