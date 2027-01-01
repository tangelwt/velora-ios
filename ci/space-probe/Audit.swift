// Compile against the candidate's ChatXCore. Input is the published 18-episode set.
// This checks save and script semantics only. No UI or device assertions here.
import Foundation
import ChatXCore

var paths = 0
var saves = 0

func restore<T: Codable>(_ value: T) throws -> T {
    let bytes = try JSONEncoder().encode(value)
    return try JSONDecoder().decode(T.self, from: bytes)
}

func inspect(_ node: StorySpaceAct.Node, remaining: Int) {
    precondition((node.endingNotice != nil) == (remaining == 0), node.id)
    precondition(node.playerOptions.count == (remaining == 0 ? 0 : 3), node.id)
    precondition(node.background != nil, node.id)
}

func replay(_ act: StorySpaceAct, checkpoint: String, completed: Bool) {
    let visit = StorySpaceVisit(start: act.start, checkpoint: checkpoint, completed: completed)
    precondition(visit.isReplay && visit.nodeID == act.start)
    precondition(act.node(visit.nodeID)?.playerOptions.count == 3)
    visit.record { fatalError("Rewatch should not write to the completed save") }
    paths += 1
}

for role in FlagshipRole.allCases {
    let act = try StorySpaceAct.load(for: role)
    var story = SharedStory()
    story.start(at: .now)
    func walk(_ id: String, remaining: Int, state: SharedStory, answer: String?) throws {
        let node = act.resume(state, position: id, replyID: answer)!
        let visit = StorySpaceVisit(start: act.start, checkpoint: node.id, completed: state.completedAt != nil)
        precondition(!visit.isReplay && visit.nodeID == id)
        inspect(node, remaining: remaining)
        if remaining == 0 {
            var done = state
            visit.record { precondition(done.finishSpace(at: .now)) }
            let loaded = try restore(done)
            let saved = act.resume(loaded, position: id, replyID: answer)!
            replay(act, checkpoint: saved.id, completed: loaded.completedAt != nil)
        }
        for option in node.playerOptions {
            let dest = act.node(option.next)!
            precondition(dest.background != node.background)
            var next = state
            if node.isSignal { visit.record { next.chooseSignal(at: .now) } }
            saves += 1
            try walk(dest.id, remaining: remaining - 1, state: restore(next),
                     answer: node.stage == .confession ? option.id : answer)
        }
    }
    let before = paths
    try walk(act.start, remaining: 4, state: story, answer: nil)
    print(role.rawValue, paths - before)
}

var ids = Set<String>()
for path in CommandLine.arguments.dropFirst() {
    let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
    let episode = SpaceEpisode.decodePlayable(bytes)!
    let act = episode.makeAct { $0 }
    precondition(ids.insert(episode.episodeId).inserted)
    precondition(episode.layout.showsOptions && episode.layout.resume)
    func walk(_ id: String, remaining: Int, state: SpaceEpisodeProgress) throws {
        let visit = StorySpaceVisit(start: act.start, checkpoint: state.nodeId, completed: state.isCompleted)
        precondition(!visit.isReplay && visit.nodeID == id)
        let node = act.node(id)!
        inspect(node, remaining: remaining)
        if remaining == 0 {
            var done = state
            visit.record { done.complete(endingNodeId: id, handoff: "test", choiceSubject: nil) }
            let loaded = try restore(done)
            replay(act, checkpoint: loaded.nodeId!, completed: loaded.isCompleted)
        }
        for option in node.playerOptions {
            let source = episode.node(id)!.options.first { $0.id == option.id }!
            let dest = act.node(option.next)!
            precondition(source.next == dest.id)
            let old = episode.asset(node.background)?.sha256
            let new = episode.asset(dest.background)?.sha256
            precondition(old != nil && new != nil && old != new)
            var next = state
            visit.record { next.recordChoice(nodeId: id, option: source, chinese: false) }
            saves += 1
            try walk(dest.id, remaining: remaining - 1, state: restore(next))
        }
    }
    let before = paths
    try walk(act.start, remaining: 3, state: SpaceEpisodeProgress(episode: episode))
    print(episode.episodeId, paths - before)
}
print("Completed paths and reentries", paths, "Intermediate checkpoints", saves)
precondition(ids.count == 18 && paths == 729 && saves == 1062)
