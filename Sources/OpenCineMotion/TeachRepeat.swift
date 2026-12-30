import Foundation

/// Heading (right positive) and elevation (up positive) of the phone's rear camera, in degrees.
public struct PhoneLook: Sendable {
    let yaw: Double
    let pitch: Double
    let at: Double

    public init(yaw: Double, pitch: Double, at: Double) {
        self.yaw = yaw
        self.pitch = pitch
        self.at = at
    }

    package func fresh(_ now: Double, since start: Double = -.infinity) -> Bool {
        at >= start && yaw.isFinite && (-90...90).contains(pitch)
            && HeadTrackNative.headSampleIsFresh(measuredAt: at, now: now)
    }
}

/// Only measured handle coordinates survive a save. Native pitch belongs to the current mounting.
public struct TaughtMove: Codable, Equatable, Sendable {
    fileprivate struct Sample: Codable, Equatable, Sendable {
        let time: Double
        let yaw: Double
        let pitch: Double
        var zoom: Double

        init(_ time: Double, _ live: GimbalWaypoint) {
            self.time = time
            yaw = live.yawDeg
            pitch = live.pitchDeg
            zoom = live.zoom
        }

        var pose: GimbalWaypoint { .init(yawDeg: yaw, pitchDeg: pitch, zoom: zoom) }
    }

    fileprivate let samples: [Sample]
    package var selfie: Bool? = nil

    /// Older takes did not store facing. Only infer it close to a known center.
    package var startFacing: Bool? {
        if let selfie { return selfie }
        guard let yaw = samples.first?.yaw else { return nil }
        if abs(yaw) <= 15 { return false }
        if abs(yaw - 180) <= 15 { return true }
        return nil
    }

    public var duration: Double { samples.last?.time ?? 0 }
    public var changesZoom: Bool { samples.contains { $0.zoom != samples.first?.zoom } }
}

/// A single owner drives the clock with fresh camera feedback, or nil on loss of control.
/// Teaching and repeat use the same bounded stream of absolute targets. Neither owns video REC.
public struct TeachRepeat: Sendable {
    public enum Phase: Sendable { case idle, steering, teaching, armed, countdown, approach, playing, finished, stopped }
    public private(set) var phase = Phase.idle
    public private(set) var elapsed = 0.0
    public private(set) var remaining = 0
    public private(set) var zoom: Double?
    package private(set) var limit: MotionAxis?

    private let capabilities: MotionCapabilities
    private var samples = [TaughtMove.Sample]()
    private var origin: GimbalWaypoint?
    private var neutral: PhoneLook?
    private var turn = 0.0
    private var previous: GimbalWaypoint?
    /// Recenter drives to a pose the operator did not turn to, so it goes there at `slewRate`.
    private var recentering = false
    private var nativeReference: Double?
    /// Native plus display pitch while the phone steers.
    private var pitchSum: Double?
    private var lensIndex = 0
    private var last = 0.0
    private var start = 0.0
    private var index = 0
    private var requiredZoom: Double?

    /// The speed toward a pose the operator did not turn to: a saved path's start, or the center.
    private static let slewRate = 45.0
    /// The camera turns the short way to a target, so a target never gets near half a turn ahead.
    private static let maxLead = 120.0

    public init(capabilities: MotionCapabilities) { self.capabilities = capabilities }

    private func valid(_ live: GimbalWaypoint) -> Bool {
        capabilities.frame == .handle && capabilities.pose == .supported
            && capabilities.target(live) != nil
            && (live.nativePitchDeg.map { (-180...180).contains($0) } ?? true)
    }

    /// Follow the phone without capturing a path or starting the recording clock.
    public mutating func steer(at now: Double, live: GimbalWaypoint, phone: PhoneLook) -> Bool {
        guard valid(live), phone.fresh(now) else { return false }
        self = Self(capabilities: capabilities)
        phase = .steering
        last = now
        center(live: live, phone: phone)
        return true
    }

    public mutating func teach(at now: Double, live: GimbalWaypoint, phone: PhoneLook) -> Bool {
        if phase == .steering {
            // Keep the neutral grip and last target when the operator starts saving mid-pan.
            guard valid(live), phone.fresh(now), (0...0.3).contains(now - last) else {
                cancel()
                return false
            }
        } else if !steer(at: now, live: live, phone: phone) { return false }
        phase = .teaching
        start = now
        samples = [.init(0, live)]
        return true
    }

    public mutating func center(live: GimbalWaypoint, phone: PhoneLook) {
        center(live: live, phone: phone, origin: live)
    }

