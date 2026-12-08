import SwiftUI

/// 纪念日模块专用图标：简洁的 RW 字母标记 + 底部横线。
/// Assets.xcassets 里是模板渲染的单色 PNG，会自动跟随前景色 / Tab 栏 tint。
struct RWMarkIcon: View {
    var size: CGFloat = 18

    var body: some View {
        Image("RWMark")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
    }
}
