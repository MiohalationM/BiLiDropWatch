import DropsCore
import Foundation
import Testing

@Test func validatesRoomAndOfficialURLs() {
    #expect(Bilibili.roomID(" https://live.bilibili.com/23612045?foo=1 ") == "23612045")
    #expect(Bilibili.roomID("https://live.bilibili.com.example/23612045") == nil)
    #expect(Bilibili.roomID("https://live.bilibili.com/blanc/23612045") == "23612045")
    #expect(Bilibili.officialURL("https://bilibili.com.example/") == nil)
    #expect(Bilibili.officialURL("https://www.bilibili.com/blackboard/era/test.html") != nil)
}

@Test func extractsOnlyAssignedActivityTaskIDs() {
    let html = """
    <script>window.__BILIACT_EVAPAGEDATA__={name:'some } text', enabled:!0,
    tasklist:[{taskId:'parent-a'}, {"task_id":"parent-b"}, {taskId:'parent-a'}]};</script>
    <script>let unrelated = {taskId:'unrelated'};</script>
    """
    #expect(Bilibili.discover(in: html) == ["parent-a", "parent-b"])
}

@Test func normalizesTiersUsingConfirmedParentProgress() {
    let progress: [String: Any] = ["list": [
        ["taskId": "parent", "indicators": [["cur_value": 84, "limit": 300]], "check_points": [
            ["sid": "first", "list": [["limit": 60, "cur_value": 60]], "status": 3],
            ["sid": "second", "list": [["limit": 120, "cur_value": 60]], "status": 1]
        ]]
    ]]
    let rewards = Bilibili.rewards(from: progress)
    #expect(rewards.map(\.id) == ["parent/first", "parent/second"])
    #expect(rewards.map(\.minutes) == [84, 84])
    #expect(rewards.map(\.target) == [60, 120])
    #expect(rewards.map(\.status) == [3, 1])
}

@Test func retainsPartialRewardsOnlyWithinSameBilibiliDay() throws {
    let clock = ISO8601DateFormatter()
    let before = try #require(clock.date(from: "2026-12-02T15:59:00Z"))
    let after = try #require(clock.date(from: "2026-12-02T16:01:00Z"))
    let prior = Bilibili.rewards(from: ["list": [
        ["task_id": "first", "cur_value": 12],
        ["task_id": "second", "cur_value": 11]
    ]])
    let partial = Bilibili.rewards(from: ["list": [["task_id": "first"]]])
    let previous = ProgressSnapshot(rewards: prior, serverTime: before)
    let sameDay = ProgressSnapshot(rewards: partial, serverTime: before)
        .retainingMissingValues(from: previous, requestedIDs: ["first", "second"])
    #expect(sameDay.rewards.map(\.minutes) == [12, 11])
    #expect(sameDay.usedPreviousValues)
    let nextDay = ProgressSnapshot(rewards: partial, serverTime: after)
        .retainingMissingValues(from: previous, requestedIDs: ["first", "second"])
    #expect(nextDay.rewards.map(\.minutes) == [nil])
    #expect(!nextDay.usedPreviousValues)
}
