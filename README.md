# WindowShelf

A macOS menu bar app that puts your least recently used windows first. Find the ones you left open, bring one forward to check it, then decide whether to close it or quit the entire app.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/dark.png">
  <img src="Docs/windows.png" alt="WindowShelf with sample windows ordered by time since last use, including Show and Close controls" width="760">
</picture>

*Example with fictional window titles and activity.*

[Download the latest release](https://github.com/hyobyun/WindowShelf/releases/latest) for Apple silicon and macOS 14 or newer. The app is ad hoc signed. See [installation notes](#install-or-build) before downloading.

## Getting started

1. Open **WindowShelf**. Click the stack of rectangles in the menu bar to bring it back at any time.
2. In **Windows**, click **Open Accessibility Settings**. Enable WindowShelf under **System Settings → Privacy & Security → Accessibility**. If it’s missing, click **+** and choose the installed app. [Apple’s guide to this permission](https://support.apple.com/guide/mac-help/mh43185/mac) explains what it allows. You can use **Apps** without granting it.
3. Leave WindowShelf running. Close its panel with the red button or ⌘W. Quit WindowShelf from the **•••** menu to stop tracking and clear the session.

### Reviewing idle windows

- Choose **Windows** to review individual windows, or **Apps** to see when each app was last used across all its windows. Apps with no windows also appear.
- Select an **Idle for** threshold, search by app or window title, or click **Oldest first** to reverse the order. Hover over a time for the date and time. Press ⌘R to refresh.
- **Show** brings the selected item forward. **Close…** asks for confirmation and closes that window with all its tabs, using its standard close button. **Quit…** asks for confirmation and sends the entire app a normal quit request.
- The owning app decides whether to show a save prompt. If a native macOS tab shows one, the tabs behind it stay open. Check for unsaved work before confirming. WindowShelf never force quits or automatically closes anything. Finder’s Quit button stays disabled.

### Keep an app or window open

Click the **shield** beside a row to exclude it. A filled shield means WindowShelf will skip it. **Show** still works.

- **Always Exclude [app name]** protects every window of that app, including future windows.
- **Always Exclude This Window…** saves its current title after you confirm. While WindowShelf is running, it follows that window even if the title changes. It also protects other windows with the same exact title in that app. After a restart, the saved title is what matches. For a browser or terminal whose title often changes, exclude the whole app if it must always stay open.
- **Exclusions** in the toolbar lets you review and remove saved rules, even when the app or window is closed. If both an app and one of its windows are excluded, removing the app rule leaves the window rule in place.

Excluded windows stay out of bulk reviews and have **Close** disabled. WindowShelf also disables **Quit** for apps with any saved window rule because a protected window may be on another desktop or behind a tab. A rule only affects actions in WindowShelf. You can still close windows normally in their own apps.

<img src="Docs/exclusions.png" alt="Manage an app exclusion for Notes and a window title exclusion for Safari" width="510">

### Closing several windows at once

1. In **Windows**, open **Close older than 24 hours**. Pick a preset or **Custom…** to set a whole number of minutes, hours or days, from one minute to 365 days. This preference survives a restart. Changing it never triggers a close.
2. Open the dropdown and choose **Review … windows**. This includes only closable windows in the current search and idle filter that have been idle longer than your cutoff. Clear the filters to consider all windows. A window marked **≥** qualifies only after WindowShelf has observed it for longer than the cutoff.
3. Uncheck any windows to keep, then confirm the selected count. WindowShelf checks each window again and skips ones it sees being used or closed during review. A title that changes by itself, as in a terminal or a music player, makes no difference. Tabs behind a window stay open if they were used more recently than the cutoff. New windows are excluded. The action never sends a quit request to an app.

<img src="Docs/review.png" alt="Review two idle windows and uncheck any to keep before confirming" width="540">

## What the times mean

**2h ago** means WindowShelf observed activity about two hours ago. **≥ 2h** means WindowShelf has seen that window for two hours without observing any activity in it. Its actual last use could be much earlier. Just-discovered windows start at **Just seen**.

WindowShelf samples [time since keyboard, click, drag and scroll events](https://developer.apple.com/documentation/coregraphics/cgeventsource/secondssincelasteventtype%28_%3Aeventtype%3A%29) about once a second during intermittent use. It waits briefly for a click or key press to take effect before checking focus. During continuous input, such as typing in one window, it can wait about 2.7 seconds between focus checks. After five seconds without input, one timer checks for new activity about every 2.7 seconds. App and window focus notifications can trigger an earlier check.

WindowShelf credits new input to the frontmost regular app and its focused window. Moving the pointer alone doesn't count. Neither does input that only uncovers or brings forward a window, such as closing the one in front of it or clicking **Show**. Background scrolling, very quick focus changes, slow apps and long periods spent reading can make the time approximate.

Only windows that apps expose through macOS Accessibility can appear. Apps leave out windows on other desktops and tabs behind the front one of a window with native macOS tabs. WindowShelf keeps their history and lists them again when you switch to them, unless the app builds the window anew, as Finder may do for its tabs. A minimized window lists each native tab on its own, and each closes on its own. Some apps hide windows or omit their close buttons. Browser tabs share a window's history. WindowShelf keeps separate identities for windows with matching titles and checks the live target again before closing.

### Background activity

WindowShelf listens for window creation and focus changes when apps support those notifications. The visible list refreshes about every six seconds during use. After 15 seconds without input, it can wait about 30 seconds between scans. Idle labels, filters and the count of windows eligible for review keep updating.

When the panel is visible behind another app, WindowShelf still checks the window list, the focused window and apps with title exclusions. For other windows in apps that report changes, titles, minimized states and close buttons can take about 30 seconds to update. Bringing the panel forward or pressing ⌘R refreshes everything right away.

When the panel is closed, minimized or fully covered, WindowShelf skips display details. It checks apps with title exclusions or missing window creation support about every 30 seconds. Quiet apps that report new windows can wait about two minutes between scans. A missed notification can delay discovery until that check. App launches and exits, input and window changes can bring the next scan forward. Input sampling and scheduled scans pause while the screens are asleep or the user session is inactive.

### Privacy

WindowShelf uses the Accessibility permission to get window identities, titles and controls. This is a broad macOS permission. Grant it only to a build you trust. `build.sh` signs the app with Apple's hardened runtime, so other programs can't load code into it to use that permission. The app reads input timing without capturing keystrokes, pointer locations, screenshots or document contents. Activity and ordinary window titles stay in memory. App preferences on this Mac store the close cutoff and exclusions. Excluding an app saves its name and identifier. Excluding a window also saves the exact title you confirm. Removing an exclusion deletes it from these preferences. The app has no network requests, analytics or history files.

Tracking starts when WindowShelf launches. Per-window tracking starts once Accessibility access is available. Quitting or restarting clears the history. For tracking after sign-in, you can add WindowShelf to **Open at Login** in System Settings. The app leaves login settings alone.

## Install or build

Requires macOS 14 or newer. The [Apple silicon release](https://github.com/hyobyun/WindowShelf/releases/latest) uses an ad hoc signature and has no Apple notarization. [macOS may block a downloaded copy](https://support.apple.com/en-us/102445). You can also build locally from source.

- **DMG** — Open the disk image, drag WindowShelf into Applications, eject the image and launch the installed copy.
- **ZIP** — Extract the archive and move WindowShelf.app into Applications before launching.
- **Source** — Run the commands below on a Mac with Apple's Command Line Tools for Xcode. No package manager or third-party libraries are required.

```sh
git clone https://github.com/hyobyun/WindowShelf.git
cd WindowShelf
./build.sh
mkdir -p "$HOME/Applications"
ditto dist/WindowShelf.app "$HOME/Applications/WindowShelf.app"
open "$HOME/Applications/WindowShelf.app"
```

The build targets the current Mac's architecture. Run `./package.sh` to build and package a DMG, ZIP and checksum file in `dist/`. To sign with a local code-signing identity, set `CODE_SIGN_IDENTITY` when running `./build.sh`. Quit WindowShelf before replacing a previous build. Rebuilding an ad hoc signed app may require removing and adding it again in Accessibility settings.

## Verification

Run `./test.sh` in a logged-in macOS desktop session. Tests cover time calculations, filters, sorting, duplicate window titles, changed titles, focus attribution, windows on other desktops, stale handles, and permission loss. They also check sampling intervals, scan counts, recovery from missing notifications, which details a background panel reads, and when the list and review count update. AppKit tests exercise single and bulk close actions on disposable windows, including native tabs, selection changes, new windows and activity during review. They check that exclusions survive a reload and prevent direct closes, stale bulk requests and app quits. A separate test requests normal termination of its own child app. Tests need no access to your apps.

Run `./preview.sh` to render the panel in light and dark mode using sample data in `.build/`.

To check the cross-app Accessibility integration, open two disposable documents in separate TextEdit windows. Type in each a few seconds apart. In WindowShelf, check their order, use **Show** to verify the target, then choose **Close…** on one. Cancel once and confirm the second time. Check that the other window remains open and that any save prompts are handled by TextEdit. Then combine several saved documents with **Window → Merge All Windows** and check that **Close…** closes all their tabs.

## License

[MIT License](LICENSE) © 2026 Hyo Byun
