# Glance

A small calendar drawer for the MacBook notch. Hover to see what’s next and how many timed items remain today. When a meeting is close, join from the notch.

## Try the release candidate from source

Requirements: an Apple silicon Mac running macOS 26 or later, and Xcode or Command Line Tools with the macOS 26 SDK.

```sh
./build.sh
open build/Glance.app
```

The local build is ad hoc signed. A notarized download is pending.

## What it does

- **Up Next.** See the next timed item and the number that follow it. Click through to scroll the day’s agenda or open a supported meeting invitation.
- **Meeting countdown.** Recognizes common invite links for Tencent Meeting, Teams, Zoom, Google Meet, Feishu/Lark and DingTalk. The notch briefly shows the 30-, 15-, 10-, 5- and 4-minute cues, then shows **Join** for the final three minutes. Calendar invitations must include a recognizable link.
- **Calendar and Reminders.** Browse a month, open Apple Calendar, and create a timed or all-day event in your default calendar. Quick reminders save to Apple Reminders. If Daily Queue is installed, Glance can also read its local Project Tasks and create tasks via its command-line interface.
- **Weather.** Use a saved city or your approximate location. The hover strip shows current temperature and a near-term chance of precipitation when available. Forecasts are provided by [Open-Meteo](https://open-meteo.com/).
- **File Shelf.** Open the tray from the hover strip. Screenshot labels omit the Screenshot prefix. Hover over a filename to preview it, drag it out, or save a separate copy to Desktop. Unpinned copies of manually dropped files move to Trash after 24 hours.
- **Presentation Mode.** Manually hide the drawer and meeting cues during screen sharing or presentations. Optional detection covers specific app states, with availability depending on permissions and the meeting client.

## Route screenshots to Glance

Choose **Open Screenshot Folder** from the Glance menu. Press `⌘⇧5`, then use **Options → Other Location…** to select `~/Library/Application Support/Glance/Screenshots`. Glance reads images in this dedicated folder and moves unpinned captures to Trash after the local day ends. Screen recordings may share the destination and are left in the folder. Desktop copies are separate from shelf cleanup.

## Permissions and data

Calendar and Reminders access are requested when you connect them. Current Location requires Location Services and sends approximate coordinates to the forecast provider. A city search sends the city name to the geocoding provider. Optional meeting and slide-show detection uses Accessibility or Automation for the supported apps. Glance checks calendar details and meeting links locally and opens an invite only when you click **Join**.

Use the manual **Presentation Mode** before sharing sensitive material. Automatic detection varies by app and does not cover every sharing method.

## Validation

The build runs checks for date ranges, link recognition, hourly forecast selection, and meeting-cue timing. To run the window smoke test in an active macOS desktop session:

```sh
build/Glance.app/Contents/MacOS/Glance --interface-test
```

The smoke test uses example data. It does not create real events, reminders, or meetings.
