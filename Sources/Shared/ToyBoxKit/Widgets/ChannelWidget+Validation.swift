import Foundation

extension ChannelWidget {
    /// The first thing wrong with a `.widget` file: where it is, as a path into its JSON, and how to fix
    /// it, written for the lead who wrote it.
    public struct Problem: Error, Equatable, Sendable, CustomStringConvertible {
        public let path: String
        public let message: String

        public var description: String { path.isEmpty ? message : "\(path): \(message)" }
    }

    /// Reads a `.widget` file, or throws the first thing wrong with it.
    public init(validating data: Data) throws(Problem) {
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            let detail = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String
            throw Problem(path: "", message: "This isn't valid JSON" + (detail.map { ": \($0)" } ?? "."))
        }
        let node = Node(root, path: "")
        if let fields = root as? [String: Any], let retired = Self.retiredKeys.first(where: { fields[$0.key] != nil }) {
            throw node.problem(retired.value)
        }
        let widget = try node.object("A widget", keys: ["tint", "small", "medium"],
                                     shape: "a JSON object with its \"small\" and \"medium\" blocks")
        let tint = try widget.optionalString("tint")
        if let tint, Tint(rawValue: tint) == nil {
            throw widget.problem("tint", "\"tint\" is one of " + Tint.allCases.map(\.rawValue).joined(separator: ", ") + ".")
        }
        self.tint = tint.flatMap(Tint.init)
        small = try Self.blocks(widget.required("small"), size: .small, inColumn: false)
        medium = try Self.blocks(widget.required("medium"), size: .medium, inColumn: false)
        for size in Size.allCases where blocks(for: size).flatMap(\.flattened).count(where: \.isButton) > 1 {
            throw Problem(path: size.rawValue, message: "A widget has room for one button in each size.")
        }
    }

    /// Keys the format no longer takes, with what to do instead.
    private static let retiredKeys: KeyValuePairs<String, String> = [
        "title": "Leave out \"title\". The widget is named by its artifact's title, which you give it when you share it.",
        "asOf": "Leave out \"asOf\". The phone shows by itself when a widget may be out of date.",
    ]

    private static let blockKeys: KeyValuePairs<String, [String]> = [
        "text": [], "value": ["label"], "countdown": ["label"], "progress": ["total", "label"],
        "list": ["title"], "columns": [], "button": ["send"], "image": ["label"],
    ]

    private static func blocks(_ node: Node, size: Size, inColumn: Bool) throws(Problem) -> [Block] {
        let what = inColumn ? "A column" : "\"\(size.rawValue)\""
        let nodes = try node.array(of: "\(what) lists its blocks, 1 to 4 of them", count: 1...4)
        var blocks: [Block] = []
        for node in nodes { blocks.append(try block(node, size: size, inColumn: inColumn)) }
        if blocks.count > 1, let image = blocks.firstIndex(where: \.isImage) {
            throw nodes[image].problem("An image fills the widget or its column by itself, so give it a column of its own.")
        }
        return blocks
    }

    private static func block(_ node: Node, size: Size, inColumn: Bool) throws(Problem) -> Block {
        let kinds = blockKeys.map(\.key)
        guard let fields = node.value as? [String: Any] else {
            throw node.problem("Each block is an object that starts with its kind, like { \"text\": \"Fly home Tue\" }.")
        }
        let named = kinds.filter { fields[$0] != nil }
        guard let kind = named.first else {
            throw node.problem("Start each block with its kind: " + Self.sentence(kinds, or: true) + ".")
        }
        guard named.count == 1 else {
            throw node.problem("A block is one kind, but this has both \"\(named[0])\" and \"\(named[1])\". Make them two blocks.")
        }
        let extras = blockKeys.first { $0.key == kind }?.value ?? []
        let block = try node.object("A \(kind) block", keys: [kind] + extras, shape: "")
        switch kind {
        case "text":
            return .text(try block.string("text"))
        case "value":
            guard block.fields["value"] is String else {
                throw block.problem("value", "Write the value as a string, like \"6\" or \"0.1.79\".")
            }
            let value = try block.string("value", max: 10,
                                         tooLong: "A value shows large, so keep it to 10 characters and put the rest in its \"label\".")
            return .value(value, label: try block.optionalString("label"))
        case "countdown":
            return .countdown(Countdown(to: try block.date("countdown"), label: try block.string("label")))
        case "progress":
            let total = try block.number("total")
            guard total > 0 else { throw block.problem("total", "\"total\" is how much there is in all, more than 0.") }
            let done = try block.number("progress")
            guard done >= 0, done <= total else {
                throw block.problem("progress", "\"progress\" is how much is done, from 0 to its \"total\".")
            }
            return .progress(Progress(done: done, total: total, label: try block.string("label")))
        case "list":
            return .list(try list(block))
        case "columns":
            guard size == .medium else {
                throw node.problem("A small widget has no room for columns, so stack its blocks instead.")
            }
            guard !inColumn else { throw node.problem("A column can't hold more columns.") }
            let nodes = try block.required("columns").array(of: "\"columns\" lists 2 or 3 columns, each a list of blocks",
                                                            count: 2...3)
            var columns: [[Block]] = []
            for column in nodes { columns.append(try blocks(column, size: size, inColumn: true)) }
            return .columns(columns)
        case "button":
            return .button(Button(title: try block.string("button", max: 20), send: try block.string("send")))
        default:
            let path = try block.string("image")
            let suffix = (path as NSString).pathExtension.lowercased()
            guard !path.hasPrefix("/"), !path.contains("://"), !path.split(separator: "/").contains(".."),
                  ["png", "jpg", "jpeg", "heic", "gif", "webp"].contains(suffix) else {
                throw block.problem("image", "\"image\" is the path of a PNG or JPEG beside the widget's own file, like \"specimen.png\".")
            }
            return .image(Image(path: path, label: try block.string("label")))
        }
    }

    private static func list(_ block: Object) throws(Problem) -> List {
        let nodes = try block.required("list").array(of: "\"list\" holds its items, 1 to 8 of them", count: 1...8)
        var items: [List.Item] = []
        for node in nodes {
            let item = try node.object("A list item", keys: ["title", "start", "end"], shape: "an object with a \"title\"")
            let title = try item.string("title")
            let start = try item.optionalDate("start")
            let end = try item.optionalDate("end")
            if end != nil, start == nil { throw item.problem("end", "An item with an \"end\" needs a \"start\" too.") }
            if let start, let end, end <= start { throw item.problem("end", "An item's \"end\" comes after its \"start\".") }
            if (start != nil) != (items.first.map { $0.start != nil } ?? (start != nil)) {
                throw item.problem("start", "Give every item in a list a \"start\", or none of them, since a list with times is a day's plan.")
            }
            items.append(List.Item(title: title, start: start, end: end))
        }
        let list = List(title: try block.optionalString("title"), items: items)
        if list.isTimed, list.title != nil {
            throw block.problem("title", "A list with times is headed by its day, like Today or Tomorrow, so leave out its \"title\".")
        }
        return list
    }

    private static func sentence(_ words: [String], or: Bool) -> String {
        words.dropLast().joined(separator: ", ") + (or ? " or " : " and ") + (words.last ?? "")
    }
}

