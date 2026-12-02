import Foundation
import Testing
@testable import PresenceSensors

@Suite struct CameraSourceTests {
    typealias Face = CameraSource.FaceMeasure

    static func observe(face: Face? = nil, body: Double? = nil, width: Double = 640, calibration: Calibration? = nil) -> Observation {
        CameraSource.observation(face: face, bodyWidthPx: body, imageWidthPx: width, calibration: calibration)
    }

    @Test func nobodySeenHasNoDistance() {
        let o = Self.observe()
        #expect(!o.person)
        #expect(o.distanceCm == nil)
        #expect(o.facingScreen == nil)
        #expect(o.source == .camera)
    }

    @Test func faceDistanceComesFromCore() {
        let o = Self.observe(face: Face(widthPx: 120, yawDegrees: 0, pitchDegrees: 0))
        #expect(o.person)
        #expect(o.distanceCm == Distance.estimate(faceWidthPx: 120, imageWidthPx: 640, calibration: nil))
    }

    @Test func calibrationIsPassedThrough() {
        let cal = Calibration(faceWidthPx: 160, imageWidthPx: 640, distanceCm: 60)
        let o = Self.observe(face: Face(widthPx: 80), calibration: cal)
        #expect(abs((o.distanceCm ?? 0) - 120) < 0.001)
    }

    @Test func upperBodyAloneGetsADistance() throws {
        // A person lying side-on: no face, a body box. Shoulders 40 cm, face 15 cm.
        let o = Self.observe(body: 200)
        #expect(o.person)
        let d = try #require(o.distanceCm)
        #expect(abs(d - Distance.estimate(faceWidthPx: 75, imageWidthPx: 640, calibration: nil)) < 0.001)
        #expect(o.facingScreen == nil)
    }

    @Test func aFarBodyIsNotClose() throws {
        let o = Self.observe(body: 40)
        #expect(try #require(o.distanceCm) > Settings().deskRadiusCm)
    }

    @Test func faceWinsOverBody() {
        let o = Self.observe(face: Face(widthPx: 120), body: 10)
        #expect(o.distanceCm == Distance.estimate(faceWidthPx: 120, imageWidthPx: 640, calibration: nil))
    }

    @Test(arguments: [
        (0.0, 0.0, true), (30.0, 25.0, true), (-30.0, -25.0, true),
        (31.0, 0.0, false), (0.0, 26.0, false), (-45.0, 10.0, false),
    ])
    func facingLimits(yaw: Double, pitch: Double, facing: Bool) {
        #expect(Self.observe(face: Face(widthPx: 100, yawDegrees: yaw, pitchDegrees: pitch)).facingScreen == facing)
    }

    @Test func facingUnknownWithoutPose() {
        #expect(Self.observe(face: Face(widthPx: 100, yawDegrees: nil, pitchDegrees: 3)).facingScreen == nil)
    }

    @Test func distanceIsAlwaysFiniteAndEncodable() throws {
        let cases: [(Face?, Double?)] = [
            (Face(widthPx: 0), nil), (nil, 0), (Face(widthPx: -5), nil), (Face(widthPx: .nan), nil),
            (Face(widthPx: 1e-9), nil), (nil, .infinity), (Face(widthPx: 1e9), nil),
        ]
        for (face, body) in cases {
            for width in [0.0, 640, 1e-6] {
                let o = Self.observe(face: face, body: body, width: width)
                let d = try #require(o.distanceCm)
                #expect(d.isFinite && d >= 0)
                _ = try JSONEncoder().encode(TraceLine(t: 1, event: .observation(o)))
            }
        }
    }

