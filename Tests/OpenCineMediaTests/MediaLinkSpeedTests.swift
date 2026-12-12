import OpenCineMedia
import Testing

// Mirrored by Android `MediaLinkSpeedTests` (#464).

@Test func linkClassSplitsUSBAndWiFiAtTheSharedFloors() {
    #expect(MediaLinkClass.classify(bytesPerSecond: 45_000_000, overUSB: true) == .usb3)
    #expect(MediaLinkClass.classify(bytesPerSecond: 44_999_999, overUSB: true) == .usb2)
    #expect(MediaLinkClass.classify(bytesPerSecond: 8_000_000, overUSB: false) == .fastWiFi)
    #expect(MediaLinkClass.classify(bytesPerSecond: 7_999_999, overUSB: false) == .typicalWiFi)
    #expect(MediaLinkClass.classify(bytesPerSecond: 3_000_000, overUSB: false) == .typicalWiFi)
    #expect(MediaLinkClass.classify(bytesPerSecond: 2_999_999, overUSB: false) == .constrainedWiFi)
    #expect(MediaLinkClass.classify(bytesPerSecond: 200_000_000, overUSB: false) == .fastWiFi)
    #expect(
        MediaLinkClass.allCases.map(\.label) == [
            "USB 3", "USB 2", "Fast Wi-Fi", "Typical Wi-Fi", "Constrained Wi-Fi",
        ])
}

@Test func readSpeedLogKeepsTheLatestReadAndTheSessionPeak() {
    var log = MediaReadSpeedLog()
    #expect(log.readout == nil)
    #expect(log.record(bytes: 84_000_000, seconds: 2, overUSB: true) == 42_000_000)
    #expect(log.readout == "42 MB/s · USB 2")
    log.record(bytes: 122_000_000, seconds: 2, overUSB: true)
    log.record(bytes: 40_000_000, seconds: 1, overUSB: true)
    #expect(log.latest == 40_000_000)
    #expect(log.peak == 61_000_000)
    #expect(log.linkClass == .usb2)
    #expect(log.readout == "40 MB/s · USB 2 · peak 61 MB/s")
}

@Test func readSpeedLogIgnoresReadsTooSmallOrShortToMeasureTheLink() {
    var log = MediaReadSpeedLog()
    #expect(log.record(bytes: 3_999_999, seconds: 1, overUSB: false) == nil)
    #expect(log.record(bytes: 8_000_000, seconds: 0.2, overUSB: false) == nil)
    #expect(log.record(bytes: 8_000_000, seconds: .nan, overUSB: false) == nil)
    #expect(log.readout == nil)
    #expect(log.record(bytes: 4_000_000, seconds: 0.25, overUSB: false) == 16_000_000)
    #expect(log.readout == "16 MB/s · Fast Wi-Fi")
}

@Test func readSpeedLogStartsOverOnAnotherTransportOrAReset() {
    var log = MediaReadSpeedLog()
    log.record(bytes: 300_000_000, seconds: 1, overUSB: true)
    log.record(bytes: 10_000_000, seconds: 2, overUSB: false)
    #expect(log.peak == 5_000_000)
    #expect(log.readout == "5.0 MB/s · Typical Wi-Fi")
    log.reset()
    #expect(log.latest == nil && log.peak == nil && log.readout == nil)
}

@Test func speedTestReadsALargeEnoughObjectWithinItsBudget() {
    #expect(MediaLinkSpeedTest.sampleBytes(overUSB: true) == 64_000_000)
    #expect(MediaLinkSpeedTest.sampleBytes(overUSB: false) == 16_000_000)
    #expect(MediaLinkSpeedTest.timeLimit == .seconds(6))
    #expect(MediaLinkSpeedTest.sourceIndex(sizes: [1_000, 90_000_000, 20_000_000]) == 1)
    #expect(MediaLinkSpeedTest.sourceIndex(sizes: [3_999_999, 12]) == nil)
    #expect(MediaLinkSpeedTest.sourceIndex(sizes: []) == nil)
    #expect(MediaLinkSpeedTest.readLength(objectBytes: 20_000_000, overUSB: true) == 20_000_000)
    #expect(MediaLinkSpeedTest.readLength(objectBytes: 20_000_000, overUSB: false) == 16_000_000)
}

@Test func speedTestStatusCopyIsShared() {
    #expect(MediaLinkSpeedTest.needsListing == "Open Media to list the card, then test.")
    #expect(MediaLinkSpeedTest.readFailed.hasPrefix("The test read failed."))
}
