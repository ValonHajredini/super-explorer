import Foundation

/// A fast, approximate version of `FinderOrder` for big lists.
///
/// `localizedStandardCompare` is the order Finder uses, but one comparison costs ~0.2 µs and the system serialises them behind a
/// lock, so sorting 100,000 names takes ~0.6 s whatever the number of cores. This lays the same rules out for names made of ASCII
/// bytes only — punctuation before digits before letters, digit runs compared as numbers, case ignored until nothing else
/// differs (lower case first), fewer leading zeros first — on raw bytes. A name with accents is compared by its accent-free
/// form (`NameFolding`), which puts "Résumé" where Finder puts it, among the r's; a name that stays non-ASCII (Chinese, Cyrillic…)
/// goes to the real comparison. It is only a first pass: `FinderOrder.sorted` runs the exact sort over its output, so a rule
/// written slightly wrong here costs time, never correctness.
enum FastOrder {
    /// The indices of `entries`, in the order the fast rules put them.
    @_optimize(speed)
    static func order(of entries: [FileEntry], by spec: SortSpec, foldersFirst: Bool) -> [Int32] {
        let n = entries.count
        if n < 2 { return (0..<n).map { Int32($0) } }

        // every name as bytes in one buffer (a name with accents as its accent-free form)
        var skeletons = [Int: String]()
        var total = 0
        for (i, e) in entries.enumerated() {
            if NameFolding.isASCII(e.name) {
                total += e.name.utf8.count
            } else {
                let folded = NameFolding.fold(e.name)
                skeletons[i] = folded
                total += folded.utf8.count
            }
        }
        let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: total + 1)
        let starts = UnsafeMutablePointer<Int>.allocate(capacity: n + 1)
        let plain = UnsafeMutablePointer<Bool>.allocate(capacity: n)
        let weights = UnsafeMutablePointer<UInt8>.allocate(capacity: 256)
        let keys = UnsafeMutablePointer<Double>.allocate(capacity: n)
        let folders = UnsafeMutablePointer<Bool>.allocate(capacity: n)
        let index = UnsafeMutablePointer<Int32>.allocate(capacity: n)
        let scratch = UnsafeMutablePointer<Int32>.allocate(capacity: n)
        defer {
            bytes.deallocate()
            starts.deallocate()
            plain.deallocate()
            weights.deallocate()
            keys.deallocate()
            folders.deallocate()
            index.deallocate()
            scratch.deallocate()
        }
        var at = 0
        for i in 0..<n {
            starts[i] = at
            var ascii = true
            for b in (skeletons[i] ?? entries[i].name).utf8 {
                bytes[at] = b
                at += 1
                if b >= 0x80 { ascii = false }
            }
            plain[i] = ascii
            folders[i] = entries[i].isDirectory
            index[i] = Int32(i)
        }
        starts[n] = at
        fillWeights(weights)

        // the primary key of every entry as a number (nil sorts first), or none for a name sort
        let byName = spec.key == .name
        let bySize = spec.key == .size
        if !byName { fillKeys(keys, entries, spec.key) }

