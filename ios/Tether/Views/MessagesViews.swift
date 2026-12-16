import Perception
import SwiftUI
import TetherCore

struct MessagesView: View {
    @Environment(\.appModel) private var model
    @Environment(\.router) private var router
    @State private var search = ""
    @State private var path: [Int64] = []
    @State private var composing = false
    @State private var composeTo = ""
    @State private var deleting: Conversation?
    @State private var blocking: String?
    @State private var editMode: EditMode = .inactive
    @State private var selection: Set<Int64> = []
    @State private var unreadOnly = false
    @State private var category: SmsCategory = .all
    @State private var showStarred = false
    @State private var showScheduled = false
    @State private var confirmDeleteSelected = false
    /// "Read All" from the row at the top of the list: asks first (it marks the texts read on the Android phone too).
    @State private var confirmReadAll = false

    private var selecting: Bool { editMode.isEditing }
    private var visibleConversations: [Conversation] {
        _ = model.smsAnalysisRevision
        var list = model.conversations
        if unreadOnly { list = list.filter { $0.unread > 0 } }
        if category != .all {
            list = list.filter {
                let c = model.analysis(for: $0.last)?.category
                    ?? SmsClassifier.analyze(sender: $0.last.addr, body: $0.last.body).category
                return c == category
            }
        }
        return list
    }
    /// Only conversations that are still on screen are acted on: one deleted or filtered out meanwhile is not.
    private var selected: [Conversation] { visibleConversations.filter { selection.contains($0.thread) } }

    private func startSelecting() {
        hideKeyboard()
        search = ""
        selection = []
        withAnimation { editMode = .active }
    }

    private func finishSelecting() {
        selection = []
        withAnimation { editMode = .inactive }
    }

    /**
     * The list always has a selection, so it offers the two-finger swipe that selects several conversations at once, as
     * Messages does (#93). Outside selecting, a row the list selects by a tap is opened and not kept (since 1.3.1 a tap
     * must open the conversation); several rows (the two-finger swipe) start selecting with them. A search hit's tag is
     * a message id, never kept as a conversation: its conversation opens.
     */
    private func listSelection(hits: [Sms]) -> Binding<Set<Int64>> {
        Binding(get: { selecting ? selection : [] }, set: { new in
            if selecting { selection = new; return }
            if !search.isEmpty {
                if let id = new.first, let hit = hits.first(where: { $0.id == id }) { path = [hit.thread] }
                return
            }
            if new.count > 1 {
                hideKeyboard()
                selection = new
                withAnimation { editMode = .active }
            } else if let t = new.first {
                path = [t]
            }
        })
    }

    @ViewBuilder private func muteButton(_ c: Conversation) -> some View {
        let muted = model.isMuted(c.thread)
        Button { model.setMuted(c.thread, !muted) } label: {
            Label(muted ? "Show Alerts" : "Hide Alerts", systemImage: muted ? "bell" : "bell.slash")
        }
    }

