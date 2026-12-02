# SiteHours

![SiteHours: opening hours for websites](docs/hero.png)

SiteHours gives websites opening hours on your Mac. Instagram stays closed, YouTube opens at lunch and in the evening, X gets half an hour after dinner. It works in every browser, survives restarts, and has no switch you can flip at 11 pm. You set the hours once. Loosening them later means reinstalling with your admin password, on purpose.

It is for people who have tried browser extensions, Screen Time and focus apps, and turned each of them off the moment it got in the way. A blocker you can pause is a blocker you will pause.

- **Every browser.** Sites are blocked in `/etc/hosts`, which Safari, Chrome, Firefox, Edge and Brave all respect, Chrome even with secure DNS on.
- **Opening hours, not timers.** Daily windows, extra hours on chosen weekdays, per site. Windows can run past midnight.
- **A clock you cannot set.** The time comes from the HTTPS headers of Apple, Google and Cloudflare and is counted forward with a clock that ignores every setting. `sudo date` changes nothing.
- **Shut by default.** Without a trusted time (just booted, offline) scheduled sites stay closed. If SiteHours is stopped, it closes everything on the way out.
- **More blocks without a password.** `sitehours add reddit.com` works at once and for good.
- **A pause, if you want one.** `sudo sitehours pause 60` opens a set of sites you chose in advance (games with friends, say) and closes them again by itself.
- **Set up in the browser.** Pick sites and hours on a page that runs on your Mac only while you set up.
- **Small.** One Swift program without dependencies. No account, no app, nothing leaves your Mac except three requests for the time.

## How a day looks

![config.json on the left, the open hours it produces on the right](docs/day.png)

## Install

Needs macOS 14 or later, an admin account and the Xcode Command Line Tools (`xcode-select --install`).

```sh
git clone https://github.com/pm920/sitehours.git
cd sitehours
sudo ./install.sh
```

The installer builds SiteHours and opens the setup in your browser. Pick your sites, choose for each one whether it is always blocked or keeps opening hours, and add extra hours or a pause if you like. When you press Install, the Terminal takes over: it checks your choices, installs the daemon, waits for the first trusted time and self test, and shows the status. Then quit Chrome once with Cmd+Q and open it again, so it reads its new policy. macOS shows a "Background Items Added" notice; that is SiteHours.

![The setup page: sites with Always or Opening hours, the windows, extra hours on some days, a pause, and the Install button](docs/setup.png)

The setup page lives on `127.0.0.1` only while you set up, behind a random address, and is gone once you press Install.

To change your sites or hours later, run `sudo ./install.sh` again. The setup opens with what is installed. That is the only way to loosen a block.

## Writing config.json yourself

The setup writes a file called `config.json`. You can also write one by hand and skip the page with `sudo ./install.sh my-config.json`.

```json
{
  "timezone": "Europe/Berlin",
  "blocked": ["instagram.com", "tiktok.com", "m.tiktok.com", "x.com", "poki.com"],
  "scheduled": {
    "open": [["12:00", "12:30"], ["20:00", "06:00"]],
    "sites": ["youtube.com", "m.youtube.com", "youtu.be", "www.google.com/fbx"]
  },
  "extra": [
    { "days": ["sun"], "open": ["16:00", "24:00"], "sites": ["youtube.com", "m.youtube.com", "youtu.be"] },
    { "open": ["20:00", "20:30"], "sites": ["x.com"] }
  ],
  "pause": { "sites": ["poki.com"], "maxMinutes": 120 }
}
```

