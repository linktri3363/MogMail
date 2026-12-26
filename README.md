# MogMail

*Kupo! You've got mail.*

A Windower 4 addon for FFXI that sends push notifications to your phone, using the free [ntfy](https://ntfy.sh) app.

## What it can tell you

| Alert | When |
|---|---|
| `tell` | Someone sends you a tell |
| `death` | You die |
| `invite` | Someone invites you to a party |
| `zone` | You change zones |
| `moved` | You end up too far from a spot you marked |
| `watch` | Chat contains text you chose |

## Setup

1. Install **ntfy** on your phone (App Store or Google Play).
2. In the app, subscribe to a topic with a long, random name. **Treat it like a password.** Anyone who knows the name can read your alerts, and send you fake ones.
3. Put this folder in `Windower\addons` and make sure it is named `MogMail`.
4. In game:

```
//lua load mogmail
//mm topic your-long-random-name
//mm test
```

Your topic is saved by itself in `data\topic.txt`. You can also create that file by hand with just the topic name in it, then reload the addon.

To load it every time, add `lua load mogmail` to `Windower\scripts\init.txt`.

## Commands

Use `//mm` or `//mogmail`.

| Command | What it does |
|---|---|
| `//mm topic <name>` | Set your ntfy topic |
| `//mm topic show` | Show your topic in chat (careful if you're streaming) |
| `//mm test` | Send a test alert |
| `//mm on` / `//mm off` | Turn all alerts on or off |
| `//mm tell on` / `off` | Turn one type on or off (`tell`, `death`, `invite`, `zone`, `moved`, `watch`) |
| `//mm spot` | Mark where you're standing |
| `//mm spot clear` | Forget the spot |
| `//mm range <yalms>` | How far you can drift from your spot (default 10) |
| `//mm watch <text>` | Alert when chat contains this text |
| `//mm unwatch <text>` / `all` | Stop watching for it |
| `//mm cooldown <seconds>` | Repeats inside this window arrive as one alert (default 15) |
| `//mm status` | Show your settings |

## Good to know

- **It can't report a crash or disconnect.** The addon stops when the game does.
- Your spot is forgotten when you zone or log out.
- Settings and the topic are shared by all your characters. Each alert's title says which character it came from.
- Alerts are sent in the background, so the game doesn't wait on the network. The one exception is looking up ntfy's address, which happens when the addon loads and again if a send fails.
- Alerts travel encrypted, but the addon doesn't check the server's certificate, and ntfy.sh can see what you send. Don't rely on it for anything secret.
- ntfy.sh limits how many free alerts you can send. If you hit the limit, MogMail says so in chat.
- MountMuzzle also uses `//mm`. If you run both, use `//mogmail` instead.
- Your topic (`data\topic.txt`) and settings (`data\settings.xml`) stay on your PC. Git ignores the whole `data` folder, so each user has their own and updates won't overwrite them.
