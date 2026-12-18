import Foundation

nonisolated struct CircleFitResult: Sendable {
    var center: SIMD2<Double>
    var radius: Double
    var rmsResidual: Double
}

/// Least-squares circle fit (Kåsa method). Used for pixel-to-mm scaling
/// (§5.6): the ankle traces a circle whose radius equals the crank length.
nonisolated enum CircleFit {
    static func fit(_ points: [SIMD2<Double>]) -> CircleFitResult? {
        guard points.count >= 8 else { return nil }

        // Minimize Σ (x² + y² + D·x + E·y + F)² — linear in (D, E, F).
        var sxx = 0.0, sxy = 0.0, syy = 0.0, sx = 0.0, sy = 0.0
        var sxz = 0.0, syz = 0.0, sz = 0.0
        let n = Double(points.count)
        for p in points {
            let z = -(p.x * p.x + p.y * p.y)
            sxx += p.x * p.x
            sxy += p.x * p.y
            syy += p.y * p.y
            sx += p.x
            sy += p.y
            sxz += p.x * z
            syz += p.y * z
            sz += z
        }
        let matrix = [
            [sxx, sxy, sx],
            [sxy, syy, sy],
            [sx, sy, n],
        ]
        guard let solution = solve3x3(matrix, [sxz, syz, sz]) else { return nil }
        let d = solution[0]
        let e = solution[1]
        let f = solution[2]

        let center = SIMD2(-d / 2, -e / 2)
        let radiusSquared = center.x * center.x + center.y * center.y - f
        guard radiusSquared > 0 else { return nil }
        let radius = sqrt(radiusSquared)

        var sumSq = 0.0
        for p in points {
            let dist = (p - center)
            let r = sqrt(dist.x * dist.x + dist.y * dist.y)
            sumSq += (r - radius) * (r - radius)
        }
        let rms = sqrt(sumSq / n)
        return CircleFitResult(center: center, radius: radius, rmsResidual: rms)
    }

    /// Gaussian elimination with partial pivoting for a 3×3 system.
    static func solve3x3(_ matrix: [[Double]], _ rhs: [Double]) -> [Double]? {
        var a = matrix
        var b = rhs
        let n = 3
        for col in 0..<n {
            var pivot = col
            for row in (col + 1)..<n where abs(a[row][col]) > abs(a[pivot][col]) {
                pivot = row
            }
            guard abs(a[pivot][col]) > 1e-12 else { return nil }
            if pivot != col {
                a.swapAt(pivot, col)
                b.swapAt(pivot, col)
            }
            for row in (col + 1)..<n {
                let factor = a[row][col] / a[col][col]
                for k in col..<n { a[row][k] -= factor * a[col][k] }
                b[row] -= factor * b[col]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for row in stride(from: n - 1, through: 0, by: -1) {
            var sum = b[row]
            for k in (row + 1)..<n { sum -= a[row][k] * x[k] }
            x[row] = sum / a[row][row]
        }
        return x
    }
}
