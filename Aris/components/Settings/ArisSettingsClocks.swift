//
//  ArisSettingsClocks.swift
//  Aris
//
//  When the settings window's moving parts run: the chosen item's glass rim (its turning ring), the 팀원 strip's 자동,
//  bars and shimmer, the detail sheet's demo loop and the shimmering words. The window is kept when it closes, and
//  its views with it, so a clock left running there draws what nobody sees (VM soak 2026-11-27: after Settings was
//  opened and closed, idle CPU stayed at 8 % native and 21 % under Rosetta, all of it the rim's ring at opacity 0).
//  So each one runs only while the window is on screen (ArisSettingsWindow.visible: not closed, minimised or covered),
//  never in the offscreen renders (still) or under Reduce Motion. Foundation only (tested).
//

import Foundation

enum ArisSettingsClocks {
    /// A moving part runs now.
    static func run(shown: Bool, still: Bool, reduced: Bool) -> Bool { shown && !still && !reduced }

    /// The rim's ring turns only while the rim can be seen: the pointer is on the glass or the rim is still fading out
    /// (`fading`), and the window is on screen.
    static func rimTurns(hovering: Bool, fading: Bool, shown: Bool) -> Bool { (hovering || fading) && shown }

    /// The rim's fade when the pointer comes or goes.
    static let rimFade = 0.2
    /// How long the ring keeps turning after the pointer left: past the fade, so the fade looks as it always did.
    static let rimLinger = 0.3
}
