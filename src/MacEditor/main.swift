import AppKit
import PDFKit
import UniformTypeIdentifiers

#if UNIFIED
let title = "PDF Workset (v6.0)"
#else
let title = "PDF Workset (v6.0 Preview)"
#endif

final class PageView: PDFView {
    let live = LiveMarkup()
    var group: [Markup] = []
    var groupDrag: (PDFPage,CGPoint,[(Markup,CGRect)])?
    var finishGroup: ((PDFPage,[(Markup,CGRect)]) -> Void)?
    var selectMark: ((Markup?) -> Void)?
    var moved: (() -> Void)?
    weak var inspector: MarkInspector?
    var move: ((Markup, PDFPage, MarkPose) -> Void)?
    var marks = Set<ObjectIdentifier>()
    private var drag: (Markup, PDFPage, CGPoint, MarkPose, Grip)?
    func captureDown(_ event: NSEvent) -> Bool {
        inspector?.endTyping()
        let location = convert(event.locationInWindow, from: nil)
        if !event.modifierFlags.contains(.command), let mark = inspector?.selected, let page = mark.page, let handle = inspector?.outline.grip(at: event) {
            drag = (mark,page,convert(location,to: page),MarkPose(style: mark.style,bounds: mark.bounds),handle)
            return true
        }
        if let page = page(for: location, nearest: false) {
            let point = convert(location, to: page)
            for case let mark as Markup in page.annotations.reversed() where marks.contains(ObjectIdentifier(mark)) {
                let pose = MarkPose(style: mark.style, bounds: mark.bounds)
                if pose.contains(point) {
                    if event.modifierFlags.contains(.command) {
                        toggleGroup(mark)
                        return true
                    }
                    if group.contains(where: { $0 === mark }) {
                        groupDrag = (page,point,group.map { ($0,$0.bounds) })
                        return true
                    }
                    if event.clickCount == 2, mark.style.text != nil {
                        inspector?.beginTyping(mark)
                        return true
                    }
                    drag = (mark,page,point,pose,.move)
                    return true
                }
            }
        }
        selectMark?(nil)
        return false
    }
    func captureDrag(_ event: NSEvent) -> Bool {
        if let (page,start,initial) = groupDrag {
            let point = convert(convert(event.locationInWindow, from: nil), to: page)
            moveGroup(initial, by:point-start, within:page.bounds(for:.cropBox))
            return true
        }
        guard let (mark, page, start, pose, grip) = drag else { return false }
        let point = convert(convert(event.locationInWindow, from: nil), to: page)
        guard let next = pose.transformed(grip, from: start, to: point, crop: page.bounds(for: .cropBox),
                                          snap: event.modifierFlags.contains(.shift)) else { return true }
        mark.style = next.style
        mark.bounds = next.bounds
        annotationsChanged(on: page)
        moved?()
        documentView?.needsDisplay = true
        return true
    }
    func captureUp(_ event: NSEvent) -> Bool {
        if let (page,_,initial) = groupDrag {
            groupDrag = nil
            finishGroup?(page,initial)
            return true
        }
        guard let (mark, page, _, pose, grip) = drag else { return false }
        drag = nil
        if grip == .remove {
            if inspector?.outline.grip(at: event) == .remove { inspector?.remove() }
        } else { move?(mark, page, pose) }
        return true
    }
}

