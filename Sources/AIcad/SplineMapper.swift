// SplineMapper.swift
// Maps shafts / bores from a stack of axial CT slices:
//   * classifies each slice's central feature as male (external) spline,
//     female (internal) spline, smooth circular shaft / bore, keyed shaft / bore,
//     or none;
//   * tooth count N from the angular DFT + autocorrelation of r(theta), cross-
//     checked by peak counting;
//   * major / minor(root) / pitch diameters, tooth radial height;
//   * spline engagement depth: axial start / end stations where teeth begin and
//     terminate (linearly refined between slices), plus smooth pilot / shoulder
//     diameters and their axial positions.
//
// Units: millimetres. Drop-in ready for Sources/AIcad/.

import Foundation

public enum CTFeatureKind: String, Sendable, Codable {
    case maleSpline
    case femaleSpline
    case smoothShaft
    case smoothBore
    case keyedShaft
    case keyedBore
    case none

    public var isInternal: Bool {
        self == .femaleSpline || self == .smoothBore || self == .keyedBore
    }
    public var isSpline: Bool { self == .maleSpline || self == .femaleSpline }
    public var isKeyed: Bool { self == .keyedShaft || self == .keyedBore }
}

public struct CTProfileAnalysis: Sendable {
    public var kind: CTFeatureKind
    public var toothCount: Int
    public var dftToothCount: Int
    public var peakCount: Int
    public var autocorrelationToothCount: Int
    public var dominantHarmonicAmplitude: Double
    public var periodicity: Double          // autocorrelation at one tooth period, -1...1
    /// Major diameter: tips of a male spline / roots of a female spline (largest).
    public var majorDiameter: Double
    /// Minor (root) diameter: roots of a male spline / tips of a female spline (smallest).
    public var minorDiameter: Double
    /// Pitch diameter: diameter where tooth width equals space width.
    public var pitchDiameter: Double
    public var toothRadialHeight: Double
    public var meanDiameter: Double
    /// Number of localized key / flat features (keyed shafts).
    public var keyCount: Int
    /// Angular coverage of deviating regions, degrees.
    public var deviationCoverageDeg: Double
    public var radialVariation: Double      // max - min radius
    public var center: SIMD2<Double>
    public var polarProfile: [Double]
    public var loopArea: Double
    public var notes: [String]
}

public struct CTSliceFeature: Sendable {
    public var station: Double
    public var analysis: CTProfileAnalysis?
    public var kind: CTFeatureKind { analysis?.kind ?? .none }
    /// Innermost closed loop surrounding the axis (the shaft surface or bore wall).
    public var featureLoop: CTLoop?
    /// Next loop outside the feature loop that surrounds the axis (e.g. housing wall / coupling OD).
    public var surroundingLoop: CTLoop?
    /// Loops surrounding the axis, innermost first.
    public var surroundingLoops: [CTLoop]
    public var section: CTSection
}

public struct CTAxialRegion: Sendable {
    public var kind: CTFeatureKind
    public var startStation: Double
    public var endStation: Double
    public var length: Double { endStation - startStation }
    public var toothCount: Int
    public var majorDiameter: Double
    public var minorDiameter: Double
    public var pitchDiameter: Double
    public var meanDiameter: Double
    public var toothRadialHeight: Double
    public var sliceCount: Int
}

public struct CTSplineMap: Sendable {
    public var axis: CTAxis
    public var center: SIMD2<Double>
    public var step: Double
    public var slices: [CTSliceFeature]
    public var regions: [CTAxialRegion]
    /// Dominant spline region (longest splined span), if any.
    public var splineRegion: CTAxialRegion?
    public var splineKind: CTFeatureKind
    public var toothCount: Int
    public var majorDiameter: Double
    public var minorDiameter: Double
    public var pitchDiameter: Double
    public var toothRadialHeight: Double
    /// Axial station where the teeth begin (refined between slices).
    public var engagementStart: Double?
    /// Axial station where the teeth terminate (refined between slices).
    public var engagementEnd: Double?
    public var engagementDepth: Double? {
        guard let a = engagementStart, let b = engagementEnd else { return nil }
        return b - a
    }
    /// Smooth pilot / shoulder regions (and smooth regions generally).
    public var smoothRegions: [CTAxialRegion]
    public var keyedRegions: [CTAxialRegion]
    /// Axial extent of the central feature (first..last slice where a central feature exists).
    public var featureStart: Double?
    public var featureEnd: Double?
    public var summary: String
}

