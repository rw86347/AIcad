import Foundation
import simd

/// One matched pair of laser dots sharing a label across two different parts.
struct PinPairMatch: Equatable, Identifiable {
    var id: String { label.lowercased() }
    let label: String
    let sourcePin: PinPoint
    let targetPin: PinPoint
}

/// Candidate part-to-part alignment discovered from shared laser-dot labels.
struct PairedPartAlignmentCandidate: Equatable, Identifiable {
    var id: String { "\(movingPartID)->\(fixedPartID)" }
    let movingPartID: String
    let movingPartName: String
    let fixedPartID: String
    let fixedPartName: String
    let pairs: [PinPairMatch]

    /// True when >= 2 pairs exist and the source/target spans differ by more than 1.5%.
    var suggestedMatchScale: Bool {
        guard pairs.count >= 2 else { return false }
        let sSpan = Self.span(pairs.map { SIMD3($0.sourcePin.x, $0.sourcePin.y, $0.sourcePin.z) })
        let tSpan = Self.span(pairs.map { SIMD3($0.targetPin.x, $0.targetPin.y, $0.targetPin.z) })
        guard sSpan > 1e-6, tSpan > 1e-6 else { return false }
        return abs((tSpan / sSpan) - 1.0) > 0.015
    }

    private static func span(_ pts: [SIMD3<Double>]) -> Double {
        guard pts.count >= 2 else { return 0 }
        let mean = pts.reduce(.zero, +) / Double(pts.count)
        return sqrt(pts.reduce(0.0) { $0 + simd_length_squared($1 - mean) })
    }
}

/// Solved 3D rigid or similarity alignment transform from paired laser dots.
struct PairedAlignmentResult: Equatable {
    let matrix: Affine4
    let scale: Double
    let rmsErrorMm: Double
    let maxErrorMm: Double
    let pairCount: Int
    /// Determinant of the pure rotation component (always +1, never a reflection).
    let determinant: Double
}

enum PairedDotAlignment {
    /// A laser-dot label discovered in either another tab or the active tab.
    struct TabPinLabel: Equatable, Identifiable {
        var id: String { "\(tabName)|\(label.lowercased())" }
        let label: String
        let color: String
        let tabName: String
        let isCurrentTab: Bool
    }

    /// Collects laser-dot labels across ALL tabs in the project (other tabs first, then the active tab).
    static func allTabLabels(
        activePins: [PinPoint],
        pending: PinPoint? = nil,
        activeTabID: UUID,
        activeTabName: String,
        tabs: [ProjectTab]
    ) -> [TabPinLabel] {
        var out: [TabPinLabel] = []
        var seenPerTab: Set<String> = []

        func add(_ pin: PinPoint, tabName: String, isCurrentTab: Bool) {
            let trimmed = pin.normalizedLabel
            guard !trimmed.isEmpty else { return }
            let key = "\(tabName.lowercased())|\(trimmed.lowercased())"
            if seenPerTab.insert(key).inserted {
                out.append(TabPinLabel(label: trimmed, color: pin.color, tabName: tabName, isCurrentTab: isCurrentTab))
            }
        }

        for tab in tabs where tab.id != activeTabID {
            for pin in tab.pins {
                add(pin, tabName: tab.name, isCurrentTab: false)
            }
        }
        for pin in activePins {
            add(pin, tabName: activeTabName, isCurrentTab: true)
        }
        if let pending {
            add(pending, tabName: activeTabName, isCurrentTab: true)
        }
        return out
    }

    /// Unique trimmed labels across all supplied pins (preserving first-seen casing).
    static func existingLabels(in pins: [PinPoint], pending: PinPoint? = nil) -> [String] {
        var seen: Set<String> = []
        var out: [String] = []
        func add(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted { out.append(trimmed) }
        }
        for p in pins { add(p.label) }
        if let pending { add(pending.label) }
        return out
    }

    /// Suggested label chips: all existing labels first, then quick defaults A, B, C if not already present.
    static func suggestedLabels(in pins: [PinPoint], pending: PinPoint? = nil) -> [String] {
        var out = existingLabels(in: pins, pending: pending)
        let existingKeys = Set(out.map { $0.lowercased() })
        for quick in ["A", "B", "C"] where !existingKeys.contains(quick.lowercased()) {
            out.append(quick)
        }
        return out
    }