    @ViewBuilder private func conversationMenu(_ c: Conversation) -> some View {
        muteButton(c)
        if model.isBlocked(c.address) {
            Button { model.setBlocked(c.address, false) } label: { Label("Unblock", systemImage: "hand.raised.slash") }
        } else {
            Button(role: .destructive) { blocking = c.address } label: { Label("Block", systemImage: "hand.raised") }
        }
        Button(role: .destructive) { deleting = c } label: { Label("Delete", systemImage: "trash") }
    }

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        let deletingTitle = deleting.map { model.displayName($0.address) } ?? ""
        let blockingTitle = blocking.map { model.displayName($0) } ?? ""
        let selectedItems = selecting ? selected : []
        let hitRows: [(sms: Sms, sender: String)] = (!search.isEmpty && !selecting)
            ? searchHits.map { ($0, model.displayName($0.addr)) }
            : []
        NavigationStack(path: $path) {
            messagesList(hitRows: hitRows)
            .listStyle(.plain)
            .accessibilityIdentifier("messages.list")
            .environment(\.editMode, $editMode)
            .overlay {
                WithPerceptionTracking {
                    if model.conversations.isEmpty && search.isEmpty {
                        EmptyStateView(model.syncing ? "Syncing…" : "No messages",
                                               systemImage: "message",
                                               description: Text(model.isPaired ? "" : "Pair with your Android phone in the Link tab."))
                    } else if (unreadOnly || category != .all) && visibleConversations.isEmpty && search.isEmpty {
                        EmptyStateView(unreadOnly ? "No Unread Messages" : "No Matching Messages", systemImage: "envelope.open")
                    }
                }
            }
            .confirmationDialog("Mark all as read?", isPresented: $confirmReadAll, titleVisibility: .visible) {
                Button("Read All") { model.markAllRead() }
                    .accessibilityIdentifier("messages.readAllConfirm")
            } message: {
                WithPerceptionTracking {
                    Text("\(model.unreadTotal) unread messages will be marked as read here, on your Android phone and on your other devices.")
                }
            }
            .confirmationDialog("\(selectedItems.count) Selected", isPresented: $confirmDeleteSelected, titleVisibility: .visible) {
                Button(selectedItems.count == 1 ? LocalizedStringKey("Delete Conversation") : LocalizedStringKey("Delete \(selectedItems.count) Conversations"),
                       role: .destructive) {
                    model.deleteConversations(selectedItems.map(\.thread))
                    finishSelecting()
                }
            } message: {
                Text(selectedItems.count == 1 ? LocalizedStringKey("This conversation will be deleted from your Android phone and all your devices.")
                     : LocalizedStringKey("These conversations will be deleted from your Android phone and all your devices."))
            }
            .confirmationDialog(deletingTitle,
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                if let c = deleting {
                    Button("Delete Conversation", role: .destructive) { model.deleteConversation(c.thread) }
                }
            } message: {
                Text("This conversation will be deleted from your Android phone and all your devices.")
            }
            .confirmationDialog(blockingTitle,
                                isPresented: Binding(get: { blocking != nil }, set: { if !$0 { blocking = nil } }), titleVisibility: .visible) {
                if let n = blocking {
                    Button("Block Contact", role: .destructive) { model.setBlocked(n, true) }
                }
            } message: {
                Text("You will not receive phone calls or messages from people on the block list.")
            }
            .searchable(text: $search, prompt: Text("Search messages"))
            .scrollDismissesKeyboard(.immediately)
            .refreshable { model.requestSync() }
            .navigationTitle(unreadOnly ? LocalizedStringKey("Unread") : LocalizedStringKey("Messages"))
            .toolbar(selecting ? .hidden : .automatic, for: .tabBar)
            .toolbar { messagesToolbar }
            .navigationDestination(for: Int64.self) { ThreadView(thread: $0) }
            .navigationDestination(isPresented: $showStarred) { StarredMessagesView() }
            .navigationDestination(isPresented: $showScheduled) { ScheduledMessagesView() }
            .sheet(isPresented: $composing, onDismiss: { composeTo = "" }) {
                ComposeView(initialTo: composeTo) { thread in
                    composing = false
                    if let thread { path = [thread] }
                }
                .environment(\.appModel, AppModel.shared).environment(\.router, Router.shared)
            }
            .onChangeCompat(of: router.openThread) { t in
                if let t { finishSelecting(); path = [t]; router.openThread = nil }
            }
            // "Send message" on a number inside a bubble: its conversation, or a new one.
            .onChangeCompat(of: router.composeTo) { n in
                guard let n else { return }
                router.composeTo = nil
                if let t = model.thread(for: n) { path = [t] } else { composeTo = n; path = []; composing = true }
            }
            // A notification tapped before this tab was ever shown sets the thread before we exist.
            .onAppear {
                if let t = router.openThread { path = [t]; router.openThread = nil }
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("-TetherDemoCompose") { composing = true }   // keyboard screenshots
                if ProcessInfo.processInfo.arguments.contains("-TetherDemoSelect") {   // selection screenshots
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { startSelecting(); selection = [2, 3] }
                }
                #endif
            }
        }
    }

    @ToolbarContentBuilder private var messagesToolbar: some ToolbarContent {
        ToolbarItem(placement: .navigationBarLeading) {
            WithPerceptionTracking {
                if selecting {
                    let all = !visibleConversations.isEmpty && selected.count == visibleConversations.count
                    Button(all ? LocalizedStringKey("Deselect All") : LocalizedStringKey("Select All")) {
                        selection = all ? [] : Set(visibleConversations.map(\.thread))
                    }
                    .accessibilityIdentifier("messages.selectAll")
                } else {
                    let hasConversations = !model.conversations.isEmpty
                    let hasUnread = model.unreadTotal > 0
                    let autoMuteAds = model.autoMuteAds
                    Menu {
                        Button { startSelecting() } label: { Label("Select Messages", systemImage: "checkmark.circle") }
                            .disabled(!hasConversations)
                        Button { model.markAllRead() } label: { Label("Read All", systemImage: "envelope.open") }
                            .disabled(!hasUnread)
                        Picker("Filter", selection: $unreadOnly) {
                            Label("All Messages", systemImage: "message").tag(false)
                            Label("Unread", systemImage: "message.badge").tag(true)
                        }
                        Divider()
                        Button { showStarred = true } label: {
                            Label("Starred Messages", systemImage: "star")
                        }
                        .accessibilityIdentifier("messages.starred")
                        Button { showScheduled = true } label: {
                            Label("Scheduled Messages", systemImage: "clock")
                        }
                        .accessibilityIdentifier("messages.scheduled")
                        Toggle(isOn: Binding(get: { autoMuteAds }, set: { model.setAutoMuteAds($0) })) {
                            Label("Mute promotional ads", systemImage: "bell.slash")
                        }
                    } label: { Text("Edit") }
                    .accessibilityIdentifier("messages.edit")
                }
            }
        }
        ToolbarItem(placement: .navigationBarTrailing) {
            WithPerceptionTracking {
                if selecting {
                    Button { finishSelecting() } label: { Text("Done").fontWeight(.semibold) }
                        .accessibilityIdentifier("messages.done")
                } else {
                    Button { hideKeyboard(); composing = true } label: { Image(systemName: "square.and.pencil") }
                        .disabled(!model.linkState.isConnected)
                        .accessibilityIdentifier("messages.compose")
                }
            }
        }
        ToolbarItemGroup(placement: .bottomBar) {
            WithPerceptionTracking {
                if selecting {
                    Button("Read") {
                        model.markRead(threads: selected.map(\.thread))
                        finishSelecting()
                    }
                    .disabled(!selected.contains { $0.unread > 0 })
                    .accessibilityIdentifier("messages.read")
                    Spacer()
                    Text("\(selected.count) Selected").font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityIdentifier("messages.selectedCount")
                    Spacer()
                    Button("Delete", role: .destructive) { confirmDeleteSelected = true }
                        .disabled(selected.isEmpty || !model.linkState.isConnected)
                        .accessibilityIdentifier("messages.delete")
                }
            }
        }
    }

    private var searchHits: [Sms] {
        let q = search.lowercased()
        _ = q
        return model.data.sms.filter { SearchText.matches(search, names: [$0.body, model.name(for: $0.addr) ?? ""], numbers: [$0.addr]) }
            .sorted { $0.date > $1.date }.prefix(200).map { $0 }
    }

    @ViewBuilder private func messagesList(hitRows: [(sms: Sms, sender: String)]) -> some View {
        // A tap on a row opens it, two fingers swiped down the rows select them (listSelection).
        List(selection: listSelection(hits: hitRows.map(\.sms))) {
            WithPerceptionTracking {
                // Search hits are messages, whose ids must not mix with the selected conversations' ids.
                if !search.isEmpty && !selecting {
                    if hitRows.isEmpty { Text("No results").foregroundStyle(.secondary) }
                    ForEach(hitRows, id: \.sms.id) { row in
                        NavigationLink(value: row.sms.thread) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.sender).font(.subheadline.weight(.semibold))
                                Text(MessageText.plain(row.sms.body)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        .accessibilityIdentifier("searchHit.\(row.sms.id)")
                    }
                } else {
                    if !selecting && !model.conversations.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(SmsCategory.allCases, id: \.self) { cat in
                                    Button {
                                        category = cat
                                    } label: {
                                        Text(cat.titleKey)
                                            .font(.caption.weight(.semibold))
                                            .padding(.horizontal, 12).padding(.vertical, 6)
                                            .background(category == cat ? Color("AccentColor") : Color(.tertiarySystemFill), in: Capsule())
                                            .foregroundStyle(category == cat ? Color.white : Color.primary)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("messages.filter.\(cat.rawValue)")
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .listRowSeparator(.hidden)
                    }
                    // Many unread texts (an SMS app's backlog): Read All in plain sight, not only in the Edit menu.
                    if !selecting && model.unreadTotal > 0 {
                        HStack {
                            Label("\(model.unreadTotal) unread", systemImage: "envelope.badge")
                                .font(.subheadline).foregroundStyle(.secondary)
                                .accessibilityIdentifier("messages.unreadCount")
                            Spacer()
                            Button("Read All") { confirmReadAll = true }
                                .buttonStyle(.borderless)
                                .font(.subheadline.weight(.semibold))
                                .accessibilityIdentifier("messages.readAllRow")
                        }
                    }
                    ForEach(visibleConversations) { c in
                        WithPerceptionTracking {
                            NavigationLink(value: c.thread) { ConversationRow(conversation: c) }
                                .accessibilityIdentifier("conversation.\(c.thread)")
                                .swipeActions(edge: .leading) {
                                    if c.unread > 0 {
                                        Button { model.markRead(threads: [c.thread]) } label: { Label("Read", systemImage: "envelope.open") }
                                            .tint(.blue)
                                    }
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    WithPerceptionTracking {
                                        Button(role: .destructive) { deleting = c } label: { Label("Delete", systemImage: "trash") }
                                        muteButton(c).tint(.indigo)
                                    }
                                }
                                .contextMenu {
                                    WithPerceptionTracking {
                                        conversationMenu(c)
                                    }
                                }
                        }
                    }
                }
            }
        }
    }
}

