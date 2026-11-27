# App Store release: iPhone Duo layout and animated previews

Prepared 2026-11-27 on the `foldable-layout` branch. This covers the store
listing and its assets. The build steps themselves are in `releasing.md`
("The phone").

## What Apple accepts (checked 2026-11-27)

Read from Apple's App Preview Specifications and Screenshot
Specifications pages through a summarising fetch, not verbatim, so
confirm the numbers in App Store Connect before relying on them.

**App previews**

- Every iPhone with Face ID or a Dynamic Island, and iPhone Duo, takes
  the same size: **886 x 1920** portrait or **1920 x 886** landscape.
- 15 to 30 seconds, up to 30 fps, H.264 up to High Profile Level 4.0 at
  about 10 to 12 Mbps, stereo AAC at 256 kbps, `.mp4`, `.m4v` or `.mov`.
- Up to three previews per device size and language.
- A preview whose aspect ratio differs from the screenshots is moved to
  the "A Closer Look" section, away from the top of the page.

This corrects `app-store.md`, which says previews are re-encoded to
1242 x 2688. That is a screenshot size, not a preview size, and is the
likeliest reason App Store Connect accepted those files and then
discarded them.

**Screenshots**

- iPhone Duo inner display: 2853 x 2007 (landscape) or 2007 x 2853.
- iPhone Duo outer display: 1398 x 2034.
- Duo screenshots are optional today. They become required in April 2027
  for any app built with the iOS 27.1 SDK or later, and they earn a badge
  on the product page.
- One iPhone set is required: Dynamic Island, medium display
  (1206 x 2622 or 1179 x 2556). Larger sizes fall back to it scaled.

## Assets in this repo

All captured from `tools/uiharness`, which runs the app's real views
against dummy projects (`weather-api`, `portfolio-site`, `notes-ios`).

| File | Slot | What it shows |
|---|---|---|
| `docs/assets/app-store/iphone/approve-preview.mp4` | iPhone preview 1 | A turn streaming in, the approval sheet, Allow Once, the agent finishing |
| `docs/assets/app-store/iphone-duo/duo-review-preview.mp4` | iPhone Duo preview 1 | Session list beside the conversation, the Changes pane, a diff, side by side |
| `docs/assets/app-store/iphone-duo/inner-1` to `inner-4` | Duo inner screenshots | List and conversation; approve in place; conversation beside diff; side by side diff |
| `docs/assets/app-store/iphone-duo/cover-1`, `cover-2` | Duo outer screenshots | Needs You on the launcher; a conversation with the rail controls |

The Duo preview is the inner screen (about 1.42 to 1) placed on Apple's
19.5 to 9 canvas, so it has margins left and right. Its shape will not
match the Duo screenshots, which may put it under "A Closer Look" on the
product page. Check where it lands after upload.

### Why the iPhone preview comes first

Most people who search for the app are on an ordinary iPhone, and they
are shown the iPhone asset set, not the Duo one. A portrait preview in
the first slot is what plays, muted, in the search result. (That
behaviour is from memory; Apple's specification pages do not describe
search results.) So the animated asset that matters most is the portrait
iPhone one, and the Duo set is for Duo owners and for the badge.

The iPhone set also has four portrait screenshots at 1206 x 2622, the
one required size: `1-needs-you`, `2-approve`, `3-conversation` and
`4-diff` in `docs/assets/app-store/iphone/`. They replace the four
uploaded ones, which predate the rename and the new launcher.

Both previews are encoded to Apple's preview size (886 x 1920 and
1920 x 886), H.264 High Profile Level 4.0 at 30 fps with a silent stereo
AAC track. Their bit rate is well under Apple's 10 to 12 Mbps target
because the footage is mostly still; if App Store Connect objects,
re-encode with a fixed rate.

## Listing copy

