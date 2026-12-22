#!/usr/bin/env python3
"""Set position, size and colours of conky-grapes.

Position and size are asked as they appear on the monitor: x and y in its
real pixels and the scale relative to the desktop scaling, so 100 is as
large as the rest of the desktop. With fractional scaling (Cinnamon or
GNOME at 125 %, for example) the X screen is larger than the monitor and
Xft.dpi is raised; the values are converted for conky, which works in the
pixels of the X screen (--raw turns this off).

Position and scale go into the placement block at the top of grapes.conkyrc
(pos_x, pos_y, scale), colours into settings.lua next to grapes.lua (rings,
title, text, ring_bg). Both files stay the only place these values live:
editing them by hand works just as well. Other lines of settings.lua are
kept. A conky running with grapes.conkyrc is stopped before the files are
written and started again afterwards, with the same command line and
environment (conky can crash when it reloads a changed file by itself, and
it does not notice a changed settings.lua at all).

Colours are a name (--list-colours), a web colour code (#165cc4, 165cc4,
#16c) or RGB values from 0 to 255 (22,92,196 or rgb(22,92,196)). A theme
from the themes folder (--theme dark, --theme green) sets all colours at
once; colour options given as well take precedence.

Without arguments every value is asked for, with the current one as the
default. With any of the options only the values given are changed; with
only some of --x, --y and --scale the missing ones are asked for.

This program is free software under the GNU GPL v3 or later, see gpl-3.0.txt.
"""

import argparse
import os
import re
import signal
import subprocess
import sys
import time
from pathlib import Path

CONKYRC = Path(__file__).resolve().parent / 'grapes.conkyrc'
KEYS = ('pos_x', 'pos_y', 'scale')
SCALE_RANGE = (20, 1000)

# settings.lua key, option, description
COLOUR_KEYS = (('rings', 'rings', 'rings'),
               ('title', 'title', 'section titles'),
               ('text', 'text', 'text'),
               ('ring_bg', 'ring-bg', 'ring background'))

THEMES = Path(__file__).resolve().parent / 'themes'
ALPHA = 'ring_bg_alpha'  # opacity factor of the ring background, 0 to 1
OWN = 'own'              # answer to the theme question for single colours

# the names of the former create_config.py
COLOURS = {
    'yellow': 'fffd1d', 'lightyellow': 'e7dc64',
    'orange': 'ff8523', 'lightorange': 'e79064',
    'red': 'ff1d2b', 'lightred': 'e7646a',
    'green': '1dff22', 'lightgreen': '64e766', 'mintgreen': '92b662',
    'pink': 'd70751', 'lightpink': 'e78cb7',
    'brown': 'b57131', 'lightbrown': 'ceab8a',
    'blue': '165cc4', 'iceblue': '43d2e5', 'skyblue': '8fd3ff',
    'violet': 'bb07d7', 'lightviolet': 'a992e6',
    'white': 'efefef', 'grey': '3b3b3b', 'lightgrey': '8c8c8c', 'black': '000000',
}


def parse_colour(value):
    """'mintgreen', '#92b662', '92B662', '#9b6', '146,182,98', 'rgb(146, 182, 98)'
    -> 0x92b662 as int; ValueError otherwise."""
    v = value.strip().lower()
    if v in COLOURS:
        return int(COLOURS[v], 16)
    m = re.fullmatch(r'(?:#|0x)?([0-9a-f]{6}|[0-9a-f]{3})', v)
    if m:
        h = m.group(1)
        if len(h) == 3:
            h = ''.join(c * 2 for c in h)
        return int(h, 16)
    m = re.fullmatch(r'(?:rgb\s*\()?\s*(\d{1,3})\s*[, ]\s*(\d{1,3})\s*[, ]\s*(\d{1,3})\s*\)?', v)
    if m and all(int(c) <= 255 for c in m.groups()):
        r, g, b = (int(c) for c in m.groups())
        return r << 16 | g << 8 | b
    raise ValueError('not a colour: {!r} (a name, #rrggbb or r,g,b)'.format(value))