public struct SplineMapper: Sendable {
    public var mesh: CTSTLMesh
    public var axis: CTAxis
    /// 2D centre of the shaft axis in slice coordinates. Defaults to the projection of axis.origin.
    public var center: SIMD2<Double>
    public var samples: Int
    /// Minimum radial tooth height (mm) for teeth to count as present.
    public var minToothHeight: Double
    /// Relative radial variation below which a profile is "smooth".
    public var smoothRelativeTolerance: Double

    public init(mesh: CTSTLMesh, axis: CTAxis = .z, center: SIMD2<Double>? = nil, samples: Int = 1440,
                minToothHeight: Double = 0.25, smoothRelativeTolerance: Double = 0.012) {
        self.mesh = mesh
        self.axis = axis
        self.center = center ?? axis.project(axis.origin)
        self.samples = samples
        self.minToothHeight = minToothHeight
        self.smoothRelativeTolerance = smoothRelativeTolerance
    }

    // MARK: Single slice

    public func analyzeSlice(_ section: CTSection) -> CTSliceFeature {
        let c = center
        let surrounding = section.loops(containing: c)
        guard let feature = surrounding.first else {
            return CTSliceFeature(station: section.station, analysis: nil, featureLoop: nil, surroundingLoop: nil,
                                  surroundingLoops: surrounding, section: section)
        }
        let inside = section.isMaterial(at: c)
        var profile = feature.polarProfile(around: c, samples: samples, nearest: true)
        profile = SplineMapper.fillMissing(profile)
        let env = feature.radialEnvelope(around: c)
        var a = SplineMapper.classify(profile: profile, envelope: env, axisInsideMaterial: inside,
                                      minToothHeight: minToothHeight, smoothRelativeTolerance: smoothRelativeTolerance,
                                      loopVertexCount: feature.points.count)
        a.center = c
        a.loopArea = feature.area
        return CTSliceFeature(station: section.station, analysis: a, featureLoop: feature,
                              surroundingLoop: surrounding.count > 1 ? surrounding[1] : nil,
                              surroundingLoops: surrounding, section: section)
    }

    public func sliceFeature(at station: Double) -> CTSliceFeature {
        let slicer = CTSectionSlicer(mesh: mesh, axis: axis)
        return analyzeSlice(slicer.slice(at: station))
    }

    // MARK: Stack

    /// `preferredStation`: when several splined spans exist, choose the one nearest this station
    /// (e.g. the mating end) instead of the longest.
    public func map(from start: Double, through end: Double, step: Double = 0.5, preferredStation: Double? = nil) -> CTSplineMap {
        let slicer = CTSectionSlicer(mesh: mesh, axis: axis)
        var slices: [CTSliceFeature] = []
        for s in CTSectionSlicer.stations(from: start, through: end, step: step) {
            slices.append(analyzeSlice(slicer.slice(at: s)))
        }
        return SplineMapper.buildMap(slices: slices, axis: axis, center: center, step: step, minToothHeight: minToothHeight, preferredStation: preferredStation)
    }

    // MARK: Classification

    static func fillMissing(_ p: [Double]) -> [Double] {
        var out = p
        let n = p.count
        if p.allSatisfy({ $0.isNaN }) { return out }
        for i in 0..<n where out[i].isNaN {
            var a = i, b = i
            while out[((a % n) + n) % n].isNaN { a -= 1 }
            while out[b % n].isNaN { b += 1 }
            let va = out[((a % n) + n) % n], vb = out[b % n]
            let f = Double(i - a) / Double(b - a)
            out[i] = va + (vb - va) * f
        }
        return out
    }

