import AppKit
import Foundation
import QuillCore

enum NSScreenGeometryAdapter {
    static func descriptors() -> [ScreenDescriptor] {
        NSScreen.screens.enumerated().map { index, screen in
            let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
                ?? UInt32(index + 1)
            let frame = RectValue(
                x: Double(screen.frame.origin.x),
                y: Double(screen.frame.origin.y),
                width: Double(screen.frame.width),
                height: Double(screen.frame.height)
            )
            let visible = RectValue(
                x: Double(screen.visibleFrame.origin.x),
                y: Double(screen.visibleFrame.origin.y),
                width: Double(screen.visibleFrame.width),
                height: Double(screen.visibleFrame.height)
            )
            let left = screen.auxiliaryTopLeftArea.map { rect in
                RectValue(
                    x: Double(rect.origin.x),
                    y: Double(rect.origin.y),
                    width: Double(rect.width),
                    height: Double(rect.height)
                )
            }
            let right = screen.auxiliaryTopRightArea.map { rect in
                RectValue(
                    x: Double(rect.origin.x),
                    y: Double(rect.origin.y),
                    width: Double(rect.width),
                    height: Double(rect.height)
                )
            }
            return ScreenDescriptor(
                displayID: id,
                frame: frame,
                visibleFrame: visible,
                safeAreaTop: Double(screen.safeAreaInsets.top),
                auxiliaryTopLeft: left,
                auxiliaryTopRight: right,
                backingScaleFactor: Double(screen.backingScaleFactor)
            )
        }
    }

    static func focusedWindowQuartzBounds(pid: pid_t) -> RectValue? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else {
            return nil
        }
        for info in list {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == pid,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }
            return RectValue(
                x: Double(rect.origin.x),
                y: Double(rect.origin.y),
                width: Double(rect.width),
                height: Double(rect.height)
            )
        }
        return nil
    }

    static func resolveCurrentGeometry(mode: IslandDisplayMode) -> IslandVisualGeometry? {
        let screens = descriptors()
        let bounds: RectValue?
        if mode == .followFocusedScreen && screens.count > 1,
           let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid > 0 {
            bounds = focusedWindowQuartzBounds(pid: pid)
        } else {
            bounds = nil
        }
        let mouse = NSEvent.mouseLocation
        guard let target = NotchGeometryResolver.selectTargetScreen(
            screens: screens,
            displayMode: mode,
            focusedWindowQuartzBounds: bounds,
            mouseLocation: (x: Double(mouse.x), y: Double(mouse.y))
        ) else {
            return nil
        }
        return NotchGeometryResolver.resolveGeometry(for: target)
    }
}
