import Foundation

// MARK: - 字重刻度
//
// 这里的逻辑不依赖 UIKit / CoreText，便于在离线测试里直接验证：
// 「按字重挑字面」全部走这里的结果，测试覆盖的就是真正生效的代码。

/// CoreText 的字重 trait（-1 … 1）与 OpenType 的 100 … 900 刻度之间的换算。
///
/// 这两套刻度常被混用：`UIFont.Weight` 用的是 trait 空间，字体文件里的 `wght` 轴用的是 100…900。
/// 所有「按字重挑字面」的判断都必须先落到同一套刻度上，否则 Regular 会被当成 Bold。
enum FontWeightScale {
    /// Apple 在 CTFontTraits.h 里给出的标准锚点（trait → 100…900）。
    static let anchors: [(trait: Double, weightClass: Double)] = [
        (-0.8, 100), (-0.6, 200), (-0.4, 300), (0.0, 400),
        (0.23, 500), (0.3, 600), (0.4, 700), (0.56, 800), (0.62, 900)
    ]

    static func weightClass(forTrait trait: Double) -> Int {
        let clamped = min(max(trait, -0.8), 0.62)
        for index in 1..<anchors.count {
            let lower = anchors[index - 1]
            let upper = anchors[index]
            if clamped <= upper.trait {
                let span = upper.trait - lower.trait
                let ratio = span <= 0 ? 0 : (clamped - lower.trait) / span
                return Int((lower.weightClass + (upper.weightClass - lower.weightClass) * ratio).rounded())
            }
        }
        return 900
    }

    static func trait(forWeightClass weightClass: Int) -> Double {
        let clamped = Double(min(max(weightClass, 100), 900))
        for index in 1..<anchors.count {
            let lower = anchors[index - 1]
            let upper = anchors[index]
            if clamped <= upper.weightClass {
                let span = upper.weightClass - lower.weightClass
                let ratio = span <= 0 ? 0 : (clamped - lower.weightClass) / span
                return lower.trait + (upper.trait - lower.trait) * ratio
            }
        }
        return 0.62
    }

    /// 刻度 → 人类可读名称（只用于说明文字，不参与匹配）。
    static func name(forWeightClass weightClass: Int) -> String {
        switch weightClass {
        case ..<150: return "Thin"
        case ..<250: return "ExtraLight"
        case ..<350: return "Light"
        case ..<450: return "Regular"
        case ..<550: return "Medium"
        case ..<650: return "Semibold"
        case ..<750: return "Bold"
        case ..<850: return "Heavy"
        default: return "Black"
        }
    }
}

// MARK: - 可变轴

/// 可变字体 `wght` 轴的声明范围。
///
/// 超出范围时按上下限截断 —— 不叠加合成加粗，避免把「轴到顶」伪装成继续变粗。
struct FontWeightAxisRange: Equatable {
    let minimum: Double
    let maximum: Double

    /// 目标字重落到轴上的取值（夹到 `minimum … maximum`）。
    func clamp(weightClass: Int) -> Double {
        let lower = min(minimum, maximum)
        let upper = max(minimum, maximum)
        return min(max(Double(weightClass), lower), upper)
    }
}

// MARK: - 字面选择

/// 在一组真实存在的字面里挑出最接近目标字重的一个。
enum FontFaceSelection {
    /// - Parameters:
    ///   - weights: 每个字面的字重刻度，顺序与真实字面数组一致。
    ///   - italicFlags: 每个字面是否为斜体，长度应与 `weights` 一致。
    ///   - requestItalic: 是否在找斜体字面。
    /// - Returns: 命中的下标；没有任何字面时返回 nil。
    ///
    /// 距离相同时优先更粗的字面，避免「要 Bold 却给了 Regular」。
    /// 找不到同斜体属性的字面时退回全部字面，保证不会因为缺斜体而渲染失败。
    static func bestIndex(targetClass: Int,
                          weights: [Int],
                          italicFlags: [Bool],
                          requestItalic: Bool) -> Int? {
        guard !weights.isEmpty else { return nil }
        var pool = weights.indices.filter { italicFlags.indices.contains($0) && italicFlags[$0] == requestItalic }
        if pool.isEmpty { pool = Array(weights.indices) }
        return pool.min { lhs, rhs in
            let leftGap = abs(weights[lhs] - targetClass)
            let rightGap = abs(weights[rhs] - targetClass)
            if leftGap != rightGap { return leftGap < rightGap }
            return weights[lhs] > weights[rhs]
        }
    }
}

// MARK: - 合成加粗

/// 字体没有更粗字面时的合成加粗强度。
enum FontSyntheticWeight {
    /// 目标比现有字面粗这么多（含）才值得合成；差距太小反而会糊字。
    static let minimumGap = 50
    /// 上限：再高会把笔画糊成一团。
    static let maximumStroke = 4.0

    /// 返回 `NSAttributedString.strokeWidth` 的绝对值（0 表示不需要合成）。
    static func stroke(targetClass: Int, effectiveClass: Int) -> Double {
        let gap = targetClass - effectiveClass
        guard gap >= minimumGap else { return 0 }
        return min(maximumStroke, 0.6 + Double(gap) / 100.0 * 0.95)
    }
}

// MARK: - 注册判定

/// 字体注册结果判定。
///
/// 「重复注册」不能盲目当成功：必须同时满足系统能取到字面、且取到的 PostScript 名
/// 与文件里的一致，才算这份字体真的可用。
enum FontRegistrationPolicy {
    enum Outcome: Equatable {
        case success
        case alreadyAvailable
        case rejected(code: Int?)
    }

    /// 系统「已有同名字体 / 已注册」类错误码。
    static let duplicatedCodes: Set<Int> = [104, 105, 305]

    static func outcome(errorCode: Int?,
                        filePostScript: String?,
                        resolvedPostScript: String?) -> Outcome {
        guard let errorCode else { return .success }
        guard duplicatedCodes.contains(errorCode),
              let filePostScript,
              !filePostScript.isEmpty,
              let resolvedPostScript,
              resolvedPostScript == filePostScript else {
            return .rejected(code: errorCode)
        }
        return .alreadyAvailable
    }
}

extension FontRegistrationPolicy.Outcome {
    var isAccepted: Bool {
        switch self {
        case .success, .alreadyAvailable: return true
        case .rejected: return false
        }
    }
}
