/// A corner of the floating panel: the one that stays put when the panel changes size,
/// or the one its resize grip sits in.
enum FloatingPanelCorner: String, CaseIterable {
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight

    init(isRight: Bool, isBottom: Bool) {
        switch (isRight, isBottom) {
        case (false, false): self = .topLeft
        case (true, false): self = .topRight
        case (false, true): self = .bottomLeft
        case (true, true): self = .bottomRight
        }
    }

    var isRight: Bool { self == .topRight || self == .bottomRight }
    var isBottom: Bool { self == .bottomLeft || self == .bottomRight }

    var opposite: FloatingPanelCorner {
        FloatingPanelCorner(isRight: !isRight, isBottom: !isBottom)
    }
}
