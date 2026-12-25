import Foundation

package struct NavigationHistory {
    package init() {}

    package struct Visit: Equatable {
        package init(path: String, selection: NSRange?) {
            self.path = path
            self.selection = selection
        }

        package let path: String
        package let selection: NSRange?
    }

    private var previous = [Visit]()
    private var future = [Visit]()

    package func canNavigate(back: Bool) -> Bool { !(back ? previous : future).isEmpty }

    package mutating func record(leaving current: Visit) {
        if !current.path.isEmpty {
            previous.append(current)
            if previous.count > 200 { previous.removeFirst() }
        }
        future.removeAll()
    }

    // A missing active file leaves the tab empty. A subsequent Back or
    // Forward must never record that empty state as a file destination.
    package mutating func move(back: Bool, leaving current: Visit, resolve: (String) -> URL?) -> (Visit, URL)? {
        while let next = back ? previous.popLast() : future.popLast() {
            guard next.path != current.path, let url = resolve(next.path) else { continue }
            if !current.path.isEmpty {
                if back { future.append(current) } else { previous.append(current) }
            }
            return (next, url)
        }
        return nil
    }

    package mutating func update(_ current: Visit, paths transform: (String) -> String?) -> Visit? {
        func updated(_ entry: Visit) -> Visit? {
            transform(entry.path).map { Visit(path: $0, selection: entry.selection) }
        }
        previous = previous.compactMap(updated)
        future = future.compactMap(updated)
        return updated(current)
    }
}
