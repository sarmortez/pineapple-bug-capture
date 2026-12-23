<img src="logo/pineapple.svg" width="96" alt="">

# Pineapple Bug Capture

Say a bug out loud while you use a web app, and it is saved as a short clip with your words and what the browser was doing. Later, Claude studies each clip and writes you a report: what is a bug, what is a wish, and a prompt to have it done.

A small menu-bar app for Mac, with a small Chrome add-on. Everything is recorded and kept on your Mac.

> "**Pineapple note.** The total at the bottom is wrong when I change the country. And I would like to sort this list. **Pineapple done.**"

becomes a clip that starts 30 seconds before you spoke, and in the report two items: a bug and a request.

## What you need

- A Mac with Apple silicon and macOS 26 or later
- Google Chrome
- Xcode, or its command line tools (`xcode-select --install`)
- To have the clips studied: [Claude Code](https://claude.com/claude-code), signed in. It uses your Claude plan. Without it you can still record, and send your items to somebody who has it
- For the end-of-day check, which finds phrases that were missed live: Python 3.10 to 3.13, and up to 5 GB of disk space

There is no ready-made download: the installer builds the app on your Mac and signs it with a certificate that it makes there.

## Install

```bash
git clone https://github.com/sarmortez/pineapple-bug-capture.git
cd pineapple-bug-capture
./install.sh
```

Options: `--project "My shop" https://shop.example.com` records that web app at once, without a set-up by Claude. `--without-study` leaves out Claude, for somebody who only collects. `--without-recheck` leaves out the end-of-day check.

Then, once:

1. In Chrome, open `chrome://extensions`, turn on **Developer mode**, press **Load unpacked** and choose `~/.pineapple-bug-capture/extension` (Command+Shift+G lets you paste the path).
2. Click the pineapple in the menu bar, then **Start**. Without a project yet, it asks for the web app you want to record. Allow **Screen Recording** and the **Microphone**. If the Mac asks to reopen the app, let it. It carries on by itself.

Run the same command again to update. Your settings, recordings and permissions stay. To remove everything: `./uninstall.sh`.

## Use

- **Morning:** menu bar icon, **Start**. **Evening:** **Stop for today**. If you forget, it stops at 4:00 a.m.
- **Anything you notice:** say "Pineapple note", explain it, say "Pineapple done" or "Pineapple stop". A bug, a wish, a half-formed idea, or several of them in one go: the report sorts and divides them.
- **The trigger word** is "Pineapple" until you choose another in Settings: one from the list, or your own one or two words. Take one you hardly use, because "<word> note" starts a recording wherever you say it.
- "Pineapple bug", "Pineapple request" and "Pineapple idea" still work. They are only a hint; what you explain decides the group.
- **The pen:** while a moment is open, press the pen beside the time and draw on the page in red, blue or green. The eraser removes one stroke, the bin all. Press the pen again to use the page; the drawing stays. It is on the pictures in the report, not in the clip you play. Drag the sign if it is in the way.
- **Without speaking the phrase:** Control+Option+N. Press it again to finish.
- The clip starts 30 seconds before the phrase. If you forget "Pineapple done", it closes after 90 seconds without a voice, or after 20 minutes. Both are under Advanced in Settings.

| Icon | Meaning |
|---|---|
| Pale grey pineapple | Off |
| Grey pineapple with a dot | On. It records when a tab of the current project is in front. |
| Grey pineapple with two bars | Paused. The menu says why, for example a Zoom call. |
| Red pineapple | Recording |
| Orange triangle | Something needs you. The menu says what. |

An amber badge on the Chrome window shows that a phrase was heard, and then that it was saved.

## The report

After **Stop**, once the Mac is on mains power, Claude studies each marked moment: is it intended, already fixed, a bug it can see again, a wish or an idea? A note that holds several things becomes several items, each marked "Item 2 of 3 from one note" and answered by itself. If the project has a git address, it works in its own copy of the code, below `~/pineapple-bug-capture-work`, and never changes your code. Leave the lid open. It uses your Claude plan.

Open it from the menu, **Report…**. It has four tabs:

| Tab | What is in it |
|---|---|
| New | Results you have not answered yet, and what Claude is reviewing again |
| Unresolved | Serious bugs, requests and ideas you took on, until you press **Resolved** |
| Archive | What you answered with **OK**, **Keep** or **Resolved** |
| Removed | Tests and false alarms. A moment marked by voice with nothing said comes here by itself, without a study |

- **Copy for Claude** copies a prompt for one item; paste it into a new Claude Code session. A project can have the prompt start with a command of its own. To do several together, tick **Select** on each and press **Copy one prompt for Claude**. However many you select, the prompt starts with its command once. Copied items move to Unresolved. An idea copies a prompt that asks for a plan instead, and cannot share a prompt with bugs and requests.
- **A project's own buttons** can copy a prompt too, for example "Add to my list". **Select all … for** at the top of the tab ticks every item such a button is for; the same button in the bar below then copies one prompt for all of them.
- **Send back with a note** has Claude look again at once, with your note. The item shows that it is under review, and comes back with a new result.
- **Move to…** puts an item in another group, for example when a bug is really a request.
- **Bring back**, in Archive and Removed, returns an item to New.
- **Not a bug** on a small bug puts it in Archive.

Clips and pictures are deleted 30 days after an item is archived; the text stays. Removed items are deleted for good after 30 days. An item that needs nothing goes to the archive by itself 7 days after you saw it.

### Sending items to a colleague

Someone who only finds bugs installs with `./install.sh --without-study --project "<name>" <address>`, records as above, opens **Report…**, ticks **Select** on the items and presses **Export…**. That makes one `.pineapplebugs` file and moves the items to Archive. They send it to you by mail or chat; the tool sends nothing itself. You press **Import…** in the report of the project with the same address. The items come in under New with their name, and Claude studies them the next night.

The file holds the clips with voice, and everything that was on the screen, also private data. Treat it that way.

On battery, at Claude's usage limit, or when you choose **Stop the report work**, it stops and keeps the rest for next time. **Study the moments after Stop** in Settings turns the automatic start off; the menu can start it by hand.

## Projects

The recorder can serve several web apps, one at a time. The menu shows the **current project** and only its report; change the project there or in Settings. New items in another project show as a number beside its name in the list. When a tab of another project comes to the front, nothing is recorded, and a small sign offers to switch. Recordings, moments and reports never mix.

**Add a project:** Settings, **Add a project…**. Give its name, its web address and, if there is one, its code folder, and say in a few words what you want to do with the results. Claude reads the code, asks what it cannot see there, and writes the set-up in a chat window. Before anything is used you see what it contains and what it would run on this Mac. **Use this set-up** starts it. Claude then tries it out once: it copies the code to `~/pineapple-bug-capture-work/projects/<id>/night` and checks that the app can run with made-up data. Notes are kept meanwhile, and studied when that has worked.

**Change a project:** **How it works…** in Settings shows the project's page. Write there what should be different. Claude can change how items are sorted, the prompts, the buttons, and small scripts behind buttons, for example "Add to my list". It cannot change the app itself; for that it gives you a prompt.

**Remove a project:** Settings, **Remove**. It can be brought back for 30 days. Then its recordings, report, set-up and the tool's copy of the code are deleted. The set-up saved in your code folder stays there.

In that chat Claude has no command line, writes only a draft, and cannot read key files such as `.env`. The set-up in use is on your Mac, in `~/.pineapple-bug-capture/projects/<id>/`.

**The set-up goes with the project's code.** When a project has a code folder, **Use this set-up** also saves it there, in `.pineapple-bug-capture/`. That is the only thing written into your code folder, unless you asked for a button that does more, and nothing is committed: you decide. Settings that git ignores, and files that may hold keys, are left out, and the app says which. Adding a project whose code already has this folder starts from it. Without the chat: `/usr/bin/python3 ~/.pineapple-bug-capture/report/projects.py add <code folder>/.pineapple-bug-capture`. `report/SETUP.md` lists its files. To change how Claude studies in general, edit `report/SKILL.md` and run the installer again. A set-up written by hand is added with `/usr/bin/python3 ~/.pineapple-bug-capture/report/projects.py add <folder>`, then quit and open the app.

## What is recorded, and where it stays

- It records only while a tab of the current project is in front, plus one minute (not when you go to another project's tab). In that minute the sound goes on, but another tab in the same window is never filmed.
- It pauses while another app uses the microphone, or a Zoom, Teams, Webex or FaceTime call window is open. **It cannot see a muted call inside a Chrome tab (Google Meet). Press Pause for those.**
- To record a meeting, for example a demo, choose **Record anyway** in the menu while it is paused. It lasts until that meeting has been over for a minute, or until you press Pause or Stop. To never pause for meetings, turn off **Pause during meetings** in Settings. Other people can then be recorded: tell them.
- People talking near you can be recorded. Tell them.
- Of a marked moment, the chosen pictures, the words and the browser notes go to Claude. The clip itself and everything unmarked do not.
- The recordings stay on your Mac in `~/.pineapple-bug-capture`, outside Time Machine. Unmarked recordings are deleted after 24 hours. Saved moments stay in `moments/`.
- The add-on sees only the pages of the projects you added. It notes addresses, clicks, errors and failed requests, and never what you type.
- macOS shows its own signs while it records: an orange dot, and a sharing mark on the Chrome window.

## Settings

Menu, **Settings…**. The top of the window shows whether it is recording and, if not, what is missing: the add-on, the project's tab, another app on the microphone, or a permission. Below are the projects, the trigger word, the microphone, the shortcuts, whether to pause during meetings, the apps it never pauses for, and an Advanced section. Changes work at once.

Your changes are kept in `~/.pineapple-bug-capture/settings.json`, which holds only what differs from `settings.default.json`. One rarer choice is only there: `language` (then quit and open the app).

## If something is wrong

| The menu says | Do this |
|---|---|
| The Chrome add-on is not connected | Open Chrome. If it stays, check that "Pineapple Bug Capture" is on at `chrome://extensions`. |
| Allow Screen Recording | System Settings, Privacy & Security, Screen & System Audio Recording. Then quit and open the app. |
| No sound from … | Choose another microphone in Settings. |
| The end-of-day check waits | Connect the Mac to power. |

Technical logs: `~/.pineapple-bug-capture/run/app.log` (recorder) and `night.log` (report), both without your words.

## For developers

```bash
swift test --package-path recorder --scratch-path ~/.pineapple-bug-capture-build   # rules
CHROME="<path>/Google Chrome for Testing.app" node tests/e2e.mjs voice                # also: start, empty, report, pen, tabs, projects, add, pause, soak. Run at most two or three at once
/usr/bin/python3 tests/test_report.py                                                 # the report, without Claude
./measure.py 10                                                                       # load of the running recorder
```

Always pass a build folder outside the repository, so that nothing built ends up in it. The scripted checks use a separate browser and a sound file, not your Chrome or your room.

## Licence

MIT, see [LICENSE](LICENSE).
