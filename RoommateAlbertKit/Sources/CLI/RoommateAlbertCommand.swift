import ArgumentParser

@main
struct RoommateAlbertCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "roommate-albert",
        abstract: "Runs the RoommateAlbert pipeline on the Mac, without the app.",
        subcommands: [CalibrateCommand.self, FitCommand.self, ScanCommand.self, ImportCommand.self]
    )
}
