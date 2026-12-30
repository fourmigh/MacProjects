#!/usr/bin/env swift
// 生成权限引导窗口使用的示意图（系统设置 → 隐私与安全性 → 辅助功能 / 输入监控）。
// 用法：swift scripts/generate-tutorial-images.swift [输出目录，默认 Resources/Tutorial]
import AppKit
import Foundation

struct TutorialStrings {
    let language: String
    let sidebar: [String]
    let windowTitle: String
    let sectionAccessibility: String
    let sectionInputMonitoring: String
    let accessibilitySubtitle: String
    let inputMonitoringSubtitle: String
    let appName: String
    let appSubtitle: String
    let callout: String
}

let zh = TutorialStrings(
    language: "zh-Hans",
    sidebar: ["Wi-Fi", "蓝牙", "网络", "通用", "外观", "辅助功能", "控制中心", "隐私与安全性"],
    windowTitle: "隐私与安全性",
    sectionAccessibility: "辅助功能",
    sectionInputMonitoring: "输入监控",
    accessibilitySubtitle: "允许以下应用控制这台电脑。",
    inputMonitoringSubtitle: "允许以下应用监控你的输入，即使你正在使用其他应用。",
    appName: "触控板手势",
    appSubtitle: "TrackpadGestures",
    callout: "打开这个开关"
)

let en = TutorialStrings(
    language: "en",
    sidebar: ["Wi-Fi", "Bluetooth", "Network", "General", "Appearance", "Accessibility", "Control Center", "Privacy & Security"],
    windowTitle: "Privacy & Security",
    sectionAccessibility: "Accessibility",
    sectionInputMonitoring: "Input Monitoring",
    accessibilitySubtitle: "Allow the apps below to control your computer.",
    inputMonitoringSubtitle: "Allow the apps below to monitor your input even while using other apps.",
    appName: "TrackpadGestures",
    appSubtitle: "Full-screen gesture",
    callout: "Turn this on"
)

let width: CGFloat = 1120
let height: CGFloat = 420

func color(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

func rect(_ x: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
    NSRect(x: x, y: height - top - h, width: w, height: h)
}

func fillRounded(_ r: NSRect, radius: CGFloat, fill: NSColor) {
    fill.setFill()
    NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
}

func strokeRounded(_ r: NSRect, radius: CGFloat, stroke: NSColor, lineWidth: CGFloat) {
    stroke.setStroke()
    let path = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
    path.lineWidth = lineWidth
    path.stroke()
}

func fillCircle(cx: CGFloat, top: CGFloat, radius: CGFloat, fill: NSColor) {
    fill.setFill()
    NSBezierPath(ovalIn: rect(cx - radius, top - radius, radius * 2, radius * 2)).fill()
}

func drawText(
    _ string: String,
    in r: NSRect,
    font: NSFont,
    color: NSColor,
    alignment: NSTextAlignment = .left,
    lineBreak: NSLineBreakMode = .byTruncatingTail
) {
    let style = NSMutableParagraphStyle()
    style.alignment = alignment
    style.lineBreakMode = lineBreak
    let attrs: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: color,
        .paragraphStyle: style,
    ]
    (string as NSString).draw(
        with: r,
        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
        attributes: attrs
    )
}

