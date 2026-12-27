import Foundation
import Testing
@testable import MarketingRenderer

/// Every key path the encoder writes, with `[]` for array items (e.g. `images[].path`).
private func keyPaths(of json: Data) throws -> Set<String> {
    var paths = Set<String>()
    func walk(_ value: Any, _ path: String) {
        if let object = value as? [String: Any] {
            for (key, child) in object {
                let childPath = path.isEmpty ? key : "\(path).\(key)"
                paths.insert(childPath)
                walk(child, childPath)
            }
        } else if let array = value as? [Any] {
            for item in array { walk(item, "\(path)[]") }
        }
    }
    walk(try JSONSerialization.jsonObject(with: json), "")
    return paths
}

@Suite struct SchemaTests {
    @Test func layoutReferenceListsExactlyTheLayoutKeys() throws {
        let data = try Data(contentsOf: marketingExamplesRoot.appendingPathComponent("layouts/large-header.json"))
        var layout = try MarketingLayout.decode(from: data)
        #expect(!layout.images.isEmpty)
        // Optional keys are only written when set.
        layout.header.font.name = "accent"
        layout.tags.font.name = "accent"
        layout.footer.font.name = "accent"
        let documented: Set<String> = Set(MarketingSchema.fields(for: .layout).map(\.path))
        let encoded: Set<String> = try keyPaths(of: layout.encodedJSON())
        #expect(documented == encoded)
    }

    @Test func contentReferenceListsExactlyTheContentKeys() throws {
        var content = MarketingContent.emptyTemplate
        content.images = [ScreenshotImage(path: "shot.png")]
        content.header = RichText(spans: [TextSpan(text: "CASE", weight: .black, color: "#F5C451", opacity: 0.9, font: "accent", scale: 1.2)])
        content.tags = [Tag(text: "Award", style: .laurel, maxLines: 1)]
        content.bgGradient.stops = [BackgroundGradient.Stop(color: "#000000", position: 0), BackgroundGradient.Stop(color: "#FFFFFF", position: 1)]
        let documented: Set<String> = Set(MarketingSchema.fields(for: .content).map(\.path))
        let encoded: Set<String> = try keyPaths(of: content.encodedJSON())
        #expect(documented == encoded)
    }

    @Test(arguments: MarketingSchema.Document.allCases)
    func referenceHasOneLinePerFieldWithTypes(document: MarketingSchema.Document) {
        let fields = MarketingSchema.fields(for: document)
        #expect(Set(fields.map(\.path)).count == fields.count)
        let reference = MarketingSchema.reference(for: document)
        #expect(reference.hasPrefix(MarketingSchema.summary(for: document)))
        for field in fields {
            #expect(reference.contains(field.path))
            #expect(!field.type.isEmpty && !field.description.isEmpty)
        }
    }

    @Test func enumValuesComeFromTheModels() {
        let layout = MarketingSchema.reference(for: .layout)
        for weight in FontWeight.allCases { #expect(layout.contains("\"\(weight.rawValue)\"")) }
        for position in BackgroundPosition.allCases { #expect(layout.contains("\"\(position.rawValue)\"")) }
        let content = MarketingSchema.reference(for: .content)
        #expect(content.contains("\(RenderLimits.minDimension)...\(RenderLimits.maxDimension)"))
    }
}
