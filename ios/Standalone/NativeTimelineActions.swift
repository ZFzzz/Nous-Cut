import Foundation

struct NativeTimelineMove {
    let command: String
    let arguments: JSON
    let start: Double
}

enum NativeTimelineActions {
    static func drop(clipID: String,trackID: String?,start: Double,anchor: Double,clips: [JSON]) -> NativeTimelineMove? {
        guard let moving = clips.first(where:{ text($0["id"]) == clipID }),start.isFinite,anchor.isFinite else { return nil }
        let position = max(0,start)
        let duration = number(moving["duration"])
        guard let trackID else {
            // Concat's stack top appends to tracks, which the native timeline displays downward.
            return NativeTimelineMove(command:"concat_edit_moveClipsToNewTrack",arguments:["moves":[["clipId":clipID,"start":position]],"bottom":false],start:position)
        }
        let lane = clips.filter { text($0["trackId"]) == trackID }.sorted {
            let first = number($0["start"]),second = number($1["start"])
            return first == second ? text($0["id"]) < text($1["id"]) : first < second
        }
        let others = lane.filter { text($0["id"]) != clipID }
        let collision = others.contains {
            position < number($0["start"])+number($0["duration"]) && number($0["start"]) < position+duration
        }
        if !collision {
            guard text(moving["trackId"]) != trackID || abs(position-number(moving["start"])) > 0.001 else { return nil }
            return moves([["clipId":clipID,"start":position,"trackId":trackID]],start:position)
        }
        let insertion = others.firstIndex { anchor < number($0["start"])+number($0["duration"])/2 } ?? others.count
        if text(moving["trackId"]) == trackID {
            var reordered = others
            reordered.insert(moving,at:insertion)
            guard reordered.map({ text($0["id"]) }) != lane.map({ text($0["id"]) }) else { return nil }
            let gaps = zip(lane,lane.dropFirst()).map { max(0,number($0.1["start"])-number($0.0["start"])-number($0.0["duration"])) }
            var cursor = lane.first.map { number($0["start"]) } ?? 0
            var destination = cursor
            let changes: [JSON] = reordered.enumerated().map { index,clip in
                let id = text(clip["id"])
                let change: JSON = ["clipId":id,"start":cursor,"trackId":trackID]
                if id == clipID { destination = cursor }
                cursor += number(clip["duration"])+(index < gaps.count ? gaps[index] : 0)
                return change
            }
            return moves(changes,start:destination)
        }
        // Shifting following clips together keeps a cross-track insertion atomic.
        let destination = insertion < others.count ? number(others[insertion]["start"]) : max(position,others.last.map { number($0["start"])+number($0["duration"]) } ?? 0)
        var changes: [JSON] = [["clipId":clipID,"start":destination,"trackId":trackID]]
        var cursor = destination+duration
        for clip in others.dropFirst(insertion) {
            let original = number(clip["start"])
            let next = max(original,cursor)
            if next > original { changes.append(["clipId":text(clip["id"]),"start":next,"trackId":trackID]) }
            cursor = next+number(clip["duration"])
        }
        return moves(changes,start:destination)
    }
    private static func moves(_ values: [JSON],start: Double) -> NativeTimelineMove {
        NativeTimelineMove(command:"concat_edit_moveClips",arguments:["moves":values],start:start)
    }
    static func icon(_ kind: String) -> String {
        switch kind {
        case "audio","soundLayer": return "waveform"
        case "text": return "textformat"
        case "shape": return "square.on.circle"
        case "layer": return "sparkles"
        case "transition": return "square.on.square"
        default: return "film"
        }
    }
}