struct ConversationRow: View {
    @Environment(\.appModel) private var model
    let conversation: Conversation

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        HStack(spacing: 10) {
            // Unread marker, where Messages puts it.
            Circle().fill(conversation.unread > 0 ? Color.blue : Color.clear).frame(width: 10, height: 10)
            Avatar(name: model.displayName(conversation.address), photo: model.photo(for: conversation.address), size: 46)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    Text(model.displayName(conversation.address)).font(.body.weight(.semibold)).lineLimit(1)
                    if model.isMuted(conversation.thread) {
                        Image(systemName: "moon.fill").font(.caption).foregroundStyle(.secondary)
                            .accessibilityLabel(Text("Alerts hidden"))
                    }
                    if model.isBlocked(conversation.address) {
                        Image(systemName: "hand.raised.fill").font(.caption).foregroundStyle(.secondary)
                            .accessibilityLabel(Text("Blocked"))
                    }
                    Spacer()
                    Text(shortTime(conversation.last.date)).font(.subheadline).foregroundStyle(.secondary)
                }
                Text(MessageText.plain(conversation.last.body)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .topLeading)
                if let sim = model.simName(conversation.last.sub) {
                    Label(sim, systemImage: "simcard").font(.caption2).foregroundStyle(.secondary).labelStyle(.titleAndIcon)
                }
            }
        }
        .padding(.vertical, 2)
        .listRowInsets(EdgeInsets(top: 6, leading: 8, bottom: 6, trailing: 14))
        .alignmentGuide(.listRowSeparatorLeading) { _ in 76 }
    }
}

struct ThreadView: View {
    @Environment(\.appModel) private var model
    let thread: Int64
    @State private var sub: Int?
    @State private var confirmDelete = false
    @State private var confirmBlock = false
    /// Selecting messages (to delete, copy or forward several).
    @State private var selecting = false
    @State private var picked: Set<Int64> = []
    /// How many of the newest messages are drawn ([ThreadWindow]); "Show earlier messages" adds more.
    @State private var shownCount = ThreadWindow.page
    @State private var confirmDeletePicked = false
    @State private var selectingText: Sms?
    @State private var forwarding: ForwardDraft?
    @State private var scheduling = false
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    private var address: String { model.messages(thread: thread).last?.addr ?? "" }

    /// The id of the transcript's end, below the last bubble and its status line.
    static let endID = "thread.end"
    /// Changes when the transcript's end changes: a text added or removed, the newest one replaced (a sent text's
    /// placeholder by the Android phone's row) or its state changing (sending, sent, not delivered).
    static func tailKey(_ messages: [Sms]) -> String {
        guard let last = messages.last else { return "0" }
        return "\(messages.count)-\(last.id)-\(last.box)"
    }

    /// One row of the transcript: the message plus what Messages derives from its neighbours.
    private struct Row: Identifiable {
        let message: Sms
        let header: String?      // centred day/time line above the bubble
        let tail: Bool           // last bubble of a run from the same side
        let status: String?      // under the newest outgoing bubble
        let failed: Bool
        var id: Int64 { message.id }
    }

    private func rows(_ msgs: [Sms]) -> [Row] {
        var out: [Row] = []
        let lastMine = msgs.last(where: { !$0.incoming })?.id
        for (i, m) in msgs.enumerated() {
            let prev = i > 0 ? msgs[i - 1] : nil
            let next = i + 1 < msgs.count ? msgs[i + 1] : nil
            let gap: Int64 = 15 * 60_000
            // With two SIMs the line above a run says which SIM it is on, and a change of SIM starts a new run.
            let sim = model.simName(m.sub)
            let simChanged = sim != nil && prev != nil && prev!.sub != m.sub
            let header = (prev == nil || m.date - prev!.date > gap || simChanged)
                ? transcriptTime(m.date) + (sim.map { " · \($0)" } ?? "") : nil
            let tail = next == nil || next!.incoming != m.incoming || next!.date - m.date > gap
            var status: String?
            if m.box == 5 { status = String(localized: "Not Delivered") }
            else if m.box == 4 || m.box == 6 { status = String(localized: "Sending…") }
            else if m.id == lastMine && !m.incoming { status = String(localized: "Sent as Text Message") }
            out.append(Row(message: m, header: header, tail: tail, status: status, failed: m.box == 5))
        }
        return out
    }

    private func startSelecting(_ id: Int64) {
        hideKeyboard()
        picked = [id]
        withAnimation { selecting = true }
    }

    private func finishSelecting() {
        picked = []
        withAnimation { selecting = false }
    }