def colour_arg(value):
    try:
        return parse_colour(value)
    except ValueError as e:
        raise argparse.ArgumentTypeError(str(e))


def alpha_arg(value):
    try:
        a = float(value)
    except ValueError:
        a = -1
    if not 0 <= a <= 1:
        raise argparse.ArgumentTypeError('not a value from 0 to 1: {!r}'.format(value))
    return a


def themes():
    return sorted(p.stem for p in THEMES.glob('*.lua')) if THEMES.is_dir() else []


def theme_arg(value):
    if value not in themes():
        raise argparse.ArgumentTypeError('no theme {!r} (themes: {})'.format(
            value, ', '.join(themes()) or 'none found in ' + str(THEMES)))
    return value


def load_theme(name):
    """Colours and ring_bg_alpha set in themes/<name>.lua."""
    return read_colours((THEMES / (name + '.lua')).read_text(), {}, only_set=True)


def colour_name(c):
    """'#92b662 (mintgreen)' for messages."""
    h = '{:06x}'.format(c)
    names = [n for n, v in COLOURS.items() if v == h]
    return '#' + h + (' ({})'.format(names[0]) if names else '')


def describe(values):
    """'rings #92b662 (mintgreen), ..., ring background ... 30 % opaque' for messages."""
    parts = ['{} {}'.format(what, colour_name(values[key]))
             for key, _, what in COLOUR_KEYS if key in values]
    if ALPHA in values:
        parts.append('{:g} % opaque'.format(values[ALPHA] * 100))
    return ', '.join(parts)


def lua_dir(conkyrc_text, conkyrc):
    """Folder of the grapes.lua the conky configuration loads."""
    m = re.search(r"^\s*lua_load\s*=\s*['\"]([^'\"]+)['\"]", conkyrc_text, re.M)
    if m:
        path = Path(os.path.expanduser(m.group(1)))
        if not path.is_absolute():
            path = conkyrc.parent / path
        if path.parent.is_dir():
            return path.parent
    return Path(__file__).resolve().parent


def _setting_matches(text, key):
    """Matches of 'key = value' in settings.lua outside of comments."""
    found = []
    for m in re.finditer(r'(?<![\w.])({}\s*=\s*)([^,\n}}]*?)(\s*)(?=[,\n}}]|--)'.format(key), text):
        line_start = text.rfind('\n', 0, m.start()) + 1
        if '--' not in text[line_start:m.start()]:
            found.append(m)
    return found


def default_colours(lua_file):
    """Defaults from the settings table at the top of grapes.lua."""
    values = {'rings': 0xd70751, 'title': 0xd70751, 'text': 0x323232, 'ring_bg': 0x3b3b3b,
              ALPHA: 1.0}
    try:
        text = lua_file.read_text()
    except OSError:
        return values
    for key in values:
        m = re.search(r'^\s*{}\s*=\s*(0x[0-9a-fA-F]{{6}}|[\d.]+)'.format(key), text, re.M)
        if m:
            values[key] = float(m.group(1)) if key == ALPHA else int(m.group(1), 16)
    return values


def read_colours(text, defaults, only_set=False):
    """Colours and ring_bg_alpha from a settings file over the defaults
    (only_set: only the values the file sets)."""
    values = {} if only_set else dict(defaults)
    for key in [k for k, _, _ in COLOUR_KEYS] + [ALPHA]:
        for m in _setting_matches(text, key):
            try:
                v = m.group(2).strip()
                values[key] = float(v) if key == ALPHA else int(v, 0)
            except ValueError:
                pass
    return values