    static func classify(profile: [Double], envelope: CTRadialEnvelope, axisInsideMaterial: Bool,
                         minToothHeight: Double, smoothRelativeTolerance: Double, loopVertexCount: Int = 100000) -> CTProfileAnalysis {
        let n = profile.count
        let rMin = envelope.minRadius
        let rMax = envelope.maxRadius
        let variation = rMax - rMin
        let mean = profile.reduce(0, +) / Double(n)
        var notes: [String] = []

        // Spectrum
        let maxK = Swift.min(80, n / 2 - 1)
        var amp = [Double](repeating: 0, count: maxK + 1)
        for k in 1...maxK {
            var re = 0.0, im = 0.0
            for i in 0..<n {
                let th = 2 * Double.pi * Double(k * i) / Double(n)
                re += (profile[i] - mean) * cos(th)
                im -= (profile[i] - mean) * sin(th)
            }
            amp[k] = 2 * (re * re + im * im).squareRoot() / Double(n)
        }
        var domK = 1
        for k in 1...maxK where amp[k] > amp[domK] { domK = k }
        // Fundamental: lowest k >= 3 whose amplitude is >= 50% of the max amplitude among k >= 3
        var maxSplineAmp = 0.0
        if maxK >= 3 { for k in 3...maxK { maxSplineAmp = Swift.max(maxSplineAmp, amp[k]) } }
        var fundK = 0
        if maxK >= 3 { for k in 3...maxK where amp[k] >= 0.5 * maxSplineAmp { fundK = k; break } }

        // Peak counting on a lightly smoothed profile
        let sm = circularSmooth(profile, radius: Swift.max(1, n / 720))
        let pMax = sm.max() ?? 0, pMin = sm.min() ?? 0
        let prom = 0.3 * (pMax - pMin)
        let peaks = countExtrema(sm, prominence: prom, maxima: true)
        let valleys = countExtrema(sm, prominence: prom, maxima: false)

        // Autocorrelation tooth count
        var acBest = 0, acVal = -2.0
        var acf = [Double](repeating: 0, count: n / 2)
        var variance = 0.0
        for x in profile { variance += (x - mean) * (x - mean) }
        if variance > 1e-18 {
            for lag in 0..<(n / 2) {
                var s = 0.0
                for i in 0..<n { s += (profile[i] - mean) * (profile[(i + lag) % n] - mean) }
                acf[lag] = s / variance
            }
            if maxK >= 3 {
                for k in 3...maxK {
                    let lag = Int((Double(n) / Double(k)).rounded())
                    if lag >= 2 && lag < n / 2 - 1 && acf[lag] >= acf[lag - 1] && acf[lag] >= acf[lag + 1] {
                        if acf[lag] > acVal { acVal = acf[lag]; acBest = k }
                    }
                }
            }
        }

        // Localized deviations from the baseline (median) radius
        let sorted = profile.sorted()
        let median = sorted[n / 2]
        let devThr = Swift.max(0.3 * variation, 1e-9)
        var devMask = profile.map { abs($0 - median) > devThr }
        // count runs
        var runs = 0, devCount = 0
        for i in 0..<n {
            if devMask[i] { devCount += 1; if !devMask[(i + n - 1) % n] { runs += 1 } }
        }
        if devCount == n { runs = 1 }
        devMask = []
        let coverage = 360.0 * Double(devCount) / Double(n)

        var kind: CTFeatureKind
        var teeth = 0
        var periodicity = 0.0
        let smoothAbs = Swift.max(0.08, smoothRelativeTolerance * mean)
        if variation <= smoothAbs {
            kind = axisInsideMaterial ? .smoothShaft : .smoothBore
        } else {
            var isSpline = false
            if fundK >= 3 && maxSplineAmp >= 0.12 * variation {
                let lag = Int((Double(n) / Double(fundK)).rounded())
                periodicity = (lag >= 1 && lag < acf.count) ? acf[lag] : 0
                let peakOK = abs(peaks - fundK) <= Swift.max(1, fundK / 10) || abs(valleys - fundK) <= Swift.max(1, fundK / 10)
                // Peak counting is only a cross-check: decimated scans merge tooth tips, so a
                // strong DFT fundamental + periodic autocorrelation is sufficient.
                let peaksPlausible = peaks >= 3 || valleys >= 3
                if periodicity >= 0.6 && (peakOK || periodicity >= 0.7) && peaksPlausible { isSpline = true }
                // Regular polygons (hexagon / octagon scan artefacts) have ~1 vertex per side:
                // a real spline loop has several vertices per tooth.
                if isSpline && loopVertexCount < 3 * fundK { isSpline = false; notes.append("periodic polygon with only \(loopVertexCount) vertices: not a spline") }
            }
            if isSpline {
                teeth = fundK
                kind = axisInsideMaterial ? .maleSpline : .femaleSpline
                if peaks != fundK { notes.append("peak count \(peaks) vs DFT tooth count \(fundK)") }
            } else if runs >= 1 && runs <= 3 && coverage <= 150 && localizedNotch(profile, median: median, variation: variation) {
                kind = axisInsideMaterial ? .keyedShaft : .keyedBore
            } else if variation <= Swift.max(1.0, 0.08 * mean) {
                // Mild non-circularity (ovality, scan noise, coarse polygon) without teeth or a key.
                kind = axisInsideMaterial ? .smoothShaft : .smoothBore
                notes.append("near-circular")
            } else {
                // Non-periodic, non-localized: treat as smooth-ish if variation is modest, else keyed/unknown -> keyed
                kind = axisInsideMaterial ? .keyedShaft : .keyedBore
                notes.append("non-periodic profile with \(runs) deviating regions")
            }
        }

        // Diameters
        let major = 2 * rMax
        let minor = 2 * rMin
        var pitch = (major + minor) / 2
        if kind.isSpline || kind.isKeyed {
            pitch = 2 * pitchRadius(profile: profile, rMin: rMin, rMax: rMax, external: !kind.isInternal)
        }
        return CTProfileAnalysis(kind: kind, toothCount: teeth, dftToothCount: fundK, peakCount: peaks,
                                 autocorrelationToothCount: acBest, dominantHarmonicAmplitude: domK < amp.count ? amp[domK] : 0,
                                 periodicity: periodicity, majorDiameter: major, minorDiameter: minor, pitchDiameter: pitch,
                                 toothRadialHeight: variation, meanDiameter: 2 * mean, keyCount: kind.isKeyed ? runs : 0,
                                 deviationCoverageDeg: coverage, radialVariation: variation, center: .zero,
                                 polarProfile: profile, loopArea: 0, notes: notes)
    }

