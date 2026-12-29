import Foundation
import UIKit
import Camera
import Display
import ComponentFlow
import ComponentDisplayAdapters

final class ZoomComponent: Component {
    let range: Camera.ZoomRange
    let tag: AnyObject?
    let accessibilityLabel: String
    let changed: (CGFloat) -> Void

    init(range: Camera.ZoomRange, tag: AnyObject?, accessibilityLabel: String, changed: @escaping (CGFloat) -> Void) {
        self.range = range
        self.tag = tag
        self.accessibilityLabel = accessibilityLabel
        self.changed = changed
    }

    static func == (lhs: ZoomComponent, rhs: ZoomComponent) -> Bool {
        lhs.range == rhs.range && lhs.tag === rhs.tag && lhs.accessibilityLabel == rhs.accessibilityLabel
    }

    final class View: UIView, ComponentTaggedView {
        private let backgroundView = BlurredBackgroundView(color: UIColor(white: 0.1, alpha: 0.55))
        private let slider = UISlider()
        private let valueLabel = UILabel()
        private var component: ZoomComponent?

        init() {
            super.init(frame: .zero)
            self.backgroundView.isUserInteractionEnabled = false
            self.backgroundView.clipsToBounds = true
            self.backgroundView.layer.cornerRadius = 21
            self.addSubview(self.backgroundView)
            self.slider.minimumTrackTintColor = .white
            self.slider.maximumTrackTintColor = UIColor(white: 1.0, alpha: 0.4)
            self.slider.addTarget(self, action: #selector(self.valueChanged), for: .valueChanged)
            self.addSubview(self.slider)
            self.valueLabel.textColor = .white
            self.valueLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            self.valueLabel.textAlignment = .center
            self.valueLabel.isAccessibilityElement = false
            self.addSubview(self.valueLabel)
        }

        required init?(coder: NSCoder) { preconditionFailure() }

        func matches(tag: Any) -> Bool {
            guard let componentTag = self.component?.tag else { return false }
            return componentTag === tag as AnyObject
        }

        @objc private func valueChanged() {
            guard let component else { return }
            let factor = CGFloat(self.slider.value)
            self.updateLabel(factor: factor, neutral: component.range.neutral)
            component.changed(factor)
        }

        private func updateLabel(factor: CGFloat, neutral: CGFloat) {
            let text = String(format: "%.1f×", factor / neutral)
            self.valueLabel.text = text
            self.slider.accessibilityValue = text
        }

        func update(component: ZoomComponent, availableSize: CGSize, transition: ComponentTransition) -> CGSize {
            self.component = component
            let range = component.range
            let size = CGSize(width: min(230, max(100, availableSize.width - 40)), height: 42)
            self.slider.accessibilityLabel = component.accessibilityLabel
            if self.slider.minimumValue != Float(range.minimum) { self.slider.minimumValue = Float(range.minimum) }
            if self.slider.maximumValue != Float(range.maximum) { self.slider.maximumValue = Float(range.maximum) }
            if !self.slider.isTracking { self.slider.value = Float(range.factor) }
            self.updateLabel(factor: CGFloat(self.slider.value), neutral: range.neutral)
            self.slider.frame = CGRect(x: 12, y: 0, width: size.width - 58, height: size.height)
            self.valueLabel.frame = CGRect(x: size.width - 47, y: 0, width: 43, height: size.height)
            transition.setFrame(view: self.backgroundView, frame: CGRect(origin: .zero, size: size))
            self.backgroundView.update(size: size, transition: transition.containedViewLayoutTransition)
            return size
        }
    }

    func makeView() -> View { View() }

    func update(view: View, availableSize: CGSize, state: EmptyComponentState, environment: Environment<Empty>, transition: ComponentTransition) -> CGSize {
        view.update(component: self, availableSize: availableSize, transition: transition)
    }
}
