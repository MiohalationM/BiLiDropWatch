import Foundation

/// Flattened, normalized activity or checkpoint task node matching Bilibili's task & drops schema.
public struct ActivityTaskNode: Sendable, Equatable, Identifiable {
    public let id: String
    /// Explicit task ID parsed from Bilibili JSON (`task_id`/`taskId`/`id`), or `nil` when synthesized (e.g. generic user task without an ID).
    public let rawTaskID: String?
    public let parentTaskID: String?
    public var taskName: String
    public var taskDescription: String
    public var awardName: String
    public var awardImageURL: URL?
    public var current: Double?
    public var target: Double?
    public var taskStatus: Int?
    public var groupLabel: String
    public var groupIndex: Int?
    public var activeStart: TimeInterval?
    public var activeEnd: TimeInterval?
    public var usesCalendarSchedule = false
    public var isActivityTask: Bool
    public var rawClaimable: Bool?
    public var rawReceived: Bool?
    public var rawUnclaimable: Bool?

    public init(
        id: String,
        parentTaskID: String? = nil,
        taskName: String = "",
        taskDescription: String = "",
        awardName: String = "",
        awardImageURL: URL? = nil,
        current: Double? = nil,
        target: Double? = nil,
        taskStatus: Int? = nil,
        groupLabel: String = "",
        groupIndex: Int? = nil,
        activeStart: TimeInterval? = nil,
        activeEnd: TimeInterval? = nil,
        isActivityTask: Bool = true,
        rawClaimable: Bool? = nil,
        rawReceived: Bool? = nil,
        rawUnclaimable: Bool? = nil
    ) {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(
            id: id,
            parentTaskID: parentTaskID,
            taskName: taskName,
            taskDescription: taskDescription,
            awardName: awardName,
            awardImageURL: awardImageURL,
            current: current,
            target: target,
            taskStatus: taskStatus,
            groupLabel: groupLabel,
            groupIndex: groupIndex,
            activeStart: activeStart,
            activeEnd: activeEnd,
            isActivityTask: isActivityTask,
            rawClaimable: rawClaimable,
            rawReceived: rawReceived,
            rawUnclaimable: rawUnclaimable,
            rawTaskID: trimmedID.isEmpty ? nil : id
        )
    }

    public init(
        id: String,
        parentTaskID: String? = nil,
        taskName: String = "",
        taskDescription: String = "",
        awardName: String = "",
        awardImageURL: URL? = nil,
        current: Double? = nil,
        target: Double? = nil,
        taskStatus: Int? = nil,
        groupLabel: String = "",
        groupIndex: Int? = nil,
        activeStart: TimeInterval? = nil,
        activeEnd: TimeInterval? = nil,
        isActivityTask: Bool = true,
        rawClaimable: Bool? = nil,
        rawReceived: Bool? = nil,
        rawUnclaimable: Bool? = nil,
        rawTaskID: String?
    ) {
        self.id = id
        let trimmedRaw = rawTaskID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.rawTaskID = (trimmedRaw?.isEmpty == false) ? trimmedRaw : nil
        self.parentTaskID = parentTaskID
        self.taskName = taskName
        self.taskDescription = taskDescription
        self.awardName = awardName
        self.awardImageURL = awardImageURL
        self.current = current
        self.target = target
        self.taskStatus = taskStatus
        self.groupLabel = groupLabel
        self.groupIndex = groupIndex
        self.activeStart = activeStart
        self.activeEnd = activeEnd
        self.isActivityTask = isActivityTask
        self.rawClaimable = rawClaimable
        self.rawReceived = rawReceived
        self.rawUnclaimable = rawUnclaimable
    }

    /// True for internal daily clock/counter widgets (e.g. "计时器 · 仅用于每日观赛计时") rather than actual drop rewards.
    public var isUtilityTimer: Bool {
        if taskDescription.contains("仅用于") && (taskDescription.contains("计时") || taskDescription.contains("统计")) {
            return true
        }
        return taskName.contains("计时器") && (awardName.isEmpty || awardName.allSatisfy(\.isNumber))
    }

    /// Clean reward-first display title avoiding redundant duration prefixes like "观看直播 30 分钟 · 200 助威".
    public var rewardDisplayTitle: String {
        if !awardName.isEmpty { return awardName }
        if !taskName.isEmpty { return taskName }
        if let target, target > 0 { return "\(ActivityParser.formatMinutes(target)) 分钟奖励" }
        return id
    }

    public var trackingID: String {
        if let parent = parentTaskID, !parent.isEmpty { return parent }
        return id
    }

    public var isReceived: Bool {
        if let status = taskStatus {
            if status == 3 { return true }
            if status == 2 { return false }
        }
        return rawReceived == true
    }

    public var isClaimable: Bool {
        if let status = taskStatus {
            return status == 2
        }
        if isReceived || rawUnclaimable == true { return false }
        if rawClaimable == true { return true }
        return isProgressFull && rawReceived != true
    }

    public var isProgressFull: Bool {
        guard let current, let target, target > 0 else { return false }
        return current >= target
    }

    public var remainingMinutes: Double? {
        guard let target, target > 0 else { return nil }
        let cur = current ?? 0
        return max(0, target - cur)
    }

    public var displayName: String {
        let base = taskName.isEmpty ? id : taskName
        let parts = [groupLabel, base, awardName].filter { !$0.isEmpty }
        return parts.isEmpty ? base : parts.joined(separator: "｜")
    }
}

public struct ActivityDiscoveryResult: Sendable, Equatable {
    public let tasks: [ActivityTaskNode]
    public let trackingTaskIDs: [String]
    public let claimTaskIDs: [String]
    public let groups: [String]
    public let serverTime: TimeInterval?

    public init(
        tasks: [ActivityTaskNode],
        trackingTaskIDs: [String],
        claimTaskIDs: [String],
        groups: [String],
        serverTime: TimeInterval?
    ) {
        self.tasks = tasks
        self.trackingTaskIDs = trackingTaskIDs
        self.claimTaskIDs = claimTaskIDs
        self.groups = groups
        self.serverTime = serverTime
    }
}

public struct FocusedTaskGroup: Sendable, Equatable {
    public let nodes: [ActivityTaskNode]
    public let groupLabel: String
    public let hiddenCount: Int
    public let headerText: String
    public let allReceived: Bool

    public var hasReportedProgress: Bool {
        nodes.contains { $0.current != nil || $0.isReceived || $0.isClaimable }
    }
}

