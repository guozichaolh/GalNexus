import GalCoreABI
import SwiftUI
import UIKit

public struct TrackpadCursorOverlay: View {
    public let sensitivity: Double
    public let hapticsEnabled: Bool
    public let onPointerEvent: (gal_input_type_t, CGFloat, CGFloat, Bool) -> Void
    public let onClickAt: (CGFloat, CGFloat, Bool) -> Void

    @State private var cursorX: CGFloat = 0.5
    @State private var cursorY: CGFloat = 0.5
    @State private var lastDragTranslation: CGSize = .zero
    @State private var dragLockEnabled: Bool = false
    @State private var isToolbarCollapsed: Bool = false

    public init(
        sensitivity: Double = 1.25,
        hapticsEnabled: Bool = true,
        onPointerEvent: @escaping (gal_input_type_t, CGFloat, CGFloat, Bool) -> Void,
        onClickAt: @escaping (CGFloat, CGFloat, Bool) -> Void
    ) {
        self.sensitivity = sensitivity
        self.hapticsEnabled = hapticsEnabled
        self.onPointerEvent = onPointerEvent
        self.onClickAt = onClickAt
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { value in
                                let dx = value.translation.width - lastDragTranslation.width
                                let dy = value.translation.height - lastDragTranslation.height
                                lastDragTranslation = value.translation
                                let sens = CGFloat(min(max(sensitivity, 0.5), 3.0))
                                let nx = clamp(cursorX + (dx * sens) / max(1.0, geo.size.width))
                                let ny = clamp(cursorY + (dy * sens) / max(1.0, geo.size.height))
                                cursorX = nx
                                cursorY = ny
                                onPointerEvent(GAL_INPUT_POINTER_MOVE, nx, ny, false)
                            }
                            .onEnded { _ in
                                lastDragTranslation = .zero
                            }
                    )
                    .onTapGesture {
                        triggerClick(rightButton: false)
                    }

                // Glowing anime virtual pointer
                ZStack {
                    Circle()
                        .fill(dragLockEnabled ? AnimeColors.amberStar.opacity(0.32) : AnimeColors.sakuraPink.opacity(0.24))
                        .frame(width: 28, height: 28)
                    Image(systemName: "cursorarrow")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(.white)
                        .shadow(color: dragLockEnabled ? AnimeColors.amberStar : AnimeColors.sakuraPink, radius: 5)
                        .offset(x: 6, y: 7)
                }
                .position(x: cursorX * geo.size.width, y: cursorY * geo.size.height)
                .allowsHitTesting(false)

                // Compact mouse action bar at bottom center
                VStack {
                    Spacer()
                    if isToolbarCollapsed {
                        Button {
                            withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                isToolbarCollapsed = false
                            }
                        } label: {
                            Label("鼠键", systemImage: "computermouse.fill")
                                .font(AnimeFont.badge)
                                .foregroundColor(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(AnimeColors.cardSurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(AnimeColors.skyCyan.opacity(0.6), lineWidth: 1))
                        }
                        .padding(.bottom, 16)
                    } else {
                        HStack(spacing: 8) {
                            mousePill("左键", icon: "hand.tap.fill", tint: AnimeColors.sakuraPink) {
                                triggerClick(rightButton: false)
                            }
                            mousePill("右键", icon: "cursorarrow.click.2", tint: AnimeColors.starlightViolet) {
                                triggerClick(rightButton: true)
                            }
                            mousePill(dragLockEnabled ? "拖拽中" : "按住拖拽", icon: "hand.draw.fill", tint: dragLockEnabled ? AnimeColors.amberStar : AnimeColors.skyCyan) {
                                toggleDragLock()
                            }
                            mousePill("归中", icon: "scope", tint: AnimeColors.mintEmerald) {
                                cursorX = 0.5
                                cursorY = 0.5
                                onPointerEvent(GAL_INPUT_POINTER_MOVE, 0.5, 0.5, false)
                            }
                            Button {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    isToolbarCollapsed = true
                                }
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundColor(.white)
                                    .frame(width: 34, height: 34)
                                    .background(Color.white.opacity(0.16), in: Circle())
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(AnimeColors.cardSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(AnimeColors.sakuraPink.opacity(0.45), lineWidth: 1))
                        .padding(.bottom, 16)
                    }
                }
            }
        }
    }

    private func triggerClick(rightButton: Bool) {
        if hapticsEnabled {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
        onClickAt(cursorX, cursorY, rightButton)
    }

    private func toggleDragLock() {
        dragLockEnabled.toggle()
        if hapticsEnabled {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
        onPointerEvent(dragLockEnabled ? GAL_INPUT_POINTER_DOWN : GAL_INPUT_POINTER_UP, cursorX, cursorY, false)
    }

    private func mousePill(_ title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .bold))
                Text(title)
                    .font(AnimeFont.badge)
            }
            .foregroundColor(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(tint.opacity(0.75), in: Capsule())
        }
    }

    private func clamp(_ v: CGFloat) -> CGFloat {
        min(max(v, 0.0), 1.0)
    }
}