    /// A keyway / flat is a localized notch: most of the circumference stays near the
    /// baseline radius and the notch edges are steep.
    static func localizedNotch(_ p: [Double], median: Double, variation: Double) -> Bool {
        let n = p.count
        let near = p.filter { abs($0 - median) <= 0.15 * variation }.count
        if Double(near) / Double(n) < 0.5 { return false }
        var maxStep = 0.0
        for i in 0..<n { maxStep = Swift.max(maxStep, abs(p[(i + 1) % n] - p[i])) }
        return maxStep >= 0.08 * variation
    }

    /// Radius at which the angular tooth width equals the space width.
    static func pitchRadius(profile: [Double], rMin: Double, rMax: Double, external: Bool) -> Double {
        guard rMax > rMin else { return rMax }
        let n = profile.count
        func toothFraction(_ rho: Double) -> Double {
            var c = 0
            for r in profile { if external ? (r >= rho) : (r <= rho) { c += 1 } }
            return Double(c) / Double(n)
        }
        // Sweep from the tip side to the root side; find where fraction crosses 0.5
        var prevRho = external ? rMax : rMin
        var prevF = toothFraction(prevRho)
        let steps = 400
        for i in 1...steps {
            let f = Double(i) / Double(steps)
            let rho = external ? rMax - (rMax - rMin) * f : rMin + (rMax - rMin) * f
            let fr = toothFraction(rho)
            if (prevF - 0.5) * (fr - 0.5) <= 0 && prevF != fr {
                let t = (0.5 - prevF) / (fr - prevF)
                return prevRho + (rho - prevRho) * t
            }
            prevRho = rho; prevF = fr
        }
        return (rMin + rMax) / 2
    }

    static func circularSmooth(_ p: [Double], radius: Int) -> [Double] {
        let n = p.count
        guard radius > 0 else { return p }
        var out = [Double](repeating: 0, count: n)
        for i in 0..<n {
            var s = 0.0
            for d in -radius...radius { s += p[((i + d) % n + n) % n] }
            out[i] = s / Double(2 * radius + 1)
        }
        return out
    }