final class Editor: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1130, height: 790),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
    let pdf = PageView()
    let table = NSTableView()
    let sidebar = NSStackView()
    let modes = PreviewSegments(labels: ["PDF編集", "PDF変換", "OCR"])
    let format = NSPopUpButton()
    let language = NSPopUpButton()
    var recognizing = false
    let toolbar = NSStackView()
    var toolbarGroups: [NSView] = []
    let footer = NSStackView()
    let orderNotice = NSTextField(labelWithString: "ページ順を変更しました（未保存）")
    private var savedPages: [PDFPage] = []
    let filename = NSTextField(labelWithString: title)
    let counter = NSTextField(labelWithString: "")
    lazy var inspector = MarkInspector(self)
    let placeholder = PreviewPill(title: "PDFを開く…", target: nil, action: nil)
    var buttons: [String: NSButton] = [:]
    var source: URL?
    var suggestedName: String?
    var document: PDFDocument? { pdf.document }
    var index: Int {
        guard let document, let page = pdf.currentPage else { return 0 }
        return min(max(0, document.index(for: page)), max(0, document.pageCount - 1))
    }
    var canEdit: Bool { document?.allowsDocumentChanges == true }
    var syncing = false
    var built = false
    var mouseMonitor: Any?
    let thumbnails = NSCache<PDFPage, NSImage>()
    let dragType = NSPasteboard.PasteboardType("com.pdfworkset.v6.page")
    struct Edit {
        let undo: () -> Void
        let redo: () -> Void
        let before: UUID
        let after: UUID
    }
    var history: [Edit] = []
    var future: [Edit] = []
    var draftRevision: UUID?
    var revision = UUID()
    lazy var saved = revision

    func row(_ views: [NSView], spacing: CGFloat = 6) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.alignment = .centerY
        stack.spacing = spacing
        return stack
    }
    func button(_ key: String, _ name: String, _ action: Selector, icon: String? = nil) -> NSButton {
        let button = PreviewPill(title: name, target: self, action: action)
        button.grouped = ["left", "right", "prev", "next", "plus", "minus", "fit", "image", "recognize"].contains(key)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.isBordered = false
        button.primary = key == "save"
        button.font = .systemFont(ofSize: 12, weight: .medium)
        button.toolTip = name
        if let icon {
            button.image = NSImage(systemSymbolName: icon, accessibilityDescription: name)
            button.imagePosition = .imageOnly
        }
        buttons[key] = button
        return button
    }
    func pin(_ child: NSView, _ parent: NSView, _ inset: CGFloat = 0) {
        child.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            child.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: inset),
            child.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -inset),
            child.topAnchor.constraint(equalTo: parent.topAnchor, constant: inset),
            child.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -inset)
        ])
    }
    func glass(_ content: NSView) -> NSView {
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = 18
            glass.contentView = content

            pin(content, glass, 4)
            return glass
        }
        #endif
        let glass = NSVisualEffectView()
        glass.material = .popover
        glass.blendingMode = .withinWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 18
        glass.layer?.borderWidth = 0.75
        glass.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        glass.layer?.masksToBounds = true
        glass.addSubview(content)
        pin(content, glass, 4)
        return glass
    }
    func setup() {
        guard !built else { return }
        built = true
        window.title = title
        window.minSize = NSSize(width: 820, height: 560)
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()
        let root = NSView()
        window.backgroundColor = previewCanvas
        window.contentView = root
        let icon = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
        icon.widthAnchor.constraint(equalToConstant: 27).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 27).isActive = true
        filename.font = .systemFont(ofSize: 14, weight: .semibold)
        filename.lineBreakMode = .byTruncatingMiddle
        filename.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let save = button("save", "別名で保存", #selector(saveAs))
        orderNotice.textColor = .systemOrange
        orderNotice.font = .systemFont(ofSize: 11, weight: .medium)
        orderNotice.isHidden = true
        let documentHeader = NSStackView(views: [filename, orderNotice])
        documentHeader.orientation = .vertical
        documentHeader.alignment = .leading
        documentHeader.spacing = 0
        let draftButton = button("draft", "作業を保存", #selector(saveDraft))
        draftButton.image = floppyIcon()
        draftButton.imagePosition = .imageLeading
        draftButton.keyEquivalent = "s"
        draftButton.keyEquivalentModifierMask = .command
        let header = row([documentHeader, NSView(),
                          button("undo", "元に戻す", #selector(undoEdit), icon: "arrow.uturn.backward"),
                          button("redo", "やり直す", #selector(redoEdit), icon: "arrow.uturn.forward"),
                          button("open", "開く…", #selector(pick)),
                          button("metadata", "文書情報", #selector(editMetadata)), draftButton, button("resume", "作業を開く", #selector(chooseDraft)), save], spacing: 10)
        root.addSubview(header)
        installWorkspace(root, icon: icon, header: header)
        header.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("page"))
        table.style = .plain
        table.intercellSpacing = NSSize(width: 0, height: 2)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        column.resizingMask = .autoresizingMask
        column.width = 115
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 109
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = false
        table.delegate = self
        table.dataSource = self
        table.registerForDraggedTypes([dragType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        thumbnails.countLimit = 64
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = table
        scroll.widthAnchor.constraint(equalToConstant: 115).isActive = true
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        sidebar.orientation = .vertical
        sidebar.alignment = .centerX
        sidebar.spacing = 7
        sidebar.edgeInsets = NSEdgeInsets(top: 10, left: 7, bottom: 10, right: 7)
        [NSTextField(labelWithString: "ページ"), scroll,
         row([button("up", "前へ移動", #selector(up), icon: "arrow.up"),
              button("down", "後ろへ移動", #selector(down), icon: "arrow.down"),
              button("delete", "ページを削除", #selector(deletePage), icon: "trash")], spacing: 6)]
            .forEach(sidebar.addArrangedSubview)
        sidebar.widthAnchor.constraint(equalToConstant: 130).isActive = true
        let stage = NSView()
        stage.wantsLayer = true
        stage.layer?.masksToBounds = true
        let rail = NSVisualEffectView()
        rail.material = .sidebar
        rail.blendingMode = .withinWindow
        rail.state = .active
        rail.wantsLayer = true
        rail.layer?.cornerRadius = 18
        rail.layer?.masksToBounds = true
        rail.layer?.borderWidth = 0.75
        rail.layer?.borderColor = NSColor.white.withAlphaComponent(0.21).cgColor
        rail.addSubview(sidebar)
        pin(sidebar, rail)
        let body = row([rail, stage, inspector.panel], spacing: 6)
        body.alignment = .height
        root.addSubview(body)
        body.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),

            header.heightAnchor.constraint(equalToConstant: 44),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -6),
            body.topAnchor.constraint(equalTo: header.bottomAnchor),
            body.bottomAnchor.constraint(equalTo: root.bottomAnchor)
        ])

        pdf.displayMode = .singlePage
        pdf.displayBox = .cropBox
        pdf.autoScales = true
        pdf.pageBreakMargins = NSEdgeInsets(top: 55, left: 18, bottom: 55, right: 18)
        pdf.backgroundColor = previewCanvas
        pdf.inspector = inspector
        pdf.finishGroup = { [weak self] page, before in
            guard let self, before.contains(where: { $0.0.bounds != $0.1 }) else { return }
            let after = before.map { ($0.0,$0.0.bounds) }
            let row = self.index
            func apply(_ editor: Editor?, _ values: [(Markup,CGRect)]) {
                for (mark,rect) in values { mark.bounds = rect }
                editor?.redraw(row,page)
            }
            self.edit({ [weak self] in apply(self,after) }, undo: { [weak self] in apply(self,before) })
        }
        pdf.moved = { [weak self] in self?.inspector.positionOutline() }
        pdf.selectMark = { [weak self] in self?.inspector.select($0) }
        pdf.move = { [weak self] in self?.finishMove($0, $1, $2) }
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged), name: .PDFViewPageChanged, object: pdf)
        stage.addSubview(pdf)
        pin(pdf, stage)
        pdf.live.pdf = pdf
        stage.addSubview(pdf.live)
        pin(pdf.live, stage)
        let fade = ToolbarFade()
        fade.material = .headerView
        fade.blendingMode = .withinWindow
        fade.wantsLayer = true
        stage.addSubview(fade)
        fade.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([fade.topAnchor.constraint(equalTo: stage.topAnchor),
            fade.widthAnchor.constraint(equalTo: stage.widthAnchor),
            fade.leadingAnchor.constraint(equalTo: stage.leadingAnchor),
            fade.heightAnchor.constraint(equalToConstant: 72)])
        let rotate = row([button("left", "左回転", #selector(left), icon: "rotate.left"),
                          button("right", "右回転", #selector(right), icon: "rotate.right")])
        toolbar.orientation = .horizontal
        toolbar.alignment = .centerY
        toolbar.spacing = 8
        let inspect = button("inspect", "文字と図形", #selector(toggleInspector), icon: "square.and.pencil")
        inspect.imagePosition = .imageLeading
        toolbarGroups = [inspect, glass(rotate), button("export", "抽出…", #selector(extract))]
        buttons["export"]?.toolTip = "選択ページを書き出す"
        format.isBordered = false
        language.isBordered = false
        format.addItems(withTitles: ["PNG", "JPEG"])
        language.addItems(withTitles: ["日本語・英語", "日本語", "英語"])
        toolbarGroups.append(glass(row([format, button("image", "このページを画像に保存…", #selector(exportImage))])))
        toolbarGroups.append(glass(row([language, button("recognize", "このページを文字認識", #selector(recognizePage))])))
        footer.orientation = .horizontal
        counter.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        footer.addArrangedSubview(glass(row([
            button("prev", "前のページ", #selector(previous), icon: "chevron.left"), counter,
            button("next", "次のページ", #selector(next), icon: "chevron.right"),
            button("minus", "縮小", #selector(zoomOut), icon: "minus"),
            button("fit", "ページ全体", #selector(fit)),
            button("plus", "拡大", #selector(zoomIn), icon: "plus")
        ])))
        placeholder.isBordered = false
        placeholder.target = self
        placeholder.action = #selector(pick)
        [toolbar, footer, placeholder].forEach {
            stage.addSubview($0)
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.centerXAnchor.constraint(equalTo: stage.centerXAnchor).isActive = true
        }
        toolbar.topAnchor.constraint(equalTo: stage.topAnchor, constant: 14).isActive = true
        footer.bottomAnchor.constraint(equalTo: stage.bottomAnchor, constant: -14).isActive = true
        placeholder.centerYAnchor.constraint(equalTo: stage.centerYAnchor).isActive = true
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self, event.window === self.window, !self.pdf.isHidden, self.modes.selectedSegment == 0 else { return event }
            switch event.type {
            case .leftMouseDown:
                guard let hit = self.window.contentView?.hitTest(event.locationInWindow),
                      hit === self.pdf || hit.isDescendant(of: self.pdf) else { return event }
                return self.pdf.captureDown(event) ? nil : event
            case .leftMouseDragged: return self.pdf.captureDrag(event) ? nil : event
            case .leftMouseUp: return self.pdf.captureUp(event) ? nil : event
            default: return event
            }
        }
        update()
    }

    #if !UNIFIED
    func applicationDidFinishLaunching(_ notification: Notification) {
        setup()
        let menu = NSMenu()
        func addMenu(_ name: String, _ entries: [(String, Selector, String)]) {
            let top = NSMenuItem()
            let submenu = NSMenu(title: name)
            for (label, action, key) in entries {
                let item = submenu.addItem(withTitle: label, action: action, keyEquivalent: key)
                item.target = action == #selector(NSApplication.terminate(_:)) ? NSApp : self
            }
            top.submenu = submenu
            menu.addItem(top)
        }
        addMenu(title, [("終了", #selector(NSApplication.terminate(_:)), "q")])
        addMenu("ファイル", [("PDFを開く…", #selector(pick), "o"), ("別名で保存…", #selector(saveAs), "S")])
        addMenu("編集", [("元に戻す", #selector(undoEdit), "z"), ("やり直す", #selector(redoEdit), "Z")])
        NSApp.mainMenu = menu
        if source == nil && CommandLine.arguments.count == 1 {
            openStandard()
            return
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        let args = CommandLine.arguments
        if args.count == 3, args[1] == "--verify" {
            DispatchQueue.main.async {
                do { try self.verify(URL(fileURLWithPath: args[2])); print("Mac editor verification passed."); exit(0) }
                catch { fputs(error.localizedDescription + "\n", stderr); exit(1) }
            }
        } else if args.count == 2, args[1].lowercased().hasSuffix(".pdf") {
            load(URL(fileURLWithPath: args[1]))
        }
    }
    func application(_ application: NSApplication, open urls: [URL]) {
        setup()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        guard let url = urls.first(where: { $0.pathExtension.lowercased() == "pdf" }) else { return }
        load(url)
        let args = CommandLine.arguments
        if args.count == 3, args[1] == "--verify-finder" {
            DispatchQueue.main.async {
                self.window.contentView?.layoutSubtreeIfNeeded()
                let shown = self.source == url && self.document?.pageCount == 3 && self.pdf.currentPage != nil
                    && self.pdf.bounds.width > 200 && self.toolbar.bounds.width > 200 && self.footer.bounds.width > 100
                let outcome = shown ? "LaunchServices delivered the PDF; page preview and glass controls laid out." : "LaunchServices preview verification failed."
                try? outcome.write(toFile: args[2], atomically: true, encoding: .utf8)
                exit(shown ? 0 : 1)
            }
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        confirmDiscard() ? .terminateNow : .terminateCancel
    }
    #endif
    func windowShouldClose(_ sender: NSWindow) -> Bool { confirmDiscard() }
    func windowWillClose(_ notification: Notification) {
        #if UNIFIED
        returnHome?()
        #endif
        savedPages.removeAll()
        source = nil
        suggestedName = nil
        history.removeAll()
        future.removeAll()
        thumbnails.removeAllObjects()
        pdf.marks.removeAll()
        saved = revision
        pdf.document = nil
        table.reloadData()
        update()
    }
    func confirmDiscard() -> Bool {
        guard revision != saved && revision != draftRevision else { return true }
        let alert = NSAlert()
        alert.messageText = "未保存の変更があります"
        alert.informativeText = "「作業を保存」で、このMacに編集途中の下書きを残せます。"
        alert.addButton(withTitle: "編集に戻る")
        alert.addButton(withTitle: "変更を破棄")
        if document?.isEncrypted == false { alert.addButton(withTitle: "作業を保存") }
        let response = alert.runModal()
        return response == .alertSecondButtonReturn || (response == .alertThirdButtonReturn && saveDraft())
    }
    #if UNIFIED
    var returnHome: (@convention(c) () -> Void)?
    @objc func openStandard() {
        window.orderOut(nil)
        returnHome?()
    }
    #else
    @objc func openStandard() {
        let directory = Bundle.main.bundleURL.deletingLastPathComponent()
        let name = "Offline PDF Converter (v5.6).app"
        let linked = "Offline PDF Converter (v5.6 Preview Link).app"
        let applications = FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
        let candidates = ([directory] + applications).map { $0.appendingPathComponent(linked) } + [
            directory.deletingLastPathComponent().appendingPathComponent("test-app-v5.6/package").appendingPathComponent(name),
            directory.appendingPathComponent(name)
        ] + applications.map { $0.appendingPathComponent(name) }
        guard let app = candidates.first(where: { Bundle(url: $0)?.executableURL != nil }) else {
            window.makeKeyAndOrderFront(nil)
            error("通常版が見つかりません。\(name) をアプリケーションフォルダに置いてください。")
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        config.createsNewApplicationInstance = false
        NSWorkspace.shared.openApplication(at: app, configuration: config) { [weak self] _, failure in
            if let failure {
                DispatchQueue.main.async { self?.window.makeKeyAndOrderFront(nil); self?.error("通常版を開けませんでした。\n" + failure.localizedDescription) }
            }
        }
    }
    #endif
    func error(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.beginSheetModal(for: window)
    }
    func load(_ url: URL) {
        guard confirmDiscard() else { return }
        guard let input = PDFDocument(url: url) else { error("PDFを読み込めませんでした。"); return }
        if input.isLocked {
            let alert = NSAlert()
            alert.messageText = "PDFのパスワード"
            alert.addButton(withTitle: "開く")
            alert.addButton(withTitle: "キャンセル")
            let field = NSSecureTextField(frame: CGRect(x: 0, y: 0, width: 250, height: 24))
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            while input.isLocked {
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                if !input.unlock(withPassword: field.stringValue) { alert.informativeText = "パスワードを確認してください。" }
            }
        }
        guard input.pageCount > 0 else { error("表示できるページがありません。"); return }
        install(input, from: url)
    }
    func install(_ input: PDFDocument, from url: URL) {
        draftRevision = nil
        modes.selectedSegment = 0
        source = url
        suggestedName = nil
        history.removeAll()
        future.removeAll()
        thumbnails.removeAllObjects()
        pdf.marks.removeAll()
        inspector.reset()
        revision = UUID()
        saved = revision
        pdf.document = input
        savedPages = currentPages
        pdf.autoScales = true
        refresh(0)
    }
    @objc func pick() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.pdf]
        picker.allowsMultipleSelection = false
        picker.beginSheetModal(for: window) { [weak self] result in
            if result == .OK, let url = picker.url { self?.load(url) }
        }
    }
    private var currentPages: [PDFPage] {
        guard let document else { return [] }
        return (0..<document.pageCount).compactMap { document.page(at: $0) }
    }
    private var pageOrderChanged: Bool {
        let before = savedPages.map(ObjectIdentifier.init)
        let after = currentPages.map(ObjectIdentifier.init)
        let shared = Set(before).intersection(after)
        return before.filter(shared.contains) != after.filter(shared.contains)
    }
    func update() {
        orderNotice.isHidden = !pageOrderChanged
        let total = document?.pageCount ?? 0
        let active = total > 0
        updateWorkspace(active)
        filename.stringValue = suggestedName ?? source?.lastPathComponent ?? title
        buttons["metadata"]?.isEnabled = active && canEdit
        buttons["draft"]?.isEnabled = active && canEdit && document?.isEncrypted == false
        let drafted = active && draftRevision == revision
        window.isDocumentEdited = revision != saved && !drafted
        if drafted {
            orderNotice.isHidden = false
            orderNotice.stringValue = "作業を保存済み"
        } else {
            orderNotice.stringValue = "ページ順を変更しました（未保存）"
        }
        placeholder.isHidden = active
        toolbar.isHidden = !active
        footer.isHidden = !active
        pdf.isHidden = !active
        sidebar.superview?.isHidden = total < 2
        counter.stringValue = active ? "\(index + 1) / \(total)" : ""
        let rows = table.selectedRowIndexes
        if rows.count > 1 { counter.stringValue += " · \(rows.count)ページ選択中" }
        buttons["undo"]?.isEnabled = !history.isEmpty
        buttons["redo"]?.isEnabled = !future.isEmpty
        buttons["save"]?.isEnabled = active && canEdit
        buttons["export"]?.isEnabled = document?.allowsCopying == true
        buttons["prev"]?.isEnabled = index > 0
        buttons["next"]?.isEnabled = index + 1 < total
        buttons["up"]?.isEnabled = canEdit && (rows.first ?? index) > 0
        buttons["down"]?.isEnabled = canEdit && (rows.last ?? index) + 1 < total
        buttons["delete"]?.isEnabled = canEdit && total > max(1, rows.count)
        for key in ["left", "right"] { buttons[key]?.isEnabled = canEdit }
        buttons["inspect"]?.isEnabled = canEdit
        inspector.sync()
    }
    func refresh(_ row: Int, reload: Bool = true) {
        syncing = true
        defer { syncing = false }
        if reload { table.reloadData() }
        if let page = document?.page(at: row) {
            if pdf.currentPage !== page { pdf.go(to: page) }
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
        update()
    }
    @objc func pageChanged() {
        if !syncing && document != nil && !table.selectedRowIndexes.contains(index) { refresh(index, reload: false) }
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !syncing, let first = table.selectedRowIndexes.first else { return }
        let row = table.selectedRowIndexes.contains(table.clickedRow) ? table.clickedRow : first
        syncing = true
        defer { syncing = false }
        if let page = document?.page(at: row), pdf.currentPage !== page { pdf.go(to: page) }
        update()
    }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        PreviewPageRow()
    }
    func numberOfRows(in tableView: NSTableView) -> Int { document?.pageCount ?? 0 }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let page = document?.page(at: row) else { return nil }
        let thumbnail = thumbnails.object(forKey: page) ?? Markup.rendering([page], { page.thumbnail(of: CGSize(width: 150, height: 164), for: .cropBox) })
        thumbnails.setObject(thumbnail, forKey: page)
        let image = NSImageView(image: thumbnail)
        image.imageScaling = .scaleProportionallyUpOrDown
        image.imageAlignment = .alignCenter
        let scale = min(76 / max(1, thumbnail.size.width), 74 / max(1, thumbnail.size.height))
        image.widthAnchor.constraint(equalToConstant: floor(thumbnail.size.width * scale)).isActive = true
        image.heightAnchor.constraint(equalToConstant: floor(thumbnail.size.height * scale)).isActive = true
        let number = NSTextField(labelWithString: String(row + 1))
        number.textColor = .labelColor
        number.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        let stack = NSStackView(views: [image, number])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 4
        let cell = NSTableCellView()
        cell.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            stack.topAnchor.constraint(greaterThanOrEqualTo: cell.topAnchor, constant: 7),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: cell.leadingAnchor, constant: 7)
        ])
        return cell
    }
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard canEdit else { return nil }
        let item = NSPasteboardItem()
        item.setString(String(row), forType: dragType)
        return item
    }
    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                   proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard canEdit, info.draggingSource as? NSTableView === table else { return [] }
        table.setDropRow(row, dropOperation: .above)
        return .move
    }
    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
                   row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let rows = IndexSet((info.draggingPasteboard.pasteboardItems ?? []).compactMap {
            $0.string(forType: dragType).flatMap(Int.init)
        })
        guard !rows.isEmpty else { return false }
        let start = row - rows.count(in: 0..<row)
        moveRows(rows, to: IndexSet(integersIn: start..<(start + rows.count)))
        return true
    }

    func edit(_ redo: @escaping () -> Void, undo: @escaping () -> Void) {
        let entry = Edit(undo: undo, redo: redo, before: revision, after: UUID())
        history.append(entry)
        future.removeAll()
        revision = entry.after
        redo()
        update()
    }
    @objc func undoEdit() {
        guard let edit = history.popLast() else { return }
        future.append(edit)
        revision = edit.before
        edit.undo()
        update()
    }
    @objc func redoEdit() {
        guard let edit = future.popLast() else { return }
        history.append(edit)
        revision = edit.after
        edit.redo()
        update()
    }
    func redraw(_ row: Int, _ changed: PDFPage? = nil) {
        if let changed {
            thumbnails.removeObject(forKey: changed)
            pdf.annotationsChanged(on: changed)
        }
        pdf.layoutDocumentView()
        pdf.documentView?.needsDisplay = true
        refresh(row)
    }
    private func showRows(_ rows: IndexSet) {
        guard let first = rows.first else { return }
        redraw(first)
        table.selectRowIndexes(rows, byExtendingSelection: false)
        update()
    }

    private func moveRows(_ rows: IndexSet, to target: IndexSet) {
        guard canEdit, let document, !rows.isEmpty, rows != target, rows.count == target.count,
              rows.last! < document.pageCount, target.last! < document.pageCount else { return }
        // PDFKit can fail to exchange cached pages after undoing a deletion.
        let pages = rows.compactMap { document.page(at: $0) }
        guard pages.count == rows.count else { return }
        func move(_ from: IndexSet, _ to: IndexSet) {
            for i in from.reversed() { document.removePage(at: i) }
            for (i, page) in zip(to, pages) { document.insert(page, at: i) }
        }
        edit({ [weak self] in move(rows, target); self?.showRows(target) },
             undo: { [weak self] in move(target, rows); self?.showRows(rows) })
    }
    private func shiftRows(_ delta: Int) {
        let rows = table.selectedRowIndexes
        guard let first = rows.first, first + delta >= 0 else { return }
        moveRows(rows, to: IndexSet(rows.map { $0 + delta }))
    }
    @objc func up() { shiftRows(-1) }
    @objc func down() { shiftRows(1) }
    @objc func previous() { refresh(index - 1, reload: false) }
    @objc func next() { refresh(index + 1, reload: false) }
    @objc func zoomIn() { pdf.autoScales = false; pdf.zoomIn(nil) }
    @objc func zoomOut() { pdf.autoScales = false; pdf.zoomOut(nil) }
    @objc func fit() { pdf.autoScales = true }
    @objc func theme() {
        let dark = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        window.appearance = NSAppearance(named: dark ? .aqua : .darkAqua)
    }
    @objc func deletePage() {
        let rows = table.selectedRowIndexes
        guard canEdit, let document, let first = rows.first, document.pageCount > rows.count else { return }
        let removed = rows.compactMap { document.page(at: $0) }
        guard removed.count == rows.count else { return }
        edit({ [weak self] in
            for row in rows.reversed() { document.removePage(at: row) }
            self?.redraw(min(first, document.pageCount - 1))
        }, undo: { [weak self] in
            for (row, page) in zip(rows, removed) { document.insert(page, at: row) }
            self?.showRows(rows)
        })
    }
    @objc func left() { rotate(-90) }
    @objc func right() { rotate(90) }
    func rotate(_ delta: Int) {
        let rows = table.selectedRowIndexes
        guard canEdit, let document, !rows.isEmpty else { return }
        let pages = rows.compactMap { document.page(at: $0) }.map { ($0, $0.rotation) }
        func apply(_ editor: Editor?, _ angle: Int) {
            for (page, before) in pages {
                page.rotation = (before + angle + 360) % 360
                editor?.thumbnails.removeObject(forKey: page)
            }
            editor?.showRows(rows)
        }
        edit({ [weak self] in apply(self, delta) }, undo: { [weak self] in apply(self, 0) })
    }

    @objc func toggleInspector() { inspector.setOpen(inspector.panel.isHidden) }

    func place(_ page: PDFPage, _ point: CGPoint, supplied style: MarkStyle) {
        guard canEdit else { return }
        let bounds = style.frame(at: point, in: page.bounds(for: .cropBox))
        let mark = Markup(bounds: bounds, forType: .stamp, withProperties: nil)
        mark.live = true
        mark.style = style
        mark.contents = style.text
        mark.shouldPrint = true
        let row = index
        edit({ [weak self] in
            page.addAnnotation(mark)
            self?.pdf.marks.insert(ObjectIdentifier(mark))
            self?.redraw(row, page)
        }, undo: { [weak self] in
            page.removeAnnotation(mark)
            self?.pdf.marks.remove(ObjectIdentifier(mark))
            self?.redraw(row, page)
        })
        inspector.select(mark)
    }
    func finishMove(_ mark: Markup, _ page: PDFPage, _ old: MarkPose) {
        let row = index
        let new = MarkPose(style: mark.style, bounds: mark.bounds)
        if new.bounds != old.bounds || new.style.radians != old.style.radians || new.size != old.size || new.style.cornerRadius != old.style.cornerRadius {
            func apply(_ editor: Editor?, _ pose: MarkPose) {
                mark.style = pose.style
                mark.bounds = pose.bounds
                editor?.redraw(row, page)
                if editor?.inspector.selected === mark { editor?.inspector.show(pose.style) }
            }
            edit({ [weak self] in apply(self, new) }, undo: { [weak self] in apply(self, old) })
        }
        inspector.select(mark)
    }

    @objc func editMetadata() {
        guard canEdit, let document, let source else { return }
        let keys: [(String, PDFDocumentAttribute)] = [
            ("タイトル", .titleAttribute), ("作成者", .authorAttribute),
            ("件名", .subjectAttribute), ("キーワード", .keywordsAttribute)
        ]
        let previous = document.documentAttributes ?? [:]
        let previousName = suggestedName
        let name = NSTextField(string: suggestedName ?? source.lastPathComponent)
        let fields = keys.map { _, key in
            let value = previous[key]
            return NSTextField(string: (value as? [String])?.joined(separator: ", ") ?? value as? String ?? "")
        }
        let form = NSGridView(views: [ [NSTextField(labelWithString: "保存ファイル名"), name] ]
                              + zip(keys, fields).map { [NSTextField(labelWithString: $0.0.0), $0.1] })
        form.rowSpacing = 8
        form.columnSpacing = 12
        name.widthAnchor.constraint(equalToConstant: 280).isActive = true
        form.frame.size = form.fittingSize
        let alert = NSAlert()
        alert.messageText = "PDFの文書情報"
        alert.informativeText = "別名で保存すると変更が反映されます。"
        alert.accessoryView = form
        alert.addButton(withTitle: "適用")
        alert.addButton(withTitle: "キャンセル")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let entered = name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !entered.isEmpty, entered != ".", entered != "..",
              entered.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)) == nil else {
            error("有効な保存ファイル名を入力してください。")
            return
        }
        let outputName = entered.lowercased().hasSuffix(".pdf") ? entered : entered + ".pdf"
        var attributes = previous
        for ((_, key), field) in zip(keys, fields) {
            let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty { attributes.removeValue(forKey: key) }
            else if key == .keywordsAttribute {
                attributes[key] = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            } else { attributes[key] = value }
        }
        edit({ [weak self] in
            document.documentAttributes = attributes
            self?.suggestedName = outputName
        }, undo: { [weak self] in
            document.documentAttributes = previous
            self?.suggestedName = previousName
        })
    }

    @objc func saveAs() { save(false) }
    @objc func extract() { save(true) }
    func save(_ extract: Bool) {
        guard let document, let source, extract ? document.allowsCopying : canEdit else { return }
        let picker = NSSavePanel()
        picker.allowedContentTypes = [.pdf]
        picker.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        picker.nameFieldStringValue = source.deletingPathExtension().lastPathComponent + (extract ? "-page-\(index + 1).pdf" : "-edited.pdf")
        if !extract, let suggestedName { picker.nameFieldStringValue = suggestedName }
        picker.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let url = picker.url else { return }
            do {
                try self.write(url, extract)
                if !extract {
                    self.saved = self.revision
                    self.savedPages = self.currentPages
                    self.update()
                }
            } catch { self.error(error.localizedDescription) }
        }
    }
    func write(_ url: URL, _ extract: Bool) throws {
        func failure(_ message: String) -> NSError {
            NSError(domain: title, code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        guard let document, extract ? document.allowsCopying : canEdit else { throw failure("PDFを書き出せません。") }
        guard url.resolvingSymlinksInPath().standardizedFileURL != source?.resolvingSymlinksInPath().standardizedFileURL else {
            throw failure("元のPDFとは別のファイルを指定してください。")
        }
        // Avoid exporting an unencrypted copy of a password-protected source in this preview.
        guard !document.isEncrypted else { throw failure("この試作版では暗号化PDFの書き出しに対応していません。") }
        let output: PDFDocument
        if extract {
            output = PDFDocument()
            for row in table.selectedRowIndexes {
                guard let original = document.page(at: row), let page = original.copy() as? PDFPage else { throw failure("ページを抽出できません。") }
                // PDFPage.copy loses the custom drawing subclass. Recreate those stamps.
                for (source, copy) in zip(original.annotations, page.annotations) {
                    guard let item = source as? Markup else { continue }
                    page.removeAnnotation(copy)
                    let replacement = Markup(bounds: item.bounds, forType: .stamp, withProperties: nil)
                    replacement.style = item.style
                    replacement.contents = item.contents
                    replacement.shouldPrint = true
                    page.addAnnotation(replacement)
                }
                output.insert(page, at: output.pageCount)
            }
            guard output.pageCount > 0 else { throw failure("ページを選択してください。") }
            output.documentAttributes = document.documentAttributes
        } else { output = document }
        guard let data = Markup.rendering(currentPages, { output.dataRepresentation() }) else { throw failure("PDFを書き出せません。") }
        try data.write(to: url, options: .atomic)
    }

    func verify(_ folder: URL) throws {
        func check(_ ok: Bool, _ label: String) throws {
            if !ok { throw NSError(domain: "PDF Workset (v6.0) Verification", code: 1, userInfo: [NSLocalizedDescriptionKey: label]) }
        }
        let input = folder.appendingPathComponent("input.pdf")
        let output = folder.appendingPathComponent("edited.pdf")
        let extracted = folder.appendingPathComponent("extracted.pdf")
        let fixture = PDFDocument()
        for index in 0..<3 {
            let image = NSImage(size: CGSize(width: 430 + 65 * index, height: 650), flipped: false) { rect in
                NSColor.white.setFill()
                rect.fill()
                ("PDF Workset (v6.0) Preview — Page \(index + 1)" as NSString).draw(at: CGPoint(x: 40, y: 540), withAttributes: [
                    .font: NSFont.boldSystemFont(ofSize: 24), .foregroundColor: NSColor.black
                ])
                return true
            }
            guard let page = PDFPage(image: image) else { throw CocoaError(.fileWriteUnknown) }
            fixture.insert(page, at: index)
        }
        try check(fixture.write(to: input), "Fixture")
        load(input)
        try check(document?.pageCount == 3 && pdf.currentPage != nil, "Open and preview")
        for (mode, key) in [(1, "image"), (2, "recognize"), (0, "left")] {
            modes.selectedSegment = mode
            changeMode()
            window.contentView?.layoutSubtreeIfNeeded()
            try check(buttons[key]?.window === window && buttons[key]?.isHiddenOrHasHiddenAncestor == false, "Mode " + key)
        }
        try check(renderedPage() != nil, "Page rendering")
        toggleInspector()
        window.contentView?.layoutSubtreeIfNeeded()
        try check(!inspector.panel.isHidden && inspector.panel.bounds.width > 250, "Inspector opens")
        inspector.insertText()
        try check(inspector.text.superview === pdf.live && inspector.text.stringValue.isEmpty, "Inline text field")
        guard let fieldEditor = inspector.text.currentEditor() as? NSTextView else { throw CocoaError(.fileReadCorruptFile) }
        fieldEditor.insertText("テキストの変更", replacementRange: fieldEditor.selectedRange())
        inspector.endTyping()
        try check(inspector.selected?.contents == "テキストの変更", "Live text")
        guard let typed = inspector.selected, let typedPage = typed.page else { throw CocoaError(.fileReadCorruptFile) }
        let center = CGPoint(x: typed.bounds.midX, y: typed.bounds.midY)
        let click = NSEvent.mouseEvent(with: .leftMouseDown, location: pdf.convert(pdf.convert(center, from: typedPage), to: nil),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 2, clickCount: 2, pressure: 1)!
        try check(pdf.captureDown(click) && pdf.live.typing === typed && inspector.text.stringValue == "テキストの変更", "Double click to edit")
        inspector.endTyping()
        inspector.duplicate()
        inspector.remove()
        undoEdit()
        try check(pdf.marks.count == 2, "Restore duplicate")
        inspector.insertShape()
        inspector.shape.selectedSegment = 2
        inspector.shapeChanged()
        try check(inspector.selected?.style.shape == .ellipse, "Live shape")
        guard let item = inspector.selected, let page = item.page else { throw CocoaError(.fileReadCorruptFile) }
        window.contentView?.layoutSubtreeIfNeeded()
        func dragHandle(_ start: CGPoint, _ end: CGPoint) throws {
            func event(_ point: CGPoint, _ type: NSEvent.EventType) -> NSEvent {
                let location = pdf.convert(pdf.convert(point, from: page), to: nil)
                return NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            }
            try check(pdf.captureDown(event(start, .leftMouseDown)), "Grab handle")
            try check(pdf.captureDrag(event(end, .leftMouseDragged)), "Drag handle")
            try check(pdf.captureUp(event(end, .leftMouseUp)), "Release handle")
        }
        inspector.shape.selectedSegment = 0
        inspector.shapeChanged()
        func pose() -> MarkPose { MarkPose(style: item.style, bounds: item.bounds) }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.25))
        inspector.positionOutline()
        let original = pose()
        try dragHandle(original.center, original.center + CGPoint(x: 35,y: 25))
        try check((pose().center-original.center).length > 40, "Move object \(original.bounds) \(pose().bounds) \(pdf.scaleFactor)")
        let resize = pose().transformed(.resize(1,1), from: .zero, to: CGPoint(x: 30,y: 5), crop: page.bounds(for: .cropBox), snap: true)
        try check(abs((resize?.size.height ?? 0) - original.size.height * 1.3) < 0.1, "Shift resize keeps ratio")
        let corner = pose().point(1,1)
        try dragHandle(corner, corner + CGPoint(x: 40,y: 30))
        try check(abs(item.style.width-140) < 1 && abs(item.style.height-82) < 1, "Resize corner")
        inspector.shape.selectedSegment = 1
        inspector.shapeChanged()
        let radiusGrip = pose().point(-1,1) + CGPoint(x: item.style.radius+10/pdf.scaleFactor, y: -12/pdf.scaleFactor)
        try dragHandle(radiusGrip, radiusGrip + CGPoint(x: 10,y: 0))
        try check(abs(item.style.radius-22) < 0.1, "Adjust corner radius")
        let top = pose().point(0,1) + CGPoint(x: 0,y: 26/pdf.scaleFactor)
        try dragHandle(top,pose().center + (top-pose().center).turned(.pi/4))
        try check(abs(item.style.radians - .pi/4) < 0.01, "Rotate object")
        undoEdit()
        try check(item.style.radians == 0, "Undo rotation")
        redoEdit()
        try check(abs(item.style.radians - .pi/4) < 0.01, "Redo rotation")
        try check(abs(item.style.radius-22) < 0.1, "Preserve corner radius")
        place(page, CGPoint(x: 28,y: 520), supplied: MarkStyle(text: "Group"))
        guard let label = inspector.selected else { throw CocoaError(.fileReadCorruptFile) }
        func commandClick(_ point: CGPoint) {
            let location = pdf.convert(pdf.convert(point, from: page), to: nil)
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: location, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
            _ = pdf.captureDown(event)
        }
        commandClick(pose().center)
        try check(pdf.group.count == 2, "Select text and shape")
        let previousLabel = label.bounds, previousItem = item.bounds
        try dragHandle(pose().center, pose().center + CGPoint(x: 14,y: -17))
        try check(abs(label.bounds.minX-previousLabel.minX-14) < 0.1 && abs(item.bounds.minY-previousItem.minY+17) < 0.1, "Move mixed group")
        undoEdit()
        try check(label.bounds == previousLabel && item.bounds == previousItem, "Undo group")
        redoEdit()
        commandClick(pose().center)
        try check(pdf.group.isEmpty && inspector.selected === label, "Toggle member")
        try write(folder.appendingPathComponent("rotated.pdf"), false)
        let work = folder.appendingPathComponent("rotated")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try storeDraft(in: work)
        let restored = try FileManager.default.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)
        try restoreDraft(restored[0])
        try check(pdf.currentPage?.annotations.contains { abs((($0 as? Markup)?.style.radians ?? 0) - .pi/4) < 0.01 } == true, "Restored angle")
        inspector.close()
        install(PDFDocument(url: input)!, from: input)
        table.selectRowIndexes([0, 2], byExtendingSelection: false)
        try write(extracted, true)
        try check(PDFDocument(url: extracted)?.pageCount == 2, "Multiple extraction")
        right()
        try check(document?.page(at: 2)?.rotation == 90 && document?.page(at: 1)?.rotation == 0, "Multiple rotation")
        undoEdit()
        deletePage()
        try check(document?.pageCount == 1, "Multiple deletion")
        undoEdit()
        try check(table.selectedRowIndexes == [0, 2], "Restore selection")
        table.selectRowIndexes([0, 1], byExtendingSelection: false)
        down()
        try check(table.selectedRowIndexes == [1, 2], "Move range")
        undoEdit()
        refresh(0)
        right()
        try check(document?.page(at: 0)?.rotation == 90, "Rotate")
        moveRows([0], to: [2])
        try check(document?.page(at: 2)?.rotation == 90, "Reorder")
        try check(!orderNotice.isHidden, "Show reorder notice")
        undoEdit()
        try check(orderNotice.isHidden, "Hide notice after undo")
        try check(document?.page(at: 0)?.rotation == 90, "Undo reorder")
        redoEdit()
        refresh(0)
        deletePage()
        try check(document?.pageCount == 2, "Delete")
        undoEdit()
        try check(document?.pageCount == 3, "Undo delete")
        refresh(2)
        if let page = pdf.currentPage {
            place(page, CGPoint(x: 45, y: 360), supplied: MarkStyle(text: "確認済み", family: "Hiragino Mincho ProN", size: 24, bold: true, underline: true, background: .yellow))
            for (i, shape) in Shape.allCases.enumerated() {
                place(page, CGPoint(x: 50 + (i % 2) * 140, y: 260 - (i / 2) * 90), supplied: MarkStyle(background: .orange, shape: shape))
            }
            undoEdit()
            try check(page.annotations.count == 4, "Undo shape")
            redoEdit()
        }
        document?.documentAttributes = [PDFDocumentAttribute.titleAttribute: "検証タイトル", PDFDocumentAttribute.authorAttribute: "PDF Workset (v6.0)"]
        try storeDraft(in: folder)
        try storeDraft(in: folder)
        let drafts = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "pwdraft" }
        try check(drafts.count == 1, "Draft overwrite")
        try restoreDraft(drafts[0])
        try check(pdf.marks.count == 5 && index == 2, "Editable draft recovery")
        try write(output, false)
        try write(extracted, true)
        let reopened = PDFDocument(url: output)
        try check(reopened?.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String == "検証タイトル", "Saved title")
        try check(PDFDocument(url: extracted)?.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String == "PDF Workset (v6.0)", "Extracted author")
        try check(reopened?.pageCount == 3 && reopened?.page(at: 2)?.rotation == 90, "Reopen edited file")
        try check(reopened?.page(at: 2)?.annotations.contains(where: { $0.contents == "確認済み" }) == true, "Saved Japanese text")
        try check(reopened?.page(at: 2)?.annotations.count == 5, "Saved shapes")
        try check(PDFDocument(url: extracted)?.pageCount == 1, "Extract")
        try check(PDFDocument(url: input)?.page(at: 0)?.rotation == 0, "Original preserved")
    }
}

#if UNIFIED
private var integratedEditor: Editor?

@_cdecl("pdfworkset_show")
public func showEditor(_ path: UnsafePointer<CChar>?, _ home: @escaping @convention(c) () -> Void) {
    let editor = integratedEditor ?? Editor()
    integratedEditor = editor
    editor.returnHome = home
    editor.setup()
    editor.window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    if let path {
        let url = URL(fileURLWithPath: String(cString: path))
        if editor.source?.standardizedFileURL != url.standardizedFileURL { editor.load(url) }
        else { editor.modes.selectedSegment = 0; editor.changeMode() }
        #if INSPECTOR_REVIEW
        editor.inspector.setOpen(true)
        #endif
    }
}

@_cdecl("pdfworkset_can_close")
public func canCloseEditor() -> Int32 {
    (integratedEditor?.confirmDiscard() ?? true) ? 1 : 0
}
#else
@main
struct StandalonePreview {
    static func main() {
        let app = NSApplication.shared
        let editor = Editor()
        app.setActivationPolicy(.regular)
        app.delegate = editor
        withExtendedLifetime(editor) { app.run() }
    }
}

#endif
