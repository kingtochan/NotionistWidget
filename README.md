# Notionist

Notionist is a small macOS app and desktop widget for tasks stored in a Notion database.

Connect once in the app — no JSON files to edit, no rebuilds to switch databases. Your integration token and database URL are stored locally on your Mac.

## Quick start

The repository includes a ready-to-run universal app at [`App/Notionist.zip`](App/Notionist.zip). It runs on macOS 14 or later on Apple silicon and Intel Macs; Xcode is not required. On macOS 26 and later it uses Liquid Glass.

**1. Install the app**

```sh
ditto -x -k App/Notionist.zip ~/Applications/
xattr -cr ~/Applications/Notionist.app
open ~/Applications/Notionist.app
```

If macOS blocks the first launch, Control-click the app, choose **Open**, then confirm. The bundle is ad-hoc signed for local use, not notarized.

**2. Connect Notion (inside the app)**

The app walks you through three steps and checks the connection before saving:

1. **Create an integration** — the app links straight to Notion's integrations page. Copy the *Internal Integration Secret*.
2. **Paste the secret** — use the *Paste* button.
3. **Share & paste your database link** — in Notion, open the database → **•••** → **Connections** → add your integration, then **•••** → **Copy link** and paste it.

Choose **Connect**. If something is wrong (bad secret, database not shared, a page link instead of a database), the app tells you exactly what to fix. The list title is filled in from your database name.

**3. Add the widget**

Right-click the desktop → **Edit Widgets** → search **Notionist** (small, medium, or large).

Notionist accepts a database URL, a database ID, or a data-source ID. It reads any title property plus optional date (`Date`, `Due`, `Deadline`, …) and status/select properties. Completed tasks (status like *Done*, or a *Done* checkbox) are hidden by default — toggle this in **Settings** (⌘,). Click a task to open it in Notion. The widget refreshes about every 30 minutes and at midnight; ⌘R in the app refreshes both.

## Build from source

**Requirements:** macOS 14+, Xcode 15+

```sh
git clone https://github.com/kingtochan/NotionistWidget.git
cd NotionistWidget
open NotionistWidget.xcodeproj
```

Select the **NotionistWidgetApp** scheme, choose **My Mac**, and run. No Apple Developer account is needed.

To verify compilation from the command line (single-arch, sufficient for a compile check):

```sh
xcodebuild \
  -project NotionistWidget.xcodeproj \
  -scheme NotionistWidgetApp \
  -configuration Release \
  -destination 'platform=macOS' \
  build
```

To rebuild the shipped universal app bundle under `App/` (recommended for release):

```sh
chmod +x scripts/build-release.sh
./scripts/build-release.sh
```

To retain registry for the widget to function normally after release, archive it:

```sh
ditto -c -k --keepParent App/Notionist.app App/Notionist.zip
```

This script handles ad-hoc signing after stripping macOS extended attributes, which can otherwise break universal Release builds checked out from GitHub or iCloud.

## Project layout

```
NotionistWidget/
├── App/Notionist.app          # Prebuilt release app (optional download path)
├── NotionistWidgetApp/        # macOS host app (SwiftUI settings + task list)
├── WidgetExtension/           # WidgetKit desktop widget
├── Shared/                    # AppSettings, NotionService, TimelineItem
├── scripts/                   # build-release.sh, strip-xattrs.sh
└── NotionistWidget.xcodeproj
```

The host app stores settings in `~/Library/Application Support/Notionist/settings.json` and mirrors them into the widget extension container so ad-hoc builds work without an App Group. Settings files are written with `0600` permissions.

## Security and privacy

- **Your Notion token never belongs in this repository.** Do not commit `settings.json`, `.env` files, or old `Config/widget-config.json` copies with real credentials.
- Tokens and database identifiers are stored only in local app containers on your Mac.
- Data is sent to the [Notion API](https://developers.notion.com/) only when refreshing your task list.
- If a token was ever committed by mistake, revoke it in Notion and create a new integration secret.