    @Test func randomSightingsAreFiniteAndEncodable() throws {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<2000 {
            let face = Bool.random(using: &rng) ? Face(widthPx: .random(in: -10...2000, using: &rng)) : nil
            let body = Bool.random(using: &rng) ? Double.random(in: -10...2000, using: &rng) : nil
            let cal = Bool.random(using: &rng)
                ? Calibration(faceWidthPx: .random(in: 0...400, using: &rng), imageWidthPx: .random(in: 0...1920, using: &rng))
                : nil
            let o = Self.observe(face: face, body: body, width: .random(in: 0...1920, using: &rng), calibration: cal)
            #expect(o.person == (face != nil || body != nil))
            #expect((o.distanceCm == nil) == !o.person)
            if let d = o.distanceCm { #expect(d.isFinite) }
            _ = try JSONEncoder().encode(o)
        }
    }

    @Test(arguments: [(SamplingMode.off, nil as Double?), (.checking, 1), (.watching, 2)])
    func modeIntervals(mode: SamplingMode, interval: Double?) {
        #expect(FrameThrottle.interval(for: mode) == interval)
    }

    @Test func throttleKeepsAboutOneFramePerInterval() {
        var throttle = FrameThrottle(interval: 1)
        // 30 fps for 10 s.
        let taken = (0..<300).filter { throttle.shouldSample(at: Double($0) / 30) }.count
        // The early tolerance lets in up to about 10% more, still about one a second.
        #expect((10...12).contains(taken))
        var off = FrameThrottle(interval: nil)
        #expect(!(0..<300).contains { off.shouldSample(at: Double($0)) })
    }

    @Test func calibrationPropertyRoundTrips() {
        let source = CameraSource()
        #expect(source.calibration == nil)
        let cal = Calibration(faceWidthPx: 150, imageWidthPx: 640)
        source.calibration = cal
        #expect(source.calibration == cal)
        #expect(source.kind == .camera)
        source.setMode(.off)
    }

    @Test(arguments: [(SamplingMode.checking, 1.0), (.watching, 2.0)])
    func jitteredFramesAtTheSampleRateAreAllKept(mode: SamplingMode, period: Double) {
        // A 1 fps external camera in checking: gaps jitter just under and over the interval.
        var throttle = FrameThrottle(interval: FrameThrottle.interval(for: mode))
        let jitter = [-0.004, 0.003, -0.002, 0.001, -0.003]
        var t = 0.0
        var taken = 0
        for i in 0..<100 {
            t += period + jitter[i % jitter.count]
            if throttle.shouldSample(at: t) { taken += 1 }
        }
        #expect(taken == 100)
    }

    @Test func throttleStillDropsFramesWellInsideTheInterval() {
        var throttle = FrameThrottle(interval: 2)
        let taken = [0, 1, 1.7, 2].map { throttle.shouldSample(at: $0) }
        #expect(taken == [true, false, false, true])
    }

    @Test func sensorRateIsTheSlowestWhileSamplingAndFastWhileCalibrating() throws {
        // This Mac's external camera reports 1-30 fps; the built-in one 15-30.
        let external = [(min: 1.0, max: 30.0)]
        #expect(CameraSource.sensorFrameRate(ranges: external, calibrating: false) == 1)
        let calibrating = try #require(CameraSource.sensorFrameRate(ranges: external, calibrating: true))
        #expect(calibrating * (CameraSource.calibrationSeconds - 0.5) >= 5 * 2, "comfortably more than the 5 widths calibration needs")
        #expect(CameraSource.sensorFrameRate(ranges: [(min: 15, max: 30)], calibrating: false) == 15)
        #expect(CameraSource.sensorFrameRate(ranges: [(min: 15, max: 30), (min: 2, max: 60)], calibrating: false) == 2)
        #expect(CameraSource.sensorFrameRate(ranges: [(min: 1, max: 3)], calibrating: true) == 3)
        #expect(CameraSource.sensorFrameRate(ranges: [], calibrating: false) == nil)
    }

    @Test func watchingLetsAutoExposureStretchFramesDownToTheSlowestRate() throws {
        // This Mac's external camera: up to 8 fps for the motion gate, down to 1 fps when the room is dark.
        let external = [(min: 1.0, max: 30.0)]
        let watching = try #require(CameraSource.frameRates(ranges: external, mode: .watching, calibrating: false))
        #expect(watching.fastest == CameraSource.motionFrameRate)
        #expect(watching.slowest == 1)
        // The built-in camera cannot go below 15 fps, so watching is fixed there.
        let builtIn = try #require(CameraSource.frameRates(ranges: [(min: 15, max: 30)], mode: .watching, calibrating: false))
        #expect(builtIn.fastest == 15 && builtIn.slowest == 15)
    }

    @Test func checkingAndCalibrationKeepAFixedRate() throws {
        let external = [(min: 1.0, max: 30.0)]
        let checking = try #require(CameraSource.frameRates(ranges: external, mode: .checking, calibrating: false))
        #expect(checking.fastest == 1 && checking.slowest == 1)
        let calibrating = try #require(CameraSource.frameRates(ranges: external, mode: .watching, calibrating: true))
        #expect(calibrating.fastest == 10 && calibrating.slowest == 10)
        #expect(CameraSource.frameRates(ranges: [], mode: .watching, calibrating: false) == nil)
    }

    @Test func tooDarkIsBelowARoomAtNight() {
        #expect(CameraSource.darkBrightness > 0 && CameraSource.darkBrightness < 0.2)
    }

    @Test func smallestUsableFormatWins() {
        let formats = [(width: 1920, height: 1080, minFps: 1.0), (640, 480, 15), (640, 480, 1), (192, 144, 1), (1280, 720, 1)]
        #expect(CameraSource.smallestFormatIndex(formats) == 2)
        #expect(CameraSource.smallestFormatIndex([(width: 160, height: 120, minFps: 1.0)]) == nil)
        #expect(CameraSource.smallestFormatIndex([]) == nil)
    }

    @Test func motionRunsVisionAtOnceUpToFourTimesASecond() {
        var schedule = VisionSchedule(mode: .watching)
        let first = schedule.shouldRun(at: 0, moved: false) == .still
        #expect(first, "the first frame is a slow sample")
        // 15 fps of continuous motion for 2 s.
        let frames = (1...30).map { Double($0) / 15 }
        let taken = frames.filter { schedule.shouldRun(at: $0, moved: true) != nil }
        #expect((7...9).contains(taken.count), "about 4 a second (every 4th frame at 15 fps), got \(taken.count)")
        #expect(taken.first! <= 0.3, "a wave right after a sample is seen within a quarter second")
    }

    @Test func aStillSceneKeepsTheSlowSample() {
        var schedule = VisionSchedule(mode: .watching)
        let frames = (0..<150).map { Double($0) / 15 }
        let taken = frames.filter { schedule.shouldRun(at: $0, moved: false) != nil }.count
        #expect((5...6).contains(taken), "one per 2 s over 10 s, give or take the early tolerance")
    }

    @Test func aMotionPassResetsTheSlowSample() {
        var schedule = VisionSchedule(mode: .watching)
        let taken = [(0.0, false), (1, true), (2, false), (3, false)].map { schedule.shouldRun(at: $0, moved: $1) }
        #expect(taken == [.still, .motion, nil, .still], "the motion pass at 1 s was the sample, so 2 s is too soon")
    }

    @Test func motionRefusedByTheCapRunsOnTheNextAllowedFrame() {
        var schedule = VisionSchedule(mode: .watching)
        let taken = [(0.0, true), (0.133, true), (0.267, false)].map { schedule.shouldRun(at: $0, moved: $1) }
        #expect(taken == [.motion, nil, .motion])
    }

    @Test func motionDuringAnOwnerCheckRunsAfterIt() {
        var schedule = VisionSchedule(mode: .watching)
        _ = schedule.shouldRun(at: 0, moved: false)
        schedule.noteMotion()
        #expect(schedule.shouldRun(at: 0.3, moved: false) == .motion)
        #expect(schedule.shouldRun(at: 0.6, moved: false) == nil, "the pending motion was used up")
    }

    @Test func checkingMotionAddsNoPassesButMarksTheNextOne() {
        var schedule = VisionSchedule(mode: .checking)
        let frames = (0..<30).map { Double($0) / 15 }
        let taken = frames.compactMap { schedule.shouldRun(at: $0, moved: true) }
        // Frames at 0, 0.93 and 1.87 s: the throttle's early tolerance lets a frame 0.9 s on through.
        #expect(taken.count == 3, "one pass a second, however much moves")
        #expect(taken.allSatisfy { $0 == .motion })
        #expect(schedule.shouldRun(at: 2.0, moved: true) == nil, "motion between passes adds none")
        #expect(schedule.shouldRun(at: 2.9, moved: false) == .motion, "but the next pass runs the full chain")
        #expect(schedule.shouldRun(at: 3.9, moved: false) == .still)
    }

    @Test func offRunsNothingEvenOnMotion() {
        var schedule = VisionSchedule(mode: .off)
        let taken = (0..<30).filter { schedule.shouldRun(at: Double($0) / 15, moved: true) != nil }
        #expect(taken.isEmpty)
    }

    @Test func brightnessIsReportedWhetherOrNotSomeoneIsSeen() {
        let nobody = CameraSource.observation(face: nil, bodyWidthPx: nil, imageWidthPx: 640, calibration: nil, brightness: 0.03)
        #expect(nobody.brightness == 0.03)
        #expect(!nobody.person)
        let face = CameraSource.observation(
            face: Face(widthPx: 120), bodyWidthPx: nil, imageWidthPx: 640, calibration: nil, brightness: 0.4)
        #expect(face.brightness == 0.4)
    }

    @Test func oneFpsCameraStillGivesEveryCheckingSample() {
        // At the slowest rate there is exactly one frame per checking sample, arriving with jitter.
        var throttle = FrameThrottle(interval: FrameThrottle.interval(for: .checking))
        let arrivals = (1...60).map { Double($0) + ($0.isMultiple(of: 2) ? -0.03 : 0.03) }
        #expect(arrivals.filter { throttle.shouldSample(at: $0) }.count == 60)
    }
}

@Suite struct CameraSourceOwnerTests {
    static let close = Observation(source: .camera, person: true, distanceCm: 60, facingScreen: true)

