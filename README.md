# Notionist

Notionist is a small macOS app and desktop widget for tasks stored in a Notion database.

Connect once in the app — no JSON files to edit, no rebuilds to switch databases. Your integration token and database URL are stored locally on your Mac.

## Quick start

The repository includes a ready-to-run universal app at [`App/Notionist.app`](App/Notionist.app). It runs on macOS 14 or later on Apple silicon and Intel Macs; Xcode is not required.

1. Open Notionist directly.

```sh
ditto -x -k App/Notionist.zip App/.
xattr -cr App/Notionist.app
lsregister -f App/Notionist.app
open App/Notionist.app
```

3. If macOS blocks the first launch, Control-click the app, choose **Open**, then confirm **Open**. The bundle is ad-hoc signed for local use, not notarized with a paid Apple Developer certificate.
4. Create an internal integration at [Notion integrations](https://www.notion.so/my-integrations) and copy its token.
5. In Notion, open your database, choose **Connections**, and add that integration.
6. In Notionist, open **Settings**, paste the token and database URL (or ID), then choose **Save and refresh**.
7. Optionally add **Notionist** from macOS **Edit Widgets**.

Notionist accepts a regular database URL, a database ID, or a data-source ID. It reads any title property plus optional date and status/select properties; `Name`, `Date`, and `Status` are preferred when present. The widget refreshes about every 30 minutes; saving settings refreshes it immediately.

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

