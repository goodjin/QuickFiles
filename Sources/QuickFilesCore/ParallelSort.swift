import Foundation

extension Array {
    /// A stable sort that uses all cores for large arrays. `areInIncreasingOrder` is called from several threads.
    func sortedInParallel(by areInIncreasingOrder: (Element, Element) -> Bool) -> [Element] {
        let runCount = Swift.min(ProcessInfo.processInfo.activeProcessorCount, count / 512)
        guard runCount > 1 else { return sorted(by: areInIncreasingOrder) }
        var runs = concurrentMap(runCount) { run in
            self[(count * run / runCount)..<(count * (run + 1) / runCount)].sorted(by: areInIncreasingOrder)
        }
        while runs.count > 1 {
            let previous = runs
            runs = concurrentMap((previous.count + 1) / 2) { pair in
                guard pair * 2 + 1 < previous.count else { return previous[pair * 2] }
                return merge(previous[pair * 2], previous[pair * 2 + 1], by: areInIncreasingOrder)
            }
        }
        return runs[0]
    }
}

private func merge<T>(_ a: [T], _ b: [T], by areInIncreasingOrder: (T, T) -> Bool) -> [T] {
    var result: [T] = []
    result.reserveCapacity(a.count + b.count)
    var i = 0, j = 0
    while i < a.count, j < b.count {
        if areInIncreasingOrder(b[j], a[i]) {
            result.append(b[j])
            j += 1
        } else {
            result.append(a[i])
            i += 1
        }
    }
    result.append(contentsOf: a[i...])
    result.append(contentsOf: b[j...])
    return result
}

private func concurrentMap<T>(_ count: Int, _ transform: (Int) -> T) -> [T] {
    var results = [T?](repeating: nil, count: count)
    results.withUnsafeMutableBufferPointer { buffer in
        DispatchQueue.concurrentPerform(iterations: count) { buffer[$0] = transform($0) }
    }
    return results.map { $0! }
}
