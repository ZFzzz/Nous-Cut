import Foundation
import CoreMedia

// Compile with the timelineFrameBoundary function from NativeTimeline.swift.
@main
struct NativeFrameBoundaryTest {
    static func main() {
        for (numerator, denominator) in [(24,1),(30000,1001),(60,1),(120,1)] {
            let rate = Double(numerator) / Double(denominator)
            func time(_ frame: Int) -> Double { Double(frame * denominator) / Double(numerator) }
            for frame in 1...100_000 {
                let boundary = time(frame) * rate
                precondition(timelineFrameBoundary(boundary,rule:.down) == Double(frame))
                precondition(timelineFrameBoundary(boundary,rule:.up) == Double(frame))
            }
            for frame in [1,15,31,123,1000] {
                let boundary = Double(frame)
                precondition(timelineFrameBoundary(boundary + 0.001,rule:.down) == boundary)
                precondition(timelineFrameBoundary(boundary + 0.001,rule:.up) == boundary + 1)
                precondition(timelineFrameBoundary(boundary - 0.001,rule:.down) == boundary - 1)
                precondition(timelineFrameBoundary(boundary - 0.001,rule:.up) == boundary)
            }
            // A previous clip ends at frame 31; a next clip starts at frame 15.
            let start = time(31)
            let previous = time(31)
            let maximum = time(100) - 1 / rate
            let snappedStart = min(timelineFrameBoundary(maximum*rate,rule:.down),max(timelineFrameBoundary(previous*rate,rule:.up),(start*rate).rounded()))
            precondition(snappedStart == 31)
            let end = time(10)
            let next = time(15)
            let snappedEnd = min(timelineFrameBoundary(next*rate,rule:.down),max(timelineFrameBoundary((1/rate)*rate,rule:.up),((end+time(5))*rate).rounded()))
            precondition(snappedEnd == 15)
            let total = time(15)
            let maxFrame = Double(Int64.max / Int64(denominator) - 1024)
            let frame = Int64(max(0,min(maxFrame,timelineFrameBoundary(total*rate,rule:.down),(total*rate).rounded())))
            let target = CMTime(value:frame*Int64(denominator),timescale:CMTimeScale(numerator))
            precondition(frame == 15 && target.value == Int64(15*denominator) && target.timescale == numerator)
            let unbounded = Double.greatestFiniteMagnitude * rate
            precondition(timelineFrameBoundary(unbounded,rule:.down) >= 15)
            print("\(numerator)/\(denominator) passed 100000 exact boundaries, subframes, trim and seek scenarios")
        }
        precondition(timelineFrameBoundary(.infinity,rule:.down) == .infinity)
        precondition(timelineFrameBoundary(-.infinity,rule:.up) == -.infinity)
        precondition(timelineFrameBoundary(.nan,rule:.down).isNaN)
        print("Nonfinite and unbounded neighbor cases passed")
    }
}
