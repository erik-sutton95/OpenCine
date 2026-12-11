import Testing

@testable import OpenCineMedia

/// Twin of Kotlin `MediaCacheLimitTest`: the same cases on both platforms.
@Suite struct MediaCacheLimitTests {
    @Test func offersTwentyToFiftyGigabytesWithFortyAsTheDefault() {
        #expect(MediaCacheLimit.choices.map(\.gigabytes) == [20, 30, 40, 50])
        #expect(MediaCacheLimit.standard.gigabytes == 40)
        #expect(MediaCacheLimit.standard.bytes == 40_000_000_000)
        #expect(MediaCacheLimit.standard.label == "40 GB")
    }

    @Test func aStoredValueReadsBackAsAnOfferedChoiceOrTheDefault() {
        #expect(MediaCacheLimit(storedGigabytes: 20).gigabytes == 20)
        #expect(MediaCacheLimit(storedGigabytes: 50).gigabytes == 50)
        #expect(MediaCacheLimit(storedGigabytes: nil) == .standard)
        #expect(MediaCacheLimit(storedGigabytes: 0) == .standard)
        #expect(MediaCacheLimit(storedGigabytes: 35) == .standard)
    }

    @Test func underTheLimitNothingIsEvicted() {
        let entries = [entry("a", 400, at: 1), entry("b", 600, at: 2)]
        #expect(MediaCacheEviction.victims(entries, limitBytes: 1_000).isEmpty)
    }

    @Test func evictsTheLeastRecentlyUsedFilesUntilTheCacheFits() {
        let entries = [
            entry("newest", 500, at: 30), entry("oldest", 300, at: 10),
            entry("middle", 400, at: 20),
        ]
        // 1200 bytes over a 600-byte limit: the two oldest go, the newest stays.
        #expect(MediaCacheEviction.victims(entries, limitBytes: 600) == ["oldest", "middle"])
        #expect(MediaCacheEviction.victims(entries, limitBytes: 900) == ["oldest"])
    }

    @Test func protectedFilesCountButAreNeverEvicted() {
        let entries = [
            entry("playing", 800, at: 1, protected: true), entry("old", 300, at: 2),
            entry("recent", 300, at: 3),
        ]
        #expect(MediaCacheEviction.victims(entries, limitBytes: 1_100) == ["old"])
        // Protected files alone over the limit: everything else goes, they stay.
        #expect(MediaCacheEviction.victims(entries, limitBytes: 500) == ["old", "recent"])
    }

    @Test func equalAgesLeaveInTheGivenOrder() {
        let entries = [
            entry("first", 100, at: 5), entry("second", 100, at: 5), entry("third", 100, at: 5),
        ]
        #expect(MediaCacheEviction.victims(entries, limitBytes: 100) == ["first", "second"])
    }

    @Test func clearedSummaryStatesTheSpaceFreed() {
        #expect(
            MediaCacheLimit.clearedSummary(freedBytes: 1_234_000_000)
                == "Removed 1.23 GB of offline media.")
        #expect(MediaCacheLimit.clearedSummary(freedBytes: 0) == "Nothing to remove.")
    }

    private func entry(_ key: String, _ bytes: UInt64, at millis: Int64, protected: Bool = false)
        -> MediaCacheEvictionEntry<String>
    {
        MediaCacheEvictionEntry(
            key: key, bytes: bytes, lastUsedMillis: millis, isProtected: protected)
    }
}
