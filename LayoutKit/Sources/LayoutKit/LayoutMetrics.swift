import Foundation
import Combine
import CoreGraphics
import SwiftUI

/// 界面文字层级（按黄金比例与窗口尺寸缩放）。
public enum LayoutTextStyle {
    case largeTitle
    case title
    case title2
    case title3
    case headline
    case body
    case callout
    case subheadline
    case caption
    case caption2
}

/// 全局界面尺寸计算：按窗口大小缩放所有控件，黄金比例用于字阶与间距；
/// 播放器控件使用单独的 playerScale（缩放幅度约为普通界面的一半，保持紧凑）。
public final class LayoutMetrics: ObservableObject {
    public static let shared = LayoutMetrics()

    public let goldenRatio: CGFloat = 1.618
    public static let baseWindowSize = CGSize(width: 1180, height: 780)

    @Published public private(set) var windowSize: CGSize = LayoutMetrics.baseWindowSize
    @Published public private(set) var appScale: CGFloat = 1.0

    private init() {}

    /// 窗口尺寸变化时调用（GeometryReader / NSWindow 尺寸）。
    public func update(windowSize size: CGSize) {
        guard size.width >= 200, size.height >= 200 else { return }
        if abs(size.width - windowSize.width) < 0.5 && abs(size.height - windowSize.height) < 0.5 {
            return
        }
        let raw = sqrt((size.width / Self.baseWindowSize.width) * (size.height / Self.baseWindowSize.height))
        let clamped = min(max(raw, 0.85), 1.8)
        windowSize = size
        appScale = clamped
    }

    /// 播放器界面缩放因子：放大比例只有普通界面的一半（方案 B）。
    public var playerScale: CGFloat {
        1 + (appScale - 1) * 0.5
    }

    public func scale(player: Bool = false) -> CGFloat {
        player ? playerScale : appScale
    }

    public func size(_ base: CGFloat, player: Bool = false) -> CGFloat {
        base * scale(player: player)
    }

    public func spacing(_ base: CGFloat = 8, player: Bool = false) -> CGFloat {
        base * scale(player: player)
    }

    public func padding(_ base: CGFloat = 12, player: Bool = false) -> CGFloat {
        base * scale(player: player)
    }

    public func radius(_ base: CGFloat = 10, player: Bool = false) -> CGFloat {
        base * scale(player: player)
    }

    /// 主要控件高度（按钮、输入框、Picker 等）。
    public func controlHeight(player: Bool = false) -> CGFloat {
        (player ? 34 : 34) * scale(player: player)
    }

    public func iconSize(player: Bool = false) -> CGFloat {
        (player ? 17 : 17) * scale(player: player)
    }

    public func smallIconSize(player: Bool = false) -> CGFloat {
        (player ? 14 : 14) * scale(player: player)
    }

    public var topBarHeight: CGFloat { 44 * appScale }
    public var bottomBarHeight: CGFloat { 58 * appScale }
    public var cardPadding: CGFloat { 16 * appScale }

    public func font(_ style: LayoutTextStyle, player: Bool = false) -> CGFloat {
        let s = scale(player: player)
        let body: CGFloat = 13.5
        let base: CGFloat
        switch style {
        case .largeTitle:
            base = body * goldenRatio * 1.35
        case .title:
            base = body * goldenRatio * 1.15
        case .title2:
            base = body * goldenRatio
        case .title3:
            base = 17
        case .headline:
            base = 14
        case .body:
            base = body
        case .callout:
            base = 12.5
        case .subheadline:
            base = 12
        case .caption:
            base = 11
        case .caption2:
            base = 10
        }
        return max(8, base * s)
    }

    public func defaultWeight(for style: LayoutTextStyle) -> Font.Weight {
        switch style {
        case .largeTitle, .title: return .bold
        case .title2, .title3, .headline: return .semibold
        default: return .regular
        }
    }
}

private struct LayoutFontModifier: ViewModifier {
    @ObservedObject var layout = LayoutMetrics.shared
    let style: LayoutTextStyle
    let weight: Font.Weight?
    let player: Bool

    func body(content: Content) -> some View {
        content.font(.system(
            size: layout.font(style, player: player),
            weight: weight ?? layout.defaultWeight(for: style)
        ))
    }
}

public extension View {
    /// 使用随窗口缩放的字号。
    func layoutFont(
        _ style: LayoutTextStyle,
        weight: Font.Weight? = nil,
        player: Bool = false
    ) -> some View {
        modifier(LayoutFontModifier(style: style, weight: weight, player: player))
    }
}