    /// Finds matching pairs between `movingPartID` and `fixedPartID` by case-insensitive trimmed label.
    /// If multiple dots share a label on the same part, the most recently added dot wins.
    static func findPairs(pins: [PinPoint], movingPartID: String, fixedPartID: String) -> [PinPairMatch] {
        guard movingPartID != fixedPartID else { return [] }
        var sourceByKey: [String: PinPoint] = [:]
        var targetByKey: [String: PinPoint] = [:]
        var order: [String] = []
        var seenOrder: Set<String> = []

        for pin in pins {
            let key = pin.normalizedLabel.lowercased()
            guard !key.isEmpty, let pid = pin.partID else { continue }
            if pid == movingPartID {
                sourceByKey[key] = pin
            } else if pid == fixedPartID {
                targetByKey[key] = pin
            }
            if seenOrder.insert(key).inserted { order.append(key) }
        }

        var matches: [PinPairMatch] = []
        for key in order {
            if let s = sourceByKey[key], let t = targetByKey[key] {
                matches.append(PinPairMatch(label: s.normalizedLabel, sourcePin: s, targetPin: t))
            }
        }
        return matches
    }

    /// Detects all part pairs that share >= 1 laser-dot label, prioritizing `preferredMovingPartID` as the moving part.
    static func detectCandidates(
        pins: [PinPoint],
        parts: [ViewportPart],
        preferredMovingPartID: String?
    ) -> [PairedPartAlignmentCandidate] {
        // Collect all part IDs present in pins (with fallback names from pins if parts list is empty).
        var partNames: [String: String] = [:]
        var orderedPartIDs: [String] = []
        for p in parts {
            partNames[p.id] = p.name
            if !orderedPartIDs.contains(p.id) { orderedPartIDs.append(p.id) }
        }
        for pin in pins {
            guard let pid = pin.partID else { continue }
            if partNames[pid] == nil { partNames[pid] = pin.partName ?? pid }
            if !orderedPartIDs.contains(pid) { orderedPartIDs.append(pid) }
        }

        var candidates: [PairedPartAlignmentCandidate] = []
        for i in 0..<orderedPartIDs.count {
            for j in (i + 1)..<orderedPartIDs.count {
                let a = orderedPartIDs[i]
                let b = orderedPartIDs[j]
                let pairsAB = findPairs(pins: pins, movingPartID: a, fixedPartID: b)
                guard !pairsAB.isEmpty else { continue }
                // Decide default direction: if preferredMovingPartID is one of them, move that one;
                // otherwise move the later part (e.g. newly added bellhousing onto transmission).
                let moveID: String
                let fixID: String
                if preferredMovingPartID == a {
                    moveID = a; fixID = b
                } else if preferredMovingPartID == b {
                    moveID = b; fixID = a
                } else {
                    moveID = b; fixID = a
                }
                let pairs = moveID == a ? pairsAB : findPairs(pins: pins, movingPartID: moveID, fixedPartID: fixID)
                candidates.append(PairedPartAlignmentCandidate(
                    movingPartID: moveID,
                    movingPartName: partNames[moveID] ?? moveID,
                    fixedPartID: fixID,
                    fixedPartName: partNames[fixID] ?? fixID,
                    pairs: pairs
                ))
            }
        }
        candidates.sort { lhs, rhs in
            let lPref = lhs.movingPartID == preferredMovingPartID ? 1 : 0
            let rPref = rhs.movingPartID == preferredMovingPartID ? 1 : 0
            if lPref != rPref { return lPref > rPref }
            return lhs.pairs.count > rhs.pairs.count
        }
        return candidates
    }

