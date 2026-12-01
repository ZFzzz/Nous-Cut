import Foundation

// Compile with NativeTimelineActions.swift, without the iOS view layer.
typealias JSON = [String:Any]
func text(_ value: Any?) -> String { value as? String ?? "" }
func number(_ value: Any?,_ fallback: Double = 0) -> Double { (value as? NSNumber)?.doubleValue ?? fallback }

@main
struct NativeTimelineActionsTest {
    static func main() {
        let lane: [JSON] = [
            ["id":"a","trackId":"main","start":0.0,"duration":2.0],
            ["id":"b","trackId":"main","start":2.0,"duration":3.0],
            ["id":"c","trackId":"main","start":5.0,"duration":1.0]
        ]
        let reordered = NativeTimelineActions.drop(clipID:"a",trackID:"main",start:4,anchor:5,clips:lane)!
        precondition(reordered.command == "concat_edit_moveClips")
        let moves = reordered.arguments["moves"] as! [JSON]
        precondition(moves.map { text($0["clipId"]) } == ["b","a","c"])
        precondition(moves.map { number($0["start"]) } == [0,3,5])
        precondition(reordered.start == 3)

        let toEnd = NativeTimelineActions.drop(clipID:"a",trackID:"main",start:5,anchor:6,clips:lane)!
        let endMoves = toEnd.arguments["moves"] as! [JSON]
        precondition(endMoves.map { text($0["clipId"]) } == ["b","c","a"])
        precondition(endMoves.map { number($0["start"]) } == [0,3,4])

        var crossLane = lane
        crossLane[0]["trackId"] = "other"
        let inserted = NativeTimelineActions.drop(clipID:"a",trackID:"main",start:4,anchor:5,clips:crossLane)!
        let crossMoves = inserted.arguments["moves"] as! [JSON]
        precondition(crossMoves.map { text($0["clipId"]) } == ["a","c"])
        precondition(crossMoves.map { number($0["start"]) } == [5,7])
        precondition(crossMoves.allSatisfy { text($0["trackId"]) == "main" })

        let newTrack = NativeTimelineActions.drop(clipID:"b",trackID:nil,start:2,anchor:3,clips:lane)!
        precondition(newTrack.command == "concat_edit_moveClipsToNewTrack")
        precondition(newTrack.arguments["bottom"] as? Bool == false)
        let newMoves = newTrack.arguments["moves"] as! [JSON]
        precondition(newMoves.count == 1 && text(newMoves[0]["clipId"]) == "b")
        precondition(number(newMoves[0]["start"]) == 2)
        precondition(NativeTimelineActions.drop(clipID:"a",trackID:"main",start:0,anchor:1,clips:lane) == nil)
        precondition(NativeTimelineActions.drop(clipID:"missing",trackID:nil,start:0,anchor:0,clips:lane) == nil)
        precondition(NativeTimelineActions.drop(clipID:"a",trackID:nil,start:.nan,anchor:0,clips:lane) == nil)
        print("NativeTimelineActions passed same-track ordering, cross-track insertion, new-track and invalid drop regressions")
    }
}
