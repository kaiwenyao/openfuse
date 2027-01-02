import SwiftUI
import UIKit

/// Hosts a specific CAMetalLayer instance for mpv rendering.
struct MobileMPVSurface: UIViewRepresentable {
    let engine: MobileMPVEngine
    let layer: MPVMetalLayer

    init(engine: MobileMPVEngine, layer: MPVMetalLayer? = nil) {
        self.engine = engine
        self.layer = layer ?? engine.metalLayer
    }

    final class HostView: UIView {
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let layer = self.layer.sublayers?.first as? CAMetalLayer else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.frame = bounds
            let size = CGSize(width: bounds.width * layer.contentsScale,
                              height: bounds.height * layer.contentsScale)
            if size.width > 1, size.height > 1 { layer.drawableSize = size }
            CATransaction.commit()
        }
    }

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.backgroundColor = .black
        layer.contentsScale = UIScreen.main.nativeScale
        view.layer.addSublayer(layer)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        return view
    }

    func updateUIView(_ uiView: HostView, context: Context) {
        uiView.setNeedsLayout()
    }
}