    /// Exact rigid (matchScale == false) or similarity (matchScale == true) alignment solver.
    /// - 1 pair: exact translation
    /// - 2 pairs: exact axis alignment + optional uniform scale + translation
    /// - 3+ pairs: exact Kabsch / Umeyama Procrustes SVD with det(R) == +1 (never reflects)
    static func solve(
        source: [SIMD3<Double>],
        target: [SIMD3<Double>],
        matchScale: Bool
    ) -> PairedAlignmentResult? {
        let n = source.count
        guard n >= 1, n == target.count else { return nil }

        // 1 pair: exact translation
        if n == 1 {
            let d = target[0] - source[0]
            let m = Affine4.translation(d.x, d.y, d.z)
            return PairedAlignmentResult(matrix: m, scale: 1.0, rmsErrorMm: 0, maxErrorMm: 0, pairCount: 1, determinant: 1.0)
        }

        // 2 pairs: exact vector alignment
        if n == 2 {
            let u = source[1] - source[0]
            let v = target[1] - target[0]
            let lu = simd_length(u)
            let lv = simd_length(v)
            let muP = (source[0] + source[1]) * 0.5
            let muQ = (target[0] + target[1]) * 0.5
            guard lu > 1e-9, lv > 1e-9 else {
                let d = muQ - muP
                return makeResult(R: matrix_identity_double3x3, scale: 1.0, t: d, source: source, target: target)
            }
            let s = matchScale ? min(1000.0, max(0.001, lv / lu)) : 1.0
            let R = shortestArcRotation(from: u / lu, to: v / lv)
            let t = muQ - s * (R * muP)
            return makeResult(R: R, scale: s, t: t, source: source, target: target)
        }

        // 3+ pairs: Kabsch / Umeyama Procrustes
        let invN = 1.0 / Double(n)
        let muP = source.reduce(.zero, +) * invN
        let muQ = target.reduce(.zero, +) * invN

        var varX = 0.0
        var c0 = SIMD3<Double>.zero
        var c1 = SIMD3<Double>.zero
        var c2 = SIMD3<Double>.zero
        // C = sum_i (Y_i * X_i^T), stored by columns (c0, c1, c2)
        for i in 0..<n {
            let x = source[i] - muP
            let y = target[i] - muQ
            varX += simd_length_squared(x)
            c0 += y * x.x
            c1 += y * x.y
            c2 += y * x.z
        }
        guard varX > 1e-12 else {
            let d = muQ - muP
            return makeResult(R: matrix_identity_double3x3, scale: 1.0, t: d, source: source, target: target)
        }

        let C = simd_double3x3(columns: (c0, c1, c2))
        let CtC = C.transpose * C
        var (eigenvalues, V) = symmetricJacobi3x3(CtC)

        // Ensure V is right-handed (det(V) = +1)
        if simd_determinant(V) < 0 {
            V = simd_double3x3(columns: (V.columns.0, V.columns.1, -V.columns.2))
        }

        let s0 = sqrt(max(0.0, eigenvalues.x))
        let s1 = sqrt(max(0.0, eigenvalues.y))
        let s2 = sqrt(max(0.0, eigenvalues.z))

        guard s0 > 1e-12 else {
            let d = muQ - muP
            return makeResult(R: matrix_identity_double3x3, scale: 1.0, t: d, source: source, target: target)
        }

        let u0 = simd_normalize(C * V.columns.0)
        let u1: SIMD3<Double>
        if s1 > 1e-12 {
            let raw1 = (C * V.columns.1) / s1
            let orth1 = raw1 - simd_dot(raw1, u0) * u0
            u1 = simd_length(orth1) > 1e-12 ? simd_normalize(orth1) : anyOrthogonal(to: u0)
        } else {
            u1 = anyOrthogonal(to: u0)
        }

        let u2: SIMD3<Double>
        let dSign: Double
        if s2 > 1e-10 {
            let raw2 = (C * V.columns.2) / s2
            let orth2 = raw2 - simd_dot(raw2, u0) * u0 - simd_dot(raw2, u1) * u1
            let candidateU2 = simd_length(orth2) > 1e-12 ? simd_normalize(orth2) : simd_cross(u0, u1)
            let Uraw = simd_double3x3(columns: (u0, u1, candidateU2))
            if simd_determinant(Uraw) < 0 {
                // Reflection guard: flip u2 so det(R) = det(U) * det(V) = +1
                u2 = -candidateU2
                dSign = -1.0
            } else {
                u2 = candidateU2
                dSign = 1.0
            }
        } else {
            // Coplanar / rank-2 (e.g. 3 bolt holes on a flat flange):
            // right-handed completion uniquely determines the exact 3D rotation!
            u2 = simd_cross(u0, u1)
            dSign = 1.0
        }

        let U = simd_double3x3(columns: (u0, u1, u2))
        let R = U * V.transpose
        let scale: Double
        if matchScale {
            let traceD = s0 + s1 + dSign * s2
            scale = min(1000.0, max(0.001, traceD / varX))
        } else {
            scale = 1.0
        }
        let t = muQ - scale * (R * muP)
        return makeResult(R: R, scale: scale, t: t, source: source, target: target)
    }

