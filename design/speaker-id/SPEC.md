# Speaker ID: design spec

## Bottom line

- **Speaker ID adds one sidebar page, People, and changes almost nothing else.** In a transcript, recognized speakers look the same as before, with a small green seal. Suggestions get a "?" and are answered in one popover. Unknown voices stay "Room 3" or "Speaker A".
- **The app only names someone automatically when two things are true** (rule set by the user, 2026-12-14):
  - you have switched that person on with **"Name … automatically"**. Your switch is the final say: it can be on before the app calls them "Ready" (it then says mistakes are more likely), and off at any time;
  - the voice in *that* meeting is a strong match: cosine ≥ 0.70 to their voice print and a lead of ≥ 0.24 over anyone else (the research operating point).
  Anything weaker is a suggestion you confirm; a weak or no match leaves "Speaker A".
- **"Ready" is the app's recommendation:** a perfect record across **10 or more meetings** (tested on your own past meetings, each against voice prints from earlier meetings only, plus your later answers). Any wrong tag or "Not them" restarts the count and shows on that person's record. On day one only you (the microphone owner) are Ready.
- **It stays calm by design.** Each screen has one decision. Numbers appear where you make that decision, not in lists. Details sit behind disclosure rows, and rarely used actions sit behind a "…" menu. Clean-up work (duplicates, sound-alikes, wrong clips) waits in a "To review" queue that shows one question at a time.
- **Everything runs on the Mac.** Matching reuses the voice fingerprints the speaker-separation step already computes, so it adds no measurable time to a transcript: research measured 0 s extra and 0.04 ms to match. A voice print is about 1 KB per meeting a person was named in.

The mock-ups are SwiftUI views rendered at 2× by `MockHarness/`. They use a copy of the app's `Theme.swift`: the same colours, cards, rows, chips, player bar and sidebar. Names, quotes, and meeting counts in the mock-ups are illustrative fictional data, and confidence numbers in the PNGs are illustrative: the built app shows measured values (see "Built" below).

## Screens

| # | File | What it shows |
|---|---|---|
| 1 | `screens/01-people.png` | People page: list plus Maya Lin's page |
| 2 | `screens/02-person-details.png`, `02b-person-menu.png` | Same page with Details expanded; the "…" menu open |
| 3 | `screens/03-transcript.png` | A meeting after Speaker ID ran, with the suggestion popover open |
| 4 | `screens/04-review-sheet.png` | "Who was in this meeting?" after transcription |
| 5 | `screens/05-settings.png`, `05b-settings-menu.png` | Settings › Speaker ID, and the "Name automatically" choices |
| 6 | `screens/06-first-run.png` | First run: no voice prints yet |
| 7 | `screens/07-building.png` | Building voice prints, with skeleton loading |
| 8 | `screens/08-needs-more-audio.png` | A person who needs one more meeting |
| 9 | `screens/09-review-same-person.png` | Review queue: two names, one voice? |
| 10 | `screens/10-review-sound-alike.png` | Review queue: two people who sound alike |

---

### 1. People page (`01-people.png`)

**Purpose.** See who the app knows, approve who it may name automatically, and check that their voice print is right.

**Layout.** It uses the same three columns as Meetings: sidebar, a list, and a detail pane.
- **Sidebar.** A new **People** item sits under Meetings: blue tile, `person.2.fill`, with a count. A small accent dot appears only when something waits in the review queue.
- **List.** The list is grouped the same way Meetings is grouped by day:
  - **Me** first ("Your microphone");
  - **Recognized**: people the app can name or suggest;
  - **Still learning**: people short of enough audio.
  Each row shows an avatar, a name and one quiet line ("7 meetings · Dec 11", or "2 of 3 meetings"). A green seal means the person is approved for automatic naming. The list shows no percentages, pills or toggles.
- **"5 to review" row.** It appears only when the review queue has something in it.
- **Detail pane, top to bottom:**
  1. A header with the avatar, the name, one line of facts and a "…" button.
  2. **One decision card:** "Name Maya automatically". It has a switch and one sentence from her measured record: "Ready: right in 12 meetings in a row, no mistakes." or "6 of 10 meetings without a mistake. Until then you get a suggestion to confirm." (switch off) or "Fewer than 10 meetings so far, so mistakes are more likely." (switch on early).
  3. **"Is this Maya?"**: three clips from different meetings. Each clip shows its quote and where it came from, with a play button and ✓ / ✗. The waveform appears only while a clip plays. "Other clips" loads three more.
  4. **Details**: two collapsed rows, each with its answer as a summary: "How her voice print was built · 7 meetings · 148 min" and "How sure it has to be · 14 right · 0 wrong" (meetings tagged right / wrong tags in testing and since).

