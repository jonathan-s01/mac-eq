# Volume keys with CamillaDSP

## Install (once)
1. Copy eqvol.c into ~/camilladsp
2. Compile it (uses the Apple developer tools Homebrew already installed):
   cd ~/camilladsp && clang -O2 -o eqvol eqvol.c
3. Replace ~/camilladsp/eq with the new eq script, then: chmod +x ~/camilladsp/eq
4. Rebuild your profiles so they include the volume control:
   eq build speakers --left left.txt --right right.txt
   eq build headphones --both "your AutoEq file.txt"
   (If you have not built them yet, skip this.)
5. Reinstall the login item so CamillaDSP starts with remote control on: eq install
6. Set a safe starting level: ~/camilladsp/eqvol set 30
7. Test: ~/camilladsp/eqvol up   then   ~/camilladsp/eqvol get

## Karabiner rule
Add this in Karabiner-Elements, Settings, Complex Modifications, Add your own rule.
It takes over volume up, volume down and mute (on F10/F11/F12 and on keyboards that send media keys).

{
  "description": "CamillaDSP volume (3% steps)",
  "manipulators": [
    { "type": "basic", "from": { "consumer_key_code": "volume_increment", "modifiers": { "optional": ["any"] } },
      "to": [ { "shell_command": "$HOME/camilladsp/eqvol up" } ] },
    { "type": "basic", "from": { "consumer_key_code": "volume_decrement", "modifiers": { "optional": ["any"] } },
      "to": [ { "shell_command": "$HOME/camilladsp/eqvol down" } ] },
    { "type": "basic", "from": { "consumer_key_code": "mute", "modifiers": { "optional": ["any"] } },
      "to": [ { "shell_command": "$HOME/camilladsp/eqvol mute" } ] }
  ]
}

Note: when you use eq off, the macOS output goes straight to your interface and normal volume works again. Disable this rule while in eq off mode, or add a separate key combination for it instead of taking over the volume keys.

## Changing the step or the curve
Edit the two numbers at the top of eqvol.c, then compile again:
- STEP 3: percent per key press
- RANGE_DB 60: how steep the curve is. With 60, 50% is -18 dB, 25% is -36 dB.
