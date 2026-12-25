# System-wide EQ on Mac: setup

## 1. Install
1. Install BlackHole 2ch: brew install blackhole-2ch  (then restart the Mac)
2. Make a folder: mkdir ~/camilladsp
3. Download the latest CamillaDSP release for macOS aarch64 (Apple Silicon) from the CamillaDSP GitHub releases page. Extract it, put the file named camilladsp in ~/camilladsp
4. Remove the download quarantine: xattr -d com.apple.quarantine ~/camilladsp/camilladsp
5. Put the eq script in ~/camilladsp, then: chmod +x ~/camilladsp/eq
6. Make it a command: sudo ln -s ~/camilladsp/eq /usr/local/bin/eq

## 2. Device names
1. Run: eq devices
2. Open ~/camilladsp/eq in TextEdit (plain text). Near the top, under SETTINGS, make the speakers and headphones names match the list exactly.
3. In Audio MIDI Setup, set BlackHole 2ch, USB Audio CODEC and the CalDigit device all to 48000 Hz.

## 3. First run
1. eq use speakers   (no profile yet, so it runs flat: you should hear audio normally)
2. eq install        (starts CamillaDSP at every login)
3. eq status

## 4. Measure (REW)
- Run eq off first, so REW plays straight to the interface with no EQ.
- Measure left and right separately, 5 to 9 mic positions each, and average each side.
- EQ window: Generic equaliser. Target settings: LF cut-off about 40 Hz. Match range about 45 Hz to 500 Hz. Max boost 0 dB.
- Match response to target, then export filter settings as text: one file for left, one for right.
- Run eq on afterwards.

## 5. Build profiles
- eq build speakers --left left.txt --right right.txt
- Headphones: download the AutoEq ParametricEQ.txt for Beyerdynamic DT 770 250 Ohm (oratory1990), then:
  eq build headphones --both "file name ParametricEQ.txt"
- eq use speakers

## 6. Keyboard shortcuts
Change the two shell commands your shortcuts run to:
- /usr/local/bin/eq use speakers
- /usr/local/bin/eq use headphones

## Everyday commands
- eq flat: same device, no EQ (A/B comparison)
- eq off: bypass completely, direct output. Use when tracking for lowest latency, or if anything breaks.
- eq on: resume
- Log, if something fails: ~/camilladsp/camilladsp.log

## Known gaps to check
- Volume keys may not work on BlackHole. If not, use the volume control on your interface or speakers.
- eq uses the command: camilladsp --check. If your CamillaDSP version reports an unknown flag, tell me the version and I will adjust.
- Requires python3. If macOS offers to install developer tools the first time, accept.