    private func forward(_ messages: [Sms]) {
        hideKeyboard()
        forwarding = ForwardDraft(body: messages.joinedText)
        finishSelecting()
    }

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        let msgs = model.messages(thread: thread)
        // Reaction texts show on the message they quote, not as bubbles of their own.
        let reacted = ReactedThread(msgs)
        let name = model.displayName(address)
        // In the transcript's order, of the bubbles shown (reaction texts folded into one are not); a message deleted
        // meanwhile is no longer selected.
        let shown = reacted.messages
        let chosen = shown.filter { picked.contains($0.id) }
        let allChosen = !shown.isEmpty && chosen.count == shown.count
        ScrollViewReader { proxy in
            WithPerceptionTracking {
                ScrollView {
                    // A plain stack of the newest messages, not a LazyVStack: with bubbles of very different heights the
                    // lazy stack's estimated height put the bottom far past the real end, and long threads opened on a
                    // blank screen until scrolled up (owner, 2026-12-01; the UI test's thread measured 388 screens).
                    let all = rows(reacted.messages)
                    let window = ThreadWindow.visible(all.count, shown: shownCount)
                    VStack(spacing: 0) {
                        if window.lowerBound > 0 {
                            Button {
                                let first = all[window.lowerBound].message.id
                                shownCount += ThreadWindow.page
                                DispatchQueue.main.async { proxy.scrollTo(first, anchor: .top) }
                            } label: {
                                Label("Show earlier messages", systemImage: "arrow.up.circle")
                                    .font(.footnote.weight(.semibold))
                            }
                            .buttonStyle(.borderless)
                            .padding(.vertical, 10)
                            .accessibilityIdentifier("thread.earlier")
                        }
                        ForEach(all[window]) { r in
                            if let h = r.header {
                                Text(h).font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                                    .padding(.top, 14).padding(.bottom, 6)
                            }
                            Bubble(message: r.message, tail: r.tail, reactions: reacted.reactions[r.message.id] ?? [],
                                   reactionTexts: reacted.folded[r.message.id] ?? [],
                                   onReact: { model.sendSms(to: address, body: $0, sub: sub) },
                                   onSelectText: { hideKeyboard(); selectingText = r.message },
                                   onForward: { forward([r.message]) },
                                   onSelect: { startSelecting(r.message.id) })
                                .modifier(SelectableRow(id: r.message.id, selecting: selecting, picked: picked.contains(r.message.id), label: r.message.body) {
                                    picked.formSymmetricDifference([r.message.id])
                                })
                                .padding(.bottom, r.tail ? 8 : 2)
                                .id(r.message.id)
                            if let st = r.status {
                                Text(st).font(.caption2.weight(r.failed ? .semibold : .regular))
                                    .foregroundStyle(r.failed ? Color.red : Color.secondary)
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                    .padding(.trailing, 6).padding(.top, -4).padding(.bottom, 8)
                            }
                        }
                        // The very end of the transcript, below the last status line ("Sending…", "Sent as Text Message"):
                        // scrolling to the last bubble left that line, and after a send the newest text, under the composer.
                        Color.clear.frame(height: 1).id(ThreadView.endID)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 8)
                }
                .accessibilityIdentifier("thread.transcript")
                .bottomAnchoredCompat(proxy, last: reacted.messages.isEmpty ? nil : ThreadView.endID)
                .scrollDismissesKeyboard(.interactively)
                // A new text, a sent text taking its place from the Android phone (same count, new id) or its status changing:
                // to the end, after the layout has the new rows.
                .onChangeCompat(of: ThreadView.tailKey(reacted.messages)) { _ in
                    DispatchQueue.main.async { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(ThreadView.endID, anchor: .bottom) } }
                }
                // The keyboard coming up (the composer focused) shortens the transcript: keep its end in view, as Messages does.
                .onChangeCompat(of: focused) { on in
                    guard on else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { withAnimation { proxy.scrollTo(ThreadView.endID, anchor: .bottom) } }
                }
                .onChangeCompat(of: msgs.count) { _ in
                    if model.appActive { model.markRead(thread: thread) }
                    // A text from the other side on another SIM: the reply goes out on that one (see TextSim).
                    let preferred = model.preferredSim(for: address)
                    if preferred != sub { sub = preferred }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            WithPerceptionTracking {
                if selecting { selectionBar(chosen) } else {
                    VStack(spacing: 0) {
                        let queued = model.scheduledSms.filter { PhoneNumber.matchKey($0.to) == PhoneNumber.matchKey(address) }
                        if !queued.isEmpty {
                            VStack(spacing: 6) {
                                ForEach(queued, id: \.id) { item in
                                    HStack(spacing: 8) {
                                        Image(systemName: item.err != nil ? "exclamationmark.triangle.fill" : "clock")
                                            .font(.caption)
                                            .foregroundStyle(item.err != nil ? Color.orange : Color("AccentColor"))
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(item.body).font(.caption).lineLimit(1)
                                            Text(Date(millis: item.at).formatted(date: .abbreviated, time: .shortened))
                                                .font(.caption2)
                                                .foregroundStyle(item.err != nil ? .orange : .secondary)
                                        }
                                        Spacer()
                                        Button("Cancel") { model.unscheduleSms(id: item.id) }
                                            .font(.caption.weight(.semibold))
                                    }
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(Color(.secondarySystemBackground))
                                }
                            }
                        }
                        ThreadComposer(address: address, focused: $focused,
                                       sub: Binding(get: { sub }, set: { sub = $0; model.setPreferredSim($0, for: address) }),
                                       onSchedule: model.status?.tools?.schedule == true ? { scheduling = true } : nil)
                    }
                }
            }
        }
        .sheet(isPresented: $scheduling) {
            WithPerceptionTracking {
                ScheduleSmsSheet(initialTo: address, initialBody: model.draft(for: address), sub: sub)
                    .environment(\.appModel, AppModel.shared)
            }
        }
        .navigationBarBackButtonHidden(selecting)
        // Like Messages: no tab bar inside a conversation (it sat under the composer and the keyboard).
        .toolbar(.hidden, for: .tabBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                if selecting {
                    Button(allChosen ? LocalizedStringKey("Deselect All") : LocalizedStringKey("Select All")) {
                        picked = allChosen ? [] : Set(shown.map(\.id))
                    }
                }
            }
            ToolbarItem(placement: .principal) {
                WithPerceptionTracking {
                    if selecting {
                        Text("\(chosen.count) Selected").font(.headline)
                            .accessibilityIdentifier("thread.selectedCount")
                    } else {
                        VStack(spacing: 1) {
                            Avatar(name: name, photo: model.photo(for: address), size: 26)
                            Text(name).font(.caption2).lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("thread.title")
                    }
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                WithPerceptionTracking {
                    if !selecting {
                        Button { model.call(address, rememberedFor: address) } label: { Image(systemName: "phone") }
                            .disabled(!model.linkState.isConnected || address.isEmpty)
                            .accessibilityIdentifier("thread.call")
                    }
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                WithPerceptionTracking {
                    if selecting {
                        Button { finishSelecting() } label: { Text("Done").fontWeight(.semibold) }
                            .accessibilityIdentifier("thread.done")
                    } else {
                        let muted = model.isMuted(thread)
                        let blocked = model.isBlocked(address)
                        Menu {
                            Color.clear.frame(width: 0, height: 0).onAppear { focused = false }
                            Button { model.setMuted(thread, !muted) } label: {
                                Label(muted ? "Show Alerts" : "Hide Alerts", systemImage: muted ? "bell" : "bell.slash")
                            }
                            if blocked {
                                Button { model.setBlocked(address, false) } label: { Label("Unblock this Caller", systemImage: "hand.raised.slash") }
                            } else {
                                Button(role: .destructive) { confirmBlock = true } label: { Label("Block this Caller", systemImage: "hand.raised") }
                            }
                            Button(role: .destructive) { confirmDelete = true } label: { Label("Delete Conversation", systemImage: "trash") }
                        } label: { Image(systemName: "ellipsis.circle") }
                        .disabled(!model.linkState.isConnected || address.isEmpty)
                        .accessibilityIdentifier("thread.menu")
                    }
                }
            }
        }
        .confirmationDialog("\(chosen.count) Selected", isPresented: $confirmDeletePicked, titleVisibility: .visible) {
            Button(chosen.count == 1 ? LocalizedStringKey("Delete Message") : LocalizedStringKey("Delete \(chosen.count) Messages"),
                   role: .destructive) {
                // The reactions on a deleted message go with it (they would come back as texts of their own).
                model.deleteMessages(chosen.flatMap { [$0.id] + (reacted.folded[$0.id] ?? []) })
                finishSelecting()
            }
        } message: {
            Text(chosen.count == 1 ? LocalizedStringKey("This message will be deleted from your Android phone and all your devices.")
                 : LocalizedStringKey("These messages will be deleted from your Android phone and all your devices."))
        }
        .sheet(item: $selectingText) { SelectTextView(text: $0.body) }
        .sheet(item: $forwarding) { draft in
            ComposeView(initialBody: draft.body) { sentTo in
                forwarding = nil
                if let sentTo { Router.shared.open(thread: sentTo) }
            }
            .environment(\.appModel, AppModel.shared).environment(\.router, Router.shared)
        }
        .confirmationDialog(name, isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Conversation", role: .destructive) { model.deleteConversation(thread); dismiss() }
        } message: {
            Text("This conversation will be deleted from your Android phone and all your devices.")
        }
        .confirmationDialog(name, isPresented: $confirmBlock, titleVisibility: .visible) {
            Button("Block Contact", role: .destructive) { model.setBlocked(address, true) }
        } message: {
            Text("You will not receive phone calls or messages from people on the block list.")
        }
        .onAppear {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-TetherDemoFocus") {   // keyboard screenshots
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { focused = true }
            }
            #endif
            #if DEBUG
            let demo = ProcessInfo.processInfo.arguments
            if demo.contains("-TetherDemoSelectMessages") || demo.contains("-TetherDemoSelectText") {   // screenshots
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    let shown = model.messages(thread: thread)
                    if demo.contains("-TetherDemoSelectText") { selectingText = shown.last }
                    else if let first = shown.first { startSelecting(first.id); picked.formUnion(shown.suffix(2).map(\.id)) }
                }
            }
            #endif
            model.openThread = thread
            model.markRead(thread: thread)
            sub = model.preferredSim(for: address)
        }
        .onDisappear {
            // The view that replaced this one (the real thread after a first text) may already have set its own.
            if model.openThread == thread { model.openThread = nil }
        }
    }

    private func selectionBar(_ chosen: [Sms]) -> some View {
        HStack {
            Button(role: .destructive) { confirmDeletePicked = true } label: { Label("Delete", systemImage: "trash") }
                // Texts on the Android phone can only be deleted while it is linked.
                .disabled(chosen.isEmpty || (!model.linkState.isConnected && chosen.contains { $0.id > 0 }))
                .accessibilityIdentifier("thread.selection.delete")
            Spacer()
            Button {
                UIPasteboard.general.string = chosen.joinedText
                model.flash(String(localized: "Copied"))
                finishSelecting()
            } label: { Label("Copy", systemImage: "doc.on.doc") }
                .disabled(chosen.isEmpty)
                .accessibilityIdentifier("thread.selection.copy")
            Spacer()
            Button { forward(chosen) } label: { Label("Forward", systemImage: "arrowshape.turn.up.right") }
                .disabled(chosen.isEmpty)
                .accessibilityIdentifier("thread.selection.forward")
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .padding(.horizontal, 28).padding(.vertical, 12)
        .background(.bar)
    }

}

