import SwiftUI
import UIKit

struct RootTabView: View {
    @EnvironmentObject private var container: AppContainer
    @State private var selectedTab: Tab = .today

    enum Tab: Hashable {
        case today
        case log
        case coach
        case reports
        case profile
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            TodayView(
                onGoToProfile: { selectedTab = .profile },
                onGoToCoach: { selectedTab = .coach }
            )
            .tabItem {
                Label("Today", systemImage: "sun.max.fill")
            }
            .tag(Tab.today)

            MealCaptureView(onGoToProfile: { selectedTab = .profile })
                .tabItem {
                    Label("Log", systemImage: "plus.circle.fill")
                }
                .tag(Tab.log)

            NutritionCoachView(onGoToProfile: { selectedTab = .profile })
                .tabItem {
                    Label("Coach", systemImage: "sparkles")
                }
                .tag(Tab.coach)

            ReportsView()
                .tabItem {
                    Label("Reports", systemImage: "chart.bar.xaxis")
                }
                .tag(Tab.reports)

            ProfileView()
                .tabItem {
                    Label("Profile", systemImage: "person.crop.circle")
                }
                .tag(Tab.profile)
        }
        .background(OutsideTapKeyboardDismisser())
    }
}

/// Dismisses the active keyboard when the user taps anywhere outside a text input or paste/edit menu,
/// without blocking buttons, pickers, navigation links, or switching between text fields.
private struct OutsideTapKeyboardDismisser: UIViewRepresentable {
    func makeUIView(context: Context) -> OutsideTapKeyboardDismissView {
        let view = OutsideTapKeyboardDismissView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: OutsideTapKeyboardDismissView, context: Context) {}
}

private final class OutsideTapKeyboardDismissView: UIView, UIGestureRecognizerDelegate {
    private weak var installedWindow: UIWindow?
    private var tapGesture: UITapGestureRecognizer?
    private weak var responderAtTouchDown: UIResponder?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        uninstallGesture()
        guard let window else { return }

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleOutsideTap))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        window.addGestureRecognizer(tap)
        installedWindow = window
        tapGesture = tap
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil {
            uninstallGesture()
        }
        super.willMove(toWindow: newWindow)
    }

    private func uninstallGesture() {
        if let tapGesture, let installedWindow {
            installedWindow.removeGestureRecognizer(tapGesture)
        }
        tapGesture = nil
        installedWindow = nil
        responderAtTouchDown = nil
    }

    @objc private func handleOutsideTap() {
        guard let original = responderAtTouchDown else { return }
        responderAtTouchDown = nil

        // Defer one runloop tick so tapping another text field's padding switches focus cleanly
        // instead of dismissing the newly focused keyboard.
        DispatchQueue.main.async { [weak self, weak original] in
            guard let window = self?.installedWindow,
                  let active = window.findFirstResponder(),
                  let original,
                  active === original else {
                return
            }
            active.resignFirstResponder()
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let window = installedWindow,
              let currentResponder = window.findFirstResponder() else {
            responderAtTouchDown = nil
            return false
        }
        if isProtectedInputView(touch.view) {
            responderAtTouchDown = nil
            return false
        }
        responderAtTouchDown = currentResponder
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    private func isProtectedInputView(_ view: UIView?) -> Bool {
        var current = view
        while let node = current {
            if node is UITextField || node is UITextView {
                return true
            }
            let typeName = String(describing: type(of: node))
            if typeName.contains("EditMenu")
                || typeName.contains("Callout")
                || typeName.contains("TextSelection")
                || typeName.contains("Loupe")
                || typeName.contains("Keyboard")
            {
                return true
            }
            current = node.superview
        }
        return false
    }
}

private extension UIView {
    func findFirstResponder() -> UIResponder? {
        if isFirstResponder { return self }
        for subview in subviews {
            if let found = subview.findFirstResponder() {
                return found
            }
        }
        return nil
    }
}