public struct TaskStageGroup: Sendable, Equatable, Identifiable {
    public var id: String { label }
    public let label: String
    public let sortIndex: Int
    public let nodes: [ActivityTaskNode]
    public let isFocused: Bool
    public let activeStart: TimeInterval?
    public let activeEnd: TimeInterval?

    public init(
        label: String,
        sortIndex: Int,
        nodes: [ActivityTaskNode],
        isFocused: Bool,
        activeStart: TimeInterval?,
        activeEnd: TimeInterval?
    ) {
        self.label = label
        self.sortIndex = sortIndex
        self.nodes = nodes
        self.isFocused = isFocused
        self.activeStart = activeStart
        self.activeEnd = activeEnd
    }

    public var receivedCount: Int { nodes.filter(\.isReceived).count }
    public var claimableCount: Int { nodes.filter(\.isClaimable).count }
    public var allReceived: Bool { !nodes.isEmpty && nodes.allSatisfy(\.isReceived) }
}

public enum ActivityParser: Sendable {
    public static let bilibiliTimeZone = TimeZone(secondsFromGMT: 8 * 3600)!

    public static func bilibiliDay(containing date: Date) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = bilibiliTimeZone
        return calendar.startOfDay(for: date)
    }

    private static let watchTaskNameHints = [
        "观看", "直播", "直播间", "观赛", "收看直播", "live", "stream",
    ]
    private static let nonLiveWatchNameHints = [
        "稿件", "视频", "回放", "录播", "video", "vod",
    ]

    /// Discover activity tasks, tab periods ("有效统计时间"), and checkpoint topologies from Bilibili HTML.
    public static func discoverActivityTasks(in html: String, serverTime: TimeInterval? = nil) -> ActivityDiscoveryResult? {
        let states = JSObjectParser.extractAssignedObjects(
            in: html,
            markers: ["window.__BILIACT_EVAPAGEDATA__", "__BILIACT_EVAPAGEDATA__", "window.__initialState", "__INITIAL_STATE__"]
        )
        guard !states.isEmpty else { return nil }

        var tasks: [ActivityTaskNode] = []
        var trackingTaskIDs: [String] = []
        var seenClaim = Set<String>()
        var seenTracking = Set<String>()
        var groupRecords: [String] = []

        for state in states {
            let tabLabels = extractTabLabels(in: state)
            let groups = extractEraTaskGroups(in: state)
            let anyGroupHasPanelLabel = groups.contains { !$0.panelLabel.isEmpty }
            for (groupIndex, group) in groups.enumerated() {
                let groupLabel = taskGroupLabel(
                    group: group,
                    tabLabels: tabLabels,
                    index: groupIndex,
                    anyGroupHasPanelLabel: anyGroupHasPanelLabel
                )
                if !groupLabel.isEmpty && !groupRecords.contains(groupLabel) {
                    groupRecords.append(groupLabel)
                }
                let activeStart = group.activeStart
                let activeEnd = group.activeEnd
                guard let tasklist = group.props["tasklist"]?.arrayValue else { continue }
                for item in tasklist {
                    guard item.objectValue != nil else { continue }
                    guard let parentID = nonEmpty(item["taskId"] ?? item["task_id"]) else { continue }
                    if seenTracking.insert(parentID).inserted {
                        trackingTaskIDs.append(parentID)
                    }
                    let taskDate = taskDateLabel(item)
                    let effectiveLabel = taskDate.isEmpty ? groupLabel : taskDate
                    let checkpoints = flattenCheckpointTasks(
                        item,
                        parentTaskID: parentID,
                        groupLabel: effectiveLabel,
                        groupIndex: groupIndex
                    )
                    if !checkpoints.isEmpty {
                        for var cp in checkpoints {
                            if let activeStart { cp.activeStart = activeStart }
                            if let activeEnd { cp.activeEnd = activeEnd }
                            if seenClaim.insert(cp.id).inserted {
                                tasks.append(cp)
                            }
                        }
                    } else if seenClaim.insert(parentID).inserted {
                        var direct = directTaskFromPageTask(
                            item,
                            taskID: parentID,
                            groupLabel: effectiveLabel,
                            groupIndex: groupIndex
                        )
                        if let activeStart { direct.activeStart = activeStart }
                        if let activeEnd { direct.activeEnd = activeEnd }
                        tasks.append(direct)
                    }
                }
            }

            // Fallback: if no EraTasklistPc groups existed, check for raw tasklist / direct taskId nodes
            if tasks.isEmpty {
                let fallbackIDs = extractRawTaskIDs(in: state)
                for id in fallbackIDs {
                    if seenTracking.insert(id).inserted { trackingTaskIDs.append(id) }
                    if seenClaim.insert(id).inserted {
                        tasks.append(ActivityTaskNode(id: id, parentTaskID: id, taskName: id))
                    }
                }
            }
        }

        let realRewards = tasks.filter { !$0.isUtilityTimer }
        if !realRewards.isEmpty && realRewards.count < tasks.count {
            tasks = realRewards
            let activeTrackingIDs = Set(tasks.map(\.trackingID))
            trackingTaskIDs = trackingTaskIDs.filter { activeTrackingIDs.contains($0) }
            let remainingLabels = Set(tasks.map(\.groupLabel).filter { !$0.isEmpty })
            groupRecords = groupRecords.filter { remainingLabels.contains($0) }
        }

        guard !tasks.isEmpty else { return nil }
        let windows = calendarStageWindows(
            in: html, labels: Set(tasks.map(\.groupLabel)), nowTimestamp: serverTime ?? Date().timeIntervalSince1970
        )
        let explicitLabels = Set(tasks.filter { $0.activeStart != nil && $0.activeEnd != nil }.map(\.groupLabel))
        for index in tasks.indices where !explicitLabels.contains(tasks[index].groupLabel) {
            guard let window = windows[tasks[index].groupLabel] else { continue }
            tasks[index].activeStart = window.start
            tasks[index].activeEnd = window.end
            tasks[index].usesCalendarSchedule = true
        }
        return ActivityDiscoveryResult(
            tasks: tasks,
            trackingTaskIDs: trackingTaskIDs,
            claimTaskIDs: tasks.map(\.id),
            groups: groupRecords,
            serverTime: serverTime
        )
    }

    /// Normalize `x/task/totalv2` JSON response into flattened `ActivityTaskNode` rows.
    public static func normalizeTotalV2Progress(
        _ payload: JSONValue,
        queriedTaskIDs: [String]
    ) -> (nodes: [ActivityTaskNode], trackingIDs: [String]) {
        var trackingIDs: [String] = []
        var seenTracking = Set<String>()
        for id in queriedTaskIDs {
            let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && seenTracking.insert(trimmed).inserted {
                trackingIDs.append(trimmed)
            }
        }

        guard let rawTasks = payload["list"]?.arrayValue else {
            return ([], trackingIDs)
        }

        var nodes: [ActivityTaskNode] = []
        var seenClaim = Set<String>()

        for rawTask in rawTasks {
            guard rawTask.objectValue != nil else { continue }
            let parentID = nonEmpty(rawTask["task_id"] ?? rawTask["taskId"] ?? rawTask["taskid"]) ?? ""
            if !parentID.isEmpty && seenTracking.insert(parentID).inserted {
                trackingIDs.append(parentID)
            }
            let dateLabel = taskDateLabel(rawTask)
            let checkpoints = flattenCheckpointTasks(
                rawTask,
                parentTaskID: parentID,
                groupLabel: dateLabel,
                groupIndex: nil
            )
            if !checkpoints.isEmpty {
                for cp in checkpoints where seenClaim.insert(cp.id).inserted {
                    nodes.append(cp)
                }
            } else if !parentID.isEmpty && seenClaim.insert(parentID).inserted {
                nodes.append(directTaskFromTotalV2(rawTask, taskID: parentID, groupLabel: dateLabel))
            }
        }
        return (nodes, trackingIDs)
    }

    /// Parse `GetUserTaskProgress` response into generic `ActivityTaskNode`s.
    public static func parseUserTaskProgress(_ payload: JSONValue) -> [ActivityTaskNode] {
        var rawNodes: [JSONValue] = []
        collectTaskishDicts(payload, into: &rawNodes)
        var results: [ActivityTaskNode] = []
        var seen = Set<String>()
        for (index, node) in rawNodes.enumerated() {
            let explicitID = nonEmpty(node["task_id"] ?? node["taskId"] ?? node["taskid"] ?? node["id"])
            let id = explicitID ?? "generic-\(index)"
            guard seen.insert(id).inserted else { continue }
            let name = nonEmpty(node["task_name"] ?? node["taskName"] ?? node["name"] ?? node["title"]) ?? "直播任务"
            let (cur, tgt) = extractProgressValues(node)
            let statusInt = node["task_status"]?.intValue ?? node["taskStatus"]?.intValue
            let receiveStatus = node["receive_status"]?.intValue ?? node["reward_status"]?.intValue
            let statusVal = node["status"]?.intValue ?? node["state"]?.intValue
            let isReceiveFlag = node["is_receive"]?.boolValue == true || node["received"]?.boolValue == true
            let received = isReceiveFlag
                || (receiveStatus == 2 || receiveStatus == 3)
                || (statusVal == 2 || statusVal == 3)
            let canReceive = node["can_receive"]?.boolValue == true
                || node["claimable"]?.boolValue == true
                || (node["is_finish"]?.boolValue == true && !isReceiveFlag)
                || receiveStatus == 1
                || statusVal == 1
            let unclaimable = node["can_receive"]?.boolValue == false
                || node["claimable"]?.boolValue == false
                || receiveStatus == 0 || receiveStatus == -1
            results.append(ActivityTaskNode(
                id: id,
                parentTaskID: nil,
                taskName: name,
                awardName: nonEmpty(node["award_name"] ?? node["awardName"]) ?? "",
                awardImageURL: extractAwardImageURL(from: node),
                current: cur,
                target: tgt,
                taskStatus: statusInt,
                isActivityTask: false,
                rawClaimable: canReceive,
                rawReceived: received,
                rawUnclaimable: unclaimable,
                rawTaskID: explicitID
            ))
        }
        return results
    }

    /// Enrich `totalv2` nodes with group labels, indices, names, and UTC+8 active period windows discovered from HTML.
    public static func enrichNodes(
        _ nodes: [ActivityTaskNode],
        with metadataByID: [String: ActivityTaskNode]
    ) -> [ActivityTaskNode] {
        nodes.map { node in
            var copy = node
            let meta = metadataByID[node.id] ?? node.parentTaskID.flatMap { metadataByID[$0] }
            guard let meta else { return copy }
            if (copy.groupLabel.isEmpty || meta.usesCalendarSchedule), !meta.groupLabel.isEmpty {
                copy.groupLabel = meta.groupLabel
            }
            if copy.groupIndex == nil { copy.groupIndex = meta.groupIndex }
            if copy.awardName.isEmpty, !meta.awardName.isEmpty { copy.awardName = meta.awardName }
            if copy.awardImageURL == nil { copy.awardImageURL = meta.awardImageURL }
            if copy.taskDescription.isEmpty, !meta.taskDescription.isEmpty { copy.taskDescription = meta.taskDescription }
            if copy.taskName.isEmpty || copy.taskName == copy.id, !meta.taskName.isEmpty {
                copy.taskName = meta.taskName
            }
            if copy.activeStart == nil { copy.activeStart = meta.activeStart }
            if copy.activeEnd == nil { copy.activeEnd = meta.activeEnd }
            copy.usesCalendarSchedule = meta.usesCalendarSchedule
            return copy
        }
    }

    /// Join scheduled rewards to the progress response without inventing progress for missing rows.
    public static func activityProgressNodes(
        _ nodes: [ActivityTaskNode], metadataByID: [String: ActivityTaskNode]
    ) -> [ActivityTaskNode] {
        let enriched = enrichNodes(nodes, with: metadataByID)
        let returnedIDs = Set(enriched.map(\.id))
        let returnedTrackingIDs = Set(enriched.map(\.trackingID))
        let pending = metadataByID.compactMap { id, metadata -> ActivityTaskNode? in
            guard id == metadata.id, metadata.activeStart != nil, metadata.activeEnd != nil,
                  !returnedIDs.contains(id), !returnedIDs.contains(metadata.trackingID),
                  id != metadata.trackingID || !returnedTrackingIDs.contains(id) else { return nil }
            var node = metadata
            node.current = nil
            node.taskStatus = nil
            node.rawClaimable = nil
            node.rawReceived = nil
            node.rawUnclaimable = nil
            return node
        }
        return enriched + pending.sorted(by: sortPredicate)
    }

    /// Filter out internal daily clock/counter widgets so only real reward drops appear.
    public static func rewardNodes(from rawNodes: [ActivityTaskNode]) -> [ActivityTaskNode] {
        rawNodes.filter { !$0.isUtilityTimer }
    }

    /// Focus on the single active / current-day task group (merging multi-group same-day tasks).
    public static func focusTaskNodes(
        _ rawNodes: [ActivityTaskNode],
        nowTimestamp: TimeInterval = Date().timeIntervalSince1970,
        manualStageLabel: String? = nil
    ) -> FocusedTaskGroup {
        let candidates = rewardNodes(from: rawNodes)
        let sorted = candidates.sorted(by: sortPredicate)

        struct GroupKey: Hashable, Comparable {
            let sortIndex: Int
            let label: String
            static func < (lhs: GroupKey, rhs: GroupKey) -> Bool {
                if lhs.sortIndex != rhs.sortIndex { return lhs.sortIndex < rhs.sortIndex }
                return lhs.label < rhs.label
            }
        }

        var grouped: [GroupKey: [ActivityTaskNode]] = [:]
        var ungrouped: [ActivityTaskNode] = []
        for node in sorted {
            if node.groupLabel.isEmpty && node.groupIndex == nil {
                ungrouped.append(node)
            } else {
                let idx = node.groupIndex ?? 999
                let label = node.groupLabel.isEmpty ? "第 \(idx + 1) 天" : node.groupLabel
                grouped[GroupKey(sortIndex: idx, label: label), default: []].append(node)
            }
        }

        guard !grouped.isEmpty else {
            let allReceived = !sorted.isEmpty && sorted.allSatisfy(\.isReceived)
            return FocusedTaskGroup(
                nodes: sorted,
                groupLabel: "",
                hiddenCount: 0,
                headerText: allReceived ? "全部奖励已领完 · 共 \(sorted.count) 项" : "共 \(sorted.count) 项奖励",
                allReceived: allReceived
            )
        }

        // Priority 1: Active period [activeStart, activeEnd) containing `nowTimestamp`
        let sortedGroupKeys = grouped.keys.sorted()
        var chosenKey: GroupKey?
        var activeMatches: [(TimeInterval, GroupKey)] = []
        for key in sortedGroupKeys {
            guard let groupNodes = grouped[key] else { continue }
            for node in groupNodes {
                if let start = node.activeStart, let end = node.activeEnd,
                   start <= nowTimestamp && nowTimestamp < end {
                    activeMatches.append((start, key))
                    break
                }
            }
        }
        if let latest = activeMatches.max(by: { lhs, rhs in
            if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
            return lhs.1 > rhs.1
        }) {
            chosenKey = latest.1
        }

        // Priority 2: Nearest past or nearest future period
        if chosenKey == nil {
            var past: [(TimeInterval, GroupKey)] = []
            var future: [(TimeInterval, GroupKey)] = []
            for key in sortedGroupKeys {
                guard let groupNodes = grouped[key] else { continue }
                let periods = groupNodes.compactMap { node -> (TimeInterval, TimeInterval)? in
                    guard let s = node.activeStart, let e = node.activeEnd else { return nil }
                    return (s, e)
                }
                guard !periods.isEmpty else { continue }
                let minStart = periods.map(\.0).min()!
                let maxEnd = periods.map(\.1).max()!
                if maxEnd <= nowTimestamp {
                    past.append((maxEnd, key))
                } else if minStart > nowTimestamp {
                    future.append((minStart, key))
                }
            }
            if let nearestPast = past.max(by: { lhs, rhs in
                if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
                return lhs.1 < rhs.1
            }) {
                chosenKey = nearestPast.1
            } else if let nearestFuture = future.min(by: { lhs, rhs in
                if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
                return lhs.1 < rhs.1
            }) {
                chosenKey = nearestFuture.1
            }
        }

        if chosenKey == nil, let manualStageLabel {
            chosenKey = grouped.keys.sorted().first { $0.label == manualStageLabel }
        }

        // Priority 3: Today's date label in UTC+8
        if chosenKey == nil {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = bilibiliTimeZone
            let comps = cal.dateComponents([.month, .day], from: Date(timeIntervalSince1970: nowTimestamp))
            if let m = comps.month, let d = comps.day {
                let labels = Set([
                    "\(m)月\(d)日",
                    String(format: "%02d月%d日", m, d),
                    String(format: "%d月%02d日", m, d),
                    String(format: "%02d月%02d日", m, d),
                ])
                chosenKey = grouped.keys.sorted().first { labels.contains($0.label.trimmingCharacters(in: .whitespaces)) }
            }
        }

        // Priority 4a: Group with visible unfinished activity (claimable or current > 0)
        if chosenKey == nil {
            chosenKey = grouped.keys.sorted().first { key in
                grouped[key]?.contains { !$0.isReceived && ($0.isClaimable || ($0.current ?? 0) > 0) } == true
            }
        }

        // Priority 4b: Latest group that already recorded progress/claims when later groups sit idle at 0
        if chosenKey == nil {
            chosenKey = grouped.keys.sorted().last { key in
                grouped[key]?.contains { ($0.current ?? 0) > 0 || $0.isReceived } == true
            }
        }

        // Priority 5: First unfinished group or first group
        if chosenKey == nil {
            chosenKey = grouped.keys.sorted().first { key in
                grouped[key]?.contains { !$0.isReceived } == true
            } ?? grouped.keys.sorted().first
        }

        let chosenLabel = chosenKey!.label
        let focusedNodes = (
            grouped
                .filter { $0.key.label == chosenLabel }
                .flatMap(\.value) + ungrouped
        ).sorted(by: withinStageSortPredicate)

        let hiddenCount = max(0, sorted.count - focusedNodes.count)
        let allReceived = !focusedNodes.isEmpty && focusedNodes.allSatisfy(\.isReceived)
        let headerText = buildGroupHeader(
            nodes: focusedNodes,
            groupLabel: chosenLabel,
            allReceived: allReceived,
            nowTimestamp: nowTimestamp
        )

        return FocusedTaskGroup(
            nodes: focusedNodes,
            groupLabel: chosenLabel,
            hiddenCount: hiddenCount,
            headerText: headerText,
            allReceived: allReceived
        )
    }

    /// Organize reward drops into ordered stage tabs (e.g. `DAY1-2`, `DAY3`, `DAY4`, `DAY5`).
    public static func stageGroups(
        from rawNodes: [ActivityTaskNode],
        nowTimestamp: TimeInterval = Date().timeIntervalSince1970,
        focusedGroupLabel: String? = nil
    ) -> [TaskStageGroup] {
        let candidates = rewardNodes(from: rawNodes)
        guard !candidates.isEmpty else { return [] }

        let focusedLabel = focusedGroupLabel ?? focusTaskNodes(candidates, nowTimestamp: nowTimestamp).groupLabel
        var byLabel: [String: [ActivityTaskNode]] = [:]
        for node in candidates {
            let label = node.groupLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = label.isEmpty ? (focusedLabel.isEmpty ? "全部奖励" : focusedLabel) : label
            byLabel[key, default: []].append(node)
        }

        return byLabel.map { label, nodes in
            let sortedNodes = nodes.sorted(by: withinStageSortPredicate)
            let minIndex = sortedNodes.compactMap(\.groupIndex).min() ?? 999
            let minStart = sortedNodes.compactMap(\.activeStart).min()
            let maxEnd = sortedNodes.compactMap(\.activeEnd).max()
            return TaskStageGroup(
                label: label,
                sortIndex: minIndex,
                nodes: sortedNodes,
                isFocused: label == focusedLabel || (focusedLabel.isEmpty && byLabel.count == 1),
                activeStart: minStart,
                activeEnd: maxEnd
            )
        }
        .sorted { lhs, rhs in
            if lhs.sortIndex != rhs.sortIndex { return lhs.sortIndex < rhs.sortIndex }
            return lhs.label < rhs.label
        }
    }

    /// Filter focused nodes down to live watch tasks (excluding follow/share/video/VOD tasks).
    public static func watchProgressNodes(
        from rawNodes: [ActivityTaskNode],
        trackingTaskIDs: [String] = [],
        nowTimestamp: TimeInterval = Date().timeIntervalSince1970
    ) -> [ActivityTaskNode] {
        let focused = focusTaskNodes(rawNodes, nowTimestamp: nowTimestamp).nodes
        let visible = focused.filter { !($0.taskName == "任务" && ($0.target ?? 0) <= 0 && !$0.isClaimable) }
        let labeled = visible.filter { matchesWatchTaskName($0) }
        if !labeled.isEmpty { return labeled }

        let uniqueParents = Set(trackingTaskIDs.filter { !$0.isEmpty })
        if uniqueParents.count == 1, let singleParent = uniqueParents.first {
            let matched = visible.filter { $0.trackingID == singleParent }
            if !matched.isEmpty { return matched }
        }
        return visible.count == 1 ? visible : []
    }

    public static func maxWatchProgressMinutes(
        from rawNodes: [ActivityTaskNode],
        trackingTaskIDs: [String] = [],
        nowTimestamp: TimeInterval = Date().timeIntervalSince1970
    ) -> Double? {
        let watchNodes = watchProgressNodes(from: rawNodes, trackingTaskIDs: trackingTaskIDs, nowTimestamp: nowTimestamp)
        let candidates: [ActivityTaskNode]
        if !watchNodes.isEmpty {
            candidates = watchNodes
        } else if trackingTaskIDs.isEmpty {
            candidates = focusTaskNodes(rawNodes, nowTimestamp: nowTimestamp).nodes
        } else {
            return nil
        }
        let values = candidates.compactMap(\.current)
        return values.max()
    }

    public static func hasPendingWatchProgress(
        from rawNodes: [ActivityTaskNode],
        trackingTaskIDs: [String] = [],
        nowTimestamp: TimeInterval = Date().timeIntervalSince1970
    ) -> Bool? {
        let watchNodes = watchProgressNodes(from: rawNodes, trackingTaskIDs: trackingTaskIDs, nowTimestamp: nowTimestamp)
        guard !watchNodes.isEmpty else { return nil }
        return watchNodes.contains { node in
            if node.isReceived { return false }
            guard let cur = node.current, let tgt = node.target, tgt > 0 else { return false }
            return cur >= 0 && cur < tgt
        }
    }

    public static func matchesWatchTaskName(_ node: ActivityTaskNode) -> Bool {
        let text = "\(node.displayName) \(node.taskName)".lowercased()
        if nonLiveWatchNameHints.contains(where: { text.contains($0) }) { return false }
        return watchTaskNameHints.contains(where: { text.contains($0) })
    }

    /// Parse `"有效统计时间：2026年12月2日 10:00 - 2026年12月3日 00:00"` in UTC+8.
    public static func parseActivityPeriod(_ text: String) -> (start: TimeInterval, end: TimeInterval)? {
        let pattern = #"(\d{4})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*日\s*(\d{1,2})\s*[:：]\s*(\d{2})\s*[-~～—–至]\s*(\d{4})\s*年\s*(\d{1,2})\s*月\s*(\d{1,2})\s*日\s*(\d{1,2})\s*[:：]\s*(\d{2})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges == 11 else { return nil }
        var nums: [Int] = []
        nums.reserveCapacity(10)
        for idx in 1...10 {
            guard let range = Range(match.range(at: idx), in: text),
                  let val = Int(text[range]) else { return nil }
            nums.append(val)
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = bilibiliTimeZone
        let startComps = DateComponents(timeZone: bilibiliTimeZone, year: nums[0], month: nums[1], day: nums[2], hour: nums[3], minute: nums[4])
        let endComps = DateComponents(timeZone: bilibiliTimeZone, year: nums[5], month: nums[6], day: nums[7], hour: nums[8], minute: nums[9])
        guard let start = cal.date(from: startComps), let end = cal.date(from: endComps), end > start else {
            return nil
        }
        return (start.timeIntervalSince1970, end.timeIntervalSince1970)
    }

    public static func formatMinutes(_ value: Double) -> String {
        guard value.isFinite else {
            return String(value)
        }
        if value >= Double(Int64.min), value < Double(Int64.max) {
            let intVal = Int64(value)
            if value == Double(intVal) {
                return String(intVal)
            }
        }
        let text = String(format: "%.1f", value)
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }

    // MARK: - Private Helpers

    private static func calendarStageWindows(
        in html: String, labels: Set<String>, nowTimestamp: TimeInterval
    ) -> [String: (start: TimeInterval, end: TimeInterval)] {
        let pattern = #"本次活动时间(?:为|\s*[:：])\s*(?:(\d{4})\s*年\s*)?(\d{1,2})\s*月\s*(\d{1,2})\s*日\s*[-~～—–至]\s*(?:(\d{4})\s*年\s*)?(\d{1,2})\s*月\s*(\d{1,2})\s*日"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [:] }
        let matches = regex.matches(in: html, range: NSRange(html.startIndex..., in: html))
        let dates = Set(matches.map { match in
            (1...6).map { index in Range(match.range(at: index), in: html).flatMap { Int(html[$0]) } }
        })
        guard dates.count == 1, let parts = dates.first,
              let startMonth = parts[1], let startDay = parts[2],
              let endMonth = parts[4], let endDay = parts[5] else { return [:] }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = bilibiliTimeZone
        let now = Date(timeIntervalSince1970: nowTimestamp)
        let currentYear = calendar.component(.year, from: now)
        let yearOffset = (endMonth, endDay) < (startMonth, startDay) ? 1 : 0
        let explicitStartYear = parts[0] ?? parts[3].map { $0 - yearOffset }
        let possibleYears = explicitStartYear.map { [$0] } ?? [currentYear - 1, currentYear, currentYear + 1]
        func date(_ year: Int, _ month: Int, _ day: Int) -> Date? {
            let components = DateComponents(year: year, month: month, day: day)
            guard let value = calendar.date(from: components),
                  calendar.dateComponents([.year, .month, .day], from: value) == components else { return nil }
            return value
        }
        let periods = possibleYears.compactMap { year -> (start: Date, end: Date)? in
            guard let start = date(year, startMonth, startDay),
                  let end = date(parts[3] ?? year + yearOffset, endMonth, endDay), end >= start else { return nil }
            return (start, end)
        }
        func distance(to period: (start: Date, end: Date)) -> TimeInterval {
            max(period.start.timeIntervalSince(now), now.timeIntervalSince(period.end), 0)
        }
        guard let period = periods.min(by: { distance(to: $0) < distance(to: $1) }),
              let dayDistance = calendar.dateComponents([.day], from: period.start, to: period.end).day,
              (1...365).contains(dayDistance) else { return [:] }

        let dayLabelPattern = #"^DAY\s*(\d+)(?:\s*[-~～—–至]\s*(?:DAY\s*)?(\d+))?$"#
        guard let dayLabelRegex = try? NSRegularExpression(pattern: dayLabelPattern) else { return [:] }

        var covered: Set<Int> = []
        var windows: [String: (start: TimeInterval, end: TimeInterval)] = [:]
        let dayCount = dayDistance + 1
        for label in labels {
            let normalized = label.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard let match = dayLabelRegex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
                  let firstRange = Range(match.range(at: 1), in: normalized),
                  let first = Int(normalized[firstRange]) else {
                continue
            }
            let last: Int
            if match.range(at: 2).location != NSNotFound,
               let secondRange = Range(match.range(at: 2), in: normalized),
               let parsedSecond = Int(normalized[secondRange]) {
                last = parsedSecond
            } else {
                last = first
            }
            guard first > 0, first <= last, last <= dayCount,
                  covered.isDisjoint(with: first...last),
                  let start = calendar.date(byAdding: .day, value: first - 1, to: period.start),
                  let end = calendar.date(byAdding: .day, value: last, to: period.start) else { return [:] }
            covered.formUnion(first...last)
            windows[label] = (start.timeIntervalSince1970, end.timeIntervalSince1970)
        }
        return (!windows.isEmpty && covered.count == dayCount) ? windows : [:]
    }

    private struct RawTaskGroup {
        let props: JSONValue
        let panelLabel: String
        let activeStart: TimeInterval?
        let activeEnd: TimeInterval?
    }

    private static func extractEraTaskGroups(in state: JSONValue) -> [RawTaskGroup] {
        var groups: [RawTaskGroup] = []
        if let top = state["EraTasklistPc"] {
            let items = top.arrayValue ?? [top]
            for item in items where isTaskGroup(item) {
                groups.append(RawTaskGroup(props: item, panelLabel: "", activeStart: nil, activeEnd: nil))
            }
        }

        func visit(_ value: JSONValue, panelLabel: String, panelPeriod: (TimeInterval, TimeInterval)?) {
            if let list = value.arrayValue {
                for child in list { visit(child, panelLabel: panelLabel, panelPeriod: panelPeriod) }
            } else if let entries = value.orderedObjectEntries {
                let name = value["name"]?.stringValue
                var nextLabel = panelLabel
                var nextPeriod = panelPeriod
                if name == "EvaTabs.Panel" {
                    let lbl = tabPanelLabel(value)
                    if !lbl.isEmpty { nextLabel = lbl }
                    if let p = activityPeriodFromPanel(value) { nextPeriod = p }
                }
                if name == "EraTasklistPc", let props = value["props"], isTaskGroup(props) {
                    groups.append(RawTaskGroup(
                        props: props,
                        panelLabel: nextLabel,
                        activeStart: nextPeriod?.0,
                        activeEnd: nextPeriod?.1
                    ))
                    return
                }
                for (_, child) in entries {
                    visit(child, panelLabel: nextLabel, panelPeriod: nextPeriod)
                }
            }
        }

        visit(state, panelLabel: "", panelPeriod: nil)
        return groups
    }

    private static func isTaskGroup(_ value: JSONValue) -> Bool {
        guard let list = value["tasklist"]?.arrayValue else { return false }
        return list.contains { nonEmpty($0["taskId"] ?? $0["task_id"]) != nil }
    }

    private static func activityPeriodFromPanel(_ panel: JSONValue) -> (TimeInterval, TimeInterval)? {
        var stack: [JSONValue] = [panel]
        var isRoot = true
        while !stack.isEmpty {
            let node = stack.removeLast()
            let currentIsRoot = isRoot
            isRoot = false
            if let list = node.arrayValue {
                stack.append(contentsOf: list.reversed())
            } else if let entries = node.orderedObjectEntries {
                if !currentIsRoot && node["name"]?.stringValue == "EvaTabs.Panel" {
                    continue
                }
                if node["name"]?.stringValue == "EvaText" {
                    let content = node["props"]?["content"]?.stringValue ?? ""
                    if content.contains("有效统计时间"), let period = parseActivityPeriod(content) {
                        return period
                    }
                    continue
                }
                stack.append(contentsOf: entries.map(\.value).reversed())
            }
        }
        return nil
    }

    private static func extractTabLabels(in state: JSONValue) -> [String] {
        var labels: [String] = []
        var seen = Set<String>()
        if let legacy = state["EvaTabs.Panel"] {
            let panels = legacy.arrayValue ?? [legacy]
            for panel in panels {
                let lbl = tabPanelLabel(panel)
                if !lbl.isEmpty && seen.insert(lbl).inserted { labels.append(lbl) }
            }
        }
        func walk(_ val: JSONValue) {
            if let list = val.arrayValue {
                list.forEach(walk)
            } else if let entries = val.orderedObjectEntries {
                if val["name"]?.stringValue == "EvaTabs.Panel" {
                    let lbl = tabPanelLabel(val)
                    if !lbl.isEmpty && seen.insert(lbl).inserted { labels.append(lbl) }
                }
                for (_, child) in entries {
                    walk(child)
                }
            }
        }
        walk(state)
        return labels
    }

    private static func tabPanelLabel(_ panel: JSONValue) -> String {
        let props = panel["props"]?.objectValue != nil ? panel["props"]! : panel
        guard let tabItem = props["tabItem"], tabItem.objectValue != nil else { return "" }
        for key in ["tabItemProps", "activatedTabItemProps"] {
            if let lbl = nonEmpty(tabItem[key]?["textContent"]?["content"]) {
                return lbl
            }
        }
        return ""
    }

    private static func taskGroupLabel(
        group: RawTaskGroup,
        tabLabels: [String],
        index: Int,
        anyGroupHasPanelLabel: Bool
    ) -> String {
        for key in ["group_label", "tabName", "tab_name", "date", "day", "title"] {
            if let label = nonEmpty(group.props[key]) { return label }
        }
        if !group.panelLabel.isEmpty { return group.panelLabel }
        if anyGroupHasPanelLabel { return "" }
        if tabLabels.isEmpty { return "第 \(index + 1) 组" }
        return index < tabLabels.count ? tabLabels[index] : tabLabels.last!
    }

    private static func taskDateLabel(_ task: JSONValue) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"(\d{1,2}\s*月\s*\d{1,2}\s*日)"#) else { return "" }
        for key in ["group_label", "taskName", "task_name", "name", "title"] {
            guard let text = task[key]?.stringValue,
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { continue }
            return String(text[range]).replacingOccurrences(of: " ", with: "")
        }
        return ""
    }

    private static func flattenCheckpointTasks(
        _ task: JSONValue,
        parentTaskID: String,
        groupLabel: String,
        groupIndex: Int?
    ) -> [ActivityTaskNode] {
        let statisticType = (task["statistic_type"] ?? task["statisticType"])?.intValue
        let taskType = (task["task_type"] ?? task["taskType"])?.intValue
        var checkpoints = task["checkpoints"]?.arrayValue
        if checkpoints == nil || checkpoints?.isEmpty == true {
            let accumulative = task["accumulative_check_points"]?.arrayValue
            let regular = (task["check_points"] ?? task["checkpoint_list"] ?? task["checkpoint"])?.arrayValue
            if statisticType == 2, let accumulative, !accumulative.isEmpty {
                checkpoints = accumulative
            } else {
                checkpoints = regular
            }
        }
        guard let checkpoints, !checkpoints.isEmpty else { return [] }
        if checkpoints.count == 1 && taskType == 1 && statisticType != 2 {
            return []
        }

        let parentName = nonEmpty(task["taskName"] ?? task["task_name"]) ?? ""
        let parentDescription = nonEmpty(task["taskDes"] ?? task["task_des"] ?? task["description"]) ?? ""
        let parentIndicator = task["indicators"]?.arrayValue?.first
        let parentCur = parentIndicator?["cur_value"]?.doubleValue ?? task["cur_value"]?.doubleValue

        var result: [ActivityTaskNode] = []
        for cp in checkpoints {
            guard cp.objectValue != nil,
                  let cpID = nonEmpty(cp["ztasksid"] ?? cp["sid"] ?? cp["task_id"] ?? cp["taskId"]) else { continue }
            let progressFirst = cp["list"]?.arrayValue?.first
            let currentVal = parentCur ?? progressFirst?["cur_value"]?.doubleValue
            let targetVal = progressFirst?["limit"]?.doubleValue
                ?? cp["limit"]?.doubleValue
                ?? cp["target"]?.doubleValue
                ?? cp["value"]?.doubleValue
                ?? parentIndicator?["limit"]?.doubleValue
            let rewardInfo = cp["reward_info"]
            let taskName = nonEmpty(cp["alias"]) ?? (parentName.isEmpty ? cpID : parentName)
            let awardName = nonEmpty(
                cp["awardname"] ?? cp["award_name"] ?? rewardInfo?["award_name"]
                    ?? task["awardName"] ?? task["award_name"]
            ) ?? ""
            let awardImg = extractAwardImageURL(from: cp)
                ?? rewardInfo.flatMap { extractAwardImageURL(from: $0) }
                ?? extractAwardImageURL(from: task)
            let status = (cp["status"] ?? cp["task_status"] ?? cp["taskStatus"])?.intValue

            result.append(ActivityTaskNode(
                id: cpID,
                parentTaskID: parentTaskID,
                taskName: taskName,
                taskDescription: parentDescription,
                awardName: awardName,
                awardImageURL: awardImg,
                current: currentVal,
                target: targetVal,
                taskStatus: status,
                groupLabel: groupLabel,
                groupIndex: groupIndex,
                isActivityTask: true
            ))
        }
        return result
    }

    private static func directTaskFromPageTask(
        _ task: JSONValue,
        taskID: String,
        groupLabel: String,
        groupIndex: Int
    ) -> ActivityTaskNode {
        let cp = task["checkpoints"]?.arrayValue?.first
        let cpProgress = cp?["list"]?.arrayValue?.first
        let indicator = task["indicators"]?.arrayValue?.first
        let progress = indicator ?? cpProgress
        let name = nonEmpty(task["taskName"] ?? task["task_name"] ?? cp?["alias"]) ?? taskID
        let des = nonEmpty(task["taskDes"] ?? task["task_des"] ?? task["description"]) ?? ""
        let award = nonEmpty(task["awardName"] ?? task["award_name"] ?? cp?["awardname"]) ?? ""
        let awardImg = extractAwardImageURL(from: task) ?? cp.flatMap { extractAwardImageURL(from: $0) }
        return ActivityTaskNode(
            id: taskID,
            parentTaskID: taskID,
            taskName: name,
            taskDescription: des,
            awardName: award,
            awardImageURL: awardImg,
            current: progress?["cur_value"]?.doubleValue,
            target: progress?["limit"]?.doubleValue,
            taskStatus: (task["taskStatus"] ?? task["task_status"])?.intValue,
            groupLabel: groupLabel,
            groupIndex: groupIndex,
            isActivityTask: true
        )
    }

    private static func directTaskFromTotalV2(
        _ rawTask: JSONValue,
        taskID: String,
        groupLabel: String
    ) -> ActivityTaskNode {
        let indicator = rawTask["indicators"]?.arrayValue?.first
        let cp = (rawTask["checkpoints"] ?? rawTask["check_points"] ?? rawTask["accumulative_check_points"])?.arrayValue?.first
        let cpProgress = cp?["list"]?.arrayValue?.first
        let rewardInfo = cp?["reward_info"] ?? rawTask["reward_info"]
        let current = indicator?["cur_value"]?.doubleValue ?? rawTask["cur_value"]?.doubleValue ?? cpProgress?["cur_value"]?.doubleValue
        let target = cpProgress?["limit"]?.doubleValue ?? indicator?["limit"]?.doubleValue ?? rawTask["limit"]?.doubleValue
        let name = nonEmpty(rawTask["task_name"] ?? rawTask["taskName"] ?? cp?["alias"]) ?? taskID
        let des = nonEmpty(rawTask["task_des"] ?? rawTask["taskDes"] ?? rawTask["description"]) ?? ""
        let award = nonEmpty(rewardInfo?["award_name"] ?? cp?["awardname"] ?? cp?["award_name"] ?? rawTask["award_name"]) ?? ""
        let awardImg = rewardInfo.flatMap { extractAwardImageURL(from: $0) }
            ?? cp.flatMap { extractAwardImageURL(from: $0) }
            ?? extractAwardImageURL(from: rawTask)
        let status = (rawTask["task_status"] ?? rawTask["taskStatus"] ?? cp?["status"] ?? rawTask["status"])?.intValue
        return ActivityTaskNode(
            id: taskID,
            parentTaskID: taskID,
            taskName: name,
            taskDescription: des,
            awardName: award,
            awardImageURL: awardImg,
            current: current,
            target: target,
            taskStatus: status,
            groupLabel: groupLabel,
            isActivityTask: true
        )
    }

    private static func extractRawTaskIDs(in value: JSONValue) -> [String] {
        var ids: [String] = []
        var seen = Set<String>()
        func walk(_ v: JSONValue) {
            if let list = v.arrayValue {
                list.forEach(walk)
            } else if let entries = v.orderedObjectEntries {
                if let id = nonEmpty(v["taskId"] ?? v["task_id"]), seen.insert(id).inserted {
                    ids.append(id)
                }
                for (_, child) in entries {
                    walk(child)
                }
            }
        }
        walk(value)
        return ids
    }

    private static func collectTaskishDicts(_ value: JSONValue, into result: inout [JSONValue]) {
        if let list = value.arrayValue {
            for item in list { collectTaskishDicts(item, into: &result) }
        } else if let entries = value.orderedObjectEntries {
            let keys = Set(entries.map(\.key))
            let markers: Set<String> = [
                "task_id", "taskId", "taskid", "id", "task_name", "name", "title",
                "status", "state", "task_status", "receive_status", "can_receive", "is_receive",
                "progress", "current", "target", "total",
            ]
            let isTaskish = !keys.isDisjoint(with: markers)
            if isTaskish { result.append(value) }
            for (k, child) in entries {
                if isTaskish && ["check_points", "checkpoints", "indicators", "list"].contains(k) {
                    continue
                }
                collectTaskishDicts(child, into: &result)
            }
        }
    }

    private static func extractProgressValues(_ node: JSONValue) -> (Double?, Double?) {
        let curKeys = ["current", "progress", "now", "finish", "cur_value", "curValue", "current_value", "currentValue", "finished", "done", "num", "count"]
        let tgtKeys = ["target", "total", "require", "max", "limit", "target_value", "targetValue", "require_value", "requireValue", "need", "goal"]
        let cur = curKeys.compactMap { node[$0]?.doubleValue }.first
        let tgt = tgtKeys.compactMap { node[$0]?.doubleValue }.first
        if cur != nil || tgt != nil { return (cur, tgt) }
        for key in ["indicators", "list"] {
            if let first = node[key]?.arrayValue?.first {
                return (first["cur_value"]?.doubleValue, first["limit"]?.doubleValue)
            }
        }
        return (nil, nil)
    }

    private static func buildGroupHeader(
        nodes: [ActivityTaskNode],
        groupLabel: String,
        allReceived: Bool,
        nowTimestamp: TimeInterval
    ) -> String {
        let periods = nodes.compactMap { n -> (TimeInterval, TimeInterval)? in
            guard let s = n.activeStart, let e = n.activeEnd else { return nil }
            return (s, e)
        }
        let activePeriods = periods.filter { $0.0 <= nowTimestamp && nowTimestamp < $0.1 }
        let displayLabel: String
        if !nodes.contains(where: \.usesCalendarSchedule), let maxEnd = activePeriods.map(\.1).max() {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = bilibiliTimeZone
            let dt = Date(timeIntervalSince1970: maxEnd)
            let c = cal.dateComponents([.month, .day, .hour, .minute], from: dt)
            let timeStr = String(format: "%d月%d日 %02d:%02d", c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0)
            displayLabel = "\(groupLabel)（B站当前生效，有效至 \(timeStr)）"
        } else {
            displayLabel = groupLabel
        }

        if allReceived {
            return "全部奖励已领完 · \(displayLabel) · 共 \(nodes.count) 项"
        }
        let prefix: String
        if !periods.isEmpty && periods.allSatisfy({ $0.1 <= nowTimestamp }) {
            prefix = "最近一场"
        } else if !periods.isEmpty && periods.allSatisfy({ $0.0 > nowTimestamp }) {
            prefix = "下一场"
        } else {
            prefix = "当前场次"
        }
        return "\(prefix)：\(displayLabel) · 共 \(nodes.count) 项奖励"
    }

    private static func withinStageSortPredicate(_ lhs: ActivityTaskNode, _ rhs: ActivityTaskNode) -> Bool {
        let lt = lhs.target ?? 999_999
        let rt = rhs.target ?? 999_999
        if lt != rt { return lt < rt }
        let lg = lhs.groupIndex ?? 999
        let rg = rhs.groupIndex ?? 999
        if lg != rg { return lg < rg }
        if lhs.displayName != rhs.displayName { return lhs.displayName < rhs.displayName }
        return lhs.id < rhs.id
    }

    private static func sortPredicate(_ lhs: ActivityTaskNode, _ rhs: ActivityTaskNode) -> Bool {
        let lg = lhs.groupIndex ?? 999
        let rg = rhs.groupIndex ?? 999
        if lg != rg { return lg < rg }
        let lt = lhs.target ?? 999_999
        let rt = rhs.target ?? 999_999
        if lt != rt { return lt < rt }
        if lhs.displayName != rhs.displayName { return lhs.displayName < rhs.displayName }
        return lhs.id < rhs.id
    }

    private static func extractAwardImageURL(from node: JSONValue) -> URL? {
        for key in ["award_img", "awardImg", "award_icon", "icon", "pic"] {
            if let url = BilibiliSigning.httpsMediaURL(node[key]?.stringValue) {
                return url
            }
        }
        if let reward = node["reward_info"] {
            for key in ["icon", "award_img", "awardImg", "pic"] {
                if let url = BilibiliSigning.httpsMediaURL(reward[key]?.stringValue) {
                    return url
                }
            }
        }
        return nil
    }

    private static func nonEmpty(_ value: JSONValue?) -> String? {
        value?.nonEmptyStringValue
    }
}
