struct GuideSection {
    let id: String
    let title: String
    let body: String
}

/// The usage guide shipped as part of the executable.
enum Guide {
    static let sections: [GuideSection] = [
        startSection, modelSection, idsSection, outputSection, findSection, readSection,
        searchSection, writeSection, watchSection, accountsSection, recipesSection,
    ]

    static func render(_ sections: [GuideSection]) -> String {
        var parts = sections.map { "## \($0.title)\n\n\($0.body)" }
        if sections.map(\.id) == Self.sections.map(\.id) {
            let list = sections.map { "- `\($0.id)` — \($0.title)" }.joined(separator: "\n")
            parts.insert("# slack-remote \(SlackRemoteVersion.current)\n\n"
                         + "Run `slack-remote instructions <id>` to revisit a section.\n\n\(list)", at: 0)
        }
        return parts.joined(separator: "\n\n") + "\n"
    }
}