    /// Feeds frame scores 0.4 s apart until the check decides; returns the decision and how many frames it took.
    static func run(_ scores: [Float?], threshold: Float = 0.55) -> (decision: (owner: Bool?, score: Float?)?, frames: Int) {
        var check = OwnerCheck(observation: close, started: 0, threshold: threshold)
        for (i, score) in scores.enumerated() {
            if let decision = check.record(score, at: Double(i) * OwnerCheck.spacing) { return (decision, i + 1) }
        }
        return (nil, scores.count)
    }

    @Test func threeFramesDecideOnTheirMeanScore() throws {
        let owner = try #require(Self.run([0.7, 0.6, 0.65]).decision)
        #expect(owner.owner == true)
        #expect(abs((owner.score ?? 0) - 0.65) < 1e-6)
        let stranger = try #require(Self.run([0.7, 0.3, 0.4]).decision)
        #expect(stranger.owner == false, "one high frame does not carry two low ones")
        #expect(try #require(Self.run([0.5, 0.5, 0.5], threshold: 0.45).decision).owner == true, "the signature's own threshold")
    }

    @Test func oneLowFrameAmongGoodOnesStillPasses() throws {
        #expect(try #require(Self.run([0.75, 0.4, 0.7]).decision).owner == true)
    }

    @Test(arguments: [0, 1, 2])
    func anUnusableFrameEndsTheCheckAsUnknown(at index: Int) throws {
        var scores: [Float?] = [0.9, 0.9, 0.9]
        scores[index] = nil
        let result = Self.run(scores)
        let decision = try #require(result.decision)
        #expect(decision.owner == nil, "unknown, never false")
        #expect(decision.score == nil)
        #expect(result.frames == index + 1)
    }

