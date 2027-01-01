import SwiftUI

struct ShelfView: View {
    @ObservedObject var monitor: Monitor
    private var scope: Scope { monitor.scope }
    @State private var query = ""
    @State private var idle: IdleFilter = .all
    @State private var oldestFirst = true
    @State private var confirming: Entry?
    @AppStorage("closeAfterMinutes") private var closeAfterMinutes = CloseThreshold.defaultMinutes
    @State private var review: CloseReview?
    @State private var customizing = false
    @State private var managing = false
    @State private var savingWindow: Entry?
    @FocusState private var searching: Bool

    private var rows: [Entry] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let scope = self.scope, idle = self.idle, now = monitor.now
        let filtered = monitor.entries.filter {
            $0.visible(in: scope, query: text, idle: idle, now: now)
        }
        return Entry.ordered(filtered, oldestFirst: oldestFirst)
    }

    private var threshold: CloseThreshold { CloseThreshold(minutes: closeAfterMinutes) }
    private var needsAccess: Bool { !monitor.trusted && scope == .windows }

    var body: some View {
        let items = rows
        VStack(spacing: 0) {
            controls
            Divider()
            if needsAccess {
                permission
            } else {
                header(items)
                Divider()
                if items.isEmpty {
                    empty
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(items) { item in
                                ShelfRow(item: item, clock: monitor.clock,
                                         show: { monitor.perform(.show, on: item) },
                                         dismiss: { confirming = item },
                                         appRule: monitor.exclusions.first { $0.appKey == item.appKey && $0.windowTitle == nil },
                                         saveWindow: { savingWindow = item },
                                         saveApp: { monitor.exclude(item, scope: .apps) },
                                         remove: monitor.remove,
                                         manage: { managing = true })
                                    .equatable()
                                    .disabled(monitor.acting)
                                Divider().padding(.leading, 68)
                            }
                        }
                    }
                    .background(Color(nsColor: .textBackgroundColor))
                }
            }
            Divider()
            footer
        }
        .frame(minWidth: 650, minHeight: 390)
        .sheet(item: $review) { snapshot in
            CloseReviewView(review: snapshot) { selection in
                monitor.close(snapshot, selected: selection)
            }
        }
        .sheet(isPresented: $managing) {
            ExclusionsView(monitor: monitor)
        }
        .alert("Always exclude this window?",
               isPresented: Binding(get: { savingWindow != nil }, set: { if !$0 { savingWindow = nil } }),
               presenting: savingWindow) { item in
            Button("Cancel", role: .cancel) {}
            Button("Always Exclude") { monitor.exclude(item, scope: .windows) }
        } message: { item in
            Text("WindowShelf will save “\(item.title)” on this Mac. It will protect this open window if its title changes, and any window in \(item.appName) with this exact title. This also disables Quit for \(item.appName) in WindowShelf.")
        }
        .sheet(isPresented: $customizing) {
            ThresholdEditor(current: threshold) { closeAfterMinutes = $0.minutes }
        }
        .onChange(of: monitor.trusted) {
            if !monitor.trusted { review = nil }
        }
        .onChange(of: idle, initial: true) { monitor.clock.idle = idle }
        .onChange(of: threshold, initial: true) { monitor.clock.threshold = threshold }
        .alert(confirming?.scope == .apps ? "Quit \(confirming?.appName ?? "app")?" : "Close this window?",
               isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
               presenting: confirming) { item in
            Button("Cancel", role: .cancel) {}
            Button(item.scope == .apps ? "Quit App" : "Close Window", role: .destructive) {
                monitor.perform(.dismiss, on: item)
            }
        } message: { item in
            if item.scope == .apps {
                Text("This asks \(item.appName) to quit, including all of its windows. Check for unsaved work.")
            } else {
                Text("“\(item.title)” in \(item.appName)\n\nIf it has tabs, they all close. The app may ask you to save changes.")
            }
        }
        .alert("WindowShelf", isPresented: Binding(get: { monitor.error != nil }, set: { if !$0 { monitor.error = nil } })) {
            Button("OK") { monitor.error = nil }
        } message: { Text(monitor.error ?? "") }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Picker("View", selection: $monitor.scope) {
                ForEach(Scope.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 176)
            Button { managing = true } label: {
                Label("Exclusions", systemImage: "shield")
            }
            .disabled(monitor.acting)
            .help("Manage apps and windows that WindowShelf will never close")
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(scope == .windows ? "Search windows or apps" : "Search apps", text: $query)
                    .textFieldStyle(.plain).focused($searching)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 10).frame(width: 228, height: 28)
            .background(.quaternary, in: Capsule())
            .overlay(Capsule().stroke(searching ? Color.accentColor : .clear, lineWidth: 2))
            .onTapGesture { searching = true }
            .disabled(needsAccess)
            Button(action: monitor.refresh) { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.borderless).help("Refresh (⌘R)").accessibilityLabel("Refresh")
                .keyboardShortcut("r").disabled(monitor.refreshing)
        }
        .padding(.horizontal, 20).padding(.vertical, 14)
        .onChange(of: scope) { query = "" }
    }

    private func header(_ items: [Entry]) -> some View {
        let count = items.count
        return HStack(spacing: 8) {
            Text("\(count) \(count == 1 ? (scope == .windows ? "window" : "app") : scope.rawValue.lowercased())")
                .fontWeight(.medium)
            if scope == .windows {
                closeMenu(items).padding(.leading, 6)
            }
            Spacer(minLength: 0)
            Picker("Idle for", selection: $idle) {
                ForEach(IdleFilter.allCases) { option in
                    Text(option == .all ? option.rawValue : "\(option.rawValue)+").tag(option)
                }
            }
            .fixedSize()
            Divider().frame(height: 15).padding(.horizontal, 6)
            Button { oldestFirst.toggle() } label: {
                HStack(spacing: 4) {
                    Text(oldestFirst ? "Oldest first" : "Newest first")
                    Image(systemName: oldestFirst ? "arrow.up" : "arrow.down")
                }.frame(width: 94, alignment: .trailing)
            }
            .buttonStyle(.plain).help("Reverse the last used order")
        }
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 20).frame(height: 40)
    }

    private func closeMenu(_ items: [Entry]) -> some View {
        let threshold = self.threshold, now = monitor.now
        let eligible = items.lazy.filter { threshold.includes($0, at: now) }.count
        let label = eligible == 1 ? "Review 1 window…" : "Review \(eligible) windows…"
        return Menu {
            Button(eligible == 0 ? "No matching windows" : label) {
                review = CloseReview(visible: rows, threshold: threshold, date: monitor.now)
            }
            .disabled(eligible == 0)
            Divider()
            Section("Idle longer than") {
                Picker("Idle longer than", selection: $closeAfterMinutes) {
                    ForEach(CloseThreshold.presets, id: \.self) { minutes in
                        Text(CloseThreshold(minutes: minutes).label).tag(minutes)
                    }
                    if !CloseThreshold.presets.contains(threshold.minutes) {
                        Text(threshold.label).tag(threshold.minutes)
                    }
                }.pickerStyle(.inline).labelsHidden()
                Button("Custom…") { customizing = true }
            }
        } label: {
            Text("Close older than \(threshold.label)")
        }
        .fixedSize()
        .disabled(monitor.acting)
        .help("Review closable windows in this list or change the idle time")
    }

    private var permission: some View {
        VStack(spacing: 12) {
            Image(systemName: "macwindow.badge.plus")
                .font(.system(size: 42, weight: .light)).foregroundStyle(Color.accentColor)
            Text("See individual windows").font(.title2.bold())
            Text("Allow WindowShelf in Privacy & Security → Accessibility so it can list, show and close windows. Only titles you choose to exclude are saved on this Mac.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
                .frame(maxWidth: 390).fixedSize(horizontal: false, vertical: true)
            Button("Open Accessibility Settings", action: monitor.requestAccess)
                .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 4)
            Text("Already enabled after an update? Remove the old entry with − and add this copy again with +.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .frame(maxWidth: 350).fixedSize(horizontal: false, vertical: true)
            Button("View apps without access") { monitor.scope = .apps }.buttonStyle(.link)
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var empty: some View {
        VStack(spacing: 12) {
            if monitor.refreshing && !monitor.entries.contains(where: { $0.scope == scope }) {
                ProgressView().controlSize(.small)
                Text("Checking open apps…")
            } else if idle != .all || !query.isEmpty {
                Image(systemName: "line.3.horizontal.decrease.circle").font(.largeTitle)
                Text("No matching \(scope.rawValue.lowercased())").font(.headline)
                Button("Clear filters") { query = ""; idle = .all }
            } else {
                Image(systemName: "macwindow").font(.largeTitle)
                Text("No \(scope.rawValue.lowercased()) found").font(.headline)
                Button("Refresh", action: monitor.refresh)
            }
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 7) {
            Circle().fill(.green).frame(width: 7, height: 7)
            Text("Tracking since \(monitor.started.formatted(date: .abbreviated, time: .shortened))")
                .help("Activity resets when you quit WindowShelf. Closing this panel keeps tracking on.")
            Spacer()
            if !needsAccess {
                Text("≥  No use seen since discovery")
                    .help("The actual idle time may be longer. WindowShelf only knows about activity while it’s running.")
            }
            Menu {
                Button("About WindowShelf") { NSApp.orderFrontStandardAboutPanel(nil) }
                Button("Accessibility Settings…", action: monitor.requestAccess)
                Divider()
                Button("Quit WindowShelf") { NSApp.terminate(nil) }.keyboardShortcut("q")
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("WindowShelf options").padding(.leading, 6)
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 20).frame(height: 36)
    }
}

private struct AgeLabel: View {
    let item: Entry
    let detail: String
    @ObservedObject var clock: ShelfClock

    var body: some View {
        let latest = clock.latest.flatMap { $0.id == item.id ? $0.activity : nil }
        let description = latest?.detail ?? detail
        Text((latest ?? item.activity).label(at: clock.now))
            .monospacedDigit().foregroundStyle(.secondary)
            .help(description).accessibilityLabel(description)
            .fixedSize()
    }
}

private struct ShelfRow: View, Equatable {
    let item: Entry
    let clock: ShelfClock
    let show: () -> Void
    let dismiss: () -> Void
    let appRule: Exclusion?
    let saveWindow: () -> Void
    let saveApp: () -> Void
    let remove: (Exclusion) -> Void
    let manage: () -> Void
    @State private var hovered = false

    // Action targets are fixed for a given entry. A clock tick for another
    // window shouldn't rebuild this row's buttons, menus or date formatter.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.item == rhs.item && lhs.clock === rhs.clock && lhs.appRule == rhs.appRule
    }

    var body: some View {
        HStack(spacing: 12) {
            AppIcon(url: item.appURL)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(item.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading).help(item.title)
            AgeLabel(item: item, detail: item.activity.detail, clock: clock)
            protectionMenu
            Button("Show", action: show)
                .accessibilityLabel("Show \(item.title)")
            Button(action: dismiss) {
                Text(item.scope == .windows ? "Close…" : "Quit…").frame(width: 52)
            }
            .disabled(!item.allowsDismiss)
            .help(dismissHelp)
            .accessibilityLabel(item.scope == .windows ? "Close \(item.title)" : "Quit \(item.title)")
        }
        .padding(.horizontal, 20).frame(height: 60)
        .background(hovered ? Color.primary.opacity(0.04) : .clear)
        .onHover { hovered = $0 }
    }

    private var dismissHelp: String {
        if let rule = item.exclusion {
            if rule.windowTitle == nil { return "\(item.appName) and all its windows are excluded." }
            if item.scope == .apps { return "Quit is disabled while this app has window exclusions." }
            return "This window is excluded from closing."
        }
        if !item.canDismiss { return item.scope == .windows ? "This window has no available close button" : "Finder stays open" }
        return item.scope == .windows ? "Close this window" : "Quit the entire app"
    }

    private var protectionMenu: some View {
        let protected = item.exclusion != nil
        return Menu {
            if item.scope == .windows {
                if let rule = item.exclusion, rule.windowTitle != nil {
                    Button("Remove Window Exclusion") { remove(rule) }
                } else {
                    Button("Always Exclude This Window…", action: saveWindow)
                }
            }
            if let appRule {
                Button("Remove App Exclusion for \(item.appName)") { remove(appRule) }
            } else {
                Button("Always Exclude \(item.appName)", action: saveApp)
            }
            Divider()
            Button("Manage Exclusions…", action: manage)
        } label: {
            Image(systemName: protected ? "shield.fill" : "shield")
                .foregroundStyle(protected ? Color.accentColor : Color.secondary)
                .frame(width: 20, height: 24)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(protected ? "Excluded. Manage protection for \(item.title)" : "Exclude \(item.title) from closing")
        .help(protected ? dismissHelp : "Always exclude this app or window from closing")
    }
}

private struct AppIcon: View {
    let url: URL?
    @State private var icon: NSImage?

    var body: some View {
        Group {
            if let icon { Image(nsImage: icon).resizable() }
            else { Image(systemName: "app.dashed").resizable().foregroundStyle(.secondary) }
        }
        .frame(width: 36, height: 36).accessibilityHidden(true)
        .onAppear { if icon == nil, let url { icon = NSWorkspace.shared.icon(forFile: url.path) } }
    }
}

private struct ThresholdEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var amount: String
    @State private var unit: CloseThreshold.Unit
    let save: (CloseThreshold) -> Void

    init(current: CloseThreshold, save: @escaping (CloseThreshold) -> Void) {
        _amount = State(initialValue: String(current.amount))
        _unit = State(initialValue: current.unit)
        self.save = save
    }

    var body: some View {
        let value = CloseThreshold(amount: amount, unit: unit)
        VStack(alignment: .leading, spacing: 16) {
            Text("Close older than").font(.headline)
            HStack {
                TextField("Amount", text: $amount)
                    .textFieldStyle(.roundedBorder).frame(width: 110)
                Picker("Unit", selection: $unit) {
                    ForEach(CloseThreshold.Unit.allCases, id: \.self) { unit in
                        Text(unit.rawValue).tag(unit)
                    }
                }.labelsHidden()
            }
            Text("Enter a whole number from 1 minute to 365 days. Changing this setting won’t close any windows.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if let value { save(value); dismiss() }
                }
                .disabled(value == nil).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 350)
    }
}

struct CloseReviewView: View {
    @Environment(\.dismiss) private var dismiss
    let review: CloseReview
    let close: (Set<UUID>) -> Void
    @State private var selected: Set<UUID>

    init(review: CloseReview, close: @escaping (Set<UUID>) -> Void) {
        self.review = review
        self.close = close
        _selected = State(initialValue: Set(review.candidates.map(\.id)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Close windows idle longer than \(review.threshold.label)?").font(.title3.bold())
            Text("Uncheck windows you want to keep. Closing a window closes all its tabs. Apps may ask you to save changes.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(review.candidates) { entry in
                        Toggle(isOn: Binding(get: { selected.contains(entry.id) }, set: { checked in
                            if checked { selected.insert(entry.id) } else { selected.remove(entry.id) }
                        })) {
                            HStack(spacing: 10) {
                                AppIcon(url: entry.appURL)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.title).lineLimit(1).truncationMode(.middle).help(entry.title)
                                    Text(entry.subtitle).font(.callout).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(entry.activity.label(at: review.date))
                                    .foregroundStyle(.secondary).fixedSize().help(entry.activity.detail)
                            }
                        }
                        .toggleStyle(.checkbox).padding(.horizontal, 12).frame(height: 54)
                        Divider()
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .frame(height: min(280, CGFloat(review.candidates.count) * 55))
            HStack {
                let all = selected.count == review.candidates.count
                Button(all ? "Deselect All" : "Select All") {
                    selected = all ? [] : Set(review.candidates.map(\.id))
                }.buttonStyle(.link)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(selected.count == 1 ? "Close 1 Window" : "Close \(selected.count) Windows", role: .destructive) {
                    dismiss()
                    close(selected)
                }
                .disabled(selected.isEmpty)
            }
        }
        .padding(22).frame(width: 540)
    }
}

struct ExclusionsView: View {
    @ObservedObject var monitor: Monitor
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Exclusions", systemImage: "shield.fill").font(.title3.bold())
            Text("Use the shield on a row to keep an app or window open. WindowShelf skips excluded windows and won’t quit an app with any exclusions.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if monitor.exclusions.isEmpty {
                Text("No exclusions yet")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 92)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(monitor.exclusions) { rule in
                            HStack(spacing: 12) {
                                Image(systemName: rule.windowTitle == nil ? "app" : "macwindow")
                                    .foregroundStyle(Color.accentColor).frame(width: 20)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(rule.windowTitle ?? rule.appName)
                                        .fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                                        .help(rule.windowTitle ?? rule.appName)
                                    Text(rule.windowTitle == nil ? "All windows" : "\(rule.appName) · Exact title")
                                        .font(.callout).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Remove") { monitor.remove(rule) }
                                    .accessibilityLabel("Remove exclusion for \(rule.windowTitle ?? rule.appName)")
                            }
                            .padding(.horizontal, 12).frame(height: 54)
                            Divider()
                        }
                    }
                }
                .frame(height: min(275, CGFloat(monitor.exclusions.count) * 55))
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 510)
    }
}