    private static func makeResult(
        R: simd_double3x3,
        scale: Double,
        t: SIMD3<Double>,
        source: [SIMD3<Double>],
        target: [SIMD3<Double>]
    ) -> PairedAlignmentResult {
        let sR = R * scale
        // Affine4 is row-major; simd_double3x3 is column-major.
        let m: [Double] = [
            sR.columns.0.x, sR.columns.1.x, sR.columns.2.x, t.x,
            sR.columns.0.y, sR.columns.1.y, sR.columns.2.y, t.y,
            sR.columns.0.z, sR.columns.1.z, sR.columns.2.z, t.z,
            0, 0, 0, 1
        ]
        let affine = Affine4(m: m)
        var sumSq = 0.0
        var maxErr = 0.0
        for i in 0..<source.count {
            let err = simd_length(affine.apply(source[i]) - target[i])
            sumSq += err * err
            if err > maxErr { maxErr = err }
        }
        let rms = sqrt(sumSq / Double(source.count))
        return PairedAlignmentResult(
            matrix: affine,
            scale: scale,
            rmsErrorMm: rms,
            maxErrorMm: maxErr,
            pairCount: source.count,
            determinant: simd_determinant(R)
        )
    }

    /// Shortest-arc 3D rotation matrix mapping unit vector `a` to unit vector `b` with det == +1.
    private static func shortestArcRotation(from a: SIMD3<Double>, to b: SIMD3<Double>) -> simd_double3x3 {
        let dot = max(-1.0, min(1.0, simd_dot(a, b)))
        if dot > 1.0 - 1e-12 {
            return matrix_identity_double3x3
        }
        if dot < -1.0 + 1e-12 {
            let axis = anyOrthogonal(to: a)
            return rotationMatrix(axis: axis, angle: .pi)
        }
        let axis = simd_normalize(simd_cross(a, b))
        return rotationMatrix(axis: axis, angle: acos(dot))
    }

    private static func rotationMatrix(axis u: SIMD3<Double>, angle: Double) -> simd_double3x3 {
        let c = cos(angle)
        let s = sin(angle)
        let t = 1.0 - c
        return simd_double3x3(columns: (
            SIMD3(t * u.x * u.x + c,       t * u.x * u.y + s * u.z, t * u.x * u.z - s * u.y),
            SIMD3(t * u.x * u.y - s * u.z, t * u.y * u.y + c,       t * u.y * u.z + s * u.x),
            SIMD3(t * u.x * u.z + s * u.y, t * u.y * u.z - s * u.x, t * u.z * u.z + c)
        ))
    }

    private static func anyOrthogonal(to v: SIMD3<Double>) -> SIMD3<Double> {
        let helper = abs(v.z) < 0.9 ? SIMD3<Double>(0, 0, 1) : SIMD3<Double>(1, 0, 0)
        return simd_normalize(simd_cross(v, helper))
    }

    /// Exact Jacobi eigendecomposition of a 3x3 symmetric matrix, sorted descending by eigenvalue.
    private static func symmetricJacobi3x3(_ input: simd_double3x3) -> (SIMD3<Double>, simd_double3x3) {
        var a = [
            [input.columns.0.x, input.columns.1.x, input.columns.2.x],
            [input.columns.0.y, input.columns.1.y, input.columns.2.y],
            [input.columns.0.z, input.columns.1.z, input.columns.2.z]
        ]
        var v = [
            [1.0, 0.0, 0.0],
            [0.0, 1.0, 0.0],
            [0.0, 0.0, 1.0]
        ]
        let pairs = [(0, 1), (0, 2), (1, 2)]
        for _ in 0..<24 {
            var maxOff = 0.0
            for (p, q) in pairs { maxOff = max(maxOff, abs(a[p][q])) }
            if maxOff < 1e-14 { break }
            for (p, q) in pairs {
                let apq = a[p][q]
                if abs(apq) < 1e-15 { continue }
                let tau = (a[q][q] - a[p][p]) / (2.0 * apq)
                let t = tau >= 0 ? 1.0 / (tau + sqrt(1.0 + tau * tau)) : -1.0 / (-tau + sqrt(1.0 + tau * tau))
                let c = 1.0 / sqrt(1.0 + t * t)
                let s = t * c

                let app = a[p][p]
                let aqq = a[q][q]
                a[p][p] = app - t * apq
                a[q][q] = aqq + t * apq
                a[p][q] = 0.0
                a[q][p] = 0.0
                for r in 0..<3 where r != p && r != q {
                    let arp = a[r][p]
                    let arq = a[r][q]
                    a[r][p] = c * arp - s * arq
                    a[p][r] = a[r][p]
                    a[r][q] = s * arp + c * arq
                    a[q][r] = a[r][q]
                }
                for r in 0..<3 {
                    let vrp = v[r][p]
                    let vrq = v[r][q]
                    v[r][p] = c * vrp - s * vrq
                    v[r][q] = s * vrp + c * vrq
                }
            }
        }
        let idx = [0, 1, 2].sorted { a[$0][$0] > a[$1][$1] }
        let vals = SIMD3<Double>(a[idx[0]][idx[0]], a[idx[1]][idx[1]], a[idx[2]][idx[2]])
        let vecs = simd_double3x3(columns: (
            SIMD3<Double>(v[0][idx[0]], v[1][idx[0]], v[2][idx[0]]),
            SIMD3<Double>(v[0][idx[1]], v[1][idx[1]], v[2][idx[1]]),
            SIMD3<Double>(v[0][idx[2]], v[1][idx[2]], v[2][idx[2]])
        ))
        return (vals, vecs)
    }
}

