import SwiftUI

#if DEBUG
    import Dependencies
    import RecognitionDemo
#endif

extension PreviewTrait where T == Preview.ViewTraits {
    /// Renders a preview against the preview catalog's database and the demo ports.
    ///
    /// Exists in every configuration because `#Preview` compiles in release builds too; only a
    /// DEBUG build seeds the catalog, so a release build carries no demo data.
    static var previewCatalog: Self { .modifier(PreviewCatalogModifier()) }
}

private struct PreviewCatalogModifier: PreviewModifier {
    static func makeSharedContext() throws {
        #if DEBUG
            try prepareDependencies { try $0.bootstrapPreviewCatalog() }
        #endif
    }

    func body(content: Content, context: Void) -> some View {
        content
    }
}
