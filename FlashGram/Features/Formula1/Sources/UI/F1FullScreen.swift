import SwiftUI

/// Opens a page over the whole screen, and lets that page close itself.
///
/// SwiftUI's own covers do not fit here: their closing goes through the hosting controller's `dismiss`,
/// which in this app removes a controller from the navigation stack instead.
struct F1FullScreen {
    private let show: (AnyView) -> Void

    init(show: @escaping (AnyView) -> Void) { self.show = show }

    func callAsFunction<Page: View>(_ page: Page) { self.show(AnyView(page)) }
}

private struct F1FullScreenKey: EnvironmentKey {
    static let defaultValue: F1FullScreen? = nil
}

private struct F1CloseKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

private struct F1ScreenInsetsKey: EnvironmentKey {
    static let defaultValue = EdgeInsets()
}

extension EnvironmentValues {
    var f1FullScreen: F1FullScreen? {
        get { return self[F1FullScreenKey.self] }
        set { self[F1FullScreenKey.self] = newValue }
    }

    /// Closes the full-screen page this view is on.
    var f1Close: () -> Void {
        get { return self[F1CloseKey.self] }
        set { self[F1CloseKey.self] = newValue }
    }

    /// What a full-screen page keeps its controls clear of: the status bar, the home indicator, the camera.
    var f1ScreenInsets: EdgeInsets {
        get { return self[F1ScreenInsetsKey.self] }
        set { self[F1ScreenInsetsKey.self] = newValue }
    }
}