| Field | Meaning |
|---|---|
| `timezone` | The zone your hours are in, as an [IANA name](https://en.wikipedia.org/wiki/List_of_tz_database_time_zones). Fixed on purpose: changing the Mac's time zone does not move your hours. |
| `blocked` | Shut all the time. |
| `scheduled.open` | Windows as `[from, to]`, the end not included. `["20:00", "06:00"]` runs past midnight. |
| `scheduled.sites` | Shut outside those windows. |
| `extra` | More open time for single sites, on the given `days` (`sun` to `sat`, leave it out for every day). A site from `blocked` opens only in its extra time. |
| `pause` | The sites `sudo sitehours pause` may open, and for how many minutes at most (default 120). They must also be in `blocked` or `scheduled`. |

How to write a site:

- `example.com` blocks example.com and www.example.com in every browser, and every subdomain in Chrome.
- `m.example.com` blocks exactly that name. Hosts files have no wildcards, so list the subdomains people actually use: `m.`, `mobile.`, `old.`.
- `www.google.com/fbx` is a path. Only Chrome can block a path, other browsers only ever see whole names. This one is Google's built-in games.
- `chrome://extensions` locks Chrome's extension page.

`sitehours check my-config.json` checks a file before you install it. It refuses sites that would break sign-in, search or the time check, such as `google.com` or `apple.com`. The setup runs the same check.

## Use

```console
$ sitehours status
SiteHours is running (pid 20982).
Trusted time:  12:10 Europe/Berlin
Open now:      m.youtube.com, www.google.com/fbx, youtu.be, youtube.com
Blocked:       11 names in /etc/hosts, 3 rules in Chrome
Self test:     ok

$ sitehours add news.ycombinator.com
Blocked within 2 seconds, for good. Only an uninstall takes it back.

$ sudo sitehours pause 45
Open until 21:15: poki.com
Chrome only lets go of them after a restart: quit it (Cmd+Q) and open it again.
When the pause ends, SiteHours quits Chrome once, so it starts with every block.
```

A pause cannot be stretched while it runs, and a restart of the Mac ends it. The log is in `/Library/Application Support/SiteHours/log.txt`.

## Ways around it

![Six ways around a blocker and what SiteHours does about each](docs/tamper.png)

What it cannot stop, honestly:

- **You, with your admin password.** Anything installed as admin can be removed as admin, and `uninstall.sh` does exactly that. If this is the hole you fall through, use a standard account for everyday work and let someone else keep the admin password. Blocks that last are, in the end, blocks whose password is with someone else.
- **Another device**, or Tor Browser.
- **A proxy or VPN extension in a browser other than Chrome** that resolves names on its side. Chrome's proxy settings are locked to direct.
- **Subdomains you did not list**, in browsers other than Chrome.

## What it changes on your Mac

| Where | What |
|---|---|
| `/usr/local/bin/sitehours` | The program |
| `/Library/LaunchDaemons/io.github.pm920.sitehours.plist` | Starts it as root at boot and restarts it when it dies |
| `/Library/Application Support/SiteHours/` | Your config, sites added later, status and log |
| `/etc/hosts` | A marked block at the top, `0.0.0.0` and `::` for every blocked name |
| `/Library/Managed Preferences/<you>/com.google.Chrome.plist` | Chrome's policy for your account: blocklist, guest mode and new profiles off, proxy direct. Chrome then says it is "managed by your organisation". |
| iCloud Private Relay | Off, by blocking its two entry names, because Safari would otherwise skip the hosts file. |
| `pf` | When a window closes, a rule in its own anchor cuts open connections to those sites for 15 seconds. `pf.conf` stays untouched. |

The installer refuses to run on a Mac managed by an organisation (MDM), since both would write Chrome's policy.

## How it works

Every 2 seconds SiteHours works out from `config.json` and the trusted time what should be shut, and puts the hosts file and Chrome's policy back into that state if anything differs. Chrome reads its policy only when it starts, so the policy carries what can wait for a restart (paths, subdomains, the pause sites), and everything that opens on the clock goes through the hosts file alone. Once a minute a self test resolves a blocked name and checks that it lands on `0.0.0.0`. On SIGTERM, which is what launchd and the switch in Login Items send, it shuts every site before it exits.

The logic test runs without root or network: `./Tests/run.sh`, or `./Tests/run.sh my-config.json` for your own file.

## Uninstall

```sh
sudo ./uninstall.sh
```

Removes the daemon, its files, the hosts block, Chrome's policy and the pf anchor. Quit and reopen Chrome afterwards.

## License

MIT
