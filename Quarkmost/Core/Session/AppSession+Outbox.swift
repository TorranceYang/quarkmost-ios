import Foundation

/// A message waiting for the server: shown in its conversation as sending (dimmed, then a spinner)
/// or, if it couldn't be sent, as failed with Retry / Delete.
public struct OutboxEntry: Codable, Sendable {
    public var post: Post
    public var fileIds: [String]
    public var failed: Bool
}

extension AppSession {
    /// Give up on one attempt after this long: on a bad connection the request can otherwise hang.
    private static let sendTimeout: Duration = .seconds(30)

    /// Unsent messages in a conversation (a thread, or the channel itself when `rootId` is nil).
    public func outboxPosts(channelId: String) -> [OutboxEntry] {
        outbox.values.filter { $0.post.channelId == channelId }
    }

    public func isFailed(pendingId: String) -> Bool { outbox[pendingId]?.failed ?? false }

    /// Sends a message, keeping it in the outbox until the server confirms it.
    public func enqueue(_ pending: Post, fileIds: [String]) {
        outbox[pending.id] = OutboxEntry(post: pending, fileIds: fileIds, failed: false)
        saveOutbox()
        deliver(pending.id, checkFirst: false)
    }

    public func retry(pendingId: String) {
        guard outbox[pendingId] != nil else { return }
        outbox[pendingId]?.failed = false
        saveOutbox()
        notify(outbox[pendingId]!.post.channelId, .outboxChanged)
        deliver(pendingId, checkFirst: true)
    }

    public func discard(pendingId: String) {
        guard let entry = outbox.removeValue(forKey: pendingId) else { return }
        outboxTasks.removeValue(forKey: pendingId)?.cancel()
        saveOutbox()
        notify(entry.post.channelId, .outboxChanged)
    }

    /// On (re)connecting: resend anything still unsent, including from before the app was closed.
    func resumeOutbox() {
        for id in outbox.keys where outboxTasks[id] == nil {
            outbox[id]?.failed = false
            if let channelId = outbox[id]?.post.channelId { notify(channelId, .outboxChanged) }
            deliver(id, checkFirst: true)
        }
        saveOutbox()
    }

    /// `checkFirst`: an earlier attempt may have reached the server even though we never heard back
    /// (the train-tunnel case), so look for it before sending a duplicate.
    private func deliver(_ id: String, checkFirst: Bool) {
        guard let entry = outbox[id] else { return }
        outboxTasks[id]?.cancel()
        outboxTasks[id] = Task { [weak self] in
            guard let self else { return }
            let post = entry.post
            do {
                if checkFirst, let existing = try await alreadySent(post) {
                    confirmOutbox(id, with: existing)
                    return
                }
                #if DEBUG
                // Launch with `-QMStallSends YES` to see the sending and failed states without a bad network.
                if UserDefaults.standard.bool(forKey: "QMStallSends") {
                    try await withTimeout(Self.sendTimeout) { try await Task.sleep(for: .seconds(3600)) }
                }
                #endif
                let sent = try await withTimeout(Self.sendTimeout) { [client] in
                    try await client.createPost(channelId: post.channelId, message: post.message,
                                                rootId: post.rootId.isEmpty ? nil : post.rootId,
                                                fileIds: entry.fileIds, pendingPostId: id)
                }
                confirmOutbox(id, with: sent)
            } catch {
                guard !Task.isCancelled, outbox[id] != nil else { return }
                outboxTasks[id] = nil
                outbox[id]?.failed = true
                saveOutbox()
                notify(post.channelId, .outboxChanged)
            }
        }
    }

    /// The server has the message (its reply, or the WebSocket echo carrying our pending ID).
    func confirmOutbox(_ id: String, with sent: Post) {
        outboxTasks[id] = nil
        guard outbox.removeValue(forKey: id) != nil else { return }
        saveOutbox()
        // Conversations swap their pending copy for the real post by its pending ID, as for the
        // WebSocket echo. The server doesn't store pending IDs, so a post found by `alreadySent`
        // has none: hand it over with ours.
        notify(sent.channelId, .posted(sent.withPendingId(id)))
        notify(sent.channelId, .outboxChanged)
    }

    /// The server keeps no pending IDs, so match on author, text, thread and files, posted no
    /// earlier than our copy (allowing for clock differences).
    private func alreadySent(_ pending: Post) async throws -> Post? {
        let recent = try await withTimeout(Self.sendTimeout) { [client] in
            try await client.posts(channelId: pending.channelId, since: pending.createAt - 120_000)
        }
        let files = outbox[pending.id]?.fileIds.count ?? 0
        return recent.orderedPosts.first {
            $0.userId == pending.userId && $0.message == pending.message && $0.rootId == pending.rootId
                && ($0.fileIds?.count ?? 0) == files && $0.deleteAt == 0
        }
    }

    private func saveOutbox() { DiskCache.save(outbox, key: "outbox") }
}

struct TimeoutError: Error {}

/// Runs `work`, cancelling it and throwing `TimeoutError` if it takes longer than `limit`.
func withTimeout<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await work() }
        group.addTask { try await Task.sleep(for: limit); throw TimeoutError() }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}

extension Post {
    func withPendingId(_ pendingId: String) -> Post {
        Post(id: id, createAt: createAt, updateAt: updateAt, editAt: editAt, deleteAt: deleteAt, userId: userId,
             channelId: channelId, rootId: rootId, message: message, type: type, props: props, fileIds: fileIds,
             metadata: metadata, pendingPostId: pendingId, replyCount: replyCount, isPinned: isPinned,
             isFollowing: isFollowing)
    }
}