    /// Take a new neutral grip and slew from the measured pose to the physical center.
    package mutating func recenter(live: GimbalWaypoint, phone: PhoneLook, selfie: Bool) {
        let bounds = capabilities.bounds
        center(live: live, phone: phone, origin: .init(
            yawDeg: bounds.clampPan(selfie ? 180 : 0), pitchDeg: bounds.clampTilt(0), zoom: live.zoom))
        recentering = true
    }

    private mutating func center(live: GimbalWaypoint, phone: PhoneLook, origin: GimbalWaypoint) {
        guard phase == .steering || phase == .teaching, valid(live), phone.fresh(max(last, phone.at)) else { return }
        self.origin = origin
        previous = live
        neutral = phone
        turn = 0
        recentering = false
        pitchSum = measuredPitchSum(live)
    }

    public mutating func save(at now: Double, live: GimbalWaypoint?) -> TaughtMove? {
        guard phase == .teaching else { return nil }
        defer { cancel() }
        if elapsed == 120 { return TaughtMove(samples: samples) }
        guard let live, valid(live), (0...0.3).contains(now - last), now - start >= 0.25 else { return nil }
        let end = min(120, now - start)
        if end > samples.last!.time { record(end, live, lensAt: nil) }
        return TaughtMove(samples: samples)
    }

    public mutating func play(
        _ move: TaughtMove, at now: Double, live: GimbalWaypoint, delay: Int, remote: Bool, maxZoom: Double?
    ) -> Bool {
        let path = move.samples
        guard valid(live), now.isFinite, (0...60).contains(delay), path.first?.time == 0,
            (0.25...120).contains(move.duration),
            zip(path, path.dropFirst()).allSatisfy({ $0.time < $1.time }),
            path.allSatisfy({ $0.zoom >= 1 && capabilities.target($0.pose) != nil })
        else { return false }
        let peak = move.changesZoom ? path.map(\.zoom).max() : nil
        if let peak {
            guard capabilities.axes.contains(.zoom), let maxZoom, maxZoom.isFinite, peak <= maxZoom
            else { return false }
        }
        self = Self(capabilities: capabilities)
        samples = path
        requiredZoom = peak
        last = now
        remaining = delay
        phase = .armed
        if !remote { trigger(at: now) }
        return true
    }

    public mutating func trigger(at now: Double) {
        guard phase == .armed else { return }
        guard (0...0.3).contains(now - last) else { cancel(); return }
        start = now + Double(remaining)
        phase = remaining > 0 ? .countdown : .approach
    }

    public mutating func cancel() {
        self = Self(capabilities: capabilities)
        phase = .stopped
    }

    // The lens can report several times more slowly than the head. Fill the intervening
    // poses only on a new lens receipt. Two equal measurements preserve a real hold.
    private mutating func record(_ time: Double, _ live: GimbalWaypoint, lensAt: Double?) {
        let anchor = samples[lensIndex]
        if live.zoom != anchor.zoom || (lensAt ?? .infinity) > start + anchor.time {
            if live.zoom != anchor.zoom {
                for i in (lensIndex + 1)..<samples.count {
                    let u = (samples[i].time - anchor.time) / (time - anchor.time)
                    samples[i].zoom = anchor.zoom + (live.zoom - anchor.zoom) * u
                }
            }
            lensIndex = samples.count
        }
        samples.append(.init(time, live))
    }