House rules apply: no em dashes, "source-available" and never an
unqualified "open source", and no Apple trademarks in the subtitle or
keywords (see the 5.2.5 note in `app-store.md`). "iPhone Duo" in the
description and What's New is a referential use and is fine.

### Promotional text (170 characters max)

> Now made for iPhone Duo: your sessions beside the conversation, diffs side by side, and one tap to approve what your agent is waiting on.

### What's New

> Made for iPhone Duo
> Open it up and your sessions sit beside the conversation. Changes and Plan open in a pane next to the thread, and any diff opens side by side across the whole screen. Controls sit at the foot of the side rail, under your thumb. Fold it shut mid-task and your draft comes with you.
>
> On every iPhone
> Needs You: anything an agent is waiting on now appears at the top of your list. Allow or reject it right there.
> Diffs can wrap long lines, and remember that you asked.

Hold these lines back until each has been tried on a real phone:

> Use a hardware keyboard: Command-Return sends, Command-Period stops.
> Drag files and images straight into the prompt bar.
> Paste a long log and it becomes an attachment, not a wall of text.
> Open two windows side by side to watch two agents at once.

### Description: paragraph to add

> Made for iPhone Duo. Unfolded, the app becomes a workspace: your sessions on one side, the conversation in the middle, and what the agent changed on the other. Read a diff side by side, then fold the phone and carry on where you were.

### Keywords

Do not add "duo", "iphone" or "fold": trademarked terms in keywords are a
2.3.7 risk. Candidates if there is room in the 100 characters:
`foldable`, `diff`, `code review`, `approve`.

## Before submitting

- [ ] Run the branch on a real iPhone. The launcher is now a split view
      and its back navigation changed for every phone; so far it has
      only run in the simulator.
- [ ] Try a real permission ask: inline card, Needs You row, and the
      sheet on a narrow screen.
- [ ] Check swipe-back still works where the system back button is
      hidden (iPhone Duo cover screen; simulator only).
- [ ] Decide what ships. `PhoneSpike` and `PhoneWidgets` are a Live
      Activity spike and must not be archived; the `Phone` scheme does
      not include them.
- [ ] Stamp `MARKETING_VERSION` and bump `CURRENT_PROJECT_VERSION` in
      `app/project.yml`.
- [ ] Archive, export and upload with the commands in `releasing.md`.
- [ ] Upload the previews and screenshots by hand in App Store Connect,
      and set each preview's poster frame.
- [ ] Update promotional text, What's New and the description.
- [ ] Re-confirm the demo video in the Notes field (standing obligation,
      see `app-store.md`).

## Status, 2026-11-27

Done in App Store Connect, on version 1.8 (Prepare for Submission):

- Promotional text, What's New, the "MADE FOR IPHONE DUO" description
  section and the review note's 1.8 sentence, all saved.
- **Search Results asset**: `docs/assets/app-store/search/search-results-duo.mp4`
  (1920 x 1280, 18.5 s). This slot is new: one 3:2 image or video, 5 to
  30 seconds, that loops muted in search results. Art safe area at
  1920 x 1280 is the centre 1084 x 515; the footage is 1280 wide, so its
  edges may crop in some placements. Check with the Preview button.
- **iPhone Duo set**: the preview and all six screenshots uploaded through
  the page's file input and were kept (1 of 3 previews, 6 of 10
  screenshots).

Not done:

- The iPhone set still holds the three previews and four screenshots
  carried over from 1.7. It is full (three previews), so
  `iphone/approve-preview.mp4` and the four new screenshots are not
  uploaded; replacing means removing the old ones first.
- No Header asset (21:9, 3840 x 1646).
- Build 1.8 (12) is uploaded, processed and attached to version 1.8
  (export checked: `aps-environment: production`, iCloud Production). The
  export needed an Apple account signed in to Xcode, which had gone
  missing.

Submitted for review 2026-11-27, 1:52 PM: version 1.8 (12), status Waiting
for Review, automatic release on approval.
