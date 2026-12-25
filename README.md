# Mac EQ

System-wide EQ for macOS, with an `eq` command that switches between speakers and headphones. It uses BlackHole to capture the sound and CamillaDSP to apply the EQ. Output is plain text, and `--say` speaks the result.

These files are a copy of the working setup in `~/camilladsp`, taken on 25 December 2026. Changing them here does not change the running setup.

## What is here

- `eq`: the command. Run it with no arguments for the full list.
- `eqaudio.c`: small helper that sets device volumes and watches for unplugged devices.
- `profiles/headphones.yml`: the built headphone profile (DT 770 Pro 250 ohm).
- `filters/`: the filter file that profile was built from.
- `presets/`: two downloaded headphone presets, by crinacle and oratory1990.
- `karabiner/mac-eq.json`: the keyboard shortcuts.

There is no speakers profile yet. It needs room measurements from REW.

## Not included

- The CamillaDSP program. The working setup uses version 4.1.3.
- BlackHole 2ch (0.7.1) and SwitchAudioSource (1.2.2), which come from Homebrew.

## Set it up again

These steps are written from the working files. They have not been tried on a clean Mac.

1. Install the two Homebrew parts, then restart the Mac:
   `brew install blackhole-2ch switchaudio-osx`
2. Make the folder: `mkdir -p ~/camilladsp`
3. Download CamillaDSP for macOS aarch64 from its GitHub releases page. Put the file named `camilladsp` in `~/camilladsp`.
4. Allow it to run: `xattr -d com.apple.quarantine ~/camilladsp/camilladsp`
5. In this folder, copy the files over:
   `cp -R eq eqaudio.c profiles filters ~/camilladsp/`
6. Build the helper:
   `cd ~/camilladsp && clang -O2 -o eqaudio eqaudio.c -framework CoreAudio -framework CoreFoundation`
7. Make it a command: `ln -s ~/camilladsp/eq /opt/homebrew/bin/eq`
8. Run `eq devices`. If the names differ, change them under SETTINGS near the top of `~/camilladsp/eq`. The headphone profile also contains the device name, so rebuild it afterwards (see below).
9. In Audio MIDI Setup, set BlackHole and both output devices to 48000 Hz.
10. Start it at login: `eq install`
11. Turn it on: `eq use headphones`

If sound ever stops, run `eq off`, or `eq mac` for the MacBook speakers.

## Keyboard shortcuts

Copy `karabiner/mac-eq.json` to `~/.config/karabiner/assets/complex_modifications/`, then add the rule in Karabiner-Elements under Complex Modifications.

- Right Command + S: speakers
- Right Command + H: headphones
- Right Command + C: MacBook speakers
- Right Command + B: EQ off

Volume uses the normal Mac volume keys.

## Build a profile

- Headphones, from an AutoEq ParametricEQ file:
  `eq build headphones --both "file name ParametricEQ.txt"`
- Speakers, from REW filter exports:
  `eq build speakers --left left.txt --right right.txt`

Before measuring in REW, run `eq off` so it plays straight to the interface. Measure left and right separately, at 5 to 9 mic positions each. Match from about 45 to 500 Hz with a maximum boost of 0 dB.

## License

GNU General Public License, version 3 or later. See [LICENSE](LICENSE). The files in `presets/` and `filters/` are other people's measurements and are not covered by it.