        let ascending = spec.ascending
        func nameCompare(_ a: Int, _ b: Int) -> Int {
            if plain[a] && plain[b] {
                return asciiCompare(bytes + starts[a], starts[a + 1] - starts[a], bytes + starts[b], starts[b + 1] - starts[b], weights)
            }
            switch entries[a].name.localizedStandardCompare(entries[b].name) {
            case .orderedAscending: return -1
            case .orderedDescending: return 1
            case .orderedSame: return 0
            }
        }
        let less: (Int32, Int32) -> Bool = { x, y in
            let a = Int(x), b = Int(y)
            if foldersFirst, folders[a] != folders[b] { return folders[a] }
            if byName {
                let c = nameCompare(a, b)
                if c != 0 { return ascending ? c < 0 : c > 0 }
                return false
            }
            let ka = keys[a], kb = keys[b]
            if bySize {
                // a folder FS1 has not measured (size −1) is last in both directions (`FinderOrder.isUnmeasured`)
                let unmeasuredA = ka < 0 && ka.isFinite, unmeasuredB = kb < 0 && kb.isFinite
                if unmeasuredA != unmeasuredB { return unmeasuredB }
                if unmeasuredA { return nameCompare(a, b) < 0 }
            }
            if ka != kb { return ascending ? ka < kb : ka > kb }
            return nameCompare(a, b) < 0  // ties by name, ascending whatever the direction
        }
        mergeSort(index, scratch, n, less)
        return Array(UnsafeBufferPointer(start: index, count: n))
    }

    // MARK: keys

    @_optimize(speed)
    private static func fillKeys(_ keys: UnsafeMutablePointer<Double>, _ entries: [FileEntry], _ key: SortKey) {
        let none = -Double.infinity
        switch key {
        case .name:
            break
        case .size:
            for (i, e) in entries.enumerated() { keys[i] = e.size.map(Double.init) ?? none }
        case .dateModified:
            for (i, e) in entries.enumerated() { keys[i] = e.modified?.timeIntervalSince1970 ?? none }
        case .dateCreated:
            for (i, e) in entries.enumerated() { keys[i] = e.created?.timeIntervalSince1970 ?? none }
        case .dateLastOpened:
            for (i, e) in entries.enumerated() { keys[i] = e.lastOpened?.timeIntervalSince1970 ?? none }
        case .dateAdded:
            for (i, e) in entries.enumerated() { keys[i] = e.dateAdded?.timeIntervalSince1970 ?? none }
        case .kind:
            // a handful of different kinds: order those with the real comparison and give every entry its kind's rank
            var rank: [String: Double] = [:]
            let distinct = Set(entries.map(\.kind)).sorted { FinderOrder.compare($0, $1) == .orderedAscending }
            for (r, kind) in distinct.enumerated() { rank[kind] = Double(r) }
            for (i, e) in entries.enumerated() { keys[i] = rank[e.kind] ?? none }
        }
    }

    // MARK: ASCII weights

    /// Punctuation in the order `localizedStandardCompare` puts it (measured), before digits, before letters.
    private static let punctuation: [UInt8] = Array(" _-,;:!?.'\"()[]{}@*/\\&#%`^+<=>|~$".utf8)

    private static let digitWeight: UInt8 = 100

    private static func fillWeights(_ w: UnsafeMutablePointer<UInt8>) {
        for byte in 0..<256 { w[byte] = UInt8(byte < 32 || byte == 127 ? byte / 2 : 60) }  // control characters first
        for (i, c) in punctuation.enumerated() { w[Int(c)] = UInt8(40 + i) }
        for c in UInt8(ascii: "0")...UInt8(ascii: "9") { w[Int(c)] = digitWeight }
        for k in 0..<26 {
            w[Int(UInt8(ascii: "a")) + k] = UInt8(120 + k)
            w[Int(UInt8(ascii: "A")) + k] = UInt8(120 + k)
        }
    }

    // MARK: comparison

    /// −1 / 0 / 1 for two ASCII names. Primary level: character by character on the weights, a run of digits against a run of
    /// digits by value. When that ties: the first difference in case (lower case first), then fewer leading zeros first.
    @_optimize(speed)
    @inline(__always)
    static func asciiCompare(
        _ a: UnsafePointer<UInt8>, _ na: Int, _ b: UnsafePointer<UInt8>, _ nb: Int, _ w: UnsafePointer<UInt8>
    ) -> Int {
        var i = 0
        var j = 0
        var caseDifference = 0
        var zeroDifference = 0
        while i < na && j < nb {
            let ca = a[i]
            let cb = b[j]
            if ca &- 0x30 < 10 && cb &- 0x30 < 10 {
                var ie = i
                while ie < na && a[ie] &- 0x30 < 10 { ie += 1 }
                var je = j
                while je < nb && b[je] &- 0x30 < 10 { je += 1 }
                var iz = i
                while iz < ie - 1 && a[iz] == 0x30 { iz += 1 }
                var jz = j
                while jz < je - 1 && b[jz] == 0x30 { jz += 1 }
                let la = ie - iz
                let lb = je - jz
                if la != lb { return la < lb ? -1 : 1 }
                var k = 0
                while k < la {
                    let da = a[iz + k]
                    let db = b[jz + k]
                    if da != db { return da < db ? -1 : 1 }
                    k += 1
                }
                if zeroDifference == 0 {
                    let za = iz - i
                    let zb = jz - j
                    if za != zb { zeroDifference = za < zb ? -1 : 1 }
                }
                i = ie
                j = je
                continue
            }
            let wa = w[Int(ca)]
            let wb = w[Int(cb)]
            if wa != wb { return wa < wb ? -1 : 1 }
            if ca != cb && caseDifference == 0 { caseDifference = ca > cb ? -1 : 1 }  // 'a' (0x61) is greater than 'A' (0x41)
            i += 1
            j += 1
        }
        if i < na { return 1 }
        if j < nb { return -1 }
        return caseDifference != 0 ? caseDifference : zeroDifference
    }

    // MARK: sort

    /// A plain stable merge sort over indices (insertion-sorted runs of 16, then bottom-up merges). The comparison is a closure, so
    /// the same routine serves every key; `@_optimize(speed)` keeps it quick in debug builds too.
    @_optimize(speed)
    private static func mergeSort(
        _ items: UnsafeMutablePointer<Int32>, _ scratch: UnsafeMutablePointer<Int32>, _ n: Int,
        _ less: (Int32, Int32) -> Bool
    ) {
        let run = 16
        var start = 0
        while start < n {
            let end = min(start + run, n)
            var i = start + 1
            while i < end {
                let value = items[i]
                var j = i - 1
                while j >= start && less(value, items[j]) {
                    items[j + 1] = items[j]
                    j -= 1
                }
                items[j + 1] = value
                i += 1
            }
            start = end
        }
        var width = run
        var source = items
        var target = scratch
        while width < n {
            var lo = 0
            while lo < n {
                let mid = min(lo + width, n)
                let hi = min(lo + 2 * width, n)
                var l = lo
                var r = mid
                var o = lo
                while l < mid && r < hi {
                    if less(source[r], source[l]) {
                        target[o] = source[r]
                        r += 1
                    } else {
                        target[o] = source[l]
                        l += 1
                    }
                    o += 1
                }
                while l < mid {
                    target[o] = source[l]
                    l += 1
                    o += 1
                }
                while r < hi {
                    target[o] = source[r]
                    r += 1
                    o += 1
                }
                lo = hi
            }
            swap(&source, &target)
            width *= 2
        }
        if source != items { items.update(from: source, count: n) }
    }
}
