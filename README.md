# Jarvis

A voice assistant for this Mac. Say "Jarvis", ask for something, and it acts and answers aloud.

<img src="docs/jarvis.png" width="300" alt="The Jarvis window: a glowing orb above a question about the weather and its answer">

## Start it

1. Sign in to Claude once: `claude auth login`
2. Build and open: `./build.sh --run`
3. Allow the microphone when macOS asks.

Needs macOS 26 on Apple silicon, Xcode, and the `claude` command.

## Talking to it

- "Jarvis, what's the weather in Mumbai?" After a reply you have 7 seconds to follow up without the name.
- Interrupt with "Jarvis, stop", or just say "Jarvis" and your next request.
- Quitting apps, running Shortcuts and opening unusual file types need a spoken yes. Silence or anything unclear means no.
- **Option-J**, in any app, starts listening without the name. Press it again to turn listening off.
- Command-M in its window also mutes it: whatever it hears is thrown away.

## Clicking, typing and searching

"Click Downloads", "scroll down", "press escape", "search for lo-fi music on YouTube", "click the search box and type hello".
It works on the app in front.

The first time, macOS asks for Accessibility permission: System Settings > Privacy & Security > Accessibility > Jarvis.
Rebuilding the app changes its signature, so the permission has to be given again after each rebuild that changes it.

Buttons such as Send, Delete, Buy, Allow or OK need a spoken yes, and so does pressing Return outside a search box, most shortcuts,
and anything typed into a terminal or code editor. It refuses to type into password boxes.

It can open apps, websites and files, set the volume, control Spotify or Music, set timers, add reminders and notes,
check the weather and the Mac's status, search the web, turn off the screen, remember facts and run your Shortcuts.
To teach it something new (lights, messages), make a Shortcut and ask for it by name.

The time, volume, music and "open <app>" are handled on the Mac and work without Claude.

## Privacy and cost

It listens all the time while open. Speech becomes text on this Mac and audio is never uploaded. Only requests go to
Claude, as text (plus the names of on-screen buttons and links when you ask it to work the screen), using your Claude login and its usage limits. Weather lookups send the city to open-meteo.com.

## Settings

`~/Library/Application Support/Jarvis/config.json`; reopen the app after a change.

| Setting | Meaning |
|---|---|
| `model` | `claude-haiku-5-5` by default. `claude-sonnet-5-6` or `claude-opus-5-6` for harder questions |
| `hotkey` | The toggle key, e.g. `option+j`, `control+shift+space` or `f9` |
| `address` | What it calls you |
| `voice` | A macOS voice name. For a better one, download "Daniel (Enhanced)" in System Settings > Accessibility > Spoken Content |
| `locale` | Your accent, e.g. `en_IN`. Empty follows the Mac's region |

`memory.txt` beside it holds what you asked it to remember.

## Testing

`./test.sh` checks the logic and safety rules, then plays spoken conversations to Jarvis with a stand-in for Claude.
It takes about 30 seconds and needs ffmpeg (`brew install ffmpeg`). It opens a small practice window for a moment.

`build/Jarvis.app/Contents/MacOS/Jarvis --simulate speech.wav 30` listens to a file for 30 seconds, speaks silently and
only describes most actions. `JARVIS_CLAUDE` points to a stand-in for `claude`; `JARVIS_TRACE=1` logs raw recognition.

## License

[MIT](LICENSE)