**Interactions and states.**
- **Switch on:** the person may be named automatically when that meeting's match is strong.
  - **Switch off:** they are only ever suggested.
  - **Not shown:** while the person is still learning (see screen 8). Before "Ready" it can be switched on, with the warning line.
- **✓ on a clip:** the clip is confirmed and kept.
  - **✗ on a clip:** the clip is removed from the voice print, and that transcript line is flagged so it can be renamed. The voice print is rebuilt in about a second.
- **"Me" is special:** it is identified from the microphone track, and the voice print only backs that up. It has no switch, because it is always on.

**Backend mapping.**

| UI | Backend |
|---|---|
| "Recognized" vs "Still learning" | **Enrolled** (Recognized): at least 3 named meetings and 5 minutes of named speech. **Ready**: enrolled and a streak of ≥ 10 meetings tagged right with no mistake since. **Still learning**: below the minimums. |
| "Ready: right in 12 meetings in a row" | `PersonStats.streak`: meetings, in date order, where the "next meeting" test (prints from earlier meetings only) tagged them right at suggest-or-auto level; reset by any wrong tag of their name or any "Not them". |
| Switch | A per-person `autoLabel` flag, the user's final say. "People I approve": only switched-on people are named automatically. "Anyone who's ready": switched-on or Ready. "No one": never. The per-meeting match (τ/δ) applies in every case. |
| Clips | Turns where that person speaks alone, longer than 3 s, trimmed 0.3 s at each edge, from different meetings. They are played from the meeting's audio, so no audio is copied. |
| ✓ / ✗ | ✓ pins that prototype. ✗ drops it, recomputes the centroid, and marks the turn for review. |

### 2. Person details (`02-person-details.png`, `02b-person-menu.png`)

**Purpose.** Answer "why does it think this?" without a statistics lecture.

- **"How her voice print was built"** expands to the meetings it came from, each with a checkbox, minutes and date.
  - A meeting can be skipped with a reason, for example "Skipped: call echo on your mic". This comes from the audit's echo check, which found the mic re-recording the call in 6 of 15 recordings.
  - Unticking a meeting leaves it out, and the voice print is rebuilt.
- **"How sure it has to be"** expands to a three-band scale and one paragraph:
  - **Stays "Speaker A"**: below 80%;
  - **Suggested**: 80% or more;
  - **Named**: 99.5% or more.
  The bands are match strength (weak / close / strong match), with a marker at the person's typical match. The paragraph explains: named only on a strong match while the switch is on; a close match is a suggestion; "Ready" means a perfect record across 10+ meetings; plus their right/wrong counts.
- **The "…" menu** holds the rare actions:
  - **Rename Everywhere…**: changes the name in all of that person's meetings and future ones;
  - **Merge With…**: for duplicates such as "Maya Lynn";
  - **Find in Past Meetings…**: runs the scan for this person only;
  - **Forget Voice Print…**: destructive. Names already in transcripts stay.

**Backend mapping.** The meeting list is the person's prototypes, one per (meeting, diarizer cluster) the user named. The echo skip is the `echo_suspect` rule: a mic cluster that mostly coincides with system-track speech. "14 right · 0 wrong" comes from the test trials, and "never put on a stranger" comes from the unknown-voice false-accept count.

### 3. Transcript with Speaker ID (`03-transcript.png`)

**Purpose.** Recognition must not change how a transcript reads. It only removes the renaming chore.

The example is an in-person meeting "Search Index Migration & API Planning", which without Speaker ID shows "Room 1, Me, Room 2, Room 3".

**What changes from today's meeting view:**
- **Speaker chips keep their look**, with one small sign added:
  - **Named automatically** (Maya Lin): a green seal replaces the pencil.
  - **Suggested** (Samira Chen?): a dashed outline, a question mark after the name, and a "?" badge.
  - **Unknown** (Room 3): unchanged, with a pencil to rename as today.
  - **Me**: unchanged, from the mic track.
- **Transcript lines** use the same name colours. A suggested name shows with "?" at slightly lower contrast. Automatically named lines carry a tiny seal.
- **Meetings list rows** show the suggestion with "?" ("Me, Maya Lin, Samira Chen? +1").

**The suggestion popover** opens when you click a "?" chip or name. It follows Evernote's speaker popover pattern:
- **"Is 'Room 2' Samira Chen?"** with "93% sure · not enough to name her automatically".
- **Two clips side by side:** this meeting's voice and a clip of Samira from an earlier meeting, so you can compare by ear.
- **Actions:** "Someone else…", **Not Samira**, and **Confirm**.
- **Footnote:** confirming names every "Room 2" line and adds this speech to Samira's voice print.
- **Clicking an automatically named chip** opens the same popover in "named automatically · 99.8%" form, with **Not Maya** in place of Confirm.

