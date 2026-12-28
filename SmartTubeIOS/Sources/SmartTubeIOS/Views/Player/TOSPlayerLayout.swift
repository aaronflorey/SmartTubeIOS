import SwiftUI

/// Places the YouTube embed and the app's own controls so neither covers the other.
///
/// All positions are relative to the safe area's origin.
/// - Boxed: when there is enough room above and below, the embed is a centred 16:9
///   box and the app's controls sit outside it.
/// - Overlaid: otherwise the embed fills the safe area and the app's controls sit
///   between YouTube's top and bottom bars.
struct TOSPlayerLayout: Equatable {
    let isBoxed: Bool
    let embedFrame: CGRect
    let primaryRowTop: CGFloat
    let secondaryRowTop: CGFloat
    let toastBottomPadding: CGFloat
    /// Drags starting below this fraction of the window belong to YouTube's scrubber.
    let swipeActivationFraction: CGFloat

    static let rowHeight: CGFloat = 48
    static let toastHeight: CGFloat = 36
    /// Heights of YouTube's own bars in the embed.
    static let embedTopBarHeight: CGFloat = 60
    static let embedBottomBarHeight: CGFloat = 120
    private static let spacing: CGFloat = 12

    init(safeAreaSize: CGSize, insets: EdgeInsets) {
        // iPhone Duo (#145) reserves a strip on one side only. Staying inside it would
        // push the video off-centre, so the embed spans the full width there.
        let isAsymmetric = abs(insets.leading - insets.trailing) > 20
        let embedX = isAsymmetric ? -insets.leading : 0
        let embedWidth = safeAreaSize.width + (isAsymmetric ? insets.leading + insets.trailing : 0)

        let boxedHeight = embedWidth * 9 / 16
        let boxedMargin = (safeAreaSize.height - boxedHeight) / 2
        let heightNeededBelow = Self.rowHeight + Self.toastHeight + Self.spacing * 3
        isBoxed = boxedMargin >= heightNeededBelow

        if isBoxed {
            embedFrame = CGRect(x: embedX, y: boxedMargin, width: embedWidth, height: boxedHeight)
            primaryRowTop = 8
            secondaryRowTop = embedFrame.maxY + Self.spacing
            toastBottomPadding = boxedMargin - heightNeededBelow + Self.spacing
            let windowHeight = safeAreaSize.height + insets.top + insets.bottom
            swipeActivationFraction = (insets.top + embedFrame.maxY - Self.embedBottomBarHeight) / windowHeight
        } else {
            embedFrame = CGRect(x: embedX, y: 0, width: embedWidth, height: safeAreaSize.height)
            primaryRowTop = Self.embedTopBarHeight
            secondaryRowTop = primaryRowTop + Self.rowHeight + Self.spacing
            toastBottomPadding = Self.embedBottomBarHeight
            swipeActivationFraction = 0.75
        }
    }
}