def write_colours(text, changes):
    """settings.lua with the given colours; other content is kept."""
    if not text.strip():
        text = 'return {\n}\n'
    missing = []
    for key, value in changes.items():
        new = '{:g}'.format(value) if key == ALPHA else '0x{:06x}'.format(value)
        found = _setting_matches(text, key)
        if found:
            m = found[-1]  # the last one wins in a Lua table
            text = text[:m.start(2)] + new + text[m.end(2):]
        else:
            missing.append('{} = {}'.format(key, new))
    if missing:
        m = re.search(r'return\s*\{[ \t]*(\n([ \t]*))?', text)
        if not m:
            sys.exit('settings.lua: "return {{" not found, add {} by hand'.format(', '.join(missing)))
        if m.group(1) is not None:  # one entry per line: same indentation as the next line
            indent = m.group(2) if m.group(2) else '    '
            add = ''.join('{}{},\n'.format(indent, e) for e in missing)
            text = text[:m.end(1) - len(m.group(2))] + add + text[m.end(1) - len(m.group(2)):]
        else:  # all on one line
            text = text[:m.end()] + ', '.join(missing) + ', ' + text[m.end():]
    return text


def read_settings(text):
    """Current pos_x, pos_y, scale and the design canvas size from grapes.conkyrc."""
    values = {}
    for key in KEYS:
        m = re.search(r'^local {} = (\d+)'.format(key), text, re.M)
        if not m:
            sys.exit('grapes.conkyrc: line "local {} = ..." not found'.format(key))
        values[key] = int(m.group(1))
    base = []
    for name in ('width', 'height'):
        m = re.search(r'^local {} = math\.ceil\((\d+) \* scale / 100\)'.format(name), text, re.M)
        base.append(int(m.group(1)) if m else None)
    if None in base:
        sys.exit('grapes.conkyrc: window size lines (local width/height = ...) not found')
    return values, tuple(base)


def write_settings(text, values):
    for key in KEYS:
        def repl(m, value=str(values[key])):
            # keep the comment after the number in its column
            pad = max(len(m.group(2)) + len(m.group(3)) - len(value), 1 if m.group(3) else 0)
            return m.group(1) + value + ' ' * pad
        text = re.sub(r'^(local {} = )(\d+)( *)'.format(key), repl, text, count=1, flags=re.M)
    return text