/// "Today 13:20" / "Yesterday 09:05" / "Mon 13:20" / "12 Nov 2026 at 13:20", as Messages writes it.
func transcriptTime(_ ms: Int64) -> String {
    let d = Date(millis: ms)
    let cal = Calendar.current
    let time = d.formatted(date: .omitted, time: .shortened)
    if cal.isDateInToday(d) { return String(localized: "Today") + " " + time }
    if cal.isDateInYesterday(d) { return String(localized: "Yesterday") + " " + time }
    if let days = cal.dateComponents([.day], from: cal.startOfDay(for: d), to: cal.startOfDay(for: .now)).day, days < 7 {
        return d.formatted(.dateTime.weekday(.abbreviated)) + " " + time
    }
    return d.formatted(.dateTime.day().month(.abbreviated).year()) + " " + time
}

/// Message bubble outline: a rounded rectangle, with the small tail Messages draws on the last bubble of a run.
struct BubbleShape: Shape {
    var mine: Bool
    var tail: Bool

    func path(in rect: CGRect) -> Path {
        let r: CGFloat = min(18, rect.height / 2)
        var p = Path(roundedRect: rect, cornerRadius: r, style: .continuous)
        if tail {
            // Drawn for the trailing (outgoing) side, then mirrored for incoming bubbles.
            var t = Path()
            let x = rect.maxX, y = rect.maxY
            t.move(to: CGPoint(x: x - r, y: y))
            t.addLine(to: CGPoint(x: x - 4, y: y))
            t.addQuadCurve(to: CGPoint(x: x + 6, y: y), control: CGPoint(x: x + 1, y: y + 0.5))
            t.addQuadCurve(to: CGPoint(x: x, y: y - 9), control: CGPoint(x: x + 0.5, y: y - 2))
            t.addLine(to: CGPoint(x: x, y: y - r))
            t.closeSubpath()
            if !mine {
                t = t.applying(CGAffineTransform(translationX: rect.minX + rect.maxX, y: 0).scaledBy(x: -1, y: 1))
            }
            if #available(iOS 17, *) { p = p.union(t) } else { p = Path(p.cgPath.union(t.cgPath)) }   // not addPath: opposite winding would punch a notch where the two overlap
        }
        return p
    }
}

struct Bubble: View {
    @Environment(\.layoutDirection) private var direction
    @Environment(\.appModel) private var model
    let message: Sms
    var tail = true
    var reactions: [ReactionMark] = []
    /// The ids of the reaction texts shown as `reactions`: deleted with this message.
    var reactionTexts: [Int64] = []
    /// Sends a reaction text to the other side.
    var onReact: (String) -> Void = { _ in }
    var onSelectText: () -> Void = {}
    var onForward: () -> Void = {}
    var onSelect: () -> Void = {}
    @State private var phone: String?
    @State private var confirmDelete = false
    @State private var reactionBar = false
    @State private var pendingReaction: PendingReaction?

    /// A reaction chosen and waiting for the user's go-ahead: it goes out as a text, which the carrier charges.
    private struct PendingReaction {
        let text: String
        let preview: String
    }

