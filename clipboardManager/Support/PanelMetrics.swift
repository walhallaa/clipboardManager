//
//  PanelMetrics.swift
//  clipboardManager
//
//  Every vertical dimension of the panel is derived from these so the window is
//  always exactly as tall as its content (plus room for hover lift and shadows).
//

import Foundation
import Synchronization

enum PanelMetrics {
    static let horizontalScreenInset: CGFloat = 18
    static let bottomScreenInset: CGFloat = 10
    static let maxWidth: CGFloat = 1800

    static let cardWidth: CGFloat = 250
    static let cardHeight: CGFloat = 236
    static let cardCornerRadius: CGFloat = 22
    /// Everything sits on a 4pt grid: 12 between cards and rows, 16 inside cards.
    static let cardSpacing: CGFloat = 12
    static let cardPadding: CGFloat = 16

    static let toolbarHeight: CGFloat = 40
    static let hintBarHeight: CGFloat = 28
    /// Shorter on a small screen, so the sheet's header stays below the menu bar.
    static var previewHeight: CGFloat { previewRoom.withLock { min(320, max(180, $0)) } }
    private static let previewRoom = Mutex<CGFloat>(320)

    /// Called with the usable height of the screen the panel opens on.
    static func fit(screenHeight: CGFloat) {
        previewRoom.withLock { $0 = screenHeight - bottomScreenInset - height - rowSpacing - 4 }
    }

    static let rowSpacing: CGFloat = 12
    static let topInset: CGFloat = 14
    static let bottomInset: CGFloat = 12
    /// Vertical breathing room around the card strip for hover scale and shadows.
    static let stripVerticalPadding: CGFloat = 12

    static let thumbnailMaxPixelSize = 640
    static let previewImageMaxPixelSize = 1600

    static var stripHeight: CGFloat { cardHeight + stripVerticalPadding * 2 }

    static var height: CGFloat {
        topInset + hintBarHeight + rowSpacing + toolbarHeight + rowSpacing + stripHeight + bottomInset
    }

    static var expandedHeight: CGFloat {
        height + previewHeight + rowSpacing
    }
}
