import ArgumentParser

/// Prints the guide embedded in the CLI.
struct Instructions: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Print a complete usage guide for agents.")

    @Argument(help: "Guide section ID.") var topic: String?
    @Flag(help: "List section IDs and titles.") var list = false

    mutating func validate() throws {
        guard let topic else { return }
        guard !list else { throw ValidationError("--list cannot be combined with a topic.") }
        guard Guide.sections.contains(where: { $0.id == topic }) else {
            let topics = Guide.sections.map(\.id).joined(separator: ", ")
            throw ValidationError("Unknown topic \(String(reflecting: topic)). Topics: \(topics).")
        }
    }

    func run() {
        if list {
            print(Guide.sections.map { "\($0.id)\t\($0.title)" }.joined(separator: "\n"))
        } else {
            let sections = topic.map { id in Guide.sections.filter { $0.id == id } } ?? Guide.sections
            print(Guide.render(sections), terminator: "")
        }
    }
}