func render(strings: TutorialStrings, sectionTitle: String, subtitle: String, to url: URL) throws {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(width),
        pixelsHigh: Int(height),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: rep) else {
        throw NSError(domain: "Tutorial", code: 1)
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context

    let windowRect = rect(0, 0, width, height)
    let windowPath = NSBezierPath(roundedRect: windowRect, xRadius: 26, yRadius: 26)
    NSGraphicsContext.saveGraphicsState()
    windowPath.addClip()

    // 窗口背景与侧边栏
    color(0xF5F5F7).setFill()
    windowRect.fill()
    color(0xE8E8ED).setFill()
    rect(0, 0, 284, height).fill()
    color(0xD4D4DA).setFill()
    rect(283, 0, 1, height).fill()

    // 红黄绿窗口按钮
    fillCircle(cx: 30, top: 26, radius: 8, fill: color(0xFF5F57))
    fillCircle(cx: 56, top: 26, radius: 8, fill: color(0xFEBC2E))
    fillCircle(cx: 82, top: 26, radius: 8, fill: color(0x28C840))

    // 侧边栏条目
    let sidebarFont = NSFont.systemFont(ofSize: 22, weight: .medium)
    var itemTop: CGFloat = 66
    for (index, item) in strings.sidebar.enumerated() {
        let isSelected = index == strings.sidebar.count - 1
        if isSelected {
            fillRounded(rect(14, itemTop, 256, 38), radius: 9, fill: color(0x0A84FF))
        }
        drawText(
            item,
            in: rect(32, itemTop + 7, 226, 28),
            font: sidebarFont,
            color: isSelected ? .white : color(0x2C2C2E)
        )
        itemTop += 42
    }

    // 内容区
    drawText(
        strings.windowTitle,
        in: rect(316, 30, 760, 44),
        font: NSFont.systemFont(ofSize: 34, weight: .bold),
        color: color(0x1D1D1F)
    )
    drawText(
        sectionTitle,
        in: rect(316, 98, 760, 36),
        font: NSFont.systemFont(ofSize: 28, weight: .semibold),
        color: color(0x1D1D1F)
    )
    drawText(
        subtitle,
        in: rect(316, 138, 760, 30),
        font: NSFont.systemFont(ofSize: 18, weight: .regular),
        color: color(0x6E6E73)
    )

    // 应用列表卡片
    let card = rect(316, 184, 768, 150)
    fillRounded(card, radius: 14, fill: color(0xFAFAFC))
    strokeRounded(card, radius: 14, stroke: color(0xD9D9DF), lineWidth: 2)

    // 应用图标
    fillRounded(rect(338, 226, 64, 64), radius: 15, fill: color(0x0A84FF))
    drawText(
        "⌃",
        in: rect(338, 236, 64, 48),
        font: NSFont.systemFont(ofSize: 38, weight: .bold),
        color: .white,
        alignment: .center
    )
    drawText(
        strings.appName,
        in: rect(420, 222, 400, 34),
        font: NSFont.systemFont(ofSize: 26, weight: .semibold),
        color: color(0x1D1D1F)
    )
    drawText(
        strings.appSubtitle,
        in: rect(420, 258, 400, 26),
        font: NSFont.systemFont(ofSize: 17, weight: .regular),
        color: color(0x6E6E73)
    )

    // 开关
    fillRounded(rect(950, 240, 76, 42), radius: 21, fill: color(0x34C759))
    fillCircle(cx: 1004, top: 261, radius: 16, fill: .white)

    // 红色高亮与提示
    let highlight = rect(936, 224, 104, 74)
    strokeRounded(highlight, radius: 20, stroke: color(0xE53935), lineWidth: 5)

    let calloutRect = rect(900, 168, 180, 40)
    fillRounded(calloutRect, radius: 20, fill: color(0xE53935))
    drawText(
        strings.callout,
        in: rect(900, 175, 180, 28),
        font: NSFont.systemFont(ofSize: 19, weight: .semibold),
        color: .white,
        alignment: .center
    )
    // 箭头指向开关
    let arrow = NSBezierPath()
    arrow.move(to: NSPoint(x: 988, y: height - 208))
    arrow.line(to: NSPoint(x: 988, y: height - 220))
    arrow.lineWidth = 4
    color(0xE53935).setStroke()
    arrow.stroke()
    let triangle = NSBezierPath()
    triangle.move(to: NSPoint(x: 988, y: height - 224))
    triangle.line(to: NSPoint(x: 979, y: height - 210))
    triangle.line(to: NSPoint(x: 997, y: height - 210))
    triangle.close()
    color(0xE53935).setFill()
    triangle.fill()

    NSGraphicsContext.restoreGraphicsState()

    // 窗口描边
    strokeRounded(rect(1, 1, width - 2, height - 2), radius: 25, stroke: color(0xC7C7CE), lineWidth: 2)

    NSGraphicsContext.restoreGraphicsState()

    guard let data = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "Tutorial", code: 2)
    }
    try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(),
        withIntermediateDirectories: true
    )
    try data.write(to: url)
}

let outputRoot = URL(
    fileURLWithPath: CommandLine.arguments.count > 1
        ? CommandLine.arguments[1]
        : "Resources/Tutorial",
    isDirectory: true
)

for strings in [zh, en] {
    let dir = outputRoot.appendingPathComponent(strings.language, isDirectory: true)
    try render(
        strings: strings,
        sectionTitle: strings.sectionAccessibility,
        subtitle: strings.accessibilitySubtitle,
        to: dir.appendingPathComponent("accessibility.png")
    )
    try render(
        strings: strings,
        sectionTitle: strings.sectionInputMonitoring,
        subtitle: strings.inputMonitoringSubtitle,
        to: dir.appendingPathComponent("input-monitoring.png")
    )
}

print("已生成示意图：\(outputRoot.path)")