    /// Only texts that reached or left the Android phone can be quoted.
    private var canReact: Bool { (message.box == 1 || message.box == 2) && !message.addr.isEmpty && !quotable.isEmpty }
    private var quotable: String { message.body.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func choose(_ tapback: Tapback) {
        // Choosing your current reaction again takes it back, as in Messages.
        let removing = reactions.contains { $0.mine && $0.emoji == tapback.emoji }
        let short = quotable.count > 40 ? String(quotable.prefix(40)) + "…" : quotable
        pendingReaction = PendingReaction(text: tapback.text(on: quotable, removing: removing),
                                          // An isolate, so the English wording reads as one piece inside the Persian sentence.
                                          preview: "\u{2068}" + tapback.text(on: short, removing: removing) + "\u{2069}")
        withAnimation { reactionBar = false }
    }

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        let mine = !message.incoming
        // The shape is drawn in left-to-right coordinates; in right-to-left layouts the sides swap.
        let onRight = (direction == .leftToRight) == mine
        let rich = RichTextCache.shared.entry(for: message, mine: mine)
        VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
            if reactionBar {
                ReactionBar(current: reactions.first { $0.mine }?.emoji, pick: choose)
                    .transition(.scale.combined(with: .opacity))
            }
            HStack(spacing: 0) {
                if mine { Spacer(minLength: 60) }
                Text(rich.text)
                    // The text's own direction (Persian / English) decides its alignment, whatever the app language.
                    .environment(\.layoutDirection, rich.parsed.rightToLeft ? .rightToLeft : .leftToRight)
                    .multilineTextAlignment(.leading)
                    .tint(mine ? .white : Color("AccentColor"))
                    .padding(.horizontal, 13).padding(.vertical, 8)
                    .foregroundStyle(mine ? .white : .primary)
                    .background(mine ? Color.green : Color(.systemGray5), in: BubbleShape(mine: onRight, tail: tail))
                    .contentShape(.contextMenuPreview, BubbleShape(mine: onRight, tail: false))
                    .environment(\.openURL, OpenURLAction { url in handle(url) })
                    // Double tap, as in Messages; simultaneous so links in the bubble keep working.
                    .simultaneousGesture(TapGesture(count: 2).onEnded {
                        if canReact { hideKeyboard(); withAnimation { reactionBar.toggle() } }
                    })
                    .contextMenu { WithPerceptionTracking { menu(rich.parsed) } }
                    .accessibilityIdentifier("bubble.\(message.id)")
                    .overlay(alignment: mine ? .topLeading : .topTrailing) {
                        if !reactions.isEmpty {
                            ReactionBadge(reactions: reactions).offset(x: mine ? -10 : 10, y: -14)
                        }
                    }
                if message.box == 5 {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).padding(.leading, 6)
                }
                if !mine { Spacer(minLength: 60) }
            }
            // One-time code: a one-tap copy button under the bubble, as Messages does.
            let _ = model.smsAnalysisRevision
            if message.incoming, let code = model.analysis(for: message)?.otpCode ?? rich.parsed.code {
                Button { copy(code) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.doc")
                        Text("Copy code")
                        Text(code).environment(\.layoutDirection, .leftToRight)
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color(.tertiarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Copy code \(code)"))
                .padding(.leading, 8)
            }
            if model.isStarred(message.id) {
                Image(systemName: "star.fill")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 8)
                    .accessibilityLabel(Text("Starred"))
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, reactions.isEmpty ? 0 : 14)
        .confirmationDialog("Send as a text message?",
                            isPresented: Binding(get: { pendingReaction != nil }, set: { if !$0 { pendingReaction = nil } }),
                            titleVisibility: .visible) {
            if let p = pendingReaction {
                Button("Send") { onReact(p.text) }
            }
        } message: {
            if let p = pendingReaction {
                Text("SMS has no reactions, so this sends the text \(p.preview). It takes about \(SmsLength.parts(p.text)) SMS.")
            }
        }
        #if DEBUG
        .onAppear {   // screenshots
            let args = ProcessInfo.processInfo.arguments
            guard message.body == "We booked the table for 7:30" else { return }
            if args.contains("-TetherDemoReactionBar") { reactionBar = true }
            if args.contains("-TetherDemoReactionConfirm") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { choose(.love) }
            }
        }
        #endif
        .confirmationDialog("Delete Message", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Message", role: .destructive) { model.deleteMessages([message.id] + reactionTexts) }
        } message: {
            Text("This message will be deleted from your Android phone and all your devices.")
        }
        .confirmationDialog(phone ?? "", isPresented: Binding(get: { phone != nil }, set: { if !$0 { phone = nil } }),
                            titleVisibility: .visible) {
            if let n = phone {
                Button("Call \(n)") { model.call(n, rememberedFor: message.addr) }
                Button("Send message") { Router.shared.compose(to: n) }
                Button("Copy") { UIPasteboard.general.string = n; model.flash(String(localized: "Copied")) }
            }
        }
    }

    private func copy(_ code: String) {
        UIPasteboard.general.string = code
        model.flash(String(localized: "Code \(code) copied"))
    }

    private func handle(_ url: URL) -> OpenURLAction.Result {
        switch RichTextAction(url) {
        case .copyCode(let c): copy(c); return .handled
        case .phone(let n): hideKeyboard(); phone = n; return .handled
        case .system(let u): return .systemAction(u)
        }
    }

    @ViewBuilder private func menu(_ p: ParsedMessage) -> some View {
        let starred = model.isStarred(message.id)
        Button { UIPasteboard.general.string = message.body } label: { Label("Copy", systemImage: "doc.on.doc") }
            .onAppear { hideKeyboard() }
        Button { model.toggleStar(message.id) } label: {
            Label(starred ? "Unstar" : "Star", systemImage: starred ? "star.slash" : "star")
        }
        if canReact {
            Button { withAnimation { reactionBar = true } } label: { Label("React", systemImage: "face.smiling") }
        }
        Button(action: onSelectText) { Label("Select Text", systemImage: "character.cursor.ibeam") }
        Button(action: onForward) { Label("Forward", systemImage: "arrowshape.turn.up.right") }
        Button(action: onSelect) { Label("Select", systemImage: "checkmark.circle") }
        ForEach(Array(p.entities.enumerated()), id: \.offset) { _, e in
            switch e.kind {
            case .code(let c):
                Button { copy(c) } label: { Label("Copy code \(c)", systemImage: "number") }
            case .link(let url):
                Button { UIPasteboard.general.url = url } label: { Label("Copy link", systemImage: "link") }
                ShareLink(item: url) { Label("Share link", systemImage: "square.and.arrow.up") }
            case .phone(let n):
                Button { model.call(n, rememberedFor: message.addr) } label: { Label("Call \(n)", systemImage: "phone") }
                Button { UIPasteboard.general.string = n } label: { Label("Copy \(n)", systemImage: "doc.on.doc") }
            case .email(let a):
                Button { UIPasteboard.general.string = a } label: { Label("Copy \(a)", systemImage: "envelope") }
            case .address:
                EmptyView()
            }
        }
        Divider()
        Button(role: .destructive) { hideKeyboard(); confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
        Text(Date(millis: message.date).formatted(date: .abbreviated, time: .shortened))
    }
}