/// Pure, testable math for viewport mouse-grab dragging of laser dots and selected parts.
enum ViewportDragMath {
    /// Projects a raw 3D OpenSCAD drag delta onto the active laser-dot axis lock.
    static func pinDragPosition(origin: SIMD3<Double>, rawDelta: SIMD3<Double>, axisLock: PinAxisLock) -> SIMD3<Double> {
        let filtered = axisLock.filter(dx: rawDelta.x, dy: rawDelta.y, dz: rawDelta.z)
        return origin + filtered
    }

    /// Computes a plane normal that contains the locked axis and faces the camera as squarely as possible.
    static func axisDragPlaneNormal(axisLock: PinAxisLock, viewDirection: SIMD3<Double>) -> SIMD3<Double> {
        let axis: SIMD3<Double>
        switch axisLock {
        case .x: axis = SIMD3(1, 0, 0)
        case .y: axis = SIMD3(0, 1, 0)
        case .z: axis = SIMD3(0, 0, 1)
        case .free:
            let len = simd_length(viewDirection)
            return len > 1e-9 ? viewDirection / len : SIMD3(0, 0, 1)
        }
        let perp = viewDirection - simd_dot(viewDirection, axis) * axis
        if simd_length(perp) > 1e-6 {
            return simd_normalize(perp)
        }
        let fallback = abs(axis.z) < 0.9 ? SIMD3<Double>(0, 0, 1) : SIMD3<Double>(1, 0, 0)
        return simd_normalize(simd_cross(axis, fallback))
    }

    /// Maps a 2D mouse drag delta (points, +X right, +Y up) to an updated PartTransformOverride for Rotate/Resize.
    static func applyPartGrab(
        base: PartTransformOverride,
        mode: PartTransformMode,
        axis: PartAxis,
        screenDeltaX dx: Double,
        screenDeltaY dy: Double,
        worldDelta: SIMD3<Double> = .zero,
        degreesPerPoint: Double = 0.5
    ) -> PartTransformOverride {
        var out = base
        switch mode {
        case .slide:
            switch axis {
            case .free:
                out.dx += worldDelta.x
                out.dy += worldDelta.y
                out.dz += worldDelta.z
            case .x:
                out.dx += worldDelta.x
            case .y:
                out.dy += worldDelta.y
            case .z:
                out.dz += worldDelta.z
            }
        case .rotate:
            let angle = (dx + dy * 0.5) * degreesPerPoint
            switch axis {
            case .x:
                out.rx += angle
            case .y:
                out.ry += angle
            case .z:
                out.rz += angle
            case .free:
                out.rz += dx * degreesPerPoint
                out.rx -= dy * degreesPerPoint
            }
        case .resize:
            let factor = exp((dx + dy) * 0.005)
            out.scale = min(1000.0, max(0.001, base.scale * factor))
        }
        return out
    }

    /// True if a mouse click on `hitPartID` should grab the selected part (vs passing through to camera orbit).
    static func shouldGrabSelectedPart(
        selectedPartID: String?,
        hitPartID: String?,
        isPinModeActive: Bool,
        isOverlayMoveMode: Bool
    ) -> Bool {
        guard !isPinModeActive, !isOverlayMoveMode else { return false }
        guard let selectedPartID, let hitPartID else { return false }
        return selectedPartID == hitPartID
    }
}
