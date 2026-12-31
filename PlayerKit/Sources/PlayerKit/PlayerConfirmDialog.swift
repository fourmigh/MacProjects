import SwiftUI
import LayoutKit

/// 应用内统一确认对话框：按钮高度与底部状态栏一致，整体尺寸随窗口缩放。
@MainActor
public struct PlayerConfirmDialog: View {
    public let title: String
    public let message: String?
    public let confirmTitle: String
    public let cancelTitle: String
    public let destructive: Bool
    public let onConfirm: () -> Void
    public let onCancel: () -> Void

    @ObservedObject private var layout = LayoutMetrics.shared

    public init(
        title: String,
        message: String? = nil,
        confirmTitle: String,
        cancelTitle: String,
        destructive: Bool = true,
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.title = title
        self.message = message
        self.confirmTitle = confirmTitle
        self.cancelTitle = cancelTitle
        self.destructive = destructive
        self.onConfirm = onConfirm
        self.onCancel = onCancel
    }

    public var body: some View {
        ZStack {
            Color.black.opacity(0.48)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { onCancel() }

            VStack(spacing: layout.spacing(20)) {
                VStack(spacing: layout.spacing(8)) {
                    Text(title)
                        .font(.system(size: layout.font(.title2), weight: .bold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    if let message, !message.isEmpty {
                        Text(message)
                            .font(.system(size: layout.font(.body)))
                            .foregroundStyle(.white.opacity(0.7))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                HStack(spacing: layout.spacing(12)) {
                    dialogButton(
                        title: cancelTitle,
                        foreground: .white,
                        background: Color.white.opacity(0.16),
                        action: onCancel
                    )
                    .keyboardShortcut(.cancelAction)

                    dialogButton(
                        title: confirmTitle,
                        foreground: .white,
                        background: destructive ? Color.red.opacity(0.72) : Color.accentColor,
                        action: onConfirm
                    )
                }
            }
            .padding(layout.padding(24))
            .frame(minWidth: layout.size(420), maxWidth: layout.size(480))
            .background(
                RoundedRectangle(cornerRadius: layout.radius(16))
                    .fill(Color(red: 0.13, green: 0.13, blue: 0.15))
            )
            .overlay(
                RoundedRectangle(cornerRadius: layout.radius(16))
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.55), radius: layout.size(24), y: layout.size(10))
        }
    }

    private func dialogButton(
        title: String,
        foreground: Color,
        background: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: layout.font(.title3), weight: .semibold))
                .foregroundStyle(foreground)
                .frame(maxWidth: .infinity)
                .frame(minHeight: layout.bottomBarHeight)
                .background(background, in: RoundedRectangle(cornerRadius: layout.radius(10)))
                .contentShape(RoundedRectangle(cornerRadius: layout.radius(10)))
        }
        .buttonStyle(.plain)
    }
}