extension ChannelWidget.Block {
    fileprivate var isButton: Bool { if case .button = self { true } else { false } }
    fileprivate var isImage: Bool { if case .image = self { true } else { false } }
}

/// A value in the file and where it is.
private struct Node {
    let value: Any
    let path: String

    init(_ value: Any, path: String) {
        self.value = value
        self.path = path
    }

    func problem(_ message: String) -> ChannelWidget.Problem { .init(path: path, message: message) }

    /// An object with only `keys`. `shape` says what it should be, for a value that isn't one.
    func object(_ what: String, keys: [String], shape: String) throws(ChannelWidget.Problem) -> Object {
        guard let fields = value as? [String: Any] else { throw problem("\(what) is \(shape).") }
        if let unknown = fields.keys.sorted().first(where: { !keys.contains($0) }) {
            let takes = keys.count == 1 ? "\"\(keys[0])\"" : keys.dropLast().map { "\"\($0)\"" }.joined(separator: ", ")
                + " and \"\(keys.last ?? "")\""
            throw problem("\"\(unknown)\" isn't part of \(what.prefix(1).lowercased() + what.dropFirst()), which takes \(takes).")
        }
        return Object(fields: fields, path: path)
    }

    func array(of message: String, count: ClosedRange<Int>) throws(ChannelWidget.Problem) -> [Node] {
        guard let values = value as? [Any], count.contains(values.count) else { throw problem(message + ".") }
        return values.enumerated().map { Node($1, path: "\(path)[\($0)]") }
    }
}

/// An object in the file whose keys are known.
private struct Object {
    let fields: [String: Any]
    let path: String

    private func pathTo(_ key: String) -> String { path.isEmpty ? key : "\(path).\(key)" }

    func problem(_ key: String, _ message: String) -> ChannelWidget.Problem { .init(path: pathTo(key), message: message) }

    func required(_ key: String) throws(ChannelWidget.Problem) -> Node {
        guard let value = fields[key] else { throw ChannelWidget.Problem(path: path, message: "Add a \"\(key)\".") }
        return Node(value, path: pathTo(key))
    }

    func string(_ key: String, max: Int? = nil, tooLong: String? = nil) throws(ChannelWidget.Problem) -> String {
        guard let string = try optionalString(key) else { throw ChannelWidget.Problem(path: path, message: "Add a \"\(key)\".") }
        if let max, string.count > max {
            throw problem(key, tooLong ?? "\"\(key)\" has room for \(max) characters, so shorten it.")
        }
        return string
    }

    func optionalString(_ key: String) throws(ChannelWidget.Problem) -> String? {
        guard let value = fields[key] else { return nil }
        guard let string = value as? String else { throw problem(key, "\"\(key)\" is a string.") }
        guard !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw problem(key, "\"\(key)\" needs some words, or leave it out.")
        }
        return string
    }

    func number(_ key: String) throws(ChannelWidget.Problem) -> Double {
        guard let value = fields[key] else { throw ChannelWidget.Problem(path: path, message: "Add a \"\(key)\".") }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            throw problem(key, "\"\(key)\" is a number, like 6.")
        }
        return number.doubleValue
    }

    func date(_ key: String) throws(ChannelWidget.Problem) -> Date {
        guard let date = try optionalDate(key) else { throw ChannelWidget.Problem(path: path, message: "Add a \"\(key)\".") }
        return date
    }

    func optionalDate(_ key: String) throws(ChannelWidget.Problem) -> Date? {
        guard let value = fields[key] else { return nil }
        guard let string = value as? String, let date = try? Date(string, strategy: .iso8601) else {
            throw problem(key, "Give \"\(key)\" a full date and time with its offset, like \"2026-12-25T09:00:00-08:00\", so every time zone agrees.")
        }
        return date
    }
}
