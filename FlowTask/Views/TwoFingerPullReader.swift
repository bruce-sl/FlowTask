import SwiftUI
import UIKit

// MARK: - 双指下拉手势

/// SwiftUI 拿不到「这次触摸有几根手指」，所以双指下滑必须借 UIKit：
/// 把两指 pan 挂到 window 上，单指触摸完全不会参与识别，
/// 不会影响列表滚动、点按和行内按钮。
///
/// 关键点：List 底下的 UIScrollView 也有一个 pan，两个 pan 谁先识别谁赢。
/// 只等双指 pan `.began` 再关滚动其实已经晚了 —— 滚动可能已经跟着手指走了一段，
/// 所以这里用自定义的 pan，在**第二根手指落下的那一刻**就把所有 ScrollView 的 pan 关掉，
/// 页面从手指落下起就定住，选区不会跟着内容漂。
struct TwoFingerPullReader: UIViewRepresentable {
    var isActive: Bool = true
    var onBegan: (CGPoint) -> Void
    var onChanged: (CGPoint) -> Void
    var onEnded: () -> Void

    func makeUIView(context: Context) -> HostView {
        let view = HostView()
        view.backgroundColor = .clear
        // 自己不接收触摸：手势是挂在 window 上的，这个视图只是个「窗口探针」。
        view.isUserInteractionEnabled = false
        view.onWindowChange = { window in
            context.coordinator.attach(window: window)
        }
        return view
    }

    func updateUIView(_ uiView: HostView, context: Context) {
        context.coordinator.onBegan = onBegan
        context.coordinator.onChanged = onChanged
        context.coordinator.onEnded = onEnded
        context.coordinator.setActive(isActive)
    }

    static func dismantleUIView(_ uiView: HostView, coordinator: Coordinator) {
        coordinator.attach(window: nil)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    // MARK: 窗口探针

    final class HostView: UIView {
        var onWindowChange: ((UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange?(window)
        }
    }

    // MARK: 手势

    /// 双指 pan：除了正常的拖动识别，还在第二根手指按下时就回调一次，
    /// 让上层赶在 UIScrollView 开始滚动之前把滚动关掉。
    final class TwoFingerPanRecognizer: UIPanGestureRecognizer {
        var onTwoFingersDown: (() -> Void)?
        /// 两指按下但最终没有形成拖动（比如只是双指轻点）时也要回调，
        /// 否则滚动会一直冻结到下次手势。
        var onAllTouchesEnded: (() -> Void)?
        private var frozeForCurrentSequence = false

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesBegan(touches, with: event)
            guard !frozeForCurrentSequence, numberOfTouches >= 2 else { return }
            frozeForCurrentSequence = true
            onTwoFingersDown?()
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesEnded(touches, with: event)
            notifyIfFinished()
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesCancelled(touches, with: event)
            notifyIfFinished()
        }

        private func notifyIfFinished() {
            guard numberOfTouches == 0 else { return }
            onAllTouchesEnded?()
        }

        override func reset() {
            super.reset()
            frozeForCurrentSequence = false
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onBegan: (CGPoint) -> Void = { _ in }
        var onChanged: (CGPoint) -> Void = { _ in }
        var onEnded: () -> Void = {}

        private weak var attachedWindow: UIWindow?
        private var recognizer: TwoFingerPanRecognizer?
        private var pausedScrollViews: [UIScrollView] = []
        /// 记住启用状态：attach 可能发生在面板关闭 / 窗口切换之后，
        /// 新装的识别器要沿用当前状态，不能一律当成启用。
        private var active = true

        func attach(window: UIWindow?) {
            if attachedWindow === window, recognizer != nil { return }

            if let recognizer {
                recognizer.view?.removeGestureRecognizer(recognizer)
            }
            recognizer = nil
            attachedWindow = window
            guard let window else { return }

            let pan = TwoFingerPanRecognizer(target: self, action: #selector(handle(_:)))
            pan.minimumNumberOfTouches = 2
            pan.maximumNumberOfTouches = 2
            pan.cancelsTouchesInView = true
            pan.delaysTouchesBegan = false
            pan.delegate = self
            pan.onTwoFingersDown = { [weak self] in
                self?.freezeScrolls()
            }
            pan.onAllTouchesEnded = { [weak self] in
                self?.resumeScrollViews()
            }
            pan.isEnabled = active
            window.addGestureRecognizer(pan)
            recognizer = pan
        }

        func setActive(_ enabled: Bool) {
            active = enabled
            recognizer?.isEnabled = enabled
            if !enabled { resumeScrollViews() }
        }

        @objc private func handle(_ gesture: UIPanGestureRecognizer) {
            guard let view = gesture.view else { return }
            // window 坐标与 SwiftUI 的 .global 坐标一致，行 frame 也用 .global 上报。
            let point = gesture.location(in: view)

            switch gesture.state {
            case .began:
                freezeScrolls()
                onBegan(point)
            case .changed:
                onChanged(point)
            case .ended, .cancelled, .failed:
                resumeScrollViews()
                onEnded()
            default:
                break
            }
        }

        // MARK: 滚动让位

        /// 双指落下的瞬间就把所有 UIScrollView 的 pan 关掉：
        /// 正在滚的列表立即停住，选区才不会跟着内容一起漂。手指数不够（单指）时不动。
        private func freezeScrolls() {
            guard pausedScrollViews.isEmpty, let root = recognizer?.view else { return }
            pausedScrollViews = scrollViews(in: root)
            for scrollView in pausedScrollViews {
                scrollView.panGestureRecognizer.isEnabled = false
                // 手指落下前列表可能还在惯性滑动，一并停住，否则页面会继续溜一段。
                if scrollView.isDecelerating {
                    scrollView.setContentOffset(scrollView.contentOffset, animated: false)
                }
            }
        }

        private func resumeScrollViews() {
            for scrollView in pausedScrollViews {
                scrollView.panGestureRecognizer.isEnabled = true
            }
            pausedScrollViews = []
        }

        private func scrollViews(in view: UIView) -> [UIScrollView] {
            var result: [UIScrollView] = []
            if let scrollView = view as? UIScrollView {
                result.append(scrollView)
            }
            for subview in view.subviews {
                result += scrollViews(in: subview)
            }
            return result
        }

        /// 和 ScrollView 的 pan 同时识别，避免「谁先识别谁赢」导致手势偶尔完全不触发。
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}
