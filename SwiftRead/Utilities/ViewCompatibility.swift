import SwiftUI

/// iOS 16.0 ~ 16.3 的 SwiftUI 兼容层。
///
/// 项目最低支持 iOS 16.0，但部分原本直接使用的 API 是 16.4 才引入的，
/// 这里统一用 `#available` 包一层，避免部署目标下调后编译报「仅 iOS 16.4 可用」。
extension View {
    /// `.presentationBackground` 需要 iOS 16.4；更低版本退化为普通背景。
    @ViewBuilder
    func presentationBackgroundCompat<S: ShapeStyle>(_ style: S) -> some View {
        if #available(iOS 16.4, *) {
            self.presentationBackground(style)
        } else {
            self.background(style)
        }
    }
}
