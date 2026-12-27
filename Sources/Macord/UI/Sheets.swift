import AppKit

/// A small form in a sheet.
class SheetController: NSViewController {
    let stack = NSStackView()
    private let heading: String
    private let confirm: String
    private var button: TextButton!

    init(_ title: String, confirm: String) { heading = title; self.confirm = confirm; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let v = NSView()
        let t = NSTextField(labelWithString: heading)
        t.font = .systemFont(ofSize: 17, weight: .bold)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        let cancel = TextButton("Cancel") { [weak self] in self?.close() }
        cancel.keyEquivalent = "\u{1b}"
        button = TextButton(confirm, prominent: true) { [weak self] in self?.submit() }
        let bottom = NSStackView(views: [NSView(), cancel, button])
        bottom.spacing = 8
        let all = NSStackView(views: [t, stack, bottom])
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 16
        v.pin(all, NSEdgeInsets(top: 22, left: 22, bottom: 20, right: 22))
        v.widthAnchor.constraint(equalToConstant: 440).isActive = true
        stack.widthAnchor.constraint(equalTo: all.widthAnchor).isActive = true
        bottom.widthAnchor.constraint(equalTo: all.widthAnchor).isActive = true
        view = v
        build()
    }

    func build() {}
    func submit() { close() }
    func close() { if let w = view.window { w.sheetParent?.endSheet(w) } }

    func label(_ s: String) -> NSTextField { let l = NSTextField(wrappingLabelWithString: s); l.font = Theme.font(-2, .medium); l.textColor = Theme.secondary; return l }

    func field(_ placeholder: String, _ value: String = "") -> NSTextField {
        let f = NSTextField(string: value)
        f.placeholderString = placeholder
        f.controlSize = .large
        f.bezelStyle = .roundedBezel
        return f
    }

    func add(_ v: NSView, fill: Bool = true) { stack.addArrangedSubview(v); if fill { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true } }

    func present(in w: NSWindow?) {
        guard let w = w ?? NSApp.mainWindow ?? Navigator.shared?.window else { return }
        let s = NSWindow(contentViewController: self)
        s.styleMask = [.titled, .fullSizeContentView]
        s.titleVisibility = .hidden
        s.titlebarAppearsTransparent = true
        w.beginSheet(s)
    }
}

final class PollEditor: SheetController {
    private let channel: Channel
    private var question: NSTextField!
    private var answers: [NSTextField] = []
    private let answerStack = NSStackView()
    private let length = NSPopUpButton()
    private let multiple = NSButton(checkboxWithTitle: "Allow more than one answer", target: nil, action: nil)
    private static let hours = [1, 4, 8, 24, 72, 168, 336]

    init(_ c: Channel) { channel = c; super.init("Create a poll", confirm: "Post") }
    required init?(coder: NSCoder) { fatalError() }
    static func present(for c: Channel, in w: NSWindow?) { PollEditor(c).present(in: w) }

    override func build() {
        question = field("What do you want to ask?")
        add(label("Question")); add(question); add(label("Answers"))
        answerStack.orientation = .vertical
        answerStack.spacing = 8
        add(answerStack)
        addAnswer(); addAnswer()
        add(TextButton("Add Answer") { [weak self] in if let self, self.answers.count < 10 { self.addAnswer() } }, fill: false)
        length.addItems(withTitles: ["1 hour", "4 hours", "8 hours", "24 hours", "3 days", "1 week", "2 weeks"])
        length.selectItem(at: 3)
        let row = NSStackView(views: [label("Runs for"), length, NSView(), multiple])
        add(row)
    }

    private func addAnswer() {
        let f = field("Answer \(answers.count + 1)")
        answers.append(f)
        answerStack.addArrangedSubview(f)
        f.widthAnchor.constraint(equalTo: answerStack.widthAnchor).isActive = true
    }

    override func submit() {
        let q = question.stringValue.trimmingCharacters(in: .whitespaces)
        let a = answers.map { $0.stringValue.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !q.isEmpty, !a.isEmpty else { NSSound.beep(); return }
        let poll: [String: Any] = ["question": ["text": String(q.prefix(300))], "answers": a.map { ["poll_media": ["text": String($0.prefix(55))]] }, "duration": PollEditor.hours[length.indexOfSelectedItem], "allow_multiselect": multiple.state == .on, "layout_type": 1]
        API.shared.post("/channels/\(channel.id)/messages", ["content": "", "nonce": String(Snowflake.nonce()), "poll": poll] as [String: Any]) { if !$0.ok { Alert.show("Couldn't post the poll", $0.problem) } }
        close()
    }
}

/// A form an app asked for.
final class ModalSheet: SheetController {
    private let data: (id: String, customID: String, application: Snowflake, channel: Channel)
    private let components: [Component]
    private var inputs: [(Component, () -> Any?)] = []

    init(_ j: JSON, _ c: Channel) {
        data = (j["id"].text, j["custom_id"].text, j["application"]["id"].id, c)
        components = j["components"].map(Component.init)
        super.init(j["title"].text, confirm: "Submit")
    }
    required init?(coder: NSCoder) { fatalError() }

    override func build() { components.forEach { add($0, title: $0.label) } }

    private func add(_ c: Component, title: String?) {
        switch c.type {
        case 1, 18: c.children.forEach { add($0, title: $0.label ?? title) }
        case 10: add(label(c.content ?? ""))
        case 4:
            add(label((title ?? "") + (c.required ? "" : " (optional)")))
            if c.style == 2 {
                let t = NSTextView(frame: CGRect(x: 0, y: 0, width: 380, height: 90))
                t.font = Theme.font(); t.string = c.content ?? ""; t.isRichText = false
                t.autoresizingMask = .width
                let s = NSScrollView(); s.documentView = t; s.borderType = .bezelBorder; s.hasVerticalScroller = true
                s.heightAnchor.constraint(equalToConstant: 90).isActive = true
                add(s)
                inputs.append((c, { t.string }))
            } else { let f = field(c.placeholder ?? "", c.content ?? ""); add(f); inputs.append((c, { f.stringValue })) }
        case 3:
            add(label(title ?? ""))
            let p = NSPopUpButton()
            p.addItem(withTitle: c.placeholder ?? "Choose…")
            p.addItems(withTitles: c.options.map(\.label))
            add(p, fill: false)
            inputs.append((c, { c.options[safe: p.indexOfSelectedItem - 1].map { [$0.value] } }))
        default: add(label("(Macord can't show part of this form yet.)"))
        }
    }

    override func submit() {
        for (c, get) in inputs where c.required { if (get() as? String)?.isEmpty ?? (get() == nil) { NSSound.beep(); return } }
        var rest = inputs[...]
        func encode(_ c: Component) -> [String: Any]? {
            switch c.type {
            case 1: return ["type": 1, "components": c.children.compactMap(encode)]
            case 18: return ["type": 18, "component": c.children.first.flatMap(encode) ?? [:]]
            case 4: let (k, g) = rest.removeFirst(); return ["type": 4, "custom_id": k.customID ?? "", "value": g() ?? ""]
            case 3: let (k, g) = rest.removeFirst(); return ["type": 3, "custom_id": k.customID ?? "", "values": g() ?? [String]()]
            default: return nil
            }
        }
        Actions.interact(5, application: data.application, channel: data.channel, data: ["id": data.id, "custom_id": data.customID, "components": components.compactMap(encode)])
        close()
    }
}