    @Test func twoFramesAloneDecideNothing() {
        #expect(Self.run([0.9, 0.9]).decision == nil)
    }

    @Test func framesAreSpreadOverAboutASecond() {
        var check = OwnerCheck(observation: Self.close, started: 0)
        #expect(check.isDue(at: 0))
        _ = check.record(0.9, at: 0)
        #expect(!check.isDue(at: 0.13), "the next camera frame is too soon")
        #expect(check.isDue(at: 0.4))
    }

    @Test func onlyAGoodFaceIsScored() {
        typealias Face = CameraSource.FaceMeasure
        let good = Face(widthPx: 120, yawDegrees: 5, pitchDegrees: -5)
        #expect(OwnerCheck.usable(good, imageWidthPx: 640, brightness: 0.4))
        #expect(OwnerCheck.usable(good, imageWidthPx: 640, brightness: nil), "no grid yet is not dark")
        #expect(!OwnerCheck.usable(Face(widthPx: 70, yawDegrees: 0, pitchDegrees: 0), imageWidthPx: 640, brightness: 0.4))
        #expect(OwnerCheck.usable(Face(widthPx: 160, yawDegrees: 0, pitchDegrees: 0), imageWidthPx: 1280, brightness: 0.4),
                "width is judged at 640 wide")
        #expect(!OwnerCheck.usable(Face(widthPx: 120, yawDegrees: 35, pitchDegrees: 0), imageWidthPx: 640, brightness: 0.4))
        #expect(!OwnerCheck.usable(Face(widthPx: 120, yawDegrees: 0, pitchDegrees: -30), imageWidthPx: 640, brightness: 0.4))
        #expect(!OwnerCheck.usable(Face(widthPx: 120), imageWidthPx: 640, brightness: 0.4), "no pose, no score")
        #expect(!OwnerCheck.usable(good, imageWidthPx: 640, brightness: 0.02), "too dark")
    }

