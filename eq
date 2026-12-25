#!/usr/bin/env python3
"""eq - CamillaDSP profile switcher for macOS. Plain text output.
Usage:
  eq use speakers | eq use headphones   switch device + EQ
  eq flat                               current device, no EQ
  eq off                                stop CamillaDSP, output direct to current device
  eq on                                 start again with last profile
  eq status
  eq devices                            list output device names
  eq install                            start CamillaDSP at login
  eq build speakers --left L.txt --right R.txt
  eq build speakers --both file.txt
  eq build headphones --both autoeq_ParametricEQ.txt
"""
import sys, os, re, math, cmath, json, shutil, subprocess

# ===== SETTINGS: edit these =====
DEVICES = {
    "speakers":   "USB Audio CODEC",
    "headphones": "CalDigit TS4 Audio - Front",   # run: eq devices  to get exact name
}
SAMPLERATE = 48000
CHUNKSIZE = 512
BLACKHOLE = "BlackHole 2ch"
SWITCHAUDIO = shutil.which("SwitchAudioSource") or "/opt/homebrew/bin/SwitchAudioSource"
# =================================

HOME = os.path.expanduser("~/camilladsp")
CAMILLA = os.path.join(HOME, "camilladsp")
PROFILES = os.path.join(HOME, "profiles")
FILTERS = os.path.join(HOME, "filters")
ACTIVE = os.path.join(HOME, "active.yml")
STATE = os.path.join(HOME, "state.txt")
LOG = os.path.join(HOME, "camilladsp.log")
LABEL = "local.camilladsp"
EQVOL = os.path.join(HOME, "eqvol")
STATEFILE = os.path.join(HOME, "statefile.yml")
def camilla_args(): return [CAMILLA, "-p", "1234", "-a", "127.0.0.1", "-s", STATEFILE, ACTIVE]
PLIST = os.path.expanduser(f"~/Library/LaunchAgents/{LABEL}.plist")

def die(msg): print("Error: " + msg); sys.exit(1)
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
           "  enable_rate_adjust: true",
           "  capture:", "    type: CoreAudio", "    channels: 2", f"    device: {q_(BLACKHOLE)}",
           "  playback:", "    type: CoreAudio", "    channels: 2", f"    device: {q_(device)}",
           "filters:", "  preamp:", "    type: Gain", "    parameters:", f"      gain: {preamp}",
           "  volume:", "    type: Volume", "    parameters:", "      ramp_time: 30", "      fader: Main"]
    names = {0: ["volume", "preamp"], 1: ["volume", "preamp"]}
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

def set_mac_output(name):
    if os.path.isfile(SWITCHAUDIO): run([SWITCHAUDIO, "-t", "output", "-s", name])
    else: print("Note: SwitchAudioSource not found; set macOS output manually.")

def agent_loaded(): return run(["launchctl", "print", f"gui/{os.getuid()}/{LABEL}"]).returncode == 0

def restart():
    if agent_loaded(): run(["launchctl", "kickstart", "-k", f"gui/{os.getuid()}/{LABEL}"])
    else:
        run(["pkill", "-x", "camilladsp"])
        subprocess.Popen(camilla_args(), stdout=open(LOG, "a"), stderr=subprocess.STDOUT, start_new_session=True)

def activate(prof, flat=False):
    if prof not in DEVICES: die("profile must be one of: " + ", ".join(DEVICES))
    if flat: text = make_config(prof + " flat", DEVICES[prof], [], [])[0]
    else:
        p = os.path.join(PROFILES, prof + ".yml")
        if not os.path.isfile(p): print(f"No {prof} profile built yet, using flat."); text = make_config(prof + " flat", DEVICES[prof], [], [])[0]; flat = True
        else: text = open(p).read()
    tmp = ACTIVE + ".new"; open(tmp, "w").write(text); check_config(tmp); os.replace(tmp, ACTIVE)
    open(STATE, "w").write(f"{prof} {'flat' if flat else 'eq'}")
    set_mac_output(BLACKHOLE); restart()
    if os.path.isfile(EQVOL): subprocess.Popen([EQVOL, "apply"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    print(f"{prof}: {'no EQ' if flat else 'EQ on'}. Output: {DEVICES[prof]}")

def state():
    try: p, m = open(STATE).read().split(); return p, m
    except Exception: return "speakers", "eq"

def cmd_off():
    if agent_loaded(): run(["launchctl", "bootout", f"gui/{os.getuid()}/{LABEL}"])
    run(["pkill", "-x", "camilladsp"]); p, _ = state(); set_mac_output(DEVICES[p])
    print(f"CamillaDSP stopped. macOS output set directly to {DEVICES[p]}. Run eq on to resume.")

def cmd_on():
    if os.path.isfile(PLIST) and not agent_loaded(): run(["launchctl", "bootstrap", f"gui/{os.getuid()}", PLIST])
    p, m = state(); activate(p, flat=(m == "flat"))

def cmd_install():
    os.makedirs(os.path.dirname(PLIST), exist_ok=True)
    if not os.path.isfile(ACTIVE): activate(state()[0])
    open(PLIST, "w").write(f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>{LABEL}</string>
<key>ProgramArguments</key><array>{"".join(f"<string>{x}</string>" for x in camilla_args())}</array>
<key>RunAtLoad</key><true/><key>KeepAlive</key><true/>
<key>StandardOutPath</key><string>{LOG}</string><key>StandardErrorPath</key><string>{LOG}</string>
</dict></plist>
""")
    run(["pkill", "-x", "camilladsp"])
    if agent_loaded(): run(["launchctl", "bootout", f"gui/{os.getuid()}/{LABEL}"])
    r = run(["launchctl", "bootstrap", f"gui/{os.getuid()}", PLIST])
    print("Installed. CamillaDSP now starts at login." if r.returncode == 0 else "launchctl error: " + r.stderr)

def cmd_status():
    p, m = state(); running = run(["pgrep", "-x", "camilladsp"]).returncode == 0
    print(f"Profile: {p}, {'EQ on' if m == 'eq' else 'no EQ'}. Device: {DEVICES[p]}. CamillaDSP {'running' if running else 'NOT running'}. Start at login: {'yes' if agent_loaded() else 'no'}.")

def cmd_devices():
    if os.path.isfile(SWITCHAUDIO): print(run([SWITCHAUDIO, "-a", "-t", "output"]).stdout)
    else: die("SwitchAudioSource not found")

def main():
    a = sys.argv[1:]
    if not a: print(__doc__); return
    c = a[0]
    if c == "use" and len(a) > 1: activate(a[1])
    elif c == "flat": activate(state()[0], flat=True)
    elif c == "build": cmd_build(a[1:])
    elif c == "off": cmd_off()
    elif c == "on": cmd_on()
    elif c == "install": cmd_install()
    elif c == "status": cmd_status()
    elif c == "devices": cmd_devices()
    else: print(__doc__)

if __name__ == "__main__": main()
