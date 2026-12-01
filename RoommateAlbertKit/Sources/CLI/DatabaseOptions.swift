import ArgumentParser

/// The option every subcommand shares: which database file to read and write.
struct DatabaseOptions: ParsableArguments {
    @Option(help: "Path to the SQLite database file; created and migrated if missing.")
    var database: String
}
