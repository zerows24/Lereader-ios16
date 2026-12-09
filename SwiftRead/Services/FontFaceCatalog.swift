import Foundation
import UIKit
import CoreText

// MARK: - UIFont 字重换算

extension FontWeightScale {
    /// `UIFont.Weight` 与 CoreText 的 trait 是同一套刻度，这里只做类型转换。
    static func weightClass(for weight: UIFont.Weight) -> Int {
        weightClass(forTrait: Double(weight.rawValue))
    }
}

// MARK: - 变体轴

/// 字体可变轴。只有 `wght` 参与字重调节，其它轴（`wdth`、`opsz`…）仅记录不修改。
struct FontVariationAxis: Hashable {
    static let weightIdentifier = 0x77676874 // 'wght'

    let identifier: Int
    let minimum: Double
    let maximum: Double
    let defaultValue: Double

    var isWeight: Bool { identifier == Self.weightIdentifier }
}

// MARK: - 字面

/// 字体文件里真实存在的一个字面（命名实例）。
struct FontFaceInfo: Identifiable, Hashable {
    let postScriptName: String
    let familyName: String
    let weightClass: Int
    let isItalic: Bool
    let hasWeightAxis: Bool

    var id: String { postScriptName }

    var weightLabel: String {
        "\(FontWeightScale.name(forWeightClass: weightClass)) \(weightClass)"
    }
}

/// 字重最终是怎么生效的。UI 必须如实告诉用户，不能把合成加粗说成独立字重。
enum FontWeightMechanism: String {
    /// 字体文件里存在对应字重的独立字面。
    case realFace
    /// 可变字体，通过 `wght` 轴连续调节。
    case variationAxis
    /// 字体没有更粗的字面，用描边模拟加粗。
    case synthetic

    var label: String {
        switch self {
        case .realFace: return "独立字面"
        case .variationAxis: return "可变轴"
        case .synthetic: return "合成加粗"
        }
    }
}

/// 一次字体解析的结果。
struct FontResolution {
    let font: UIFont
    let mechanism: FontWeightMechanism
    /// 实际落到字面的字重刻度（可能是最接近的，不一定等于请求值）。
    let effectiveWeightClass: Int
    /// 需要额外合成加粗时为正数（对应 `.strokeWidth` 的负值），0 表示不需要。
    let syntheticStroke: Double

    var strokeWidth: Double? {
        syntheticStroke > 0 ? -syntheticStroke : nil
    }
}

// MARK: - 字族

/// 一个字族：可能是单文件多字面、多文件同族，或带 `wght` 轴的可变字体。
struct FontFamilyInfo: Identifiable, Hashable {
    /// 系统内部字族名（用于归并与描述符），可能不是用户看得懂的名字。
    let rawName: String
    /// 本地化字族名，界面优先显示这个。
    let name: String
    let faces: [FontFaceInfo]
    let weightAxis: FontVariationAxis?

    var id: String { rawName }

    var isVariable: Bool { weightAxis != nil }

    /// 去重后的真实字重（升序）。
    var realWeightClasses: [Int] {
        Array(Set(faces.filter { !$0.isItalic }.map(\.weightClass))).sorted()
    }

    /// 供 UI 展示的一句话字重说明：真实有些什么就写什么。
    var weightSummary: String {
        if let axis = weightAxis {
            return "可变字重 \(Int(axis.minimum))–\(Int(axis.maximum))（真实变体轴）"
        }
        let classes = realWeightClasses
        guard !classes.isEmpty else { return "字重未知" }
        if classes.count == 1 {
            return "仅 \(FontWeightScale.name(forWeightClass: classes[0])) 单字面（加粗为合成）"
        }
        let detail = classes.map { "\(FontWeightScale.name(forWeightClass: $0))" }.joined(separator: " / ")
        return "真实字重 \(detail)（\(classes.count) 个独立字面）"
    }

    /// 是否只有单一真实字面（此时任何更粗的请求都要靠合成）。
    var isSingleFace: Bool {
        !isVariable && realWeightClasses.count <= 1
    }
}

// MARK: - 目录

/// 已导入字体的真实能力目录。
///
/// 全部信息来自 CoreText（`CTFontCopyTraits` / `CTFontCopyVariationAxes`），
/// 不靠字体名称里的关键字去猜——文件名和 PostScript Name 都不可靠。
final class FontFaceCatalog {
    static let shared = FontFaceCatalog()

    private let lock = NSLock()
    private var familiesByName: [String: FontFamilyInfo] = [:]
    private var familyByPostScript: [String: String] = [:]
    private var loaded = false
    private var resolutionCache: [String: FontResolution] = [:]

