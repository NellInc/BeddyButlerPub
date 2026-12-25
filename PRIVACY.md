# Privacy

Beddy Butler stores these locally in macOS preferences:

- **Schedules:** names, nights, times, one-night changes, and frequency.
- **Preferences:** voice, volume, delivery, firmness, snooze, alerts, and setup progress.
- **Tonight:** snoozes, pauses, whether you have finished for the night, the number of pending visual nudges, and the times of the latest nudge and badge preview.

It does not collect analytics, create an account, contact a server, or transmit any of this.

The **Beddy Butler Website** command opens beddybutler.com in the default browser. **Send Feedback** opens the project's GitHub issue form, and **View source** in About opens its GitHub repository. The website is hosted on GitHub Pages, and GitHub logs visitors' IP addresses for security. Any information subsequently shared with either site remains under the user's control and is governed by that site's privacy terms.

Voice recordings are bundled with the application and play locally. Beddy Butler does not request microphone access.

Visual nudges appear on the menu bar icon, in the Tonight panel, and in Preferences. They remain visible across relaunches until acknowledged. Users can optionally enable silent local Notification Centre alerts; Beddy Butler requests macOS notification permission only when that option is enabled. These alerts are created locally and do not contact a notification server.

## Release verification

Each release should confirm that:

1. The App Sandbox remains enabled.
2. No network client entitlement is present.
3. No telemetry or crash-reporting dependency has been introduced.
4. Notification permission is requested only after an explicit user choice and visual badge delivery still works when permission is declined.
5. This notice still describes the shipped binary accurately.