/// A transcript row while messages are being selected: a check circle at its start; a tap anywhere on it toggles.
private struct SelectableRow: ViewModifier {
    let id: Int64
    let selecting: Bool
    let picked: Bool
    let label: String
    let toggle: () -> Void

    func body(content: Content) -> some View {
        HStack(spacing: 8) {
            if selecting {
                Image(systemName: picked ? "checkmark.circle.fill" : "circle").font(.title3)
                    .foregroundStyle(picked ? Color("AccentColor") : Color.secondary)
            }
            content.allowsHitTesting(!selecting)
        }
        .overlay {
            if selecting {
                Button(action: toggle) { Color.clear.contentShape(Rectangle()) }
                    .accessibilityLabel(Text(verbatim: label))
                    .accessibilityIdentifier("pick.\(id)")
                    .accessibilityAddTraits(picked ? .isSelected : [])
            }
        }
    }
}

/// "Select Text" on a bubble: the message in a read-only text view, where the system's selection handles choose any
/// part to copy. (SwiftUI's `textSelection` only takes the whole text on the older iOS versions the app supports.)
struct SelectTextView: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 8) {
                SelectableText(text: text)
                Text("Hold a word, then drag the handles to choose part of the text.")
                    .font(.footnote).foregroundStyle(.secondary).padding([.horizontal, .bottom])
            }
            .navigationTitle("Select Text")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct SelectableText: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        guard view.text != text else { return }   // setting it again would drop the selection
        let paragraph = NSMutableParagraphStyle()
        // The text's own direction (Persian / English), as in its bubble.
        paragraph.baseWritingDirection = MessageText.parse(text).rightToLeft ? .rightToLeft : .leftToRight
        view.attributedText = NSAttributedString(string: text, attributes: [
            .font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label, .paragraphStyle: paragraph])
    }
}

/// Text on its way into a new message.
private struct ForwardDraft: Identifiable {
    let id = UUID()
    let body: String
}

extension Array where Element == Sms {
    /// Several messages as one text (Copy and Forward of a selection), one after the other.
    var joinedText: String { map(\.body).joined(separator: "\n") }
}

/// The six Tapback reactions, above a bubble.
private struct ReactionBar: View {
    let current: String?
    let pick: (Tapback) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Tapback.allCases, id: \.self) { t in
                Button { pick(t) } label: {
                    Text(verbatim: t.emoji).font(.title2).frame(width: 42, height: 40)
                        .background(current == t.emoji ? Color("AccentColor").opacity(0.35) : Color.clear, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(current == t.emoji ? .isSelected : [])
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(Color(.secondarySystemBackground), in: Capsule())
    }
}

/// The reactions on a bubble, at its top corner; dimmed while their text is being sent.
private struct ReactionBadge: View {
    let reactions: [ReactionMark]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(reactions.enumerated()), id: \.offset) { _, r in
                Text(verbatim: r.emoji).font(.footnote).opacity(r.sending ? 0.5 : 1)
            }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(Color(.systemGray4), in: Capsule())
        .overlay(Capsule().strokeBorder(Color(.systemBackground), lineWidth: 1.5))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Reactions: \(reactions.map(\.emoji).joined(separator: " "))"))
    }
}

struct ComposeView: View {
    @Environment(\.appModel) private var model
    var initialTo = ""
    var initialBody = ""
    let done: (Int64?) -> Void
    @State private var to = ""
    @State private var text = ""
    @State private var sub: Int?
    /// The SIM button was used here: the number typed afterwards no longer changes the SIM.
    @State private var simPicked = false
    private enum Field { case to, message }
    @FocusState private var field: Field?

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        let suggestionRows: [(name: String, number: String, formatted: String)] = to.isEmpty
            ? []
            : suggestions.map { (name: $0.0, number: $0.1, formatted: model.formatted($0.1)) }
        NavigationStack {
            Form {
                Section {
                    // Name or number (suggestions search both); Return moves on to the message.
                    TextField("To", text: $to).keyboardType(.namePhonePad).textContentType(.telephoneNumber)
                        .autocorrectionDisabled().focused($field, equals: .to)
                        .accessibilityIdentifier("compose.to")
                        .submitLabel(.next).onSubmit { field = .message }
                    if !suggestionRows.isEmpty {
                        ForEach(suggestionRows, id: \.number) { entry in
                            Button { to = entry.number; field = .message } label: {
                                VStack(alignment: .leading) { Text(entry.name); Text(entry.formatted).font(.caption).foregroundStyle(.secondary) }
                            }
                            .accessibilityIdentifier("compose.suggestion.\(entry.number)")
                        }
                    }
                }
                Section {
                    TextField("Message", text: $text, axis: .vertical).lineLimit(3...8).focused($field, equals: .message)
                        .accessibilityIdentifier("compose.body")
                    SimPicker(sub: Binding(get: { sub }, set: { sub = $0; simPicked = true }))
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .keyboardDoneButton()
            // The number of an existing conversation starts on that conversation's SIM, any other on Link › SIM for texts.
            .onChangeCompat(of: to) { n in if !simPicked { sub = model.preferredSim(for: n) } }
            .navigationTitle("New message")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { done(nil) } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") {
                        model.sendSms(to: to, body: text, sub: sub)
                        // The conversation keeps the SIM this first text used, as one chosen in the conversation does.
                        if simPicked { model.setPreferredSim(sub, for: to) }
                        done(model.thread(for: to))
                    }
                    .disabled(to.isEmpty || text.isEmpty)
                }
            }
            .onAppear {
                if to.isEmpty { to = initialTo }
                sub = model.preferredSim(for: to)
                if text.isEmpty { text = initialBody }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { field = to.isEmpty ? .to : .message }
            }
        }
    }

    private var suggestions: [(String, String)] {
        let q = to.lowercased()
        var out: [(String, String)] = []
        for c in model.data.contacts where c.name.lowercased().contains(q) || c.phones.contains(where: { $0.n.contains(q) }) {
            for p in c.phones { out.append((c.name, p.n)) }
            if out.count > 6 { break }
        }
        return out
    }
}

/// Which messages of a conversation are drawn: the newest [page], and [page] more per "Show earlier messages".
enum ThreadWindow {
    static let page = 150
    /// The range of rows (oldest first) to draw out of [count], given how many are [shown].
    static func visible(_ count: Int, shown: Int) -> Range<Int> { max(0, count - max(shown, page))..<count }
}

