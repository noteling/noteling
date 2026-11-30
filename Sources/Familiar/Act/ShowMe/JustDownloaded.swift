import Foundation

/// A Finder step on the file the way downloaded is a step on today's download, not on the file of that name: the one
/// downloaded when the way was recorded is often still in Downloads, and ringing it would open last week's file.
extension ShowFinder {
    /// The step as this run of the way looks for it. Most steps are as recorded. A step in Finder on a file the way
    /// downloaded (an earlier step names that file, such as the browser's "Show … in Finder", or the window was
    /// Downloads and the name carries an id or a timestamp) is on the file that earlier step names today, as the tour
    /// found it: nil, the step is missing, when nothing ties it to today's file. `seen` is the name each earlier step's
    /// control had when the tour found it, by index.
    static func forThisRun(_ step: ShowStep, earlier: [ShowStep], seen: [Int: String]) -> ShowStep? {
        guard step.app == "Finder", let label = step.label?.trimmingCharacters(in: .whitespacesAndNewlines),
              let file = fileName(label) else { return step }
        let naming = earlier.indices.reversed().filter { earlier[$0].label.map { $0.contains(label) } ?? false }
        let inDownloads = step.title?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "downloads"
        guard !naming.isEmpty || (inDownloads && changes(file.base)) else { return step }
        // The nearest earlier step that names the file and was found today: what it says now in the file's place.
        for index in naming {
            guard let recorded = earlier[index].label, let now = seen[index],
                  let range = recorded.range(of: label) else { continue }
            let before = String(recorded[..<range.lowerBound]), after = String(recorded[range.upperBound...])
            guard now.hasPrefix(before), now.hasSuffix(after) else { continue }
            let today = String(now.dropFirst(before.count).dropLast(after.count))
            guard let todays = fileName(today), todays.ext?.lowercased() == file.ext?.lowercased() else { continue }
            var mine = step
            mine.label = today
            return mine
        }
        return nil
    }

    /// A file's name in its two parts, the extension nil when the name shows none (Finder can hide them): nil when it
    /// isn't a file's name, or one without an extension that doesn't look like a download's.
    static func fileName(_ name: String) -> (base: String, ext: String?)? {
        if let dot = name.range(of: #"\.[A-Za-z0-9]{2,5}$"#, options: .regularExpression), dot.lowerBound > name.startIndex,
           name[dot].contains(where: \.isLetter) {
            return (String(name[..<dot.lowerBound]), String(name[dot].dropFirst()))
        }
        return !name.contains(where: \.isWhitespace) && changes(name) ? (name, nil) : nil
    }

    /// Whether a name carries what is another file's next time: a long number (a timestamp, an id) or a slug with digits.
    static func changes(_ base: String) -> Bool {
        base.split(whereSeparator: \.isWhitespace).contains { word in
            word.range(of: #"\d{6,}"#, options: .regularExpression) != nil
                || (word.count >= 8 && (word.contains("-") || word.contains("_")) && word.contains(where: \.isNumber) && word.contains(where: \.isLetter))
        }
    }
}
