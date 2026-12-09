import Foundation

/// 全屏九宫格点击翻页区域配置。
///
/// 九个区域（3×3）各自绑定一个点击行为；中间区域固定为菜单，不可改。
/// 存储在 `ReadingSettings.tapZones`（同一份持久化链路），解码兼容缺失字段。
struct TapZoneSettings: Codable, Equatable, Sendable {
    /// 区域点击行为。
    enum Action: String, Codable, CaseIterable, Sendable, Identifiable {
        case previous = "上一页"
        case next = "下一页"
        case menu = "菜单"
        case none2 = "无操作"

        var id: String { rawValue }
    }

    /// 九个区域的标识。
    enum Zone: String, Codable, CaseIterable, Sendable, Identifiable {
        case topLeft, topCenter, topRight
        case middleLeft, center, middleRight
        case bottomLeft, bottomCenter, bottomRight

        var id: String { rawValue }

        /// 编辑器里的区域名称。
        var title: String {
            switch self {
            case .topLeft: "左上"
            case .topCenter: "上中"
            case .topRight: "右上"
            case .middleLeft: "左中"
            case .center: "中间"
            case .middleRight: "右中"
            case .bottomLeft: "左下"
            case .bottomCenter: "下中"
            case .bottomRight: "右下"
            }
        }
    }

    /// 中间区域固定菜单，不参与可编辑集合。
    static let editableZones: [Zone] = Zone.allCases.filter { $0 != .center }

    private var actions: [Zone: Action]

    /// 默认布局：左侧上一页、右侧下一页、上下中下一页、中间菜单。
    static let `default` = TapZoneSettings(
        topLeft: .previous, topCenter: .next, topRight: .next,
        middleLeft: .previous, middleRight: .next,
        bottomLeft: .previous, bottomCenter: .next, bottomRight: .next
    )

    init(topLeft: Action,
         topCenter: Action,
         topRight: Action,
         middleLeft: Action,
         middleRight: Action,
         bottomLeft: Action,
         bottomCenter: Action,
         bottomRight: Action) {
        actions = [
            .topLeft: topLeft,
            .topCenter: topCenter,
            .topRight: topRight,
            .middleLeft: middleLeft,
            .center: .menu,
            .middleRight: middleRight,
            .bottomLeft: bottomLeft,
            .bottomCenter: bottomCenter,
            .bottomRight: bottomRight,
        ]
    }

    /// 兼容旧配置：缺键回落默认值；center 强制菜单。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read(_ zone: Zone, fallback: Action) throws -> Action {
            try c.decodeIfPresent(Action.self, forKey: CodingKeys(rawValue: zone.rawValue)!) ?? fallback
        }
        let d = Self.default
        self.init(topLeft: try read(.topLeft, fallback: d.action(for: .topLeft)),
                  topCenter: try read(.topCenter, fallback: d.action(for: .topCenter)),
                  topRight: try read(.topRight, fallback: d.action(for: .topRight)),
                  middleLeft: try read(.middleLeft, fallback: d.action(for: .middleLeft)),
                  middleRight: try read(.middleRight, fallback: d.action(for: .middleRight)),
                  bottomLeft: try read(.bottomLeft, fallback: d.action(for: .bottomLeft)),
                  bottomCenter: try read(.bottomCenter, fallback: d.action(for: .bottomCenter)),
                  bottomRight: try read(.bottomRight, fallback: d.action(for: .bottomRight)))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        // center 固定菜单不落盘；CodingKeys 也故意没有 center 键。
        for zone in Zone.allCases where zone != .center {
            try c.encode(action(for: zone), forKey: CodingKeys(rawValue: zone.rawValue)!)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case topLeft, topCenter, topRight
        case middleLeft, middleRight
        case bottomLeft, bottomCenter, bottomRight
    }

    /// 查询区域行为；center 永远返回菜单，未知键防御性返回菜单。
    func action(for zone: Zone) -> Action {
        if zone == .center { return .menu }
        return actions[zone] ?? Self.default.action(for: zone)
    }

    /// 编辑接口：center 不可修改。
    mutating func set(_ action: Action, for zone: Zone) {
        guard zone != .center else { return }
        actions[zone] = action
    }

    /// 把容器内归一化坐标（0…1）映射到九宫格区域。
    func zone(at ratioX: CGFloat, ratioY: CGFloat) -> Zone {
        let col: Int
        if ratioX < 1.0 / 3.0 { col = 0 } else if ratioX < 2.0 / 3.0 { col = 1 } else { col = 2 }
        let row: Int
        if ratioY < 1.0 / 3.0 { row = 0 } else if ratioY < 2.0 / 3.0 { row = 1 } else { row = 2 }
        let index = row * 3 + col
        return Zone.allCases[index]
    }
}
