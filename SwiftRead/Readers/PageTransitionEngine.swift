import SwiftUI

enum PageTurnDirection {
    case forward
    case backward
}

/// 翻页动画引擎：所有过渡效果集中在此，便于扩展新的动画。
///
/// 引擎只做一件事：把外部传入的 `progress`（0…1，由手指位移实时算出）
/// 映射成当前页 / 下一页的几何变换。它不持有动画状态、不驱动时间轴，
/// 因此手指停住时进度不变，页面就停在原地。
struct PageTransitionEngine: View {
    let type: PageTransitionType
    /// 翻页进度：0 = 完全停留在当前页，1 = 下一页完全就位。
    let progress: Double
    let direction: PageTurnDirection
    let size: CGSize
    let current: AnyView
    let incoming: AnyView

    private var p: CGFloat { CGFloat(min(max(progress, 0), 1)) }
    private var width: CGFloat { max(size.width, 1) }
    /// 当前页的位移符号：向左（下一页）为 -1，向右（上一页）为 +1。
    private var sign: CGFloat { direction == .forward ? -1 : 1 }

    var body: some View {
        ZStack {
            switch type {
            case .none:
                current
            case .fade:
                ZStack {
                    incoming.opacity(p)
                    current.opacity(1 - p)
                }
            case .slide:
                slide
            case .cover:
                cover
            case .curl:
                curl
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    // MARK: - 平移：两页同进度一起移动，中间不出现空白

    private var slide: some View {
        ZStack {
            // 下一页从手指来向的那一侧进入，位移与当前页严格互补：
            // current 移出 width*p，incoming 恰好补上 width*(1-p) 的空隙。
            incoming
                .offset(x: -sign * width * (1 - p))
                .shadow(color: .black.opacity(0.12 * p), radius: 6, x: sign * 2)
            current.offset(x: sign * width * p)
        }
    }

    // MARK: - 覆盖：当前页跟随手指移开，下一页在原位逐渐露出

    private var cover: some View {
        ZStack {
            // 下一页固定铺满，当前页作为上层被手指拖走，露出下面的新页。
            incoming
            current
                .offset(x: sign * width * p)
                .shadow(color: .black.opacity(0.22 * p), radius: 8, x: -sign * 4)
        }
    }

    // MARK: - 仿真：手指实时控制折页角度与光影

    private var curl: some View {
        // 书脊在左侧：页面向左绕 y 轴翻转，角度完全由进度决定。
        let angle = direction == .forward ? -95 * Double(p) : -95 * Double(1 - p)
        let turner = direction == .forward ? current : incoming
        let under = direction == .forward ? incoming : current
        let fold = direction == .forward ? p : (1 - p)

        return ZStack {
            under
                // 折页投在被压住那页上的阴影，随折角加深。
                .overlay(
                    LinearGradient(colors: [.black.opacity(0.18 * Double(fold)),
                                            .clear],
                                   startPoint: direction == .forward ? .leading : .trailing,
                                   endPoint: direction == .forward ? .trailing : .leading)
                        .allowsHitTesting(false)
                )
            turner
                .rotation3DEffect(.degrees(angle),
                                  axis: (x: 0, y: 1, z: 0),
                                  anchor: .leading,
                                  perspective: 0.34)
                .overlay(
                    // 折面高光：靠近书脊处暗、外侧亮，模拟纸张弧度。
                    LinearGradient(colors: [.black.opacity(0.38 * Double(fold)),
                                            .black.opacity(0.06),
                                            .white.opacity(0.05 * Double(fold))],
                                   startPoint: .leading,
                                   endPoint: .trailing)
                        .allowsHitTesting(false)
                )
                .overlay(alignment: .trailing) {
                    // 随手指移动的折边：让「翻到哪儿了」有明确的视觉边界。
                    Rectangle()
                        .fill(Color.black.opacity(0.10 * Double(fold)))
                        .frame(width: 1.5)
                        .opacity(fold > 0.02 ? 1 : 0)
                }
                .shadow(color: .black.opacity(0.3 * Double(fold)), radius: 12, x: 6)
        }
    }
}
