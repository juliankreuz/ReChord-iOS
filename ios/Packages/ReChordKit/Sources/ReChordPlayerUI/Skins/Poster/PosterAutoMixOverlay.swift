// ReChordPlayerUI — Poster skin curved rim AutoMix transition marker & blend overlay (Android v1.32.4 parity).
// Licensed under GNU GPL-3.0-or-later (see LICENSE and NOTICE).

import ReChordCore
import ReChordSkinMath
import SwiftUI

/// Renders a subtle monochrome mix-out marker along the Poster curved seek rim and a gentle
/// luminous transition sheen across the rim while an AutoMix blend is actively running.
struct PosterAutoMixOverlay: View {
    let rim: PosterRimGeometry
    let arcStart: Double
    let arcEnd: Double
    let durationSeconds: Double
    let upcomingSummary: AutomixUpcomingSummary?
    let liveStatus: AutomixLiveStatus?
    let reduceAnimation: Bool

    var body: some View {
        Canvas { ctx, _ in
            guard durationSeconds > 8.0 else { return }

            // 1. Subtle mix-out tick on the curved seek rim when an AutoMix handoff is planned.
            if let summary = upcomingSummary, summary.outgoingMixOutSeconds > 0, summary.outgoingMixOutSeconds < durationSeconds {
                let frac = min(1.0, max(0.0, summary.outgoingMixOutSeconds / durationSeconds))
                let t = arcStart + (arcEnd - arcStart) * frac
                let pt = rim.seekPoint(at: t)
                let normal = rim.outwardNormal(at: t)
                let p0 = CGPoint(x: pt.x - normal.x * 4.5, y: pt.y - normal.y * 4.5)
                let p1 = CGPoint(x: pt.x + normal.x * 4.5, y: pt.y + normal.y * 4.5)
                var tick = Path()
                tick.move(to: p0)
                tick.addLine(to: p1)
                ctx.stroke(
                    tick,
                    with: .color(.white.opacity(liveStatus != nil ? 0.92 : 0.56)),
                    style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
                )
            }

            // 2. Active AutoMix luminous arc highlight along the remaining fade-out tail.
            if let live = liveStatus {
                let progress = min(1.0, max(0.0, live.progress))
                let startFrac: Double
                if let summary = upcomingSummary, summary.outgoingMixOutSeconds > 0 {
                    startFrac = min(1.0, max(0.0, summary.outgoingMixOutSeconds / durationSeconds))
                } else {
                    startFrac = max(0.0, 1.0 - 8.0 / durationSeconds)
                }
                let tStart = arcStart + (arcEnd - arcStart) * startFrac
                let tEnd = arcEnd
                if tEnd > tStart + 0.005 {
                    let segments = 20
                    var arcPath = Path()
                    for i in 0...segments {
                        let s = Double(i) / Double(segments)
                        let pt = rim.seekPoint(at: tStart + (tEnd - tStart) * s)
                        let cgPt = CGPoint(x: pt.x, y: pt.y)
                        if i == 0 {
                            arcPath.move(to: cgPt)
                        } else {
                            arcPath.addLine(to: cgPt)
                        }
                    }
                    let intensity = reduceAnimation ? 0.55 : (0.45 + 0.45 * sin(progress * .pi))
                    ctx.stroke(
                        arcPath,
                        with: .color(.white.opacity(intensity)),
                        style: StrokeStyle(lineWidth: 3.5, lineCap: .round)
                    )
                }
            }
        }
        .allowsHitTesting(false)
    }
}
