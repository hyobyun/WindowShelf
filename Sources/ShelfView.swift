import SwiftUI

struct ShelfView: View {
    @ObservedObject var monitor: Monitor
    @State private var scope: Scope = .windows
    @State private var query = ""
    @State private var idle: IdleFilter = .all
    @State private var oldestFirst = true
    @State private var confirming: Entry?
    @FocusState private var searching: Bool

    private var rows: [Entry] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = monitor.entries.filter {
            $0.visible(in: scope, query: text, idle: idle, now: monitor.now)
        }
        return Entry.ordered(filtered, oldestFirst: oldestFirst)
    }

    private var needsAccess: Bool { !monitor.trusted && scope == .windows }

    var body: some View {
        let items = rows
        VStack(spacing: 0) {
            controls
            Divider()
            if needsAccess {
                permission
            } else {
                header(count: items.count)
                Divider()
                if items.isEmpty {
                    empty
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(items) { item in
                                ShelfRow(item: item, now: monitor.now,
                                         show: { monitor.perform(.show, on: item) },
                                         dismiss: { confirming = item })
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
                Text("“\(item.title)” in \(item.appName)\n\nThe app may ask you to save changes.")
            }
        }
        .alert("WindowShelf", isPresented: Binding(get: { monitor.error != nil }, set: { if !$0 { monitor.error = nil } })) {
            Button("OK") { monitor.error = nil }
        } message: { Text(monitor.error ?? "") }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Picker("View", selection: $scope) {
                ForEach(Scope.allCases) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 176)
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

    private func header(count: Int) -> some View {
        HStack(spacing: 8) {
            Text("\(count) \(count == 1 ? (scope == .windows ? "window" : "app") : scope.rawValue.lowercased())")
                .fontWeight(.medium)
            Spacer()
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

    private var permission: some View {
        VStack(spacing: 12) {
            Image(systemName: "macwindow.badge.plus")
                .font(.system(size: 42, weight: .light)).foregroundStyle(Color.accentColor)
            Text("See individual windows").font(.title2.bold())
            Text("Allow WindowShelf in Privacy & Security → Accessibility so it can list, show and close windows. Window titles and activity stay in memory on this Mac.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary)
                .frame(maxWidth: 390).fixedSize(horizontal: false, vertical: true)
            Button("Open Accessibility Settings", action: monitor.requestAccess)
                .buttonStyle(.borderedProminent).controlSize(.large).padding(.top, 4)
            Button("View apps without access") { scope = .apps }.buttonStyle(.link)
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var empty: some View {
        VStack(spacing: 12) {
            if monitor.refreshing && monitor.entries.isEmpty {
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

private struct ShelfRow: View {
    let item: Entry
    let now: Date
    let show: () -> Void
    let dismiss: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 12) {
            AppIcon(url: item.appURL)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title).font(.body.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(item.subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading).help(item.title)
            Text(item.activity.label(at: now))
                .monospacedDigit().foregroundStyle(.secondary)
                .help(item.activity.detail).accessibilityLabel(item.activity.detail)
                .fixedSize()
            Button("Show", action: show)
                .accessibilityLabel("Show \(item.title)")
            Button(action: dismiss) {
                Text(item.scope == .windows ? "Close…" : "Quit…").frame(width: 52)
            }
            .disabled(!item.canDismiss)
            .help(item.canDismiss ? (item.scope == .windows ? "Close this window" : "Quit the entire app")
                  : (item.scope == .windows ? "This window has no available close button" : "Finder stays open"))
            .accessibilityLabel(item.scope == .windows ? "Close \(item.title)" : "Quit \(item.title)")
        }
        .padding(.horizontal, 20).frame(height: 60)
        .background(hovered ? Color.primary.opacity(0.04) : .clear)
        .onHover { hovered = $0 }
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
        .onAppear { if let url { icon = NSWorkspace.shared.icon(forFile: url.path) } }
    }
}