**Backend mapping.**
- **Per diarizer cluster:** score = cosine of the cluster's inline vector (FluidAudio `speakerDatabase` centroid or mean chunk embedding) against each person's voice print.
- **Named automatically:** score ≥ the person's auto threshold, the margin over the second-best person ≥ delta, and speech ≥ the minimum, with at most one auto name per person per meeting.
- **Suggested:** score ≥ the suggest threshold.
- **"93% sure":** the calibrated P(correct) for that match (a logistic fit of score and lead on the "next meeting" test trials).
- **Confirm:** writes the name into `transcript.json`/`.md` exactly as rename does today, and adds a prototype.
- **Not Samira:** stores a negative for that cluster, so the same meeting never suggests her again.

### 4. After-transcription review (`04-review-sheet.png`)

**Purpose.** Settle names once, right after a meeting, in about ten seconds.

- **When it appears.** A sheet on the meeting, only when there is something to decide: a suggestion or a new voice. If everyone was named automatically, no sheet appears; the chips already show it.
- **What's done collapses to one line:** "Me and Maya Lin were named automatically ✓".
- **Each open item gets one row:**
  - **Suggestion:** "'Room 2' sounds like Samira Chen", with a play button, **Not Samira** and **Confirm**.
  - **Unknown voice:** "'Room 3' isn't someone it knows yet", with a play button and a name field. As you type, it offers matches from people you've named (the same list the rename popover uses today).
- **Footer:** "Names you confirm help it recognize them next time." **Later** leaves the suggestions in the transcript, where the popover still works. **Done** applies them.
- **Setting:** "Ask who was there after a meeting" can turn the sheet off.

**Backend mapping.** The sheet is a summary of the per-cluster decisions, and it is written after the transcript is saved. Speaker ID never delays the transcript. If the inline path ever needs a separate pass, the transcript appears first with plain "Room 2" labels, and the chips update when matching finishes. That is a skeleton state on the chips only.

### 5. Settings › Speaker ID (`05-settings.png`, `05b-settings-menu.png`)

**Placement.** A new section in the existing Settings page, after Meeting notes. It has five rows and uses the same SettingsSection style.

| Row | Control | Notes |
|---|---|---|
| Recognize people I've named | Switch, on | Master switch. "Adds no time to transcription." |
| Name automatically | Pop-up: **People I approve** (default), Anyone who's ready, No one, just suggest | "Only on a strong match. Everyone else gets a suggestion to confirm." |
| Ask who was there after a meeting | Switch, on | Controls the screen 4 sheet. |
| Past meetings | **Scan…** | Re-scans the 152 meetings that still have generic names. It produces suggestions only, and nothing changes until you confirm. Results land in the review queue. |
| People | **Open People** | "14 people · 4 named automatically". |

The **footer** carries the privacy note: what a voice print is, where it is stored, that no audio is copied, and that nothing leaves the Mac.

### 6. First run (`06-first-run.png`)

**Purpose.** Turn existing renames into voice prints with one click.

It shows a centred empty state with one sentence: "You've already named 14 people in past meetings…" and a **Build Voice Prints** button. The note under the button gives a measured estimate: "About 41 minutes, in the background. It pauses while you record or transcribe. Everything stays on this Mac." (Past meetings carry no stored voice vectors, so the build re-runs the diarizer over every meeting with typed names: measured ~1 s per minute of audio on this M4 Air, 2,480 min of audio.)

**Backend.** It builds prototypes from every meeting where the user typed a name. It does not trust Meeting Scribe's automatic names (37% were wrong) or VoiceInk's automatic "Me".

### 7. Building, with skeleton loading (`07-building.png`)

**Purpose.** Show progress without a progress dialog.
- **List:** people appear as they finish ("Building voice prints · 5 of 14"). The rest show skeleton rows with a shimmer.
- **Detail pane:** a small spinner, "Listening to “<meeting>” · 12 of 64 meetings · about 20 min left", **Stop**, and skeleton cards in the page's final shape, so nothing jumps when the page loads. While the app records or transcribes, it says "Paused" and does nothing.

### 8. Needs more audio (`08-needs-more-audio.png`)

**Purpose.** Explain, without numbers overload, why someone isn't recognized yet, and offer a way forward.
- **The card:** a progress ring showing "2/3" meetings, then "Still learning Hannah's voice. Name her in one more meeting and she'll start getting suggested. Or let it look for her in past meetings…", and a **Find Hannah…** button. Find Hannah runs the past-meeting scan for her (suggestions only, into the review queue).
- **Clips:** shown so wrong ones can be fixed before she is recognized.
- **The approval switch:** does not appear until she is ready.

### 9–10. Review queue (`09-review-same-person.png`, `10-review-sound-alike.png`)

**Purpose.** Fix the data (duplicates, sound-alikes, wrong labels) one question at a time, instead of a dashboard of problems.

Opening "5 to review" shows one card with "1 of 5", a "Next: …" line and **Skip**. There are three kinds of question:

