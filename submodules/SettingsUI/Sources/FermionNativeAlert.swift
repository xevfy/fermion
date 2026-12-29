import UIKit

/// UIKit alert actions may execute while the root controller is still presenting the alert.
@MainActor
func fermionAfterAlert(_ alert: UIAlertController?, perform: @escaping () -> Void) {
    DispatchQueue.main.async {
        guard let alert, alert.presentingViewController != nil else {
            perform()
            return
        }
        if alert.isBeingDismissed, let coordinator = alert.transitionCoordinator,
           coordinator.animate(alongsideTransition: nil, completion: { _ in perform() }) {
            return
        }
        alert.dismiss(animated: true, completion: perform)
    }
}