    /// Count significant extrema by topographic prominence on a circular signal.
    static func countExtrema(_ p: [Double], prominence: Double, maxima: Bool) -> Int {
        let n = p.count
        guard n > 4, prominence > 0 else { return 0 }
        let s = maxima ? p : p.map { -$0 }
        var count = 0
        var i = 0
        while i < n {
            // plateau-aware local maximum
            if s[i] > s[(i + n - 1) % n] {
                var j = i
                while s[(j + 1) % n] == s[i] && (j + 1) % n != i { j = (j + 1) % n }
                if s[(j + 1) % n] < s[i] {
                    // prominence: descend both ways until a higher point
                    func drop(_ dir: Int, from start: Int) -> Double {
                        var m = s[start]
                        var k = start
                        for _ in 0..<n {
                            k = (k + dir + n) % n
                            if s[k] > s[start] { break }
                            m = Swift.min(m, s[k])
                        }
                        return s[start] - m
                    }
                    let prom = Swift.min(drop(1, from: i), drop(-1, from: j))
                    if prom >= prominence { count += 1 }
                }
                i = j + 1
            } else {
                i += 1
            }
        }
        return count
    }

    // MARK: Map assembly

    static func median(_ xs: [Double]) -> Double {
        guard !xs.isEmpty else { return 0 }
        let s = xs.sorted()
        return s.count % 2 == 1 ? s[s.count / 2] : 0.5 * (s[s.count / 2 - 1] + s[s.count / 2])
    }

