#!/usr/bin/env python3
"""eq - CamillaDSP profile switcher for macOS. Plain text output.
Usage:
  eq use speakers | eq use headphones   switch device + EQ
  eq flat                               current device, no EQ
  eq off                                stop CamillaDSP, output direct to current device
  eq mac                                stop CamillaDSP, use the MacBook speakers
  eq on                                 start again with last profile
  eq status
  eq devices                            list output device names
  eq install                            start CamillaDSP at login
  eq build speakers --left L.txt --right R.txt
  eq build speakers --both file.txt
  eq build headphones --both autoeq_ParametricEQ.txt
Add --say to speak the result aloud. Volume: use the normal Mac volume keys.
If the device is unplugged while EQ is on, sound moves to the MacBook speakers
and returns when it is plugged back in.
"""
import sys, os, re, math, cmath, json, shutil, subprocess, socket, time, fcntl

# ===== SETTINGS: edit these =====
DEVICES = {
    "speakers":   "USB Audio CODEC",
    "headphones": "CalDigit TS4 Audio - Front",   # run: eq devices  to get exact name
}
SAMPLERATE = 48000
CHUNKSIZE = 512
BLACKHOLE = "BlackHole 2ch"
SWITCHAUDIO = shutil.which("SwitchAudioSource") or "/opt/homebrew/bin/SwitchAudioSource"
FALLBACK = "MacBook Pro Speakers"   # used when a device is unplugged
HEADROOM_DB = {"speakers": 24, "headphones": 18}   # how much louder the volume keys can go after switching
# =================================

HOME = os.path.expanduser("~/camilladsp")
CAMILLA = os.path.join(HOME, "camilladsp")
PROFILES = os.path.join(HOME, "profiles")
FILTERS = os.path.join(HOME, "filters")
ACTIVE = os.path.join(HOME, "active.yml")
STATE = os.path.join(HOME, "state.txt")
LOG = os.path.join(HOME, "camilladsp.log")
LABEL = "local.camilladsp"
AUDIO = os.path.join(HOME, "eqaudio")
OFFFLAG = os.path.join(HOME, "off.flag")            # EQ deliberately off
FALLFLAG = os.path.join(HOME, "fallback.flag")      # on MacBook speakers because device was unplugged
RAISED = os.path.join(HOME, "raised.json")          # devices whose own volume is raised for headroom
LEVEL = os.path.join(HOME, "level.json")             # volume the active device was raised to
WLABEL = "local.camilladsp.guard"
def camilla_args(): return [CAMILLA, "-p", "1234", "-a", "127.0.0.1", "-l", "warn", ACTIVE]
WPLIST = os.path.expanduser(f"~/Library/LaunchAgents/{WLABEL}.plist")
PLIST = os.path.expanduser(f"~/Library/LaunchAgents/{LABEL}.plist")