    // MARK: 加载

    func ensureLoaded() {
        lock.lock()
        let needsLoad = !loaded
        lock.unlock()
        if needsLoad { reload() }
    }

    /// 重新扫描字体目录。导入 / 删除字体后必须调用。
    func reload() {
        var families: [String: FontFamilyInfo] = [:]
        var byPostScript: [String: String] = [:]

        let files = (try? FileManager.default.contentsOfDirectory(at: AppPaths.fonts,
                                                                 includingPropertiesForKeys: nil)) ?? []
        for file in files where ["ttf", "otf", "ttc", "otc"].contains(file.pathExtension.lowercased()) {
            guard let descriptors = CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor] else { continue }
            for descriptor in descriptors {
                let font = CTFontCreateWithFontDescriptor(descriptor, 16, nil)
                let postScript = CTFontCopyPostScriptName(font) as String
                let familyName = CTFontCopyFamilyName(font) as String
                guard !postScript.isEmpty, !familyName.isEmpty else { continue }

                let traits = CTFontCopyTraits(font) as? [CFString: Any]
                let weightTrait = (traits?[kCTFontWeightTrait] as? NSNumber)?.doubleValue ?? 0
                let symbolic = (traits?[kCTFontSymbolicTrait] as? NSNumber)?.uint32Value ?? 0
                let isItalic = (symbolic & UInt32(CTFontSymbolicTraits.traitItalic.rawValue)) != 0

                let axes = (CTFontCopyVariationAxes(font) as? [[CFString: Any]] ?? []).compactMap { axis -> FontVariationAxis? in
                    guard let identifier = (axis[kCTFontVariationAxisIdentifierKey] as? NSNumber)?.intValue else { return nil }
                    let minimum = (axis[kCTFontVariationAxisMinimumValueKey] as? NSNumber)?.doubleValue ?? 0
                    let maximum = (axis[kCTFontVariationAxisMaximumValueKey] as? NSNumber)?.doubleValue ?? 0
                    let defaultValue = (axis[kCTFontVariationAxisDefaultValueKey] as? NSNumber)?.doubleValue ?? minimum
                    return FontVariationAxis(identifier: identifier,
                                             minimum: minimum,
                                             maximum: maximum,
                                             defaultValue: defaultValue)
                }
                let weightAxis = axes.first { $0.isWeight }

                let face = FontFaceInfo(postScriptName: postScript,
                                        familyName: familyName,
                                        weightClass: FontWeightScale.weightClass(forTrait: weightTrait),
                                        isItalic: isItalic,
                                        hasWeightAxis: weightAxis != nil)

                let localized = CTFontCopyLocalizedName(font, kCTFontFamilyNameKey, nil) as String?
                if var family = families[familyName] {
                    var faces = family.faces
                    if !faces.contains(where: { $0.postScriptName == postScript }) {
                        faces.append(face)
                    }
                    family = FontFamilyInfo(rawName: familyName,
                                            name: family.name,
                                            faces: faces,
                                            weightAxis: family.weightAxis ?? weightAxis)
                    families[familyName] = family
                } else {
                    families[familyName] = FontFamilyInfo(rawName: familyName,
                                                          name: localized ?? familyName,
                                                          faces: [face],
                                                          weightAxis: weightAxis)
                }
                byPostScript[postScript] = familyName
            }
        }

        let normalized = families.mapValues { family in
            FontFamilyInfo(rawName: family.rawName,
                           name: family.name,
                           faces: family.faces.sorted { $0.weightClass < $1.weightClass },
                           weightAxis: family.weightAxis)
        }