    static func buildMap(slices: [CTSliceFeature], axis: CTAxis, center: SIMD2<Double>, step: Double, minToothHeight: Double, preferredStation: Double? = nil) -> CTSplineMap {
        // Regions of consecutive slices with the same kind (splines also same tooth count)
        var regions: [CTAxialRegion] = []
        var i = 0
        while i < slices.count {
            let k = slices[i].kind
            var j = i
            while j + 1 < slices.count && slices[j + 1].kind == k &&
                    (!k.isSpline || slices[j + 1].analysis?.toothCount == slices[i].analysis?.toothCount) { j += 1 }
            let group = Array(slices[i...j])
            let an = group.compactMap { $0.analysis }
            // Region boundaries halfway to the neighbouring slice
            let startS = slices[i].station - (i > 0 ? (slices[i].station - slices[i - 1].station) / 2 : 0)
            let endS = slices[j].station + (j + 1 < slices.count ? (slices[j + 1].station - slices[j].station) / 2 : 0)
            regions.append(CTAxialRegion(kind: k, startStation: startS, endStation: endS,
                                         toothCount: an.first?.toothCount ?? 0,
                                         majorDiameter: median(an.map { $0.majorDiameter }),
                                         minorDiameter: median(an.map { $0.minorDiameter }),
                                         pitchDiameter: median(an.map { $0.pitchDiameter }),
                                         meanDiameter: median(an.map { $0.meanDiameter }),
                                         toothRadialHeight: median(an.map { $0.toothRadialHeight }),
                                         sliceCount: group.count))
            i = j + 1
        }

        // Dominant spline region: longest span among spline regions
        // Ignore isolated single-slice periodic artefacts: a spline must persist axially.
        let splineRegions = regions.filter { $0.kind.isSpline && $0.sliceCount >= 3 && $0.length >= 1.5 }
        var splineRegionsNear = splineRegions
        var dominant = splineRegionsNear.max { $0.length < $1.length }
        if let pref = preferredStation {
            // Coupler analysis: only splines near the mating face belong to the shaft/input coupling.
            let window = Swift.max(150.0, 0.35 * ((slices.last?.station ?? 0) - (slices.first?.station ?? 0)))
            splineRegionsNear = splineRegions.filter { r in
                let d = pref < r.startStation ? r.startStation - pref : (pref > r.endStation ? pref - r.endStation : 0)
                return d <= window
            }
        }
        if preferredStation != nil {
            dominant = splineRegionsNear.isEmpty ? nil : splineRegionsNear.max { $0.length < $1.length }
        }
        if let pref = preferredStation, !splineRegionsNear.isEmpty {
            // Prefer the spline nearest the mating end (coupler analysis).
            dominant = splineRegionsNear.min { a, b in
                func dist(_ r: CTAxialRegion) -> Double {
                    if pref < r.startStation { return r.startStation - pref }
                    if pref > r.endStation { return pref - r.endStation }
                    return 0
                }
                let da = dist(a), db = dist(b)
                if abs(da - db) > 1e-9 { return da < db }
                return a.length > b.length
            }
        }

        var engStart: Double? = nil, engEnd: Double? = nil
        if let d = dominant {
            let idx = slices.indices.filter { slices[$0].station >= d.startStation - 1e-9 && slices[$0].station <= d.endStation + 1e-9 && slices[$0].kind.isSpline }
            if let first = idx.first, let last = idx.last {
                let fullHeight = median(idx.compactMap { slices[$0].analysis?.toothRadialHeight })
                let thr = Swift.max(minToothHeight, 0.5 * fullHeight)
                func height(_ s: CTSliceFeature) -> Double {
                    guard let a = s.analysis else { return 0 }
                    return a.kind.isSpline ? a.toothRadialHeight : 0
                }
                // start
                if first > 0 {
                    let h0 = height(slices[first - 1]), h1 = height(slices[first])
                    let s0 = slices[first - 1].station, s1 = slices[first].station
                    if h1 > h0 && thr >= h0 && thr <= h1 {
                        engStart = s0 + (s1 - s0) * (thr - h0) / (h1 - h0)
                    } else { engStart = s1 }
                } else { engStart = slices[first].station }
                if last + 1 < slices.count {
                    let h0 = height(slices[last]), h1 = height(slices[last + 1])
                    let s0 = slices[last].station, s1 = slices[last + 1].station
                    if h0 > h1 && thr <= h0 && thr >= h1 {
                        engEnd = s0 + (s1 - s0) * (h0 - thr) / (h0 - h1)
                    } else { engEnd = s0 }
                } else { engEnd = slices[last].station }
            }
        }

        let present = slices.filter { $0.kind != .none }
        var summary = ""
        if let d = dominant {
            summary = "\(d.kind.rawValue) N=\(d.toothCount) major ⌀\(fmt(d.majorDiameter)) minor ⌀\(fmt(d.minorDiameter)) pitch ⌀\(fmt(d.pitchDiameter)) tooth height \(fmt(d.toothRadialHeight)) mm"
            if let a = engStart, let b = engEnd { summary += ", engagement \(fmt(a))..\(fmt(b)) (\(fmt(b - a)) mm)" }
        } else if let k = regions.filter({ $0.kind.isKeyed }).max(by: { $0.length < $1.length }) {
            summary = "no spline detected; keyed \(k.kind.rawValue) major ⌀\(fmt(k.majorDiameter)) root ⌀\(fmt(k.minorDiameter)) from \(fmt(k.startStation)) to \(fmt(k.endStation))"
        } else if let f = present.first?.analysis {
            summary = "no spline detected; central feature \(f.kind.rawValue) ⌀\(fmt(f.meanDiameter))"
        } else {
            summary = "no central shaft/bore feature found around the axis"
        }

        return CTSplineMap(axis: axis, center: center, step: step, slices: slices, regions: regions,
                           splineRegion: dominant, splineKind: dominant?.kind ?? (present.first(where: { !$0.kind.isSpline })?.kind ?? .none),
                           toothCount: dominant?.toothCount ?? 0,
                           majorDiameter: dominant?.majorDiameter ?? 0,
                           minorDiameter: dominant?.minorDiameter ?? 0,
                           pitchDiameter: dominant?.pitchDiameter ?? 0,
                           toothRadialHeight: dominant?.toothRadialHeight ?? 0,
                           engagementStart: engStart, engagementEnd: engEnd,
                           smoothRegions: regions.filter { $0.kind == .smoothShaft || $0.kind == .smoothBore },
                           keyedRegions: regions.filter { $0.kind.isKeyed },
                           featureStart: present.first?.station, featureEnd: present.last?.station,
                           summary: summary)
    }
}

func fmt(_ x: Double, _ digits: Int = 2) -> String {
    String(format: "%." + String(digits) + "f", x)
}
