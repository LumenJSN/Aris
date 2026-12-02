//
//  ArisShimmerText.swift
//  Aris
//
//  The settings window's waiting words (moved out of ArisSettingsPageView so the sign-in sheet's render can use it alone).
//

import SwiftUI

/// Words with a soft light passing over them every 2.4 s (the measured shimmer) while
/// something is on its way: one sweep, nothing blinks. Under Reduce Motion, and offscreen, the words are still; while
/// the window is closed, minimised or covered the light is gone, and it starts again when the window shows.
struct ArisShimmerText: View {
    @Environment(\.arisPalette) private var palette
    @Environment(\.arisSettingsStill) private var still
    @Environment(\.arisSettingsShown) private var shown
    let text: String
    var size: CGFloat = 13
    @State private var sweep = false

    private var moving: Bool { ArisSettingsClocks.run(shown: shown, still: still, reduced: ArisSettingsMotion.reduced) }

    var body: some View {
        let words = Text(text).font(.system(size: size))
        words.foregroundStyle(palette.desc)
            .overlay {
                if moving {
                    GeometryReader { proxy in
                        LinearGradient(colors: [.clear, palette.title, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: proxy.size.width * 0.5)
                            .offset(x: sweep ? proxy.size.width * 1.2 : -proxy.size.width * 0.7)
                    }
                    .mask(words)
                    .allowsHitTesting(false)
                }
            }
            .onAppear { startSweep() }
            .onChange(of: shown) { _, _ in startSweep() }
    }

    /// From the left edge, as when the words first appear; nothing when they are still.
    private func startSweep() {
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) { sweep = false }
        guard moving else { return }
        withAnimation(.linear(duration: 2.4).repeatForever(autoreverses: false)) { sweep = true }
    }
}
