> [!CAUTION]
> # 🛑 DO NOT CONTACT ME IN GAME ABOUT THIRD-PARTY CONTENT OR ADD-ONS 🛑
> **This means no tells, no party chat, no linkshell chat. Do not bring it up in game at all.**

# MogMail

*Kupo! You've got mail.*

A Windower 4 addon for FFXI that sends push notifications to your phone, using the free [ntfy](https://ntfy.sh) app. You can answer tells from your phone, too, and keep a running log of your linkshell's chat in a Discord channel.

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

It takes about five minutes. You need your phone and your PC.

### Part 1: On your phone

1. Install the free **ntfy** app from the App Store or Google Play. You don't need an account.
2. Open it. If it asks to send you notifications, tap **Allow**.
3. Make up a topic name. This is the private channel your alerts travel on.
   - Make it long and random, like `mogmail-` followed by 15 or more random letters and numbers.
   - Use only letters, numbers, `-` and `_`, with no spaces. The limit is 64 characters.
   - **Treat it like a password.** Anyone who knows it can read your alerts, send you fake ones, and answer your recent tells as you. Don't share it or copy one from someone else.
4. In ntfy, tap the **+** button, type your topic name, and subscribe. Leave the server setting alone.

### Part 2: On your PC

1. Get the addon, either way:
   - **GitHub Desktop:** clone this repo into your `Windower\addons` folder.
   - **Zip:** click **Code > Download ZIP** on this page and unzip it into `Windower\addons`.
2. Make sure the folder is named `MogMail` (a zip will name it `MogMail-main`, so rename it). You should have `Windower\addons\MogMail\mogmail.lua`.

### Part 3: In game

1. Log in to a character and load the addon:
   ```
   //lua load mogmail
   ```
2. Type `//mm` to open the settings window. It opens on the **Setup** tab.
3. Click the box under **My ntfy topic**, type the **exact same** name you used on your phone, and press Enter. Capital letters matter.
4. Next to **Send a test alert**, click **Send**. Your phone should get an alert.

Haven't picked a topic yet? Click **Make one** and MogMail makes a random name for you to enter in ntfy.

You only set the topic once. All alert types start turned on. If you'd rather type commands, use `//mm topic your-topic-name` and `//mm test`.

### Part 4: Load it every time (optional)

Add this line to `Windower\scripts\init.txt`:

```
lua load mogmail
```

### Setting the topic by hand

MogMail saves your topic by itself in `data\topic.txt`. If you'd rather not type it in game, create that file with just the topic name in it, then run `//lua reload mogmail`.

### If the test doesn't arrive

| What you see | What to try |
|---|---|
| Chat says "Test sent" but your phone gets nothing | Compare the name in ntfy with `//mm topic show`; they must match exactly. Then check that notifications are allowed for ntfy and that Focus or Do Not Disturb is off. |
| Chat says "an alert did not go out" | The reason is in the message. Check your internet connection, and that your firewall isn't blocking the game. |
| "Set your topic first" | Run `//mm topic your-topic-name`. |
| `//mm` does something else | Another addon, such as MountMuzzle, uses `//mm`. Use `//mogmail` instead. |
| Nothing happens at all | Check the folder name from Part 2, then load the addon again. |

## The settings window

Type `//mm`, or click the gold **Mog** button. Drag the button to move it; it snaps to the other LinkUI addon buttons.

| Tab | What's there |
|---|---|
| **Alerts** | Turn each alert on or off, combine repeats, and mark your spot |
| **Replies** | Turn phone replies on or off, pick iPhone or Android, and see the setup steps for it |
| **Watch words** | Add and remove chat text to watch for |
| **Discord** | Log linkshell chat to a Discord channel |
| **Setup** | Your topic, a test alert, and the Mog button |

Changes are saved right away. The top of the window shows whether alerts are on and whether MogMail is listening for replies. Your topic stays hidden until you click **Show**, so it won't end up in a stream or screenshot.

## Answer tells from your phone

Reply to a tell without opening the game. This is on by default once your topic is set, and MogMail says "Listening for replies from your phone, kupo!" when it's ready. To turn it off, type `//mm replies off`.

If you used MogMail before version 1.1.3, it may have saved replies as off. Type `//mm replies on` once.

**On iPhone:** the ntfy app can't send messages, so you make a small shortcut once.

1. Open Apple's **Shortcuts** app and tap **+**.
2. Name the shortcut exactly `MogMail Reply`.
3. Add the action **Dictate Text**. (To type instead of talk, use **Ask for Input**.)
4. Add the action **Get Contents of URL**, and set the URL to `https://ntfy.sh`
5. Open that action's options and set:
   - **Method:** POST
   - **Request Body:** JSON
6. Add two **Text** fields:

   | Key | Text |
   |---|---|
   | `topic` | your topic name |
   | `message` | the **Shortcut Input** variable, then `: ` (a colon and a space), then the **Dictated Text** variable |

7. Save it. Your phone will ask for permission the first time it runs.

Now tap a tell alert. The shortcut opens and starts listening, you speak, and your answer goes to the person who sent that tell.

**On Android:** open the topic in the ntfy app and send a message from there. Leave the title empty. In the settings window, set **My phone** to **Android** on the Replies tab (or type `//mm phone android`), because tapping an alert to reply only works on iPhone.

**If replies don't arrive,** type `//mm status`. **Reply connection** should say `listening`. If the shortcut itself says "The network connection was lost," open its **Headers** section and delete any blank rows.

**Who gets the reply**

- Tapping an alert answers the person in that alert.
- A message with no name goes to the last person who sent you a tell.
- To pick someone, start with their name: `Bob: on my way` or `@Bob on my way`.
- If two people messaged you close together and you didn't use a name, MogMail doesn't guess. It asks you for one.

**What it will and won't do**

- It only sends tells, and only to people who sent that character a tell in the last 30 minutes. It never runs commands.
- You get a quiet alert when a reply is sent, and a louder one if it couldn't be.
- Emoji are removed, and long replies are split into up to three tells.
- Replies use the same topic as your alerts. **Anyone who knows your topic name could send tells as you** to those people, so keep it private. If it gets out, change it with `//mm topic`.
- `//mm off` stops replies too.

## Log linkshell chat to Discord

MogMail can copy your linkshell's chat into a Discord channel as it happens. This is off by default, and it doesn't need ntfy or a phone.

You need permission to manage webhooks in that Discord server.

1. Make a text channel for the log. To keep it read-only, turn off **Send Messages** for everyone in its permissions.
2. Open the channel's settings (the gear), then **Integrations > Webhooks**, and make a new webhook.
3. Click **Copy Webhook URL**.
4. In game, equip the linkshell in your main slot (linkshell 1). Type `//mm`, open the **Discord** tab, and click **Paste**.
5. Click **Post** to send a test. Everyone in the channel will see it.
6. Turn on **Log linkshell chat to Discord**.

**What to know**

- It logs one linkshell on one character, the ones you were on when you turned it on. Switch linkshells or characters and it waits, so another linkshell's chat can't end up in the channel. To change which one it follows, click **Linkshell to log**.
- Only linkshell 1 chat is copied. Tells, party chat and phone alerts never go to Discord.
- It only hears chat while you're logged in with MogMail loaded.
- **Only one person should run it per channel,** or every line posts more than once.
- Lines are posted in small groups every few seconds, without notification sounds. Times show in each reader's own time zone, and `@everyone` in chat won't ping anyone.
- If Discord can't be reached, MogMail holds up to 500 lines and keeps trying.
- `//mm off` stops phone alerts, not the log. Use `//mm log off`.
- **Treat the webhook link like a password.** Anyone who has it can post in the channel. If it gets out, delete the webhook in Discord and make a new one.
- Tell your linkshell members their chat is being saved, and do that on Discord, not in game.

## Using it

- Before you step away, type `//mm spot` to get an alert if you're moved from where you're standing.
- Use `//mm watch <text>` to get an alert when certain text appears in chat, such as `//mm watch treasure chest`.
- When you're back at the keyboard, `//mm off` stops the alerts. `//mm on` starts them again.

## Commands

Use `//mm` or `//mogmail`.

| Command | What it does |
|---|---|
| `//mm` | Open or close the settings window |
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
| `//mm replies on` / `off` | Answer tells from your phone (on by default) |
| `//mm phone iphone` / `android` | Which phone you use |
| `//mm button` / `button reset` | Show or hide the Mog button, or put it back in the row |
| `//mm tap on` / `off` | Tapping a tell alert opens the iPhone shortcut (on by default) |
| `//mm log on` / `off` | Copy linkshell chat to Discord (off by default) |
| `//mm log paste` | Save the webhook link from your clipboard |
| `//mm log test` | Post a test message in the channel |
| `//mm log here` | Follow the linkshell and character you're on now |
| `//mm log forget` | Turn the log off and delete the saved link |
| `//mm cooldown <seconds>` | Repeats inside this window arrive as one alert (default 15) |
| `//mm status` | Show your settings |

## Good to know

- **It can't report a crash or disconnect.** The addon stops when the game does.
- Your spot is forgotten when you zone or log out.
- Settings and the topic are shared by all your characters. Each alert's title says which character it came from.
- Alerts are sent in the background, so the game doesn't wait on the network. The one exception is looking up the address of ntfy (and Discord, if you use the log), which happens when the addon loads or you first turn the log on and, if a connection failed, the next time you zone.
- Alerts travel encrypted, but the addon doesn't check the server's certificate, and ntfy.sh can see what you send. Don't rely on it for anything secret.
- ntfy.sh limits how many free alerts you can send. If you hit the limit, MogMail says so in chat.
- MountMuzzle also uses `//mm`. If you run both, use `//mogmail` instead.
- Your topic (`data\topic.txt`), Discord link (`data\discord.txt`) and settings (`data\settings.xml`) stay on your PC. Git ignores the whole `data` folder, so each user has their own and updates won't overwrite them.
