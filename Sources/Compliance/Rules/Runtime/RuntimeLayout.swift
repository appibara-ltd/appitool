import Foundation

extension RuntimeReview {
    /// Layout problems in one `maestro hierarchy` tree: labelled views outside the screen, with an
    /// empty frame, or drawn over another labelled view by more than half of the smaller one.
    public struct LayoutReport: Sendable, Equatable {
        public var nodes: Int
        /// Three nodes or fewer: Flutter and Compose expose no semantics, so nothing can be judged.
        public var degenerate: Bool
        public var clipped: [String]
        public var zeroSize: [String]
        public var overlap: [[String]]
    }

    struct Frame: Equatable {
        let x1: Int, y1: Int, x2: Int, y2: Int
        var width: Int { x2 - x1 }
        var height: Int { y2 - y1 }
        var area: Int { width * height }
    }

    /// The layout report for a hierarchy. The screen is `width` × `height` when given, else the
    /// root view's frame; without either, nothing is judged as clipped.
    public static func layout(_ tree: JSONValue, width: Int = 0, height: Int = 0) -> LayoutReport {
        var nodes: [JSONValue] = []
        collectNodes(tree, into: &nodes)
        let labelled: [(label: String, frame: Frame, leaf: Bool)] = nodes.compactMap { node in
            let label = viewLabel(node)
            guard !label.isEmpty, let frame = viewFrame(node) else { return nil }
            return (label, frame, (node["children"]?.arrayValue ?? []).isEmpty)
        }
        var screen: (w: Int, h: Int)?
        if width > 0 && height > 0 {
            screen = (width, height)
        } else if let root = nodes.first.flatMap(viewFrame) {
            screen = (root.x2, root.y2)
        }
        var clipped: [String] = []
        if let screen, screen.w > 0, screen.h > 0 {
            clipped = labelled.filter {
                $0.frame.x1 < -1 || $0.frame.y1 < -1 || $0.frame.x2 > screen.w + 1 || $0.frame.y2 > screen.h + 1
            }.map(\.label)
        }
        let zeroSize = labelled.filter { $0.frame.width <= 0 || $0.frame.height <= 0 }.map(\.label)
        let leaves = labelled.filter { $0.leaf && $0.frame.width > 0 && $0.frame.height > 0 }
        var overlap: [[String]] = []
        for i in leaves.indices {
            for j in leaves.indices where j > i {
                let a = leaves[i].frame
                let b = leaves[j].frame
                let w = min(a.x2, b.x2) - max(a.x1, b.x1)
                let h = min(a.y2, b.y2) - max(a.y1, b.y1)
                guard w > 0, h > 0 else { continue }
                if Double(w * h) > 0.5 * Double(min(a.area, b.area)) {
                    overlap.append([leaves[i].label, leaves[j].label])
                }
            }
        }
        return LayoutReport(nodes: nodes.count, degenerate: nodes.count <= 3, clipped: clipped, zeroSize: zeroSize, overlap: overlap)
    }

    /// One layout record: SKIP for a degenerate tree, FINDING when any heuristic hits, else PASS.
    public static func layoutRecord(_ report: LayoutReport, guideline: String, check: String, context: String, screenshot: String?) -> Record {
        if report.degenerate {
            let eye = screenshot.map { " — judge the screenshot by eye: \($0)" } ?? ""
            return Record(.skip, guideline, check, "\(context): accessibility tree has \(report.nodes) node(s) (degenerate: Flutter/Compose expose no semantics to Maestro); layout cannot be judged from the tree\(eye)")
        }
        let shot = screenshot.map { "; screenshot \($0)" } ?? ""
        let hits = report.clipped.count + report.zeroSize.count + report.overlap.count
        guard hits > 0 else {
            return Record(.pass, guideline, check, "\(context): no clipped, zero-size or overlapping labelled frame in a \(report.nodes)-node tree\(shot)")
        }
        let examples = (report.clipped.map { "clipped: \($0)" }
            + report.zeroSize.map { "zero-size: \($0)" }
            + report.overlap.map { "overlap: \($0[0]) / \($0[1])" }).prefix(3).joined(separator: "; ")
        return Record(.finding, guideline, check, "\(context): \(report.clipped.count) clipped, \(report.zeroSize.count) zero-size, \(report.overlap.count) overlapping labelled frame(s) in a \(report.nodes)-node tree (\(examples))\(shot)")
    }

    /// Every object with `attributes`, in document order.
    static func collectNodes(_ value: JSONValue, into nodes: inout [JSONValue]) {
        switch value {
        case .object(let members):
            if value["attributes"] != nil { nodes.append(value) }
            for member in members { collectNodes(member.value, into: &nodes) }
        case .array(let items):
            for item in items { collectNodes(item, into: &nodes) }
        default:
            break
        }
    }

    /// The label a view exposes: `accessibilityText`, else `text`.
    static func viewLabel(_ node: JSONValue) -> String {
        let attributes = node["attributes"]
        if let accessibility = attributes?["accessibilityText"]?.stringValue, !accessibility.isEmpty { return accessibility }
        return attributes?["text"]?.stringValue ?? ""
    }

    /// `bounds` as `[x1,y1][x2,y2]`.
    static func viewFrame(_ node: JSONValue) -> Frame? {
        guard let bounds = node["attributes"]?["bounds"]?.stringValue,
              let match = bounds.firstMatch(of: #/\[(-?[0-9]+),(-?[0-9]+)\]\[(-?[0-9]+),(-?[0-9]+)\]/#),
              let x1 = Int(match.1), let y1 = Int(match.2), let x2 = Int(match.3), let y2 = Int(match.4)
        else { return nil }
        return Frame(x1: x1, y1: y1, x2: x2, y2: y2)
    }
}
