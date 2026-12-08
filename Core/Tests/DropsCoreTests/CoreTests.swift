import DropsCore
import Foundation
import Testing

@Test func validatesRoomAndOfficialURLs() {
    #expect(Bilibili.roomID(" https://live.bilibili.com/23612045?foo=1 ") == "23612045")
    #expect(Bilibili.roomID("https://live.bilibili.com.example/23612045") == nil)
    #expect(Bilibili.roomID("https://live.bilibili.com/blanc/23612045") == "23612045")
    #expect(Bilibili.roomID("live.bilibili.com/23612045") == "23612045")
    #expect(Bilibili.officialURL("https://bilibili.com.example/") == nil)
    #expect(Bilibili.officialURL("https://www.bilibili.com/blackboard/era/test.html") != nil)
    #expect(Bilibili.officialURL("https://evil.com/?u=https://live.bilibili.com/23612045") == nil)
}

@Test func normalizesManualTaskIDsAndAccountDisplayName() {
    #expect(Bilibili.taskIDs(" task-a, task-b，task-a \n task-c ; task-b ") == ["task-a", "task-b", "task-c"])
    #expect(Bilibili.taskIDs("   ") == [])
    #expect(Account(id: 42, name: "测试号").displayName == "测试号")
    #expect(Account(id: 42, name: "测试号", alias: "大号").displayName == "大号")
}
