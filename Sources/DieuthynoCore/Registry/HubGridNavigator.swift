import Foundation

public enum HubNavigationDirection: Sendable {
    case up, down, left, right
}

/// Pure keyboard navigation over the hub's stacked tile grids. Each section starts its own row,
/// matching how the hub lays tiles out.
public enum HubGridNavigator {
    /// Returns the item to highlight next. With no valid current item, any arrow highlights the first one.
    /// Movement stops at the edges instead of wrapping.
    public static func next(
        from currentID: String?,
        direction: HubNavigationDirection,
        sections: [[String]],
        columns: Int
    ) -> String? {
        let columnCount = max(1, columns)
        let rows: [[String]] = sections.flatMap { section in
            stride(from: 0, to: section.count, by: columnCount).map { start in
                Array(section[start..<min(start + columnCount, section.count)])
            }
        }
        let flat = rows.flatMap { $0 }
        guard let currentID, let index = flat.firstIndex(of: currentID) else {
            return flat.first
        }

        switch direction {
        case .left:
            return flat[max(0, index - 1)]
        case .right:
            return flat[min(flat.count - 1, index + 1)]
        case .up, .down:
            guard let row = rows.firstIndex(where: { $0.contains(currentID) }),
                  let column = rows[row].firstIndex(of: currentID)
            else { return currentID }
            let target = direction == .up ? row - 1 : row + 1
            guard rows.indices.contains(target) else { return currentID }
            return rows[target][min(column, rows[target].count - 1)]
        }
    }
}
