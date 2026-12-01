import Dependencies
import DependenciesTestSupport
import Models
import Testing

/// Every suite in this target extends this one: a fresh, migrated in-memory database per test and
/// incrementing UUIDs for primary keys the database generates, and a clock that never waits.
@Suite(
    .dependencies {
        $0.uuid = .incrementing
        $0.continuousClock = ImmediateClock()
        try $0.bootstrapDatabase(at: ":memory:")
    }
)
struct BaseSuite {}
