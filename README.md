# Linux Audio Fix

![Stars](https://img.shields.io/github/stars/hello2himel/linux-audio-fix?style=flat-square)
![Forks](https://img.shields.io/github/forks/hello2himel/linux-audio-fix?style=flat-square)
![Issues](https://img.shields.io/github/issues/hello2himel/linux-audio-fix?style=flat-square)
![Last commit](https://img.shields.io/github/last-commit/hello2himel/linux-audio-fix?style=flat-square)
![Bash](https://img.shields.io/badge/shell-bash-green?style=flat-square&logo=gnu-bash)
![Linux](https://img.shields.io/badge/platform-linux-blue?style=flat-square&logo=linux)
![Visitors](https://komarev.com/ghpvc/?username=hello2himel&repo=linux-audio-fix&color=blue&style=flat-square)

A script for Realtek chips that play no sound on Linux, even though nothing is muted. Typical cases: the speakers stay silent after you unplug headphones, or the front jack is dead while the rear jack works.

You can run the script or follow the manual steps further down.

## Run the script

```bash
curl -fsSL https://raw.githubusercontent.com/hello2himel/linux-audio-fix/main/AudioFix.sh | bash
```

You can also download it and run `./AudioFix.sh`. It opens a menu you use with the arrow keys and Enter. Nothing changes until you confirm on the review screen.

What it does:

1. Detects your Realtek chip. It installs `alsa-utils` and `alsa-tools` only if they are missing.
2. Saves a backup of your sound settings.
3. Unmutes the outputs and turns off Auto-Mute. On a laptop it asks first, because with Auto-Mute off the speakers keep playing when headphones are plugged in.
4. Sends the four Realtek start-up commands with `hda-verb`.
5. Optionally installs a systemd service that sends the commands again at every boot and after wake-up. Without it the fix is lost on restart.
6. Checks the result and offers to restart. The fix is already active at that point, so restarting is optional.

If the chip rejects the commands, the script says so, exits with code 6 and installs nothing.

| Option | Effect |
| --- | --- |
| `--dry-run` | Show what would change and change nothing |
| `--yes` | No menus: accept the terms and apply the recommended fix |
| `--keep-automute` | Leave Auto-Mute as it is |
| `--no-persist` | Apply for this session only |
| `--restore` | Put back the newest saved sound settings |
| `--uninstall` | Remove the boot service and put back saved settings |
| `--list-chips` | Show detected chips and exit |

`./AudioFix.sh --help` lists the rest. Through `curl`, pass options after `bash -s --`, for example `... | bash -s -- --dry-run`.

Limits:

- A chip that is not on the tested list is stopped before anything changes. `--chip ALCxxx --force` overrides that.
- USB audio (such as ALC4080) and Intel SOF audio need other fixes, so the chip commands are skipped for them.
- The script comes with no warranty. Use it at your own risk.

## Manual method

1. Update your motherboard BIOS. Your manufacturer's site has the instructions.

2. Install `alsa-utils` if it is missing. On Arch:
   ```bash
   sudo pacman -S alsa-utils
   ```
   Ubuntu and Fedora usually have it already.

3. Run `alsamixer`. If the command is not found, `alsa-utils` is not installed.

4. Press `F6` to open the sound card list and select your Realtek card with the arrow keys and Enter. Its chip name (ALC897, ALC1220 and so on) appears in the menu. If the card is not a Realtek chip, pick another one.

5. Find the Auto-Mute control on the right side and switch it to Disabled with the up and down arrows. Press `Esc` to leave `alsamixer`.

   ![Disable Auto-Mute](res/disableAutomute.gif)

6. Install `hda-verb`, which is part of `alsa-tools`:
   ```bash
   sudo apt-get install alsa-tools   # Debian, Ubuntu, Raspbian, Kali
   sudo pacman -S alsa-tools         # Arch
   sudo dnf install alsa-tools       # Fedora
   ```

7. Send the start-up commands. `hwC0D0` is card 0, codec 0. Use your own numbers if they differ.
   ```bash
   sudo hda-verb /dev/snd/hwC0D0 0x20 0x500 0x1b
   sudo hda-verb /dev/snd/hwC0D0 0x20 0x477 0x4a4b
   sudo hda-verb /dev/snd/hwC0D0 0x20 0x500 0xf
   sudo hda-verb /dev/snd/hwC0D0 0x20 0x477 0x74
   ```

8. These commands are lost on restart. Run them again at boot (a systemd service works), or use the script, which sets that up.

## FAQ

**Why update the BIOS?**
A newer BIOS can fix hardware compatibility problems, including ones with onboard sound.

**`alsamixer` does not show my sound card.**
Check that `alsa-utils` is installed and that onboard audio is enabled in the BIOS.

**The script did not fix it.**
Try the manual method. If the script printed an error, the log path is on its last screen. Include that log when you open an issue.

**Do I have to run the commands after every restart?**
By hand, yes. The script's boot service does it for you.

**Which distributions work?**
Most that use ALSA. The script installs missing tools on Arch, Debian and Ubuntu, Fedora, openSUSE, Gentoo, Alpine and Void. On SteamOS, Fedora Atomic and NixOS the system is read-only or declarative, so the script tells you what to install and stops.
