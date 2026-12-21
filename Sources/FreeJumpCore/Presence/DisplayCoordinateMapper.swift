import Foundation

public struct DisplayDescriptor: Equatable, Sendable {
    public let id: UInt32
    public let quartzBounds: AgentPresenceRect
    public let scaleFactor: Double
    public let isPrimary: Bool

    public init(
        id: UInt32,
        quartzBounds: AgentPresenceRect,
        scaleFactor: Double = 1.0,
        isPrimary: Bool = false
    ) {
        self.id = id
        self.quartzBounds = quartzBounds
        self.scaleFactor = scaleFactor
        self.isPrimary = isPrimary
    }
}

public struct MappedDisplayPoint: Equatable, Sendable {
    public let displayID: UInt32
    public let localPoint: AgentPresencePoint

    public init(displayID: UInt32, localPoint: AgentPresencePoint) {
        self.displayID = displayID
        self.localPoint = localPoint
    }
}

public struct MappedDisplayRect: Equatable, Sendable {
    public let displayID: UInt32
    public let localRect: AgentPresenceRect

    public init(displayID: UInt32, localRect: AgentPresenceRect) {
        self.displayID = displayID
        self.localRect = localRect
    }
}

public struct LabelPlacement: Equatable, Sendable {
    public let origin: AgentPresencePoint
    public let placedBelow: Bool

    public init(origin: AgentPresencePoint, placedBelow: Bool) {
        self.origin = origin
        self.placedBelow = placedBelow
    }
}

/// Pure, Foundation-only coordinate mapper converting Quartz global logical coordinates
/// (top-left origin on the primary display) into display-local top-left coordinates.
public enum DisplayCoordinateMapper {
    public static func mapPoint(
        _ point: AgentPresencePoint,
        displays: [DisplayDescriptor]
    ) -> MappedDisplayPoint? {
        guard point.isFinite, !displays.isEmpty else { return nil }

        // 1. Exact containment in a display's Quartz bounds.
        if let match = displays.first(where: { $0.quartzBounds.contains(point) }) {
            return MappedDisplayPoint(
                displayID: match.id,
                localPoint: AgentPresencePoint(
                    x: point.x - match.quartzBounds.x,
                    y: point.y - match.quartzBounds.y
                )
            )
        }

        // 2. Fallback to nearest display (clamped into its bounds) so edge-rounding points still render.
        let nearest = displays.min { lhs, rhs in
            squaredDistance(from: point, to: lhs.quartzBounds) < squaredDistance(from: point, to: rhs.quartzBounds)
        } ?? displays.first(where: { $0.isPrimary }) ?? displays[0]

        let clampedX = max(0, min(point.x - nearest.quartzBounds.x, nearest.quartzBounds.width))
        let clampedY = max(0, min(point.y - nearest.quartzBounds.y, nearest.quartzBounds.height))
        return MappedDisplayPoint(
            displayID: nearest.id,
            localPoint: AgentPresencePoint(x: clampedX, y: clampedY)
        )
    }

    public static func mapRect(
        _ rect: AgentPresenceRect,
        displays: [DisplayDescriptor]
    ) -> [MappedDisplayRect] {
        guard rect.isValid, !displays.isEmpty else { return [] }
        var mapped: [MappedDisplayRect] = []
        for display in displays {
            guard let clipped = rect.intersection(with: display.quartzBounds) else { continue }
            let local = AgentPresenceRect(
                x: clipped.x - display.quartzBounds.x,
                y: clipped.y - display.quartzBounds.y,
                width: clipped.width,
                height: clipped.height
            )
            if local.isValid {
                mapped.append(MappedDisplayRect(displayID: display.id, localRect: local))
            }
        }
        return mapped
    }

    /// Places a label pill centred above `targetRect`, flipping below when near the top edge,
    /// and clamping inside `[margin, displaySize - margin]` so it never leaves the display.
    public static func clampLabel(
        for targetRect: AgentPresenceRect,
        labelSize: (width: Double, height: Double),
        displaySize: (width: Double, height: Double),
        margin: Double = 8,
        gap: Double = 8
    ) -> LabelPlacement {
        let halfW = labelSize.width / 2.0
        let minCenterX = min(displaySize.width / 2.0, margin + halfW)
        let maxCenterX = max(displaySize.width / 2.0, displaySize.width - margin - halfW)
        let centerX = max(minCenterX, min(targetRect.midX, maxCenterX))

        let aboveY = targetRect.minY - gap - labelSize.height
        let belowY = targetRect.maxY + gap
        let placedBelow: Bool
        let rawY: Double

        if aboveY >= margin {
            placedBelow = false
            rawY = aboveY
        } else if belowY + labelSize.height <= displaySize.height - margin {
            placedBelow = true
            rawY = belowY
        } else {
            placedBelow = false
            rawY = max(margin, min(displaySize.height - margin - labelSize.height, aboveY))
        }

        let clampedY = max(margin, min(rawY, max(margin, displaySize.height - margin - labelSize.height)))
        return LabelPlacement(
            origin: AgentPresencePoint(x: centerX - halfW, y: clampedY),
            placedBelow: placedBelow
        )
    }

    private static func squaredDistance(from point: AgentPresencePoint, to rect: AgentPresenceRect) -> Double {
        let dx: Double
        if point.x < rect.minX {
            dx = rect.minX - point.x
        } else if point.x > rect.maxX {
            dx = point.x - rect.maxX
        } else {
            dx = 0
        }
        let dy: Double
        if point.y < rect.minY {
            dy = rect.minY - point.y
        } else if point.y > rect.maxY {
            dy = point.y - rect.maxY
        } else {
            dy = 0
        }
        return dx * dx + dy * dy
    }
}