        lock.lock()
        familiesByName = normalized
        familyByPostScript = byPostScript
        loaded = true
        resolutionCache.removeAll()
        lock.unlock()
    }

    // MARK: 查询

    func families() -> [FontFamilyInfo] {
        ensureLoaded()
        lock.lock()
        defer { lock.unlock() }
        return familiesByName.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func family(forPostScript name: String) -> FontFamilyInfo? {
        ensureLoaded()
        lock.lock()
        let familyName = familyByPostScript[name]
        let family = familyName.flatMap { familiesByName[$0] }
        lock.unlock()
        return family
    }

    // MARK: 解析

    /// 把「用户选的字面 + 字重」解析为真正可渲染的 UIFont。
    ///
    /// 顺序：可变轴 → 同族最接近字面 → 合成加粗。
    /// 任何一步都基于字体文件的真实数据，字体缺失时返回 nil 由调用方回退系统字体。
    func resolve(postScriptName: String, size: CGFloat, weight: UIFont.Weight, italic: Bool) -> FontResolution? {
        let targetClass = FontWeightScale.weightClass(for: weight)
        let cacheKey = "\(postScriptName)|\(Int(size.rounded()))|\(targetClass)|\(italic ? 1 : 0)"

        lock.lock()
        if let cached = resolutionCache[cacheKey] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let base = UIFont(name: postScriptName, size: size) else { return nil }
        let family = family(forPostScript: postScriptName)

        var font = base
        var mechanism: FontWeightMechanism = .realFace
        var effectiveClass: Int
        if let face = family?.faces.first(where: { $0.postScriptName == postScriptName }) {
            effectiveClass = face.weightClass
        } else {
            let traits = CTFontCopyTraits(base as CTFont) as? [CFString: Any]
            let weightTrait = (traits?[kCTFontWeightTrait] as? NSNumber)?.doubleValue ?? 0
            effectiveClass = FontWeightScale.weightClass(forTrait: weightTrait)
        }

        // 1) 可变字体：直接用 wght 轴连续调节，值夹到字体声明范围。
        if let axis = family?.weightAxis {
            let value = FontWeightAxisRange(minimum: axis.minimum, maximum: axis.maximum)
                .clamp(weightClass: targetClass)
            if let varied = makeVariedFont(base: base, size: size, axis: axis, value: value, italic: italic) {
                font = varied
                mechanism = .variationAxis
                effectiveClass = Int(value.rounded())
            }
        }

        // 2) 静态字体：在同族真实字面里挑最接近的。
        if mechanism != .variationAxis {
            let faces = family?.faces ?? []
            if let index = FontFaceSelection.bestIndex(targetClass: targetClass,
                                                       weights: faces.map(\.weightClass),
                                                       italicFlags: faces.map(\.isItalic),
                                                       requestItalic: italic) {
                let best = faces[index]
                effectiveClass = best.weightClass
                if best.postScriptName != postScriptName,
                   let picked = UIFont(name: best.postScriptName, size: size) {
                    font = picked
                }
            }
            if italic { font = applyItalic(to: font, size: size) ?? font }
        }

        // 3) 目标比现有最粗字面明显更粗时，才补合成加粗，并如实标注。
        var stroke: Double = 0
        if mechanism != .variationAxis {
            stroke = FontSyntheticWeight.stroke(targetClass: targetClass,
                                                effectiveClass: effectiveClass)
            if stroke > 0 { mechanism = .synthetic }
        }

        let resolution = FontResolution(font: font,
                                        mechanism: mechanism,
                                        effectiveWeightClass: effectiveClass,
                                        syntheticStroke: stroke)
        lock.lock()
        if resolutionCache.count > 512 { resolutionCache.removeAll() }
        resolutionCache[cacheKey] = resolution
        lock.unlock()
        return resolution
    }

    // MARK: 私有

    private func makeVariedFont(base: UIFont,
                                size: CGFloat,
                                axis: FontVariationAxis,
                                value: Double,
                                italic: Bool) -> UIFont? {
        let ctBase = base as CTFont
        var descriptor = CTFontCopyFontDescriptor(ctBase)
        let variation: [NSNumber: NSNumber] = [NSNumber(value: axis.identifier): NSNumber(value: value)]
        descriptor = CTFontDescriptorCreateCopyWithAttributes(descriptor, [
            kCTFontVariationAttribute: variation
        ] as CFDictionary)

        var attributes: [CFString: Any] = [:]
        if italic {
            let current = CTFontGetSymbolicTraits(ctBase)
            attributes[kCTFontSymbolicTrait] = current.rawValue | CTFontSymbolicTraits.traitItalic.rawValue
        }
        if !attributes.isEmpty {
            descriptor = CTFontDescriptorCreateCopyWithAttributes(descriptor, attributes as CFDictionary)
        }

        let ctFont = CTFontCreateWithFontDescriptor(descriptor, size, nil)
        let traits = CTFontCopyTraits(ctFont) as? [CFString: Any]
        let resulting = (traits?[kCTFontWeightTrait] as? NSNumber)?.doubleValue ?? 0
        // 轴值没生效（有些命名实例会忽略 variation）时不要假装成功，交给字面匹配。
        guard abs(FontWeightScale.weightClass(forTrait: resulting) - Int(value.rounded())) <= 60 else {
            return nil
        }
        return ctFont as UIFont
    }

    private func applyItalic(to font: UIFont, size: CGFloat) -> UIFont? {
        guard let descriptor = font.fontDescriptor.withSymbolicTraits(.traitItalic) else { return nil }
        let adjusted = UIFont(descriptor: descriptor, size: size)
        return adjusted.familyName == font.familyName ? adjusted : nil
    }
}
