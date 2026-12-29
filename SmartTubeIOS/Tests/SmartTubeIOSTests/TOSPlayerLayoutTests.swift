import SwiftUI
import Testing

@testable import SmartTubeIOS

@Suite("TOSPlayerLayout")
struct TOSPlayerLayoutTests {

    @Test(
        "portrait keeps the app's controls outside the video",
        arguments: [
            (CGSize(width: 402, height: 778), EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0)),
            (CGSize(width: 375, height: 647), EdgeInsets(top: 20, leading: 0, bottom: 0, trailing: 0)),
            (CGSize(width: 834, height: 1150), EdgeInsets(top: 24, leading: 0, bottom: 20, trailing: 0)),
        ])
    func portrait(size: CGSize, insets: EdgeInsets) {
        let layout = TOSPlayerLayout(safeAreaSize: size, insets: insets)
        let toastTop = size.height - layout.toastBottomPadding - TOSPlayerLayout.toastHeight

        #expect(layout.isBoxed)
        #expect(layout.primaryRowTop + TOSPlayerLayout.rowHeight <= layout.embedFrame.minY)
        #expect(layout.secondaryRowTop >= layout.embedFrame.maxY)
        #expect(toastTop >= layout.secondaryRowTop + TOSPlayerLayout.rowHeight)
        #expect(layout.toastBottomPadding >= 0)
    }

    @Test("portrait leaves drags on YouTube's scrubber alone")
    func portraitScrubber() {
        let insets = EdgeInsets(top: 62, leading: 0, bottom: 34, trailing: 0)
        let layout = TOSPlayerLayout(safeAreaSize: CGSize(width: 402, height: 778), insets: insets)
        let lastSwipeY = layout.swipeActivationFraction * 874 - insets.top

        #expect(lastSwipeY < layout.embedFrame.maxY - 80)
        #expect(lastSwipeY > layout.embedFrame.minY)
    }

    @Test(
        "landscape keeps the app's controls between YouTube's bars",
        arguments: [
            (CGSize(width: 750, height: 381), EdgeInsets(top: 0, leading: 62, bottom: 21, trailing: 62)),
            (CGSize(width: 667, height: 375), EdgeInsets()),
        ])
    func landscape(size: CGSize, insets: EdgeInsets) {
        let layout = TOSPlayerLayout(safeAreaSize: size, insets: insets)

        #expect(!layout.isBoxed)
        #expect(layout.embedFrame == CGRect(origin: .zero, size: size))
        #expect(layout.primaryRowTop >= TOSPlayerLayout.embedTopBarHeight)
        #expect(
            layout.secondaryRowTop + TOSPlayerLayout.rowHeight
                <= size.height - TOSPlayerLayout.embedBottomBarHeight)
    }

    @Test("a one-sided inset does not push the video off-centre (#145)")
    func asymmetricInsets() {
        let layout = TOSPlayerLayout(
            safeAreaSize: CGSize(width: 716, height: 560),
            insets: EdgeInsets(top: 0, leading: 84, bottom: 21, trailing: 0))

        #expect(layout.embedFrame.minX == -84)
        #expect(layout.embedFrame.width == 800)
    }
}