def monitors():
    """Connected monitors as (name, width, height, x, y), [] without xrandr."""
    try:
        out = subprocess.run(['xrandr', '--listmonitors'], capture_output=True,
                             text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return []
    found = []
    for m in re.finditer(r'(\d+)/\d+x(\d+)/\d+\+(\d+)\+(\d+)\s+(\S+)\s*$', out, re.M):
        w, h, x, y = (int(v) for v in m.groups()[:4])
        found.append((m.group(5), w, h, x, y))
    return found


def modes():
    """Current mode of each connected output as {name: (width, height)}, {} without xrandr."""
    try:
        out = subprocess.run(['xrandr'], capture_output=True, text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return {}
    found, output = {}, None
    for line in out.splitlines():
        m = re.match(r'(\S+) connected', line)
        if m:
            output = m.group(1)
            continue
        if not line.startswith(' '):
            output = None
            continue
        m = re.match(r'\s+(\d+)x(\d+)\S*\s.*\*', line)
        if output and m and output not in found:
            found[output] = (int(m.group(1)), int(m.group(2)))
    return found


def xft_dpi():
    try:
        out = subprocess.run(['xrdb', '-query'], capture_output=True, text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return None
    m = re.search(r'^Xft\.dpi:\s*([\d.]+)', out, re.M)
    return float(m.group(1)) if m else None


def running_conkys(conkyrc):
    """Conky processes using conkyrc: list of (pid, exe, argv, cwd, env)."""
    want = conkyrc.resolve()
    found = []
    for d in Path('/proc').iterdir():
        if not d.name.isdigit():
            continue
        try:
            if (d / 'comm').read_text().strip() != 'conky':
                continue
            argv = [a.decode() for a in (d / 'cmdline').read_bytes().split(b'\0') if a]
            cwd = os.readlink(str(d / 'cwd'))
            exe = os.readlink(str(d / 'exe'))
            env = dict(e.decode().split('=', 1) for e in (d / 'environ').read_bytes().split(b'\0')
                       if b'=' in e)
        except OSError:
            continue  # gone meanwhile or not ours
        config = None
        for i, a in enumerate(argv):
            if a in ('-c', '--config') and i + 1 < len(argv):
                config = argv[i + 1]
            elif a.startswith('--config='):
                config = a.split('=', 1)[1]
            elif a.startswith('-c') and len(a) > 2:
                config = a[2:]
        if config is None:
            continue
        path = Path(os.path.expanduser(config))
        if not path.is_absolute():
            path = Path(cwd) / path
        if path.resolve() == want:
            found.append((int(d.name), exe, argv, cwd, env))
    return found


def stop(procs):
    for pid, *_ in procs:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    deadline = time.time() + 5
    for pid, *_ in procs:
        while Path('/proc/{}'.format(pid)).exists() and time.time() < deadline:
            time.sleep(0.1)
        if Path('/proc/{}'.format(pid)).exists():
            os.kill(pid, signal.SIGKILL)


def start(procs):
    for _, exe, argv, cwd, env in procs:
        subprocess.Popen(argv, executable=exe, cwd=cwd, env=env, stdin=subprocess.DEVNULL,
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         start_new_session=True)


def ask_colour(prompt, default):
    while True:
        answer = input('{} [{}]: '.format(prompt, colour_name(default))).strip()
        if not answer:
            return default
        try:
            return parse_colour(answer)
        except ValueError as e:
            print('  ' + str(e))


def ask_int(prompt, default, low=None, high=None):
    while True:
        answer = input('{} [{}]: '.format(prompt, default)).strip()
        if not answer:
            return default
        try:
            value = int(answer)
        except ValueError:
            print('  please enter a whole number')
            continue
        if (low is not None and value < low) or (high is not None and value > high):
            print('  please enter a value from {} to {}'.format(low, high))
            continue
        return value


def size(base, scale):
    # same rounding as grapes.conkyrc: math.ceil(base * scale / 100)
    return tuple(-(-b * scale // 100) for b in base)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('-x', '--x', type=int, help='left edge in pixels of the monitor')
    parser.add_argument('-y', '--y', type=int, help='top edge in pixels')
    parser.add_argument('-s', '--scale', type=int,
                        help='size in percent, 100 = as large as the rest of the desktop')
    parser.add_argument('--raw', action='store_true',
                        help='x, y and scale as conky gets them: pixels of the X screen, scale '
                             '100 = design size, no conversion for the desktop scaling')
    parser.add_argument('-m', '--monitor', type=int,
                        help='number of the monitor x and y refer to (see xrandr --listmonitors); '
                             'without it they are screen coordinates')
    for key, opt, what in COLOUR_KEYS:
        parser.add_argument('--' + opt, type=colour_arg, metavar='COLOUR', dest=key,
                            help='colour of the {}'.format(what))
    parser.add_argument('--ring-bg-alpha', type=alpha_arg, metavar='0..1', dest=ALPHA,
                        help='opacity of the ring background, 1 = opaque')
    parser.add_argument('-t', '--theme', type=theme_arg,
                        help='set all colours from themes/THEME.lua ({})'.format(
                            ', '.join(themes()) or 'none found'))
    parser.add_argument('--list-colours', '--list-colors', action='store_true',
                        help='show the colour names and themes and exit')
    parser.add_argument('-f', '--file', type=Path, default=CONKYRC,
                        help='conky configuration to change (default: %(default)s)')
    parser.add_argument('--settings', type=Path,
                        help='settings file for the colours (default: settings.lua next to the '
                             'grapes.lua the conky configuration loads, or the file in '
                             'GRAPES_SETTINGS of a running conky)')
    parser.add_argument('-n', '--dry-run', action='store_true',
                        help='only show the new values, change nothing')
    parser.add_argument('--no-restart', action='store_true',
                        help='do not stop and restart a running conky')
    args = parser.parse_args()

    if args.list_colours:
        width = max(len(n) for n in COLOURS)
        print('Colours:')
        for name, h in COLOURS.items():
            print('  {:{}}  #{}'.format(name, width, h))
        print('Themes (--theme):')
        for name in themes():
            print('  {:{}}  {}'.format(name, width, describe(load_theme(name))))
        return

    text = args.file.read_text()
    current, base = read_settings(text)
    theme_values = load_theme(args.theme) if args.theme else {}
    colour_args = dict(theme_values)
    colour_args.update({key: getattr(args, key) for key in [k for k, _, _ in COLOUR_KEYS] + [ALPHA]
                        if getattr(args, key) is not None})
    position_given = (args.x, args.y, args.scale) != (None, None, None)
    ask_all = not position_given and not colour_args
    procs = [] if args.no_restart else running_conkys(args.file)

    # colours: settings.lua next to grapes.lua, unless the running conky reads another one
    lua = lua_dir(text, args.file)
    settings_file = args.settings
    if settings_file is None:
        env_files = {p[4]['GRAPES_SETTINGS'] for p in procs if p[4].get('GRAPES_SETTINGS')}
        settings_file = Path(env_files.pop()) if len(env_files) == 1 else lua / 'settings.lua'
    settings_text = settings_file.read_text() if settings_file.exists() else ''
    colours = read_colours(settings_text, default_colours(lua / 'grapes.lua'))

    mons = monitors()

    # monitor the corner refers to; the stored values are screen coordinates
    mon = None
    if args.monitor is not None:
        if not 0 <= args.monitor < len(mons):
            sys.exit('monitor {} not found ({} found)'.format(args.monitor, len(mons)))
        mon = mons[args.monitor]
    elif (ask_all or position_given) and None in (args.x, args.y) and len(mons) > 1:
        print('Monitors:')
        default = 0
        for i, (name, w, h, x, y) in enumerate(mons):
            print('  {}: {} {}x{} at {},{}'.format(i, name, w, h, x, y))
            if x <= current['pos_x'] < x + w and y <= current['pos_y'] < y + h:
                default = i
        mon = mons[ask_int('Monitor', default, 0, len(mons) - 1)]
    elif len(mons) == 1:
        mon = mons[0]
    ox, oy = (mon[3], mon[4]) if mon else (0, 0)

    # desktop scaling: X screen pixels per monitor pixel (fractional scaling
    # draws a larger X screen and shrinks it) and Xft.dpi / 96
    fx = fy = ui = 1.0
    mode = None
    dpi = xft_dpi()
    if not args.raw:
        mode = modes().get(mon[0]) if mon else None
        if mode and mode[0] and mode[1]:
            fx, fy = mon[1] / mode[0], mon[2] / mode[1]
        if dpi:
            ui = dpi / 96
    if mon:
        mon_w, mon_h = (mode if mode else mon[1:3])
    else:
        mon_w = mon_h = None

    if ask_all or position_given:
        if not args.raw and (abs(fx - 1) > 0.01 or abs(ui - 1) > 0.01):
            note = 'Desktop scaling: '
            if abs(fx - 1) > 0.01:
                note += 'the X screen is drawn at {}x{} for the {}x{} pixels of {}, '.format(
                    mon[1], mon[2], mode[0], mode[1], mon[0])
            note += ('Xft.dpi is {:g} ({:g} times 96). Values below are monitor pixels and '
                     'percent of the desktop size; conky gets them converted (--raw: as they are).'
                     ).format(dpi, ui)
            print(note)
        if None in (args.x, args.y):
            where = 'on {}'.format(mon[0]) if mon else 'on the screen'
            print('Top left corner of conky-grapes, in pixels {}:'.format(where))
        x = args.x if args.x is not None else \
            ask_int('  x', max(round((current['pos_x'] - ox) / fx), 0), 0)
        y = args.y if args.y is not None else \
            ask_int('  y', max(round((current['pos_y'] - oy) / fy), 0), 0)
        if args.scale is None:
            w100, h100 = base
            print('Scale in percent: 100 = {} x {} px{}.'.format(
                round(w100 * ui / fx), round(h100 * ui / fy),
                ' on the monitor, as large as the rest of the desktop' if not args.raw else ''))
            scale = ask_int('  scale', max(round(current['scale'] / ui), 1))
        else:
            scale = args.scale
        stored = {'pos_x': ox + round(x * fx), 'pos_y': oy + round(y * fy),
                  'scale': round(scale * ui)}
    else:
        stored = dict(current)

    new_colours = dict(colours)
    new_colours.update(colour_args)
    if ask_all:
        names = [n for n in themes() if n != OWN]
        if names:
            # the theme the current colours come from, else own colours
            current_theme = next((n for n in names if all(
                colours.get(k) == v for k, v in load_theme(n).items())), OWN)
            choices = names + [OWN]
            while True:
                answer = input('Theme ({}; {} = single colours) [{}]: '.format(
                    ', '.join(names), OWN, current_theme)).strip() or current_theme
                if answer in choices:
                    break
                print('  please enter one of: ' + ', '.join(choices))
            if answer != OWN:
                theme_values = load_theme(answer)
                new_colours.update(theme_values)
        if not theme_values:  # a theme sets all colours, single ones only without it
            print('Colours: a name (--list-colours shows them), #rrggbb or r,g,b:')
            for key, _, what in COLOUR_KEYS:
                new_colours[key] = ask_colour('  ' + what, new_colours[key])
            while True:
                answer = input('  ring background opacity, 0 to 1 [{:g}]: '
                               .format(new_colours[ALPHA])).strip()
                if not answer:
                    break
                try:
                    new_colours[ALPHA] = alpha_arg(answer)
                    break
                except argparse.ArgumentTypeError as e:
                    print('  ' + str(e))

    if not SCALE_RANGE[0] <= stored['scale'] <= SCALE_RANGE[1]:
        sys.exit('scale must be from {} to {} for conky (Xft.dpi factor {:g})'.format(
            round(SCALE_RANGE[0] / ui), round(SCALE_RANGE[1] / ui), ui))
    if stored['pos_x'] < ox or stored['pos_y'] < oy:
        sys.exit('x and y must not be negative')

    new = stored
    position_changed = new != current
    # a theme writes all its values, so settings.lua shows the whole theme
    colour_changes = {k: v for k, v in new_colours.items() if v != colours[k] or k in theme_values}
    new_settings_text = write_colours(settings_text, colour_changes) if colour_changes else settings_text
    if new_settings_text == settings_text:
        colour_changes = {}

    if ask_all or position_given:
        w, h = size(base, new['scale'])
        print('\nconky-grapes: {} x {} px, top left corner at {},{} for conky (X screen pixels, '
              'scale {})'.format(w, h, new['pos_x'], new['pos_y'], new['scale']))
        if mon:
            # in monitor pixels
            mx, my = (new['pos_x'] - ox) / fx, (new['pos_y'] - oy) / fy
            mw_, mh_ = w / fx, h / fy
            if abs(fx - 1) > 0.01:
                print('On {}: {:.0f} x {:.0f} px at {:.0f},{:.0f}.'.format(mon[0], mw_, mh_, mx, my))
            over_x, over_y = mx + mw_ - mon_w, my + mh_ - mon_h
            if over_x > 0.5 or over_y > 0.5:
                print('Warning: it does not fit on {} ({}x{}): {:.0f} px too wide, {:.0f} px too high.'
                      .format(mon[0], mon_w, mon_h, max(over_x, 0), max(over_y, 0)))
    if colour_args or ask_all:
        print('Colours: ' + describe(new_colours))

    if not position_changed and not colour_changes:
        print('No change.')
        return
    if args.dry_run:
        print('Dry run, nothing changed.')
        return
    stop(procs)
    if position_changed:
        args.file.write_text(write_settings(text, new))
        print('Written to {}.'.format(args.file))
    if colour_changes:
        settings_file.write_text(new_settings_text)
        print('Written to {}.'.format(settings_file))
    if procs:
        start(procs)
        print('Conky restarted.')
    elif args.no_restart:
        print('Restart conky to apply it.')
    else:
        print('No conky is running with this file. Start it with:\n  conky -c {}'.format(args.file))

if __name__ == '__main__':
    try:
        main()
    except (KeyboardInterrupt, EOFError):
        print('\nCancelled, nothing changed.')
        sys.exit(1)
