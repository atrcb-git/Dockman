import CoreGraphics
import ConfigKit

/// Pure, view-free geometry for classic Dock magnification: given a cursor
/// position along the bar's *length* axis and the centers of the icons, it
/// produces a per-icon scale that peaks under the cursor and falls off to 1.0
/// for neighbours outside the influence radius. Kept free of AppKit so the
/// falloff curve can be unit-tested directly (docs/07 Phase 4).
public enum Magnifier {
    /// Default peak scale directly under the cursor (user-tunable per dock).
    public static let maxScale: CGFloat = 1.6
    /// Influence radius as a multiple of the icon stride (icon + gap). Icons
    /// farther than this from the cursor stay at scale 1.0.
    public static let influenceStrides: CGFloat = 2.0

    /// Scale for an icon whose center is `distance` points from the cursor along
    /// the length axis. `stride` is the icon-to-icon spacing (icon + gap);
    /// `maxScale` the peak zoom under the cursor.
    ///
    /// A raised-cosine falloff: smooth at both the peak and the edge of the
    /// influence window, so neighbours ease in rather than stepping.
    public static func scale(distance: CGFloat, stride: CGFloat,
                             maxScale: CGFloat = Magnifier.maxScale) -> CGFloat {
        guard stride > 0, maxScale > 1 else { return 1 }
        let radius = influenceStrides * stride
        let d = abs(distance)
        if d >= radius { return 1 }
        // cos ramps 1→0 over [0, radius]; map onto [maxScale, 1].
        let t = cos((d / radius) * (.pi / 2))   // 1 at center, 0 at edge
        return 1 + (maxScale - 1) * t
    }

    /// Result of a spreading-magnification pass: one scale per arranged view
    /// (1 for non-magnifiable views), and how far the row must shift toward its
    /// leading end so the point under the cursor stays put.
    public struct Layout: Equatable {
        public var scales: [CGFloat]
        /// Total extra length the row gained (sum over icons of iconSize·(s−1)).
        public var totalExtra: CGFloat
        /// The part of `totalExtra` that lies before the cursor.
        public var extraBefore: CGFloat
    }

    /// macOS-style magnification where grown icons push their neighbours apart.
    /// `restLengths` are each arranged view's length along the bar at rest, in
    /// order from the leading end; `cursor` is measured in the same rest
    /// coordinates (0 = leading edge of the first view). `level` (0…1) eases
    /// the whole effect in and out. Only the icon part of a view grows, so each
    /// magnifiable view gains `iconSize·(s−1)`.
    public static func layout(restLengths: [CGFloat], magnifiable: [Bool], spacing: CGFloat,
                              iconSize: CGFloat, cursor: CGFloat, level: CGFloat,
                              maxScale: CGFloat = Magnifier.maxScale) -> Layout {
        let stride = iconSize + spacing
        var scales: [CGFloat] = []
        var total: CGFloat = 0, before: CGFloat = 0, start: CGFloat = 0
        for (i, len) in restLengths.enumerated() {
            var s: CGFloat = 1
            if i < magnifiable.count, magnifiable[i] {
                let peak = scale(distance: cursor - (start + len / 2), stride: stride, maxScale: maxScale)
                s = 1 + (peak - 1) * min(max(level, 0), 1)
            }
            let extra = iconSize * (s - 1)
            total += extra
            // Fraction of this view lying before the cursor keeps the shift continuous.
            let fraction = len > 0 ? min(max((cursor - start) / len, 0), 1) : (cursor >= start ? 1 : 0)
            before += extra * fraction
            scales.append(s)
            start += len + spacing
        }
        return Layout(scales: scales, totalExtra: total, extraBefore: before)
    }

    /// Transparent length to reserve at each end of the window so a spreading
    /// row never runs past it. The raised-cosine window over ±2 strides sums to
    /// at most ~2.6 icons of growth; 3 leaves margin.
    public static func spreadReserve(iconSize: CGFloat, enabled: Bool,
                                     maxScale: CGFloat = Magnifier.maxScale) -> CGFloat {
        guard enabled, maxScale > 1 else { return 0 }
        return ceil(iconSize * (maxScale - 1) * 3)
    }

    /// Extra cross-axis room a magnified bar needs beyond `iconSize` so the
    /// peak icon isn't clipped by the window bounds. Zero when magnification is
    /// off.
    public static func headroom(iconSize: CGFloat, enabled: Bool,
                                maxScale: CGFloat = Magnifier.maxScale) -> CGFloat {
        guard enabled, maxScale > 1 else { return 0 }
        return iconSize * (maxScale - 1)
    }
}
