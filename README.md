# Linux Audio Fix

![Stars](https://img.shields.io/github/stars/hello2himel/linux-audio-fix?style=flat-square)
![Forks](https://img.shields.io/github/forks/hello2himel/linux-audio-fix?style=flat-square)
![Issues](https://img.shields.io/github/issues/hello2himel/linux-audio-fix?style=flat-square)
![Last commit](https://img.shields.io/github/last-commit/hello2himel/linux-audio-fix?style=flat-square)
![Bash](https://img.shields.io/badge/shell-bash-green?style=flat-square&logo=gnu-bash)
![Linux](https://img.shields.io/badge/platform-linux-blue?style=flat-square&logo=linux)
![Visitors](https://komarev.com/ghpvc/?username=hello2himel&repo=linux-audio-fix&color=blue&style=flat-square)

AudioFix repairs silent, muted or cut-off sound on Realtek audio chips. It walks you through the fix in a small keyboard-driven menu (arrow keys and Enter). There are two ways to use it: the guided script, or the manual steps below.

## 1. Guided Script

```bash
curl -fsSL https://raw.githubusercontent.com/hello2himel/linux-audio-fix/main/AudioFix.sh | bash
```

Or download it and run `./AudioFix.sh`. Nothing changes until you confirm on the review screen. The script:

1. Checks your system and detects the Realtek chip (it installs `alsa-utils` / `alsa-tools` only if they are missing).
2. Saves a backup of your sound settings.
3. Unmutes the outputs and, unless you choose otherwise, turns off Auto-Mute.
4. Sends the four Realtek start-up commands with `hda-verb`.
5. Optionally keeps the fix after restart: a small systemd service re-sends the commands at every boot and after wake-up. This needs systemd.
6. Checks the result and offers **Restart now / Restart later**. The fix is already active before you restart; restarting only confirms it survives boot.

If the commands are rejected by the chip, the script says so, exits with code 6 and does not make anything permanent.

### Useful options

| Option | What it does |
| --- | --- |
| `--dry-run` | Show what would change, change nothing |
| `--yes` | No menus: accept the terms and apply the recommended fix |
| `--keep-automute` | Leave Auto-Mute as it is (useful on laptops) |
| `--no-persist` | Apply for this session only |
| `--restore` | Put back the newest saved sound settings |
| `--uninstall` | Remove the permanent fix and put back saved settings |
| `--list-chips` | Show detected chips and exit |

Run `./AudioFix.sh --help` for the full list. With `curl | bash`, pass options as `... | bash -s -- --dry-run`.

### Notes

- A chip that is not on the tested list is stopped before anything is changed. `--chip ALCxxx --force` overrides this.
- USB audio (for example ALC4080) and Intel SOF audio need different fixes, so the chip commands are skipped for them.
- AudioFix is carefully tested but comes with no warranty. Use it at your own risk.

---

## 2. Manual Method

If the guided script does not resolve your issue, you can follow the manual process below to fix your Realtek audio drivers.

### Step-by-Step:

1. **Update Your Motherboard BIOS:**
   Ensure that your motherboard BIOS is updated to the latest version. Check your motherboard manufacturer's website for the latest BIOS update instructions.

2. **Install alsa-utils (if not already installed):**
   Open your terminal and type the following command to install `alsa-utils`. For Arch-based systems, use:
   ```bash
   sudo pacman -S alsa-utils
   ```

   For other distributions like Ubuntu/Fedora, `alsa-utils` might already be installed.

3. **Launch alsamixer:**
   In your terminal, type `alsamixer` and press Enter. If the terminal doesn't detect the command, ensure that `alsa-utils` is installed.

4. **Select the Realtek Sound Card:**
   - After launching `alsamixer` in your terminal, press `F6` to open the **"Select Sound Card"** menu.
   - You will see a list of available sound cards. The names may appear generic, such as **"HD-Audio Generic"** or similar, depending on your system's configuration.
   - Use the **arrow keys** to navigate through the list of sound cards. Once you highlight a card, press **Enter** to select it.
   - After selecting a card, if it's a Realtek chip, you'll see its details in the new menu (such as **ALC897**, **ALC1220**, etc.). This confirms that you have selected the correct Realtek sound card.

   If the selected card is not a Realtek chip, you may need to check the system's audio hardware to ensure the correct card is selected.

   **Here’s a tutorial showing how to disable Auto-Mute:**

   ![Disable Auto-Mute](res/disableAutomute.gif)

5. **Disable Auto-Mute:**
   Using the arrow keys, navigate to the **Auto-Mute** option on the right side and disable it by pressing the `UP/DOWN` arrow keys. Press `ESC` to exit `alsamixer`.

6. **Install hda-verb (if not already installed):**
   You need to install `hda-verb` to run specific commands. Install it using the following commands:

   For **Debian/Ubuntu/Raspbian/Kali Linux**:
   ```bash
   sudo apt-get install alsa-tools
   ```

   For **Arch Linux**:
   ```bash
   sudo pacman -S alsa-tools
   ```

   For **Fedora**:
   ```bash
   sudo dnf install alsa-tools
   ```

7. **Run the following `hda-verb` commands:**
   These commands modify audio configurations:
   ```bash
   sudo hda-verb /dev/snd/hwC0D0 0x20 0x500 0x1b
   sudo hda-verb /dev/snd/hwC0D0 0x20 0x477 0x4a4b
   sudo hda-verb /dev/snd/hwC0D0 0x20 0x500 0xf
   sudo hda-verb /dev/snd/hwC0D0 0x20 0x477 0x74
   ```

8. **Keep it after restart:**
   The `hda-verb` commands are lost on restart. Re-run them at boot (for example with a systemd service), or use the guided script above, which sets that up for you.

---

## Tools Used

### 1. **Git**
   Git is used to clone the repository onto your system. This allows you to download the necessary scripts and files directly from the source repository.

   **Command:**
   ```bash
   git clone https://github.com/hello2himel/linux-audio-fix.git
   ```

### 2. **chmod**
   The `chmod` command is used to change the permissions of the `AudioFix.sh` script, allowing it to be executed.

   **Command:**
   ```bash
   chmod +x AudioFix.sh
   ```

### 3. **alsamixer**
   `alsamixer` is a terminal-based utility to control the volume and settings of your sound card on Linux. We use it to disable the auto-mute function, which is known to cause audio issues with some Realtek sound chips.

   **Command:**
   ```bash
   alsamixer
   ```

### 4. **hda-verb**
   `hda-verb` is a tool used to send specific commands to the audio hardware via the `hda` driver. It helps in fine-tuning the audio driver settings, which can help resolve issues like no sound or mic problems.

   **Commands:**
   ```bash
   sudo hda-verb /dev/snd/hwC0D0 0x20 0x500 0x1b
   sudo hda-verb /dev/snd/hwC0D0 0x20 0x477 0x4a4b
   sudo hda-verb /dev/snd/hwC0D0 0x20 0x500 0xf
   sudo hda-verb /dev/snd/hwC0D0 0x20 0x477 0x74
   ```

---

## FAQ

### 1. **Why should I update my motherboard BIOS?**
   Updating your motherboard BIOS can fix compatibility issues with various hardware, including sound cards. A new BIOS version may have improvements or fixes related to your Realtek sound card.

### 2. **What if `alsamixer` does not detect my sound card?**
   If `alsamixer` doesn't detect your sound card, ensure that `alsa-utils` is properly installed. You can try reinstalling it.
### 3. **What if the guided script does not work?**
   If the guided script does not fix the issue, try following the manual method. The manual method involves more direct control over your system's audio settings, including disabling auto-mute and running `hda-verb` commands.

### 4. **Do I need to run `hda-verb` commands every time I reboot?**
   Yes, if you run them by hand: they are volatile and reset on restart. The guided script installs a small systemd service that re-sends them at every boot and after wake-up, so you do not have to.

### 5. **Can I use this fix on any Linux distribution?**
   On most distributions that use ALSA (Ubuntu, Fedora, Arch and others). The script installs missing tools on Arch, Debian/Ubuntu, Fedora, openSUSE, Gentoo, Alpine and Void. On SteamOS, Fedora Atomic and NixOS it explains what to install first, because their system is read-only or declarative.

---

## Conclusion

If the guided script doesn't work for you, follow the manual steps to resolve the issue. By disabling auto-mute and running `hda-verb` commands, you should be able to fix the Realtek audio driver issue on Linux.

---
