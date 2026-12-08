import SwiftUI
import UIKit

// MARK: - 标题输入框（带自然语言高亮）

/// 创建面板的大标题输入框。
///
/// SwiftUI 的 `TextField` 只能整段设一个颜色，做不到「明天中午 12 点」这种
/// 只把时间片段染色的效果，所以这里用 UITextView 承接：
/// - 富文本属性直接写进 textStorage（不重建字符串，光标不会跳）；
/// - 中文输入法组字期间（markedTextRange != nil）不改属性，否则候选会被打断；
/// - 行高随内容自适应，由 `sizeThatFits` 交给 SwiftUI 布局。
struct ComposerTitleField: UIViewRepresentable {
    @Binding var text: String
    /// 需要高亮的日期片段（解析器输出，按原文匹配）
    let tokens: [String]
    @Binding var isFocused: Bool
    var placeholder: String = "准备做什么?"
    var onSubmit: () -> Void

    static let font = UIFont.systemFont(ofSize: 20, weight: .semibold)

    static var accent: UIColor {
        UIColor(named: "AccentColor") ?? .systemBlue
    }

    static var baseAttributes: [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        paragraph.lineBreakMode = .byWordWrapping
        return [
            .font: font,
            .foregroundColor: UIColor.label,
            .paragraphStyle: paragraph
        ]
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PlaceholderTextView {
        let storage = NSTextStorage()
        // 自定义 layoutManager 才能把高亮底色画成圆角。
        let layoutManager = RoundedHighlightLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.addTextContainer(container)

        let view = PlaceholderTextView(frame: .zero, textContainer: container)
        view.backgroundColor = .clear
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.keyboardDismissMode = .none
        view.returnKeyType = .done
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.tintColor = Self.accent
        view.delegate = context.coordinator
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        view.placeholderLabel.text = placeholder
        view.placeholderLabel.font = Self.font
        view.placeholderLabel.textColor = .tertiaryLabel

        view.text = text
        view.textStorage.setAttributes(Self.baseAttributes, range: NSRange(location: 0, length: view.textStorage.length))
        context.coordinator.applyHighlight(view)
        view.placeholderLabel.isHidden = !text.isEmpty
        return view
    }

    func updateUIView(_ view: PlaceholderTextView, context: Context) {
        context.coordinator.parent = self

        if view.text != text, view.markedTextRange == nil {
            view.text = text
            view.textStorage.setAttributes(Self.baseAttributes, range: NSRange(location: 0, length: view.textStorage.length))
            context.coordinator.applyHighlight(view)
        } else if view.markedTextRange == nil, context.coordinator.lastTokens != tokens {
            // 打字时先由 textViewDidChange 用「上一帧的 token」上了色，新解析结果要到
            // SwiftUI 下一次 updateUIView 才送过来；文本没变，但 token 变了，
            // 必须再刷一次——否则「明天早上9点」要等再敲一个字才整体高亮。
            context.coordinator.applyHighlight(view)
        }
        view.placeholderLabel.isHidden = !text.isEmpty

        if isFocused, !view.isFirstResponder {
            DispatchQueue.main.async { view.becomeFirstResponder() }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PlaceholderTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let fitting = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        // 最多三行，再长就内部滚动（面板不能无限长高把键盘顶上去）。
        return CGSize(width: width, height: min(max(fitting.height, 28), 96))
    }

    // MARK: 协调器

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ComposerTitleField
        /// 上一次真正写进 textStorage 的 token 集合，用来判断是否需要补刷一次高亮。
        var lastTokens: [String] = []

        init(_ parent: ComposerTitleField) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            let value = textView.text ?? ""
            parent.text = value
            applyHighlight(textView)
            (textView as? PlaceholderTextView)?.placeholderLabel.isHidden = !value.isEmpty
            textView.invalidateIntrinsicContentSize()
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            // 回车即创建，和原来 TextField 的 submitLabel(.done) 行为保持一致。
            if text == "\n" {
                parent.onSubmit()
                return false
            }
            return true
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            parent.isFocused = true
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            parent.isFocused = false
        }

        /// 只改属性、不换字符串：不会移动光标，也不会打断输入法的候选。
        func applyHighlight(_ textView: UITextView) {
            guard textView.markedTextRange == nil else { return }
            lastTokens = parent.tokens
            let storage = textView.textStorage
            let content = storage.string as NSString
            let fullRange = NSRange(location: 0, length: content.length)
            let accent = ComposerTitleField.accent

            storage.beginEditing()
            storage.setAttributes(ComposerTitleField.baseAttributes, range: fullRange)

            for token in parent.tokens {
                let needle = token.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !needle.isEmpty else { continue }
                var search = NSRange(location: 0, length: content.length)
                while search.location < content.length {
                    let found = content.range(of: needle, options: [], range: search)
                    if found.location == NSNotFound { break }
                    storage.addAttributes(
                        [
                            .foregroundColor: accent,
                            .backgroundColor: accent.withAlphaComponent(0.16)
                        ],
                        range: found
                    )
                    let next = found.location + max(found.length, 1)
                    search = NSRange(location: next, length: content.length - next)
                }
            }
            storage.endEditing()
            textView.typingAttributes = ComposerTitleField.baseAttributes
        }
    }
}

// MARK: - 占位文字

final class PlaceholderTextView: UITextView {
    let placeholderLabel = UILabel()

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        placeholderLabel.numberOfLines = 1
        placeholderLabel.isUserInteractionEnabled = false
        addSubview(placeholderLabel)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        placeholderLabel.sizeToFit()
        placeholderLabel.frame.origin = CGPoint(
            x: textContainerInset.left + textContainer.lineFragmentPadding,
            y: textContainerInset.top
        )
    }
}

// MARK: - 圆角高亮

/// 系统把 `.backgroundColor` 画成直角矩形，这里换成圆角，和参考里的日期胶囊一致。
final class RoundedHighlightLayoutManager: NSLayoutManager {
    override func fillBackgroundRectArray(
        _ rectArray: UnsafePointer<CGRect>,
        count rectCount: Int,
        forCharacterRange charRange: NSRange,
        color: UIColor
    ) {
        guard let context = UIGraphicsGetCurrentContext() else {
            super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
            return
        }
        context.saveGState()
        context.setFillColor(color.cgColor)
        for index in 0..<rectCount {
            let rect = rectArray[index].insetBy(dx: -2.5, dy: -1.5)
            context.addPath(UIBezierPath(roundedRect: rect, cornerRadius: 5).cgPath)
        }
        context.fillPath()
        context.restoreGState()
    }
}
