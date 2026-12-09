import Foundation

/// 全局通用的字符串清洗。
///
/// 放在纯 Foundation 文件里，解析器（OPF、TXT）与离线测试都能直接使用，
/// 不必为了一个 `trimmed` 去依赖 UIKit。
extension String {
    /// HTML / 文本排版里常见的空白折叠。
    func whiteSpaceCollapsed() -> String {
        let collapsed = replacingOccurrences(of: "[\\t\\r\\n ]+", with: " ", options: .regularExpression)
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