1. **Same person?** Two names, two avatars, two play buttons, and **Different People** / **Merge into Devon Brooks**.
   - Example duplicate patterns: Devon Weekly ↔ Devon Brooks, Maya Lynn → Maya Lin, Hanna Cole → Hannah Cole, and Ben Moralez → Ben Morales.
   - Spelling-only duplicates can be offered as **Merge** without listening.
2. **Sound alike.** "Jordan and Owen sound alike" means that when either could be speaking, you get a suggestion instead of an automatic name. The card offers a short "Whose voice is this?" game, with **Jordan** / **Owen** buttons per clip, to sharpen both voice prints.
3. **Wrong clip?** A clip whose label is probably wrong. Example: a clip labeled "Devon Brooks" in which the speaker introduces themselves as "Ben Morales". The answer is ✓ / ✗ / Rename.

**Backend mapping.**
- **Same person:** two people whose voice prints are closer than the auto threshold, or names within a small spelling distance (the audit's identity map).
- **Sound alike:** two different people whose voice prints sit within the margin (delta) of each other. The matcher already refuses to auto-name when the second-best person is within delta.
- **Wrong clip:** a prototype that scores far below its own person's centroid, or closer to someone else.

## Design decisions

1. **Its own sidebar page, not a Settings section.** People is something you browse and fix, like Meetings. Settings keeps only the global switches.
2. **One decision per screen.** The page's only switch is "Name … automatically". Readiness, scores and history are there, but one click deeper.
3. **Confidence is a sentence, not a dashboard.** "99.8% sure on her past meetings" plus the 99.5% rule in plain words ("at most 1 wrong name in 200"). Precision and recall jargon appear nowhere.
4. **Listening is the proof.** Every decision has a play button: clips on the People page, side-by-side clips in the popover, and two voices in the review queue.
5. **The transcript barely changes.** A seal for named, a "?" for suggested, and today's look for everything else. The user's existing rename flow still works everywhere.
6. **Clean-up is a queue, not a page of warnings.** Problems wait quietly behind one row with a dot and come one at a time.

### Pattern references (Mobbin; ideas, not copies)
- **Otter AI's transcript:** speakers as plain names with a share percentage, and nothing more. https://mobbin.com/screens/e31facc9-63f8-46c7-a04e-da8560ceadc3
- **Evernote's speaker popover:** reassign a speaker in place, with "Apply to all". This is the model for the suggestion popover. https://mobbin.com/screens/433329cf-ad7e-46b2-b0fa-70b7a8b8c2ec
- **Snapchat's sample picker:** small ✓ / ✗ marks on each sample. This is the model for clip verification. https://mobbin.com/screens/4824bec7-89bc-4775-8a3e-53a81477a98f
- **Xero's contact page:** secondary history collapsed behind one disclosure row. This is the model for Details. https://mobbin.com/screens/6d42919c-1f78-4f9c-b61b-329c971b7059
- **Contra's "Complete profile 90%" ring:** progress as one ring, not a checklist. This is the model for "2/3 meetings". https://mobbin.com/screens/c120198c-f524-4d16-8da4-0a06efe6ba68

## Decisions (answered by the user, 2026-12-14)

1. "Name automatically" defaults to **People I approve**.
2. The review sheet appears only when there's a suggestion or a new voice.
3. ~~The 99.5% bar is fixed; approval is a second condition~~ → **Revised:** "Ready" = a perfect record across 10+ meetings, shown as a recommendation; the per-person switch is the final say (on or off at any time); the per-meeting match threshold always applies; any "Not them" records a mistake and restarts the count without flipping the switch.
4. "Scan past meetings" covers all generic-named meetings, as suggestions only.
5. "Me" correction: automatic on new meetings when your voice print is Ready and the match is strong; a suggestion on past meetings.

## Original open questions

1. **What should "Name automatically" default to?** The mocks use **People I approve**, so nobody is auto-named until you switch them on. The alternative, "Anyone who's ready", is less work but less control.
2. **Should the review sheet appear by itself after every meeting, or only show as a "?" in the transcript?** The mocks show the sheet only when there's a suggestion or a new voice.
3. **Should the app automatically name a person whose tested score is just under 99.5% (for example 99.2%) once you have approved them?** The mocks say no: the 99.5% bar is fixed, and your approval only adds a second condition.
4. **How far back should "Scan past meetings" go?** All 152 meetings with generic names, or only the last 90 days?
5. **Should "Me" be confirmable or editable?** The research found VoiceInk's automatic "Me" wrong in 4 of 6 reviewed meetings, because of call echo picked up by the mic. Speaker ID's voice print for you could correct it. Should that correction be automatic or a suggestion?

## Rebuilding the images

```bash
cd design/speaker-id/MockHarness && swift build -c release && .build/release/SpeakerIDMocks ../screens
```