    @Test func onlyACloseSightingIsChecked() {
        #expect(OwnerCheck.wanted(for: Self.close))
        #expect(!OwnerCheck.wanted(for: Observation(source: .camera, person: false)))
        #expect(!OwnerCheck.wanted(for: Observation(source: .camera, person: true, distanceCm: 300)))
        #expect(!OwnerCheck.wanted(for: Observation(source: .camera, person: true)))
    }

    @Test func farFromTheCameraIsDecidedByTheSameObservationMaths() {
        // A face 1 m off at 640 px wide is still close enough to check; the body fallback at 10 m is not.
        let face = CameraSource.observation(
            face: .init(widthPx: 90, yawDegrees: 0, pitchDegrees: 0), bodyWidthPx: nil, imageWidthPx: 640, calibration: nil)
        #expect(OwnerCheck.wanted(for: face))
        let body = CameraSource.observation(face: nil, bodyWidthPx: 20, imageWidthPx: 640, calibration: nil)
        #expect(!OwnerCheck.wanted(for: body))
    }

    @Test func aCheckWhoseFramesStopIsDropped() {
        let check = OwnerCheck(observation: Self.close, started: 10)
        #expect(!check.isStale(at: 12.4))
        #expect(check.isStale(at: 12.6))
    }

    @Test func theHeldSampleKeepsItsMeasurements() {
        let check = OwnerCheck(observation: Self.close, started: 0)
        #expect(check.observation == Self.close)
        #expect(check.observation.owner == nil)
    }

    @Test func setOwnerIsSafeAtAnyTime() {
        let camera = CameraSource()
        camera.setOwner(FaceSignature(vectors: [[0.1, 0.2]], threshold: 0.4))
        camera.setMode(.off)
        camera.setOwner(nil)
    }
}
