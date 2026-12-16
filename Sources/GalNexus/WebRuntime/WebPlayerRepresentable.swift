import SwiftUI
import WebKit

public struct WebPlayerRepresentable: UIViewRepresentable {
    public let coordinator: WebGameSessionCoordinator
    public let gestureConfig: GestureConfig
    public let textHookEnabled: Bool

    public init(
        coordinator: WebGameSessionCoordinator,
        gestureConfig: GestureConfig,
        textHookEnabled: Bool
    ) {
        self.coordinator = coordinator
        self.gestureConfig = gestureConfig
        self.textHookEnabled = textHookEnabled
    }

    public func makeUIView(context: Context) -> WKWebView {
        let wv = coordinator.makeConfiguredWebView(
            gestureConfig: gestureConfig,
            textHookEnabled: textHookEnabled
        )
        coordinator.startGameServerAndLoad()
        return wv
    }

    public func updateUIView(_ uiView: WKWebView, context: Context) {
        coordinator.updateGestureConfig(gestureConfig)
    }
}