SAY = False
def speak(msg):
    if SAY: subprocess.Popen(["/usr/bin/say", msg], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
def die(msg): print("Error: " + msg); speak(msg.splitlines()[0]); sys.exit(1)
def run(cmd, check=False): return subprocess.run(cmd, capture_output=True, text=True, check=check)

# ---------- parsing REW / AutoEq text ----------
def num(s): return float(s.replace(",", "."))
def parse_filters(path):
    if not os.path.isfile(path): die(f"file not found: {path}")
    filters, preamp, warnings = [], None, []
    for line in open(path, encoding="utf-8", errors="replace"):
        l = line.strip()
        m = re.match(r"(?i)preamp:\s*([-+]?[\d.,]+)\s*dB", l)
        if m: preamp = num(m.group(1)); continue
        m = re.match(r"(?i)filter\s*\d*\s*:\s*(ON|OFF)\s+(\S+)(.*)", l)
        if not m: continue
        state, ftype, rest = m.group(1).upper(), m.group(2).upper(), m.group(3)
        if state == "OFF" or ftype in ("NONE",): continue
        fc = re.search(r"(?i)Fc\s*([\d.,]+)\s*(k?)Hz", rest)
        g = re.search(r"(?i)Gain\s*([-+]?[\d.,]+)\s*dB", rest)
        q = re.search(r"(?i)\bQ\s*([\d.,]+)", rest)
        bw = re.search(r"(?i)BW\s*Oct\s*([\d.,]+)", rest)
        if not fc or not g:
            warnings.append(f"skipped (no Fc or Gain): {l}"); continue
        f = num(fc.group(1)) * (1000 if fc.group(2) else 1)
        gain = num(g.group(1))
        if q: qv = num(q.group(1))
        elif bw:
            n = num(bw.group(1)); qv = math.sqrt(2**n) / (2**n - 1)
        else:
            qv = 0.707; warnings.append(f"no Q given, used 0.707: {l}")
        if ftype.startswith("PK") or ftype in ("PEQ", "MODAL"): kind = "Peaking"
        elif ftype.startswith("LS"): kind = "Lowshelf"
        elif ftype.startswith("HS"): kind = "Highshelf"
        else: warnings.append(f"skipped unsupported type {ftype}: {l}"); continue
        if abs(gain) < 0.05: continue
        filters.append({"type": kind, "freq": round(f, 2), "gain": round(gain, 2), "q": round(qv, 4)})
    return filters, preamp, warnings

# ---------- exact combined response, for safe preamp ----------
def biquad(kind, f, g, q, fs):
    A = 10 ** (g / 40); w = 2 * math.pi * f / fs; c = math.cos(w); al = math.sin(w) / (2 * q); s = 2 * math.sqrt(A) * al
    if kind == "Peaking":
        return [1 + al*A, -2*c, 1 - al*A], [1 + al/A, -2*c, 1 - al/A]
    if kind == "Lowshelf":
        return [A*((A+1)-(A-1)*c+s), 2*A*((A-1)-(A+1)*c), A*((A+1)-(A-1)*c-s)], \
               [(A+1)+(A-1)*c+s, -2*((A-1)+(A+1)*c), (A+1)+(A-1)*c-s]
    return [A*((A+1)+(A-1)*c+s), -2*A*((A-1)+(A+1)*c), A*((A+1)+(A-1)*c-s)], \
           [(A+1)-(A-1)*c+s, 2*((A-1)-(A+1)*c), (A+1)-(A-1)*c-s]

def peak_db(filters, fs=SAMPLERATE):
    best = -99.0
    for i in range(600):
        f = 20 * (1000 ** (i / 599)); z = cmath.exp(-1j * 2 * math.pi * f / fs); tot = 0.0
        for x in filters:
            b, a = biquad(x["type"], x["freq"], x["gain"], x["q"], fs)
            h = (b[0] + b[1]*z + b[2]*z*z) / (a[0] + a[1]*z + a[2]*z*z)
            tot += 20 * math.log10(abs(h))
        best = max(best, tot)
    return best

# ---------- YAML writing ----------
def q_(s): return json.dumps(s)
def make_config(name, device, left, right):
    peak = max(peak_db(left) if left else 0.0, peak_db(right) if right else 0.0)
    preamp = -round(max(0.0, peak) + 0.5, 1) if peak > 0.05 else 0.0
    out = [f"title: {q_(name)}", "devices:", f"  samplerate: {SAMPLERATE}", f"  chunksize: {CHUNKSIZE}",
           "  enable_rate_adjust: true", "  volume_ramp_time: 30",
           "  capture:", "    type: CoreAudio", "    channels: 2", f"    device: {q_(BLACKHOLE)}",
           "  playback:", "    type: CoreAudio", "    channels: 2", f"    device: {q_(device)}",
           "filters:", "  preamp:", "    type: Gain", "    parameters:", f"      gain: {preamp}"]
    names = {0: ["preamp"], 1: ["preamp"]}  # Main volume fader is built into CamillaDSP
    for ch, flist, tag in ((0, left, "L"), (1, right, "R")):
        for i, x in enumerate(flist, 1):
            n = f"{tag}{i:02d}"; names[ch].append(n)
            out += [f"  {n}:", "    type: Biquad", "    parameters:", f"      type: {x['type']}",
                    f"      freq: {x['freq']}", f"      gain: {x['gain']}", f"      q: {x['q']}"]
    out.append("pipeline:")
    for ch in (0, 1):
        out += ["  - type: Filter", f"    channels: [{ch}]", "    names:"] + [f"      - {n}" for n in names[ch]]
    return "\n".join(out) + "\n", preamp, peak

# ---------- commands ----------
def cmd_build(args):
    if not args or args[0] not in DEVICES: die("usage: eq build speakers|headphones --left L.txt --right R.txt  (or --both F.txt)")
    prof = args[0]; opts = dict(zip(args[1::2], args[2::2]))
    if "--both" in opts: L, pL, w1 = parse_filters(opts["--both"]); R, w2 = L, []
    elif "--left" in opts and "--right" in opts:
        L, pL, w1 = parse_filters(opts["--left"]); R, _, w2 = parse_filters(opts["--right"])
    else: die("give --both FILE, or --left FILE and --right FILE")
    for w in w1 + w2: print("Warning: " + w)
    if not L and not R: die("no usable filters found in the file(s).")
    os.makedirs(PROFILES, exist_ok=True); os.makedirs(FILTERS, exist_ok=True)
    for k, v in opts.items(): shutil.copy(v, os.path.join(FILTERS, f"{prof}_{k.strip('-')}_{os.path.basename(v)}"))
    text, preamp, peak = make_config(prof, DEVICES[prof], L, R)
    path = os.path.join(PROFILES, prof + ".yml"); open(path, "w").write(text)
    print(f"Built {prof} profile. Left: {len(L)} filters. Right: {len(R)} filters.")
    print(f"Highest combined boost: {peak:.1f} dB. Preamp set to {preamp} dB.")
    if pL is not None: print(f"(File's own preamp was {pL} dB; the calculated value is used instead.)")
    print(f"Run: eq use {prof}")

def check_config(path):
    if not os.path.isfile(CAMILLA): die(f"camilladsp program not found at {CAMILLA}")
    r = run([CAMILLA, "--check", path])
    if r.returncode != 0: die("config check failed, not switching:\n" + r.stdout + r.stderr)

def outputs(): return run([SWITCHAUDIO, "-a", "-t", "output"]).stdout.splitlines()
def current_output(): return run([SWITCHAUDIO, "-c", "-t", "output"]).stdout.strip()
def set_mac_output(name):
    run([SWITCHAUDIO, "-t", "output", "-s", name])
    return current_output() == name

def flag(path, on):
    if on: open(path, "w").close()
    elif os.path.exists(path): os.remove(path)

# ---------- volume ----------
# While EQ is on, the Mac volume keys move BlackHole's volume. The real device is raised
# by its HEADROOM_DB and BlackHole lowered to match, so loudness stays the same but can go up.
def get_db(name):
    r = run([AUDIO, "get", name])
    return float(r.stdout) if r.returncode == 0 else None
def set_db(name, db): run([AUDIO, "setdb", name, f"{db:.2f}"])
def raised():
    try: return json.load(open(RAISED))
    except Exception: return {}
def save_raised(d): open(RAISED, "w").write(json.dumps(d))

def settle_volumes():
    """Put every raised device back to its true loudness. Unplugged ones are remembered."""
    d, bh = raised(), get_db(BLACKHOLE) or 0.0
    for name in list(d):
        cut = bh if d[name] is None else d[name]
        own = get_db(name)
        if own is None: d[name] = cut
        else: set_db(name, min(0.0, own + cut)); del d[name]
    save_raised(d)

def raise_volume(name, headroom):
    level = get_db(name)
    if level is None: set_db(BLACKHOLE, -12.0); return   # device has no volume control
    level = min(0.0, level); up = min(0.0, level + headroom)
    set_db(BLACKHOLE, level - up)
    d = raised(); d[name] = None; save_raised(d)
    return up

# ---------- engine ----------
def loaded(label): return run(["launchctl", "print", f"gui/{os.getuid()}/{label}"]).returncode == 0
def agent_loaded(): return loaded(LABEL)
def bootout(label):
    if loaded(label):
        run(["launchctl", "bootout", f"gui/{os.getuid()}/{label}"])
        for _ in range(50):
            if not loaded(label): break
            time.sleep(0.1)
def bootstrap(label, plist):
    for _ in range(20):
        r = run(["launchctl", "bootstrap", f"gui/{os.getuid()}", plist])
        if r.returncode == 0 or loaded(label): return True
        time.sleep(0.2)
    print("launchctl error: " + r.stderr); return False

def stop_engine():
    bootout(LABEL); run(["pkill", "-x", "camilladsp"])

def engine_state():
    try:
        s = socket.create_connection(("127.0.0.1", 1234), 1); s.settimeout(1)
        s.sendall(b"GET / HTTP/1.1\r\nHost: 127.0.0.1\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                  b"Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n")
        s.recv(4096); p = b'"GetState"'; s.sendall(bytes([0x81, 0x80 | len(p), 0, 0, 0, 0]) + p)
        r = s.recv(4096)[2:]; s.sendall(bytes([0x88, 0x80, 0, 0, 0, 0])); s.close()
        return json.loads(r)["GetState"]["value"]
    except Exception: return None

def start_engine():
    """Restart CamillaDSP and wait until audio is really running."""
    if os.path.isfile(PLIST):
        if agent_loaded(): run(["launchctl", "kickstart", "-k", f"gui/{os.getuid()}/{LABEL}"])
        else: run(["pkill", "-x", "camilladsp"]); bootstrap(LABEL, PLIST)
    else:
        run(["pkill", "-x", "camilladsp"]); time.sleep(0.3)
        subprocess.Popen(camilla_args(), stdout=open(LOG, "a"), stderr=subprocess.STDOUT, start_new_session=True)
    time.sleep(0.5); good = 0
    for _ in range(40):
        good = good + 1 if engine_state() == "Running" else 0
        if good >= 3: return True
        time.sleep(0.2)
    return False

def write_active(prof, flat):
    if not flat and not os.path.isfile(os.path.join(PROFILES, prof + ".yml")):
        print(f"No {prof} profile built yet, using flat."); flat = True
    text = make_config(prof + " flat", DEVICES[prof], [], [])[0] if flat else open(os.path.join(PROFILES, prof + ".yml")).read()
    tmp = ACTIVE + ".new"; open(tmp, "w").write(text); check_config(tmp); os.replace(tmp, ACTIVE)
    open(STATE, "w").write(f"{prof} {'flat' if flat else 'eq'}")
    return flat

def activate(prof, flat=False):
    if prof not in DEVICES: die("profile must be one of: " + ", ".join(DEVICES))
    dev, outs = DEVICES[prof], outputs()
    if dev not in outs: die(f"{prof} not connected. Nothing changed.\nLooked for: {dev}")
    if BLACKHOLE not in outs: die(f"{BLACKHOLE} is missing. Nothing changed.")
    flat = write_active(prof, flat)
    settle_volumes()
    if not start_engine():
        stop_engine(); set_mac_output(dev); flag(OFFFLAG, True); flag(FALLFLAG, False)
        die(f"EQ could not start. Using {prof} without EQ.\nSee {LOG}")
    up = raise_volume(dev, HEADROOM_DB[prof])
    if not set_mac_output(BLACKHOLE):
        settle_volumes(); stop_engine(); set_mac_output(dev); flag(OFFFLAG, True)
        die(f"could not switch the Mac output. Using {prof} without EQ.")
    if up is not None: set_db(dev, up); open(LEVEL, "w").write(json.dumps([dev, up]))
    flag(OFFFLAG, False); flag(FALLFLAG, False)
    print(f"{prof}: {'no EQ' if flat else 'EQ on'}. Output: {dev}")
    speak(f"{prof}, {'flat' if flat else 'EQ on'}")

def state():
    try: p, m = open(STATE).read().split(); return p, m
    except Exception: return "speakers", "eq"

def fallback_name():
    outs = outputs()
    if FALLBACK in outs: return FALLBACK
    skip = ("BlackHole", "ZoomAudio", "Microsoft Teams")
    return next((o for o in outs if not o.startswith(skip)), None)

def go_direct(target):
    settle_volumes(); set_mac_output(target); stop_engine()

def cmd_off(mac=False):
    p, _ = state(); dev = DEVICES[p]; missing = dev not in outputs()
    target = fallback_name() if mac or missing else dev
    if not target: die("no real output device found. Nothing changed.")
    flag(OFFFLAG, True); flag(FALLFLAG, False); go_direct(target)
    note = f"{p} not connected. " if missing and not mac else ""
    print(f"{note}EQ off. Output: {target}. Run eq on to resume.")
    speak(note + ("MacBook speakers" if target == FALLBACK else f"{p}, EQ off"))

def cmd_on():
    p, m = state(); activate(p, flat=(m == "flat"))

def restore_level(dev):
    """After login a USB device may not really be at the volume macOS shows. Set it again."""
    try: name, up = json.load(open(LEVEL))
    except Exception: return
    if name == dev and dev in raised(): set_db(dev, up - 3); set_db(dev, up)

def cmd_guard(start=False):
    """Run by the login watcher when audio devices or the Mac output change."""
    global SAY
    SAY = True
    if os.path.exists(OFFFLAG):
        if agent_loaded(): stop_engine()
        return
    p, m = state(); dev = DEVICES[p]; cur = current_output()
    if cur == BLACKHOLE:
        for _ in range(12):                      # give USB a few seconds, e.g. at login
            if dev in outputs(): break
            time.sleep(0.5)
        else:
            target = fallback_name()
            if target:
                flag(FALLFLAG, True); go_direct(target)
                print(f"{p} unplugged, moved to {target}"); speak(f"{p} disconnected. Using MacBook speakers")
            return
        for _ in range(10):
            if engine_state() == "Running":
                if start: restore_level(dev)
                return
            time.sleep(0.3)
        activate(p, flat=(m == "flat"))
    elif os.path.exists(FALLFLAG):
        if dev in outputs() and cur in (FALLBACK, dev): time.sleep(1); activate(p, flat=(m == "flat"))
        elif cur not in (FALLBACK, dev): flag(FALLFLAG, False)
    elif raised(): settle_volumes()              # output was changed by hand in Sound settings

def write_plist(path, label, args):
    open(path, "w").write(f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>{label}</string>
<key>ProgramArguments</key><array>{"".join(f"<string>{x}</string>" for x in args)}</array>
<key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
<key>ProcessType</key><string>Interactive</string>
<key>StandardOutPath</key><string>{LOG}</string><key>StandardErrorPath</key><string>{LOG}</string>
</dict></plist>
""")

def cmd_install():
    os.makedirs(os.path.dirname(PLIST), exist_ok=True)
    if not os.path.isfile(ACTIVE): write_active(*[(p, m == "flat") for p, m in [state()]][0])
    write_plist(PLIST, LABEL, camilla_args())
    write_plist(WPLIST, WLABEL, [AUDIO, "watch", os.path.join(HOME, "eq")])
    if current_output() != BLACKHOLE: flag(OFFFLAG, True)   # stay off until eq use / eq on
    bootout(WLABEL)
    if bootstrap(WLABEL, WPLIST): print("Installed. EQ and the unplugged-device guard now start at login.")

def cmd_status():
    p, m = state(); cur = current_output(); es = engine_state()
    on = cur == BLACKHOLE and es == "Running"
    print(f"EQ system: {'on' if on else 'off'}. Profile: {p}, {'EQ' if m == 'eq' else 'flat'}. "
          f"{DEVICES[p]}: {'connected' if DEVICES[p] in outputs() else 'NOT connected'}. Mac output: {cur}. "
          f"CamillaDSP: {es or 'not running'}. Start at login: {'yes' if loaded(WLABEL) else 'no'}.")

def cmd_devices():
    if os.path.isfile(SWITCHAUDIO): print(run([SWITCHAUDIO, "-a", "-t", "output"]).stdout)
    else: die("SwitchAudioSource not found")

def main():
    global SAY
    a = sys.argv[1:]
    if "--say" in a: SAY = True; a.remove("--say")
    if a and a[0] in ("use", "flat", "off", "mac", "on", "install", "guard"):
        lock = open(os.path.join(HOME, "lock"), "w"); fcntl.flock(lock, fcntl.LOCK_EX)
    if not a: print(__doc__); return
    c = a[0]
    if c == "use" and len(a) > 1: activate(a[1])
    elif c == "flat": activate(state()[0], flat=True)
    elif c == "build": cmd_build(a[1:])
    elif c == "off": cmd_off()
    elif c == "mac": cmd_off(mac=True)
    elif c == "guard": cmd_guard(start="start" in a)
    elif c == "on": cmd_on()
    elif c == "install": cmd_install()
    elif c == "status": cmd_status()
    elif c == "devices": cmd_devices()
    else: print(__doc__)

if __name__ == "__main__": main()
