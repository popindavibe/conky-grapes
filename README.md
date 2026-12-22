# conky-grapes

**The Github repository is only a mirror, only for visibility purppose.** I use GitLab CE for my own projects (which now has mirroring feature on Community Edition).

You can authenticate on [my gitlab server](https://gitlab.nomagic.uk/popi/conky-grapes) using your Github or Gitlab account to submit issues or merge requests.

### Updates
- 2026-12: rework for current conky (1.19 and later, tested with 1.22). The layout is drawn entirely by `grapes.lua` and the hardware is detected at runtime, so `create_config.py` and its templates are gone: position and size are set with `configure.py` or at the top of `grapes.conkyrc`, colours and other options go into `settings.lua`, and four themes are included. Any number of CPU threads (P and E cores in groups), up to four filesystems, one or two batteries or mains power, WiFi, Ethernet, mobile modem and VPN, IPv4 and IPv6, values with two decimals in aligned columns, warning colours, and IO TOP and the network with rates scaled to the recent peak. If you start conky through a script that calls `create_config.py`, start `grapes.conkyrc` directly instead (see below).
- 2018-07-22: changed option `--arch` to `--old` with reverse meaning, so that by default we create config for freetype >= 2.8.
- 2018-04-04: tagging first stable as reference.
- 2018-01-28: Activating mirror between gitlab and github for this project. Also latest updates should allow the script to work on gnome-shell (though there might still be shome issues).
- 2017-08-13: New io_wait ring! Due to the nature of io_wait monitoring in conky, I reversed display for this one. In the middle you will see average values for reads and writes and the rigns will show the 3 processes using most IO.
It's not perfect, but it can point out which process is creating a bottleneck.

## What is it
This repository aims at providing you everything you need to be able to **very quickly** build a fantastic grape-shaped lua/ conky adapted to your machine including:
* Metrics on temperature, cpu, the 3 processes using most cpu, memory and IO, disk read and write, filesystems, memory (ram and swap), networking (we select the interface used as default gateway, WiFi or ethernet, checked again every second), a clock,
and battery when relevant.
* Any number of CPU threads: up to 6 one ring per thread like the original, above that one segment per thread (P and E cores of Intel hybrid CPUs in two groups).
* One ring per filesystem, up to 4: `/`, `/home`, `/boot`, other partitions, `/boot/efi` if a place is left.
* Date and time in the format of the system language (`LC_TIME`), e.g. `Mo 21.12.2026` / `20:44:21` in German, `Mon 12/21/2026` / `09:02:15` with `PM` below in US English. The digits of the time have a fixed width, so the line does not move with the seconds.
* Network: the kind of connection (WiFi, Ethernet, VPN, Mobile or offline), the interface and the name of the WiFi network, a long one on two lines; current rate right after Up / Down, the total since boot with ∑, rings full at the highest rate of the last while with a mark and the value of the recent peak; local and public IPv4 and the global IPv6 address, DS-Lite or CGNAT instead of a shared public IPv4 address, a small number for two or more NAT levels. If the local IPv4 address could not be set because another device has it, it is shown as "already in use" with the MAC address of that device in the warning colour (needs NetworkManager and the right to read its journal).
* The system name with the uptime and, on systems with apt, the number of pending updates below it.
* IO TOP: the three processes with the most disk IO and their rates, scaled like the network.
* Visual monitoring for high temperature, low disk space and low battery charge (orange is warning, red is critical)
* Colours that are easy to adapt to different backgrounds (in `settings.lua`, see the defaults at the top of `grapes.lua`).
* Possibility to select different colors for the rings, the section titles, the text and the ring background, with `configure.py` (names, web colour codes or RGB values).

Four themes are included, each made for one kind of background (`./configure.py --theme NAME`). Without a theme or colours of your own, conky-grapes uses `purple`, the colours of the original README.

| `blue`: dark blue, the colours of `sample1.jpeg` | `dark`: dark or almost black |
|---|---|
| ![theme blue](screenshot.png) | ![theme dark](screenshot-dark.png) |
| **`green`: green** | **`purple`: light, the colours of the original README** |
| ![theme green](screenshot-green.png) | ![theme purple](screenshot-purple.png) |

_The screenshots use test values (see `test` below) for different machines: `blue` 4 threads with one ring each and Ethernet, `dark` 16 threads (8 P-cores, 8 E-cores) as segments, WiFi behind two routers (double NAT, the small 2), two batteries (8 % red, 27 % orange) and 76 °C in the warning colour, `green` 6 threads, a VPN (WireGuard) over carrier NAT (CGNAT), one battery at 18 % and 91 °C in the critical colour, `purple` 64 threads, Ethernet on DS-Lite and no battery. All addresses are documentation addresses. The backgrounds are the moon picture of `sample1.jpeg`, the Linux Mint wallpapers `sele_ring` and `sele_ring_green`, and the Statue of Liberty picture of the original README (popindavibe/conky-grapes)._

## Why use it
To tune up your desktop of course! It is under [GPLv3 License](gpl-3.0.txt), so feel free to use, study, improve and share as you please.

Not made for this project:
* The fonts Play (Jonas Hecksher, Playtypes, e-types AS) and Michroma (Vernon Adams) are under the SIL Open Font License 1.1, see [OFL-Play.txt](OFL-Play.txt) and [OFL-Michroma.txt](OFL-Michroma.txt).
* The wallpapers `sele_ring` and `sele_ring_green` in two of the screenshots are from the package `mint-artwork` of Linux Mint (Copyright 2012-2018 Linux Mint, GPL-3+).


## How to use it
* If you already know your way around, all you need is:
  - install conky-full
  - clone this repo to ~/.conky/conky-grapes
  - install the fonts
  - set the top left corner and the size: run `./configure.py`, which asks for them (`-h` shows the options), or edit `pos_x`, `pos_y` and `scale` at the top of `grapes.conkyrc`. `configure.py` asks in pixels of your monitor, and scale 100 is as large as the rest of your desktop: with fractional scaling (e.g. Cinnamon at 125 %, where the X screen is drawn larger than the monitor and Xft.dpi is raised) it converts the values for conky; `--raw` gives them as conky gets them. In `grapes.conkyrc` the values are pixels of the X screen, and scale 100 is the design size of 512 x 598 px. `configure.py` stops a conky running with `grapes.conkyrc` before it writes the file and starts it again afterwards; after editing by hand, restart conky yourself (conky 1.22 can crash when it reloads the changed file on its own)
  - optional: a theme with `./configure.py --theme dark` (or `blue`, `green`, `purple`; the files are in `themes/`), which writes its colours into `settings.lua`. A new theme is just another file there.
  - optional: single colours with `./configure.py --rings blue --title '#8fd3ff' --text 239,239,239 --ring-bg 3b3b3b --ring-bg-alpha 0.8`; colours given together with `--theme` take precedence over it. Colours are a name (`--list-colours` shows them), a web colour code (`#165cc4`, `#16c`) or RGB values (`22,92,196`). They are written into `settings.lua` next to `grapes.lua`, other lines there are kept, and a running conky is restarted. `./configure.py` without options asks for them too.
  - other options by hand in `settings.lua`, e.g. `return { rings = 0x43d2e5, cpu_style = 'segments' }` (defaults at the top of `grapes.lua`). The network rings are full at the highest rate of the last while, which sinks slowly (half-life 15 minutes); `net_max_kib = 12500` gives a fixed scale instead (100 Mbit/s). A white mark on each ring shows the peak of the last seconds with its value. IO TOP shows the read and write rate of each process in the same way (it used to show each process's share of all disk activity, which jumped between 0 and 100 %). Instead of a public IPv4 address that cannot be reached from outside, the widget shows DS-Lite or CGNAT, and a small number after the address counts NAT levels (two routers in a row); it looks at the first hops with `tracepath` or `traceroute` after each change of network. At the start the widget fades in as a whole once conky has its first values; `intro = false` shows it at once.
  - for testing the layout on another machine, a `test` table in `settings.lua` pretends other hardware (another settings file can be given with the environment variable `GRAPES_SETTINGS`):
    - `test = { threads = 16, groups = {8, 8}, net = 'wifi', iface = 'wlp0s20f3', essid = 'MyNetwork', battery = 64, battery_status = 'charging', temp = 52, ram = 87, swap = 55, fs = {'/', '/home', '/boot', '/data'} }`
    - `net_values = { addr = '10.8.0.3', addr6 = '2001:db8::3', public = '198.51.100.23', total_up = '311MiB', total_down = '4.8GiB', upf = 12, downf = 640, max_down = 1400, peak_down = 990, nat = 'dslite' }` inside `test` shows these values for an interface this machine does not have (rates in KiB/s; `max_up`/`max_down` fix the scale of the rings, `peak_up`/`peak_down` the peak marks; `nat` is `'dslite'`, `'cgnat'` or a number of NAT levels; `conflict = {'192.168.1.5', '00:00:5E:00:53:01'}` with `addr = ''` shows an address another device has)
    - `io = { {'rsync', 0, 96000}, {'firefox', 2100, 5300}, max = 160000, peak_io1 = 118000 }` inside `test` shows these processes in IO TOP (name, read and write in KiB/s)
    - `mounts` and `power_supply` inside `test` read another file than `/proc/mounts` and another folder than `/sys/class/power_supply`, to try ZFS or several batteries
  - start it with `conky -q -d -c ~/.conky/conky-grapes/grapes.conkyrc`
  - enjoy color combinations and spend a fairly big amount of time looking at those magic rings

```
 -----------------------------
< ALL GLORY TO THE HYPNOTOAD! >
 -----------------------------
        \   ^__^
         \  (@@)\_______
            (__)\       )\/\
             U ||----w |
                ||     ||
```

* If you haven't used or set up any conky before, please go to the [Wiki](https://gitlab.nomagic.fr/popi/conky-grapes/wikis/home) page (that you can also edit with your inputs!)