/// The conversation's text field and Send button, with the typed text as its own state: typed into the conversation
/// view itself, every keystroke rebuilt and measured up to 150 bubbles, and the transcript jittered while typing (#78).
/// The draft is kept per address while the field is away (another screen, selecting) and restored when it comes back.
struct ThreadComposer: View {
    @Environment(\.appModel) private var model
    let address: String
    var focused: FocusState<Bool>.Binding
    @Binding var sub: Int?
    var onSchedule: (() -> Void)? = nil
    @State private var text = ""

    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.linkState.isConnected && !address.isEmpty
    }

    var body: some View { WithPerceptionTracking { bodyContent } }

    private var bodyContent: some View {
        HStack(alignment: .bottom, spacing: 8) {
            SimPicker(sub: $sub)
                .padding(.bottom, 3)
            if let onSchedule, model.linkState.isConnected, !address.isEmpty {
                Button {
                    model.setDraft(text, for: address)
                    onSchedule()
                } label: {
                    Image(systemName: "clock")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                        .padding(6)
                }
                .accessibilityLabel(Text("Schedule message"))
                .accessibilityIdentifier("thread.schedule")
            }
            HStack(alignment: .bottom, spacing: 4) {
                TextField("Text Message · SMS", text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .focused(focused)
                    .accessibilityIdentifier("thread.composer")
                    .padding(.leading, 12).padding(.vertical, 7)
                Button {
                    model.sendSms(to: address, body: text, sub: sub)
                    text = ""
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 28))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, canSend ? Color.green : Color(.systemGray3))
                }
                .disabled(!canSend)
                .padding(.trailing, 3).padding(.bottom, 3)
                .accessibilityLabel(Text("Send"))
                .accessibilityIdentifier("thread.send")
            }
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color(.separator), lineWidth: 1))
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.bar)
        .onAppear { text = model.draft(for: address) }
        .onDisappear { model.setDraft(text, for: address) }
    }
}

private extension SmsCategory {
    var titleKey: LocalizedStringKey {
        switch self {
        case .all: return "All"
        case .personal: return "Personal"
        case .banking: return "Banks"
        case .otp: return "OTP"
        case .ads: return "Ads"
        }
    }
}

struct StarredMessagesView: View {
    @Environment(\.appModel) private var model

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        let rows = model.data.sms
            .filter { model.isStarred($0.id) }
            .sorted { $0.date > $1.date }
            .map { (sms: $0, senderName: model.displayName($0.addr)) }
        List {
            ForEach(rows, id: \.sms.id) { entry in
                NavigationLink(value: entry.sms.thread) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(entry.senderName).font(.subheadline.weight(.semibold))
                            Spacer()
                            Text(Date(millis: entry.sms.date).formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Text(MessageText.plain(entry.sms.body))
                            .font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                    }
                    .padding(.vertical, 2)
                }
                .swipeActions {
                    Button { model.toggleStar(entry.sms.id) } label: { Label("Unstar", systemImage: "star.slash") }
                        .tint(.orange)
                }
            }
        }
        .overlay {
            if rows.isEmpty {
                EmptyStateView("No Starred Messages", systemImage: "star",
                               description: Text("Long-press any message bubble to star it."))
            }
        }
        .navigationTitle("Starred Messages")
    }
}

struct ScheduledMessagesView: View {
    @Environment(\.appModel) private var model
    @State private var composing = false

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        let canCompose = model.status?.tools?.schedule == true && model.linkState.isConnected
        let errBanner = model.scheduledSmsError
        let rows = model.scheduledSms.map { (item: $0, recipientName: model.displayName($0.to)) }
        List {
            if let errBanner {
                Section {
                    Label(errBanner, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
            ForEach(rows, id: \.item.id) { entry in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(entry.recipientName).font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(Date(millis: entry.item.at).formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text(entry.item.body).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                    if let err = entry.item.err {
                        Text(err).font(.caption).foregroundStyle(.orange)
                    }
                }
                .swipeActions {
                    Button("Cancel", role: .destructive) { model.unscheduleSms(id: entry.item.id) }
                }
            }
        }
        .overlay {
            if rows.isEmpty {
                EmptyStateView("No Scheduled Messages", systemImage: "clock",
                               description: Text("Tap the clock in any conversation to schedule an SMS."))
            }
        }
        .navigationTitle("Scheduled Messages")
        .toolbar {
            if canCompose {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { composing = true } label: { Image(systemName: "plus") }
                }
            }
        }
        .sheet(isPresented: $composing) {
            ScheduleSmsSheet(initialTo: "", initialBody: "", sub: nil)
                .environment(\.appModel, AppModel.shared)
        }
    }
}

struct ScheduleSmsSheet: View {
    @Environment(\.appModel) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var to: String
    @State private var text: String
    @State private var sub: Int?
    @State private var at: Date = Date().addingTimeInterval(3600)

    init(initialTo: String, initialBody: String, sub: Int?) {
        _to = State(initialValue: initialTo)
        _text = State(initialValue: initialBody)
        _sub = State(initialValue: sub)
    }

    var body: some View { WithPerceptionTracking { bodyContent } }

    @ViewBuilder private var bodyContent: some View {
        let pendingCount = model.scheduledSms.count
        let sims = model.sims
        NavigationStack {
            WithPerceptionTracking {
                Form {
                    WithPerceptionTracking {
                        if to.isEmpty {
                            TextField("Phone number", text: $to)
                                .keyboardType(.phonePad)
                                .environment(\.layoutDirection, .leftToRight)
                        } else {
                            LabeledContent("To", value: model.displayName(to))
                        }
                        if sims.count > 1 {
                            Picker("SIM", selection: Binding(get: { sub ?? -1 }, set: { sub = $0 == -1 ? nil : $0 })) {
                                Text("Phone's default").tag(-1)
                                ForEach(sims) { s in
                                    Text("SIM \(s.slot + 1) · \(s.name)").tag(s.sub)
                                }
                            }
                        }
                        Section("Message") {
                            TextField("Text Message · SMS", text: $text, axis: .vertical).lineLimit(3...8)
                        }
                        Section("Send at") {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(ScheduleTimes.presets()) { preset in
                                        Button(LocalizedStringKey(preset.titleKey)) { at = preset.date }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                    }
                                }
                            }
                            DatePicker("Time", selection: $at, in: Date().addingTimeInterval(60)...)
                        }
                        if let err = model.scheduledSmsError {
                            Text(err).font(.footnote).foregroundStyle(.red)
                        }
                    }
                }
                .navigationTitle("Schedule message")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Schedule") {
                            model.scheduleSms(to: to, body: text, at: at, sub: sub)
                            if model.scheduledSmsError == nil {
                                if !to.isEmpty { model.setDraft("", for: to) }
                                dismiss()
                            }
                        }
                        .disabled(ScheduleValidator.validate(to: to, body: text, at: at, pendingCount: pendingCount) != nil)
                    }
                }
            }
        }
    }
}