    public mutating func tick(
        at now: Double, live: GimbalWaypoint?, phone: PhoneLook? = nil, maxZoom: Double? = nil,
        zoomReceivedAt: Double? = nil
    ) -> GimbalWaypoint? {
        switch phase {
        case .idle, .finished, .stopped: return nil
        default: break
        }
        if phase == .teaching && elapsed == 120 { return nil }
        let dt = now - last
        guard let live, valid(live), (0...0.3).contains(dt) else { cancel(); return nil }
        if let requiredZoom {
            guard let maxZoom, maxZoom.isFinite, requiredZoom <= maxZoom else { cancel(); return nil }
        }
        last = now
        if phase == .armed { return nil }
        if phase == .countdown {
            remaining = max(0, Int(ceil(start - now)))
            if remaining > 0 { return nil }
            phase = .approach
        }

        let target: GimbalWaypoint
        if phase == .steering || phase == .teaching {
            guard let phone, phone.fresh(now), let neutral, let origin else { cancel(); return nil }
            if phase == .teaching {
                elapsed = min(120, now - start)
                if elapsed == 120 || elapsed - samples.last!.time >= 0.02 {
                    record(elapsed, live, lensAt: zoomReceivedAt)
                }
                if elapsed == 120 { return nil }
            }
            turn = HeadTrack.unwrap(phone.yaw - neutral.yaw, previous: turn)
            let rise = phone.pitch - neutral.pitch
            let bounds = capabilities.bounds
            let look = bounds.project(lookRight: turn, lookUp: rise, yaw0: origin.yawDeg, pitch0: origin.pitchDeg)
            // Discard travel beyond a stop on that axis only. The first degree
            // of reverse motion should move the head again.
            let tiltStop = look.pitch == bounds.tilt.lowerBound || look.pitch == bounds.tilt.upperBound
            let panStop = look.yaw == bounds.pan.lowerBound || look.yaw == bounds.pan.upperBound
            if tiltStop { self.origin?.pitchDeg = look.pitch - rise }
            if panStop { self.origin?.yawDeg = look.yaw - turn }
            limit = tiltStop ? .tilt : panStop ? .pan : nil
            target = .init(yawDeg: look.yaw, pitchDeg: look.pitch, zoom: live.zoom)
        } else {
            // The approach is outside the recorded clock. Wait for actual arrival at both ends.
            if phase == .approach {
                if arrived(live, samples[0].pose) {
                    start = now
                    phase = .playing
                } else if now - start > 12 { cancel(); return nil }
            }
            if phase == .playing { elapsed = now - start }
            let end = samples.last!
            if elapsed >= end.time {
                if arrived(live, end.pose) {
                    elapsed = end.time
                    phase = .finished
                    zoom = nil
                    return nil
                }
                if elapsed - end.time > 2 { cancel(); return nil }
            }
            while index + 1 < samples.count - 1, elapsed >= samples[index + 1].time { index += 1 }
            let a = samples[index], b = samples[index + 1]
            target = GimbalPath.lerp(a.pose, b.pose, u: (elapsed - a.time) / (b.time - a.time))
            if requiredZoom != nil { zoom = target.zoom }
        }

        // The phone and a saved path set their own speed, as the head does in head tracking. Never
        // take a shortcut through the gap in the pan arc, even from the opposite end of the range.
        let slewing = phase == .approach || recentering
        let from = previous ?? live
        let distance = hypot(from.yawDeg - target.yawDeg, from.pitchDeg - target.pitchDeg)
        var fraction = 1.0
        if distance > 0, let rate = slewing ? min(Self.slewRate, capabilities.maxRateDegPerSec ?? Self.slewRate)
            : capabilities.maxRateDegPerSec
        {
            fraction = min(1, rate * dt / distance)
        }
        var next = fraction == 1 ? target : GimbalPath.lerp(from, target, u: fraction)
        let lead = hypot(next.yawDeg - live.yawDeg, next.pitchDeg - live.pitchDeg)
        if slewing {
            // Let the head catch up before advancing again. The approach has its own deadline.
            if lead > 15 { next = from } else if fraction == 1 { recentering = false }
        } else if lead > Self.maxLead {
            next = GimbalPath.lerp(live, next, u: Self.maxLead / lead)
        }
        next.zoom = zoom ?? live.zoom
        guard capabilities.bounds.contains(next) else { cancel(); return nil }
        if let measured = measuredPitchSum(live) {
            let steered = phase == .steering || phase == .teaching
            next.nativePitchDeg = (steered ? heldPitchSum(measured, dt: dt) : measured) - next.pitchDeg
        }
        previous = next
        return next
    }

    /// Native plus display pitch, continuous even if a later camera reading crosses +/-180.
    private mutating func measuredPitchSum(_ live: GimbalWaypoint) -> Double? {
        guard let native = live.nativePitchDeg else { return nil }
        let reference = nativeReference ?? native
        nativeReference = reference
        return reference + GimbalPath.wrapAngle(native - reference) + live.pitchDeg
    }

    /// The two pitches of one report differ by a hair from report to report. Passing that on would
    /// give a still phone a new target every time, so only a real change is followed, gently.
    private mutating func heldPitchSum(_ measured: Double, dt: Double) -> Double {
        let held = pitchSum ?? measured
        let drift = measured - held
        let sum = abs(drift) > 0.5 ? held + drift * min(1, dt / 0.5) : held
        pitchSum = sum
        return sum
    }

    private func arrived(_ live: GimbalWaypoint, _ target: GimbalWaypoint) -> Bool {
        GimbalPath.angularDistance(live, target) <= capabilities.arrivalToleranceDeg
            && (requiredZoom == nil || abs(live.zoom - target.zoom) <= 0.03)
    }
}
