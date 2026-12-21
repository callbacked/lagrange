<img src="assets/icon.png" width="80" alt="lagrange">

# lagrange

a supplemental tool for moonlight that streams only audio and input



https://github.com/user-attachments/assets/01bc39b9-971e-4e0a-bf5e-d601ac605d83



i use moonlight a lot when i'm away, but at my desk my macbook sits right in front of my pc. i could plug it into my gaming monitor and run moonlight, but the picture quality isn't the same as having the pc on displayport, and i'd have to unplug my macbook every time i leave. i don't want two sets of peripherals either. so i made this to switch between them whenever, and i can still grab my macbook and go

your pc's sound plays on your mac. press <kbd>option</kbd> + <kbd>`</kbd> to move your keyboard and mouse to the pc, and again to come back. text you copy on your mac pastes on the pc with <kbd>ctrl</kbd> + <kbd>v</kbd>. if you want the full stream, switch to moonlight from the menu bar.

## run it

you need [sunshine](https://github.com/LizardByte/Sunshine) on the pc and [moonlight](https://moonlight-stream.org) on the mac **already paired**, because lagrange reuses that pairing

there's no download yet, so [build it](#build-it) first. open it, hit use this pc, and allow accessibility if you want the keyboard and mouse.

## good to know

- lagrange and moonlight can't play at the same time. lagrange waits until you quit moonlight
- sunshine sees them as the same device, so unpairing one unpairs both
- paste is mac to pc only, and text only. it gets typed out, so line breaks in the middle count as enter
- your pc's speakers go quiet while your mac plays. turn on keep pc speakers on if you want both
- it tries your local network first, then the addresses moonlight saved, so tailscale works
- if you have more than one pc in moonlight, pick one from the menu

## build it

xcode with swift 6, and homebrew.

```sh
brew install cmake pkgconf opus openssl@3
git clone --recursive https://github.com/callbacked/lagrange.git
cd lagrange
./scripts/run.sh
```

macos ties the accessibility permission to the app's signature. to keep it between builds, run `cmake -S . -B build -DSIGN_IDENTITY="your identity"` once.

## license

[gpl-3.0](LICENSE), because it's built on [moonlight-common-c](https://github.com/moonlight-stream/moonlight-common-c). not affiliated with moonlight or sunshine.
