import AVFoundation
import UIKit
import WebKit
import AVKit

@main
final class Launch: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let w = UIWindow(frame:UIScreen.main.bounds)
        w.rootViewController = Lab()
        w.makeKeyAndVisible()
        window = w
        return true
    }
}

final class Lab: UIViewController, WKUIDelegate, UITextFieldDelegate, WKNavigationDelegate {
    let store = WKWebsiteDataStore.nonPersistent()
    lazy var reader: WKWebView = {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = store
        c.mediaTypesRequiringUserActionForPlayback = .all
        c.allowsInlineMediaPlayback = true
        c.allowsPictureInPictureMediaPlayback = false
        return WKWebView(frame:.zero,configuration:c)
    }()
    let stage = UIView()
    let field = UITextField()
    let status = UILabel()
    let picker = UIButton(type:.system)
    var mode = Mode.web
    var trial: Trial?
    var last: URL?
    var origin: CGFloat = 0
    var trace = Trace(build:Bundle.main.object(forInfoDictionaryKey:"LabSHA") as? String ?? "local",
                      os:UIDevice.current.systemVersion)
    func button(_ title:String, _ action:@escaping (Lab)->Void) -> UIButton {
        let b = UIButton(type:.system)
        b.configuration = .tinted()
        b.configuration?.title = title
        b.configuration?.contentInsets = .init(top:9,leading:5,bottom:9,trailing:5)
        b.titleLabel?.adjustsFontSizeToFitWidth = true
        b.addAction(UIAction { [weak self] _ in if let self { action(self) } },for:.touchUpInside)
        return b
    }
    func row(_ items:[UIView]) -> UIStackView {
        let s = UIStackView(arrangedSubviews:items)
        s.spacing = 5
        return s
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.tintColor = .systemTeal
        field.keyboardType = .URL
        field.placeholder = "Địa chỉ HTTPS"
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.clearButtonMode = .whileEditing
        field.borderStyle = .roundedRect
        field.delegate = self
        field.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        reader.uiDelegate = self
        reader.navigationDelegate = self
        reader.allowsBackForwardNavigationGestures = true
        status.numberOfLines = 2
        status.font = .monospacedSystemFont(ofSize:12,weight:.medium)
        status.text = "MEDIA LAB   /   01\nGiữ link hoặc nhập URL rồi bấm PiP"
        picker.showsMenuAsPrimaryAction = true
        refresh()
        let top = row([button("Mẫu"){$0.home()},field,button("Mở"){$0.enter(false)},button("PiP"){$0.enter(true)}])
        let controls = row([picker,button("Lại"){ if let u = $0.last { $0.run(u) } },
                            button("Hủy"){$0.trial?.stop("cancel")},button("TRACE"){$0.report()}])
        let manual = row([button("▶ Phát"){ lab in
            lab.record("tap.play")
            if let p = lab.trial?.player { p.play() } else { lab.trial?.invoke("play") }
        },button("↗ PiP"){ $0.record("tap.pip"); $0.trial?.request() },
        button("Đúng"){ $0.record("owner.correct") },button("Sai"){ $0.record("owner.wrong") }])
        manual.distribution = .fillEqually
        let stack = UIStackView(arrangedSubviews:[top,controls,reader,status,manual])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let g = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([stack.topAnchor.constraint(equalTo:g.topAnchor),
            stack.leadingAnchor.constraint(equalTo:g.leadingAnchor,constant:10),
            stack.trailingAnchor.constraint(equalTo:g.trailingAnchor,constant:-10),
            stack.bottomAnchor.constraint(equalTo:g.bottomAnchor,constant:-4),
            status.heightAnchor.constraint(equalToConstant:34)])
        stage.backgroundColor = .black
        stage.layer.cornerRadius = 12
        stage.clipsToBounds = true
        stage.isHidden = true
        view.addSubview(stage)
        for name in [UIApplication.didEnterBackgroundNotification,UIApplication.didBecomeActiveNotification,
                     UIApplication.didReceiveMemoryWarningNotification,AVAudioSession.interruptionNotification,
                     AVAudioSession.routeChangeNotification] {
            NotificationCenter.default.addObserver(self,selector:#selector(note(_:)),name:name,object:nil)
        }
        home()
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let r = reader.frame
        let p = reader.convert(reader.bounds,to:view)
        stage.frame = CGRect(x:p.minX,y:p.maxY-min(180,r.height*0.48),width:r.width,height:min(180,r.height*0.48))
        trial?.layer?.frame = stage.bounds
    }
    @objc func note(_ n:Notification) {
        let type = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? Int ?? 0
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch n.name {
            case UIApplication.didEnterBackgroundNotification:
                self.record("background")
                if self.trial?.active == false { self.trial?.stop("background") }
            case UIApplication.didBecomeActiveNotification: self.record("foreground")
            case UIApplication.didReceiveMemoryWarningNotification: self.record("memoryWarning")
            case AVAudioSession.interruptionNotification: self.record("interruption",type)
            default: self.record("routeChange")
            }
        }
    }
    func refresh() {
        picker.setTitle(mode.rawValue + " ▾",for:.normal)
        picker.menu = UIMenu(title:"Đổi mode rồi bấm Lại · [] có thể tự phát tiếng",children:Mode.allCases.map { m in
            UIAction(title:m.rawValue,state:m == mode ? .on : .off) { [weak self] _ in self?.mode = m; self?.refresh() }
        })
    }
    func home() {
        field.text = ""
        reader.loadFileURL(fixtures.appendingPathComponent("home.html"),allowingReadAccessTo:fixtures)
    }
    func textFieldShouldReturn(_ textField: UITextField) -> Bool { enter(false); return true }
    func enter(_ quick:Bool) {
        field.resignFirstResponder()
        let s = (field.text ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        guard !s.isEmpty, let u = URL(string:s.contains("://") ? s : "https://"+s), secure(u) else {
            record("HTTPS.required"); return
        }
        if quick { run(u) } else { reader.load(URLRequest(url:u)) }
    }
    func webView(_ webView: WKWebView,didFinish navigation: WKNavigation!) {
        if !field.isEditing { field.text = webView.url?.isFileURL == true ? "" : webView.url?.absoluteString }
    }
    func webView(_ webView: WKWebView,decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy)->Void) {
        decisionHandler(action.request.url.map(allowed) == true ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, contextMenuConfigurationForElement elementInfo: WKContextMenuElementInfo,
                 completionHandler: @escaping (UIContextMenuConfiguration?) -> Void) {
        guard let u = elementInfo.linkURL, allowed(u) else { completionHandler(nil); return }
        completionHandler(UIContextMenuConfiguration(identifier:nil,previewProvider:nil) { [weak self] _ in
            UIMenu(children:[UIAction(title:"Mở PiP nhanh",image:UIImage(systemName:"pip.enter")) { _ in
                self?.run(u)
            }])
        })
    }
    func run(_ u:URL) {
        if trial?.active == true && trial?.stopped == false { record("closePiPFirst"); return }
        trial?.stop("replace")
        trace.begin(mode)
        last = u
        origin = reader.scrollView.contentOffset.y
        reader.pauseAllMediaPlayback(completionHandler:nil)
        stage.isHidden = false
        let t = Trial(mode,stage,store) { [weak self] e,v in
            self?.record(e,v)
            if e == "cleanup" { self?.stage.isHidden = true }
        }
        trial = t
        t.start(u)
    }
    func record(_ e:String,_ value:Int = 0) {
        trace.add(e,value)
        if e == "pip.active" { trace.add("scrollDelta",Int(reader.scrollView.contentOffset.y-origin)) }
        status.text = trace.events.suffix(2).map { "#\($0.run)  \($0.ms)  \($0.event)  \($0.value)" }.joined(separator:"\n")
    }
    func report() {
        let vc = UIViewController()
        let text = UITextView()
        text.font = .monospacedSystemFont(ofSize:13,weight:.regular)
        text.isEditable = false
        text.text = trace.events.reversed().map { "#\($0.run)  \($0.ms)  \($0.event)  \($0.value)" }.joined(separator:"\n")
        vc.view = text
        vc.title = "TRACE · mới nhất trước"
        vc.navigationItem.rightBarButtonItem = UIBarButtonItem(title:"Xuất",primaryAction:UIAction { [weak self,weak vc] _ in
            guard let self, let vc else { return }
            do {
                let file = FileManager.default.temporaryDirectory.appendingPathComponent("Lab-\(UUID()).json")
                try JSONEncoder().encode(self.trace).write(to:file,options:.atomic)
                let share = UIActivityViewController(activityItems:[file],applicationActivities:nil)
                share.popoverPresentationController?.barButtonItem = vc.navigationItem.rightBarButtonItem
                share.completionWithItemsHandler = { _,_,_,_ in try? FileManager.default.removeItem(at:file) }
                vc.present(share,animated:true)
            } catch { vc.title = "Lỗi ghi JSON" }
        })
        present(UINavigationController(rootViewController:vc),animated:true)
    }
}
