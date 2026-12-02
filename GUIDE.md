# Bobcat Miner 300 → Meshpoint: Complete Setup Guide

**Goal:** Turn a retired Bobcat Miner 300 into a Meshpoint — an EU868 Meshtastic base station with an 8-channel SX1302 concentrator, browser dashboard, and native TX/RX. Optionally reports upstream to [Meshradar](https://meshradar.io).

**Region:** EU868 — required. UK operation under Ofcom IR 2030; this is a legal constraint, not a preference.
**Covers:** G280, G285, G290, G295 — pick your branch in Phase 1 once the unit arrives.

---

## How to use this guide

Everything except **Phase 1** is the same regardless of model. Phase 1 has four self-contained branches — read only the one matching your unit, then rejoin the common path at Phase 2.

**Before you buy**, read the buying guide below. Two decisions (model and RF band) are much cheaper to get right at purchase than to work around later.

> **Reality check.** This is not plug-and-play. The Bobcat is a Rockchip RK3566, not a Raspberry Pi, so Meshpoint can't auto-detect it. Expect manual `local.yaml` edits, a systemd drop-in, and kernel package holds. Budget an evening.

---

## The scripted path

**Start here: open `index.html`.** Double-click it — it runs in your browser, works offline, and nothing you type leaves the page. Pick your model, enter your antenna gain and coordinates, and it generates the exact commands to paste. It also computes your legal TX power live, keeps a progress checklist, and can diagnose a broken build.

Four scripts in `scripts/` do the actual work. **Read this section before using them** — one part genuinely can't be automated.

| Script | Runs on | Does |
|---|---|---|
| `flash-sd.sh` | your Mac | Downloads the right image for your model, refuses internal disks, writes the SD card |
| `find-bobcat.sh` | your Mac | Finds the Bobcat on your LAN, pushes and runs the setup script over SSH |
| `meshpoint-uk-setup.sh` | the Bobcat | **Phases 2–7 in one command**, resuming itself across two reboots |
| `meshpoint-doctor.sh` | the Bobcat | Checks every known failure mode, attaches a specific fix to each. Read-only — safe to run any time |

Typical run:

```bash
# 1. Write the card (then physically insert it and power-cycle the Bobcat)
./scripts/flash-sd.sh --model G295

# 2. Once Armbian is booted, find it and set everything up
./scripts/find-bobcat.sh --setup \
    --api-key YOUR_MESHRADAR_KEY \
    --lat 51.5074 --lon -0.1278 \
    --antenna-dbi 3 \
    --name "My Meshpoint"
```

### What the setup script does for you

Model detection, kernel holds with **auto-detected package names** (which solves the G285 unknown in Appendix A), the SPI overlay, the Meshpoint install with `apt-get upgrade` neutralised, the full `local.yaml` including UK-legal TX power computed from your antenna gain, the systemd drop-in, and a chip-version check at the end. It backs up every file it touches and logs to `/var/log/meshpoint-uk-setup.log`.

Useful flags: `--dry-run` (change nothing, show the plan), `--status`, `--reset`, `--enable-tx`, `--offline`, and `--reset-gpio` / `--pa-gpio` / `--spi-path` for the G285 overrides.

### What it cannot do

**Flashing Armbian is physical and unavoidable.** A stock Bobcat runs Helium firmware; there's no network or USB path from that to Meshpoint. Someone has to write an SD card, put it in the unit, and power-cycle it. On G290/G295 the eMMC flash then takes up to 10 minutes with the power left alone.

So `find-bobcat.sh` only finds a Bobcat **already running Armbian**. If it reports nothing found, the overwhelmingly likely reason is that step 1 hasn't happened yet.

**The script also needs a Meshradar API key**, even if you plan to run offline — Meshpoint won't start without `upstream.auth_token` present in the config. Free key at [meshradar.io](https://meshradar.io); add `--offline` to set `upstream.enabled: false` afterwards.

### When something goes wrong

Run the doctor. It checks the host, the kernel pin, SPI, GPIO, the install, your config, the drop-in, the service, and the radio — and prints a specific remedy for anything that isn't right.

```bash
sudo ./meshpoint-doctor.sh
```

For a guided version, run it with `--json` and paste the output into section 5 of the wizard. It renders the results sorted worst-first with the fix attached to each one.

```bash
sudo ./meshpoint-doctor.sh --json
```

Among other things it catches the duty-cycle trap described in Phase 8, an SPI path in `local.yaml` that doesn't exist, kernel packages that silently failed to hold, a `local.yaml` that no longer parses, and the specific combination of a pinned frequency with a 10% duty cycle — which would put you outside IR 2030.

### On "does it work every time"

No installer works 100% of the time, and I'd rather be straight about where this one can fail than imply otherwise:

- **G285 GPIO pins are unknown.** The script auto-detects the U-Boot package name and the SPI bus, which covers two of the three unknowns in Appendix A. The reset and PA pins it cannot detect — it uses G295 values and tells you when they're a guess.
- **Hardware faults are hardware faults.** A latched SX1302, a damaged front end from transmitting without an antenna, or a dying SD card will not be fixed by software.
- **Upstream changes.** The script is pinned to Meshpoint's config schema as of v0.7.7. If the project renames a key, the config it writes could drift.

What the script does guarantee: it backs up every file before touching it, it validates arguments before doing anything irreversible, it fails loudly with the stage name and a resume command rather than leaving you at a dead prompt, and every stage is re-runnable.

> Everything the scripts do is documented in the phases below. If a step fails, the manual instructions are the fallback — and worth reading first anyway, so you know what's being changed on your device.

---

## Buying guide — read before you purchase

Used Bobcat 300s run roughly **$15–40**. What you pay matters less than what you get.

### Confidence by model

| Model | Boot method | Flashing documented | Meshpoint documented | Reversible | Verdict |
|---|---|---|---|---|---|
| **G295** | eMMC flasher | Yes | **Validated** — TX/RX confirmed | No | **Buy this one** |
| **G290** | eMMC flasher (same image) | Yes | Expected to match G295 | No | Solid second choice |
| **G285** | SD card only | Yes | **Untested** — you'd be first | Yes | Only if you like tinkering |
| **G280** | — | Image not released | No | — | **Don't buy yet** |

The G295 is the one the community actually got working end to end. The G290 uses the identical flasher image and the same SX1302, so the path should carry over. The G285 is a different animal — see the [G285 appendix](#appendix-a-g285-unknowns).

### Buy an 868 MHz unit — not a nice-to-have

You're operating in the UK, so the radio must run in the 863–870 MHz band under Ofcom IR 2030. Buy hardware built for it.

Bobcat 300s shipped in region-specific SKUs. The SX1250 RF front end, filtering, and bundled antenna are all tuned per band. **Ask the seller for a photo of the bottom label and confirm an 868/EU marking before paying.** UK-sourced units are usually 868, but plenty of US 915 stock has drifted onto eBay.

**If you end up with a 915 MHz unit:** the SX1302 can be *configured* to 868 in software, and transmitting at 868 within Ofcom limits is what keeps you legal — but a front end matched for 902–928 MHz will radiate poorly at 868 and its out-of-band emission behaviour isn't something you can assume meets UK requirements. Treat it as the wrong hardware rather than a fixable inconvenience. At $15–40 a unit, buying the right one is cheaper than working around the wrong one.

### Avoid lookalikes

**Nebra Indoor** units (Rock Pi 4) carry an **SX1301** concentrator, which is not supported — different HAL entirely. Confirm the listing is genuinely a Bobcat Miner 300.

### What should be in the box

- [ ] The miner itself
- [ ] Power supply (check it's included — replacements are annoying)
- [ ] Antenna (band-matched, ideally)

---

## Phase 0 — Pre-flight (all models)

### 0.1 Confirm the model

Read the label on the bottom. This decides your Phase 1 branch. If the label is missing or unreadable, you can also check after first boot — but you need the model *before* flashing, so it's worth asking the seller.

### 0.2 Gather hardware

- [ ] Bobcat Miner 300 + power supply
- [ ] **microSD card** — 8 GB+ for G290/G295 (temporary, used to flash). For **G285 the card stays in permanently**, so use a 32 GB+ endurance card (SanDisk High Endurance / Samsung Pro Endurance) — it'll be written to 24/7.
- [ ] **868 MHz LoRa antenna** — attach before any power
- [ ] Ethernet cable (simplest first boot) or Wi-Fi credentials
- [ ] Computer with Balena Etcher or `dd`
- [ ] Optional: powered USB hub + Heltec V3/V4 for a MeshCore companion later

> **Warning:** **Never power on without the antenna attached.** Transmitting into an open port damages the radio. RX-only without an antenna is safe but pointless.

### 0.3 Decide on Meshradar

Meshpoint runs fully standalone. The Meshradar cloud uplink is optional — it aggregates your traffic into a fleet/city-wide view. If you want it, grab a free API key at [meshradar.io](https://meshradar.io) before the setup wizard so you can paste it straight in.

### 0.4 Note your network setup

You'll need the device's IP address throughout. Ethernet + DHCP is the path of least resistance for the build; move to Wi-Fi afterwards if you need to.

---

## Phase 1 — Flash Armbian (pick your branch)

Source for all branches: [sicXnull/Bobcat-Armbian](https://github.com/sicXnull/Bobcat-Armbian) — v26.02 rolling, kernel 6.18.4-current-rockchip64. Use the [1.0 release assets](https://github.com/sicXnull/Bobcat-Armbian/releases/tag/1.0).

---

### Branch A: G295 (validated path)

**Image:** `Bobcat29X_EMMC_Flasher.img.xz`
**SHA-256:** `f797aaff9406e8db66a5c49075ac569e070a2ddc25b84de38b6995d621b56889`

Before writing the card, compare this digest with `shasum -a 256 Bobcat29X_EMMC_Flasher.img.xz` on macOS, `sha256sum Bobcat29X_EMMC_Flasher.img.xz` on Linux, or PowerShell’s `Get-FileHash -Algorithm SHA256 Bobcat29X_EMMC_Flasher.img.xz` on Windows. Stop if it differs.

**What happens:** the SD card boots a flasher that writes Armbian to internal eMMC. **This overwrites the stock Helium firmware permanently.** Keep a backup image if you ever want vendor software back.

#### Step 1. Write the flasher image to SD

**macOS:**

```bash
xz -d Bobcat29X_EMMC_Flasher.img.xz
diskutil list                           # find your card — get this right
diskutil unmountDisk /dev/diskX
sudo dd if=Bobcat29X_EMMC_Flasher.img of=/dev/rdiskX bs=4m
diskutil eject /dev/diskX
```

**Linux:**

```bash
xz -d Bobcat29X_EMMC_Flasher.img.xz
sudo dd if=Bobcat29X_EMMC_Flasher.img of=/dev/sdX bs=4M status=progress conv=fsync
sync
```

**Windows:** Balena Etcher — select image, select card, Flash.

> `dd` will cheerfully overwrite the wrong disk. Verify `diskX` / `sdX` twice.

#### Step 2. Flash the eMMC

1. Power off the Bobcat
2. Insert the SD card
3. Power on — flashing starts automatically
4. **Wait up to 10 minutes.** Do not cut power.
5. The LED starts flashing when complete
6. Power off, **remove the SD card**, power on again

The unit now boots from internal eMMC. First boot may take several minutes.

→ **Continue to [Phase 1.9](#19-first-login-all-models)**

---

### Branch B: G290 (same image, expected to match)

Identical to Branch A in every respect — the G290 and G295 share the `Bobcat29X_EMMC_Flasher.img.xz` image and the same SX1302 concentrator.

Follow **[Branch A](#branch-a-g295-validated-path)** exactly.

**What's different:** nothing in the flashing process. The uncertainty is downstream — the Meshpoint SPI/GPIO configuration in Phases 3–6 was validated on a G295. Same SoC and same concentrator means it's expected to carry over, but you're slightly ahead of the documentation. If something doesn't line up, the [G285 appendix](#appendix-a-g285-unknowns) diagnostics apply to you too.

→ **Continue to [Phase 1.9](#19-first-login-all-models)**

---

### Branch C: G285 (SD boot, reversible, unvalidated)

**Image:** `BobcatArmbian285.img.xz`
**SHA-256:** `a75f1ca460f982ad435aa7fd8d94cb24192a64bdf855fc5610a0eb9f82195270`

Before writing the card, compare this digest with `shasum -a 256 BobcatArmbian285.img.xz` on macOS, `sha256sum BobcatArmbian285.img.xz` on Linux, or PowerShell’s `Get-FileHash -Algorithm SHA256 BobcatArmbian285.img.xz` on Windows. Stop if it differs.

**What happens:** the G285 boots and runs **entirely from the SD card**. Nothing is written to internal eMMC — pull the card and you're back to stock. That's a genuinely nice property for experimenting.

**The catch:** nobody has confirmed Meshpoint works on a G285. The flashing is documented; everything from Phase 2 onward is inferred from the G295. Read [Appendix A](#appendix-a-g285-unknowns) before starting.

#### Step 1. Write the image to SD

Use an endurance-grade card — it's the permanent boot device, written to continuously.

**macOS:**

```bash
xz -d BobcatArmbian285.img.xz
diskutil list
diskutil unmountDisk /dev/diskX
sudo dd if=BobcatArmbian285.img of=/dev/rdiskX bs=4m
diskutil eject /dev/diskX
```

**Linux:**

```bash
xz -d BobcatArmbian285.img.xz
sudo dd if=BobcatArmbian285.img of=/dev/sdX bs=4M status=progress conv=fsync
sync
```

**Windows:** Balena Etcher.

#### Step 2. Boot

1. Power off the Bobcat
2. Insert the SD card — **it stays in permanently**
3. Power on — boots directly from the card

No eMMC flashing, no waiting process, fully reversible.

→ **Continue to [Phase 1.9](#19-first-login-all-models)**, then read [Appendix A](#appendix-a-g285-unknowns) before Phase 2.

---

### Branch D: G280 (not possible yet)

The Bobcat-Armbian project lists the G280 image as **"Coming soon."** There is no released image, so there is no path to Meshpoint on this model today.

**If you already own one:** watch the [releases page](https://github.com/sicXnull/Bobcat-Armbian/releases) and the [Meshpoint Discord](https://discord.gg/BnhSeFXVY8). Nothing else to do.

**If you're shopping:** don't buy a G280 for this project. Spend the same money on a G295.

---

### 1.9 First login (all models)

Console or SSH:

```
Username: root
Password: 1234
```

You'll be prompted to change the root password and create a user. Do both — this box will be on your network permanently.

Note the IP address; you'll need it throughout.

**Checkpoint:** You can SSH in, and `uname -a` shows an aarch64 rockchip64 kernel.

---

## Phase 2 — Lock the kernel (all models)

Bobcat hardware isn't mainlined in Armbian. A kernel or U-Boot upgrade can break both boot and the SPI overlays. Do this **immediately** after first boot, before installing anything.

```bash
sudo apt-mark hold linux-image-current-rockchip64 \
  linux-dtb-current-rockchip64 \
  linux-u-boot-bobcat-29x-current
```

Verify:

```bash
apt-mark showhold
```

> **G285 note:** the `-29x-` in that U-Boot package name refers to the 29x series (G290/G295). Your unit may ship a differently-named U-Boot package. Check what's actually installed before assuming:
>
> ```bash
> dpkg -l | grep -E "u-boot|linux-image|linux-dtb"
> ```
>
> Hold whatever the real package names are. A hold on a non-existent package silently does nothing — which is exactly the failure you don't want to discover after an upgrade bricks boot.

> **Warning:** These holds work for `apt upgrade`. They may **not** hold through `apt full-upgrade` — avoid `full-upgrade` on this box entirely.

**Checkpoint:** `apt-mark showhold` lists your kernel, DTB, and U-Boot packages.

---

## Phase 3 — Enable SPI (all models)

The concentrator sits on SPI bus 5, not enabled by default.

```bash
sudo nano /boot/armbianEnv.txt
```

Add:

```
overlays=spi5-m1
```

Reboot:

```bash
sudo reboot
```

Confirm the device nodes appeared:

```bash
ls -l /dev/spidev5.*
```

You want `/dev/spidev5.0` (and possibly `/dev/spidev5.1`).

> **G285 note:** the `spi5-m1` overlay and the bus number are documented from the G295. If `/dev/spidev5.0` doesn't appear on your G285, see [Appendix A](#appendix-a-g285-unknowns) for how to find the right bus.

**Checkpoint:** `/dev/spidev5.0` exists. Nothing downstream works without it — don't proceed past this until it does.

---

## Phase 4 — Install Meshpoint (all models)

Run the **Install and configure** command from the current wizard, or the refreshed
`scripts/meshpoint-uk-setup.sh` setup helper. They use a pinned upstream revision and
install a validated, root-owned service policy. Running the upstream installer directly
would restore its broader update privileges and can replace the Bobcat kernel.

The dashboard can restart its own service. Run software updates from a trusted
administrator shell using a reviewed installer. Preserve the kernel hold while validating
any candidate kernel on spare hardware.

**Checkpoint:** The installer completes without errors.


---

## Phase 5 — Configure (all models)

### 5.1 Run the wizard

```bash
sudo meshpoint setup
```

Answer:

- **Region: EU868** — correct setting for the UK; see [Phase 8](#phase-8-eu868-in-the-uk-ofcom)
- Node long name / short name
- Location — enter coordinates manually (right-click a spot in Google Maps to copy decimal format)
- Meshradar API key, if using

**The wizard will probably fail to detect the concentrator. That's expected** — the SPI path isn't wired up yet. **Do not start the service** at the end.

### 5.2 Point capture at the Bobcat's SPI bus

```bash
sudo nano /opt/meshpoint/config/local.yaml
```

```yaml
capture:
  sources:
    - concentrator
  concentrator:
    board: "sx1302"
    spi_path: "/dev/spidev5.0"
    reset_pin: 149
```

### 5.3 Permissions

```bash
sudo chown meshpoint:meshpoint /opt/meshpoint/config/local.yaml
sudo chmod 0600 /opt/meshpoint/config/local.yaml
sudo usermod -aG dialout meshpoint
```

The installer keeps the configuration directory root-owned while allowing Meshpoint
to update `local.yaml`.

**Checkpoint:** `local.yaml` has the SPI path and reset pin above; region reads EU868.

---

## Phase 6 — The systemd drop-in (all models)

The heart of the Bobcat port. Meshpoint assumes `/dev/spidev0.0` and Pi-style GPIO numbering, so every service start has to prepare the bus first.

```bash
sudo systemctl edit meshpoint
```

Paste **above** the line reading `### Lines below this comment will be discarded`:

```ini
[Service]
ExecStartPre=

ExecStartPre=+/bin/sh -c '[ ! -e /dev/spidev0.0 ] && ln -sf /dev/spidev5.0 /dev/spidev0.0 || true'
ExecStartPre=+/bin/sh -c '[ ! -e /dev/spidev0.1 ] && ln -sf /dev/spidev5.1 /dev/spidev0.1 || true'

ExecStartPre=+/bin/sh -c 'chown root:dialout /dev/spidev5.* && chmod 660 /dev/spidev5.* || true'

ExecStartPre=+/bin/sh -c '[ ! -d /sys/class/gpio/gpio149 ] && echo 149 > /sys/class/gpio/export || true'
ExecStartPre=+/bin/sh -c '[ ! -d /sys/class/gpio/gpio147 ] && echo 147 > /sys/class/gpio/export || true'
ExecStartPre=+/bin/sleep 0.2

ExecStartPre=+/bin/sh -c 'echo out > /sys/class/gpio/gpio149/direction'
ExecStartPre=+/bin/sh -c 'echo out > /sys/class/gpio/gpio147/direction'

ExecStartPre=+/bin/sh -c 'echo 1 > /sys/class/gpio/gpio147/value'
ExecStartPre=+/bin/sh -c 'echo 0 > /sys/class/gpio/gpio149/value'
ExecStartPre=+/bin/sleep 0.3
ExecStartPre=+/bin/sh -c 'echo 1 > /sys/class/gpio/gpio149/value'
ExecStartPre=+/bin/sleep 0.3
ExecStartPre=+/bin/sh -c 'echo 0 > /sys/class/gpio/gpio149/value'

ExecStartPre=+/bin/sleep 1.5
```

**What each part does:**

| Line group | Purpose |
|---|---|
| Empty `ExecStartPre=` | Clears the inherited Pi-oriented pre-start commands |
| `ln -sf` lines | Symlink `spidev5.x` → the `spidev0.x` paths Meshpoint expects |
| `chown` / `chmod` | Give the `meshpoint` user access to the SPI device |
| GPIO **147** | Enables the TX amplifier rail |
| GPIO **149** | Concentrator reset line — the pulse sequence resets the SX1302 |
| `sleep` lines | Timing margin; the chip needs settling time |

Save, exit, reboot:

```bash
sudo reboot
```

**Checkpoint:** Service starts with no permission errors in the journal.

---

## Phase 7 — Verify (all models)

### 7.1 Watch the logs

```bash
journalctl -u meshpoint -f
```

Look for:

- **Chip version `0x10`** — the SX1302 answering. `0x00` means it isn't responding.
- **`lgw_start()` success**
- **RX lines** as packets arrive

### 7.2 Open the dashboard

`http://<device-ip>:8080` → complete `/setup` to set an admin password (8 characters minimum). All access after that requires sign-in.

Forgot it later: `sudo meshpoint reset-password` over SSH.

### 7.3 Enable TX

On the **Radio** tab, toggle TX on if you want to send. Confirm region shows **EU868**.

### 7.4 Bench test

Send a message from the dashboard to a nearby Meshtastic node and confirm arrival. Send one back and watch it hit the packet feed.

**Checkpoint:** Chip version `0x10`, dashboard reachable, round-trip message with a real node.

---

## Phase 8 — EU868 in the UK (Ofcom)

Set **Region: EU868** and leave it there. Meshtastic has no separate UK region — the 863–870 MHz band stayed harmonised after Brexit, and EU868 is the correct setting for UK operation under [Ofcom IR 2030](https://www.ofcom.org.uk/siteassets/resources/documents/spectrum/interface-requirements/ir-2030.pdf?v=415470).

### What you're allowed

Meshtastic EU868 defaults to **slot 1, centre 869.525 MHz**, which sits in the **869.4–869.65 MHz** sub-band. That sub-band is the generous one:

| | Limit |
|---|---|
| Max power | **500 mW e.r.p.** (= 27 dBm e.r.p.) |
| Duty cycle | **≤ 10%**, hourly |

The 10% duty cycle is the alternative to implementing Listen Before Talk / Adaptive Frequency Agility. Meshtastic doesn't provide certified LBT, so **the duty cycle limit is the one that applies to you.** Meshtastic enforces it on a rolling 1-hour basis, recalculated every minute, and stops transmitting when you hit it.

> **This corrects a common assumption.** The oft-quoted "14 dBm / 1% duty cycle" figure is real, but it belongs to the **868.0–868.6 MHz** sub-band. It does not apply to the 869.4–869.65 slot Meshtastic actually uses. You have considerably more headroom than that — 27 dBm e.r.p. and 10%.

### Meshpoint's default duty cycle is stricter than the law requires

Meshpoint auto-derives `transmit.max_duty_cycle_percent` from your region, and for `EU_868` it picks **1%**. That's a defensible conservative default — the wider 863–870 MHz band does contain 1% sub-bands — but at the EU868 default frequency of 869.525 MHz, Ofcom permits **10%**. Left alone, you'd run at a tenth of your lawful airtime.

Set it explicitly in `local.yaml`:

```yaml
transmit:
  max_duty_cycle_percent: 10.0
```

**The condition attached to that:** it's only correct while you stay on the region default frequency. `radio.frequency_mhz` is deliberately left unset — omitting it tunes to 869.525 MHz, inside the 869.4–869.65 sub-band. **If you ever pin `frequency_mhz` to something in 868.0–868.6, remove the 10% override**, because 1% is the correct figure there. The setup script sets this override and never pins a frequency, for exactly this reason.

### Setting TX power correctly — e.r.p., not conducted power

This is where the limit is easiest to breach by accident. The TX power number in the dashboard is **conducted power at the antenna port**. The legal limit is **e.r.p.**, which includes your antenna gain. A high-gain rooftop antenna can put you over the limit while the dashboard still reads 27 dBm.

e.r.p. is referenced to a dipole, so subtract 2.15 from any dBi figure to get dBd:

```
e.r.p. (dBm) = conducted TX (dBm) + antenna gain (dBd) − cable loss (dB)
             = conducted TX (dBm) + (antenna dBi − 2.15) − cable loss (dB)
```

Working backwards from the 27 dBm e.r.p. ceiling, assuming negligible cable loss (rounded down, the safe direction):

| Antenna gain | In dBd | Max conducted TX to stay ≤ 27 dBm e.r.p. |
|---|---|---|
| 3 dBi (typical bundled) | 0.85 | 26 dBm |
| 5 dBi | 2.85 | 24 dBm |
| 6 dBi | 3.85 | 23 dBm |
| 8 dBi | 5.85 | 21 dBm |
| 10 dBi | 7.85 | 19 dBm |
| 12 dBi | 9.85 | 17 dBm |

Cable loss works in your favour — every dB lost in feedline is a dB you can add back at the radio. With 30 m of LMR-400 and an 8 dBi antenna you could run a couple of dB higher than the table shows.

**Set this deliberately.** The concentrator will happily transmit at 27 dBm conducted, which with an 8 dBi antenna puts you roughly 6 dB over the limit.

### A note on amateur licences

868 MHz is not a UK amateur allocation, so a foundation/intermediate/full licence grants no additional power or duty cycle privileges here. These IR 2030 licence-exempt limits apply regardless.

### Antenna selection

| Use case | Recommended |
|---|---|
| Indoor / window | 3–5 dBi omni (bundled is fine) |
| Rooftop / pole, line of sight to neighbourhood | 6–8 dBi omni — sweet spot for most urban sites |
| Rooftop / tower, distant horizon | 10–12 dBi omni (flatter pattern, loses very-close low-elevation nodes) |
| Feedline over ~10 m | LMR-400 — cheap RG-58 loss dominates the link budget |

Remember the gain/power trade-off above: a 12 dBi antenna doesn't get you more total radiated power, it reshapes where that power goes.

### Duty cycle and smart relay

If you enable smart relay later, relay traffic shares the 10% duty cycle budget with your own messaging. Meshpoint is designed so relay can never crowd out user TX, but on a busy mesh you may find yourself duty-cycle limited sooner than expected.

**Read before tuning:** [Radio Config Explained](https://github.com/KMX415/meshpoint/blob/main/docs/RADIO-CONFIG-EXPLAINED.md).

> Figures above are from Ofcom IR 2030 and Meshtastic's published EU868 defaults as of July 2026. IR 2030 is revised periodically — check the current edition before a permanent or high-power install. I'm not a regulatory authority; if you're mounting something on a roof, the source documents are the ones that count.

---

## Phase 9 — Optional extras

### MeshCore USB companion

MeshCore uses 62.5 kHz bandwidth in most regions. The SX1302 **cannot tune below 125 kHz** — a hardware limit of the baseband, not a config gap — so MeshCore packets are physically invisible to the concentrator. A single-channel SX1262 USB radio handles them instead.

**On the Bobcat:** the front micro-USB is primarily for flashing, and native OTG did **not** enumerate as host on the G295. A **powered USB hub** with a self-powered companion radio (e.g. a T-Deck) has been reported working.

Flash the radio with the `companion_radio_usb` variant from [flasher.meshcore.co.uk](https://flasher.meshcore.co.uk/) before plugging it in.

> **Enumeration gotcha:** with MeshCore firmware a Heltec V4 appears as the *named* device (`303a:0002`); with Meshtastic firmware it appears as a *generic* JTAG/serial unit (`303a:1001`). That's the opposite of what most people assume. With both attached, pin the port explicitly:
>
> ```yaml
> capture:
>   meshcore_usb:
>     auto_detect: false
>     serial_port: "/dev/ttyACM0"
> ```

### Smart relay (experimental)

Re-broadcasts captured packets through the same SX1302, preserving original sender attribution — only the hop counter decrements. Set `relay.enabled: true` in `local.yaml`. See [Configuration → Smart Relay](https://github.com/KMX415/meshpoint/blob/main/docs/CONFIGURATION.md#smart-relay).

### MQTT / Home Assistant

Publish to community MQTT brokers and Home Assistant with auto-discovery. See the [Home Assistant cookbook](https://github.com/KMX415/meshpoint/blob/main/docs/HOME-ASSISTANT-COOKBOOK.md).

---

## Upgrades

Back up the configuration and data, then run **Install and configure** from the updated
wizard or rerun the current setup helper. Use the current instructions for the service
drop-in. Restart only after the installer has succeeded and a maintenance window is
available. Use a supported kernel and bootloader tested for the specific board and SPI
configuration before changing the package holds.


---

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| **Chip version `0x00`** | SPI overlay, symlinks, or GPIO reset sequence wrong | Recheck `armbianEnv.txt`, the systemd drop-in, and that kernel packages are still held. Power-cycle **with the antenna connected**. |
| **Permission denied on `/dev/spidev5.0`** | User or device permissions | Confirm `meshpoint` is in `dialout` and the `chmod 660` `ExecStartPre` lines actually run |
| **Service fails after an apt upgrade** | Kernel drift | Reflash / restore Bobcat-Armbian, re-apply `apt-mark hold`, keep `apt-get upgrade` commented out |
| **No packets** | Antenna or frequency | Verify antenna connected and region is EU868. Check logs for `lgw_receive returned N packet(s)` |
| **Upstream 401** | Bad Meshradar API key | Fresh key at meshradar.io, re-run `sudo meshpoint setup` |
| **`/dev/spidev5.0` never appears** | Overlay wrong for your model | G290/G295: recheck `armbianEnv.txt` and holds. G285: see Appendix A |

Deeper reference: [COMMON-ERRORS.md](https://github.com/KMX415/meshpoint/blob/main/docs/COMMON-ERRORS.md) · [TROUBLESHOOTING.md](https://github.com/KMX415/meshpoint/blob/main/docs/TROUBLESHOOTING.md)

**Stuck?** The [Meshpoint Discord](https://discord.gg/BnhSeFXVY8) is where the Bobcat path was worked out in the first place.

---

## Appendix A: G285 unknowns

The G285 flashing process is documented. **Everything after that is not.** Meshpoint's Bobcat guide was written against a G295, and the Hardware Matrix explicitly lists G285 as "not validated." Three specific things may differ. Check each before assuming the G295 values work.

### A.1 U-Boot package name (Phase 2)

The documented hold command names `linux-u-boot-bobcat-29x-current` — the 29x series. Your G285 may ship something else, and holding a package that doesn't exist fails silently.

```bash
dpkg -l | grep -E "u-boot|linux-image|linux-dtb"
```

Hold the real names. Confirm with `apt-mark showhold` that all three actually took.

### A.2 SPI bus number (Phase 3)

If `/dev/spidev5.0` doesn't appear after adding `overlays=spi5-m1` and rebooting, find what did:

```bash
ls -l /dev/spidev*                       # what buses exist now
ls /boot/dtb/rockchip/overlay/ | grep spi   # what overlays are available
dmesg | grep -i spi                      # what the kernel bound at boot
```

If a different bus appears (say `spidev1.0`), use that path in `local.yaml` **and** update the symlink targets in the systemd drop-in to match.

### A.3 GPIO numbers (Phase 6)

GPIO **149** (concentrator reset) and **147** (TX amplifier rail) are G295 values. If the concentrator reports chip version `0x00` with everything else correct, the reset line is the prime suspect.

```bash
cat /sys/kernel/debug/gpio                # full GPIO map (needs root)
gpioinfo                                  # if libgpiod is installed
```

There's no shortcut here — identifying the right pins on undocumented hardware means cross-referencing the GPIO map against the RK3566 pin layout. This is the step most likely to end the G285 attempt.

### A.4 If it works — please report it

The G285 being unvalidated is just an absence of data. If you get it running, post the details (u-boot package, SPI bus, GPIO numbers) to the [Meshpoint Discord](https://discord.gg/BnhSeFXVY8) or open a [GitHub issue](https://github.com/KMX415/meshpoint/issues). You'd be the person who validates it for everyone else.

### A.5 If it doesn't

Pull the SD card and the unit is back to stock — you've lost nothing but time. That reversibility is the G285's one real advantage over the G290/G295.

---

## Known limits on this hardware

| Area | Status |
|---|---|
| Meshtastic concentrator TX/RX | Validated on G295 (bench / limited RF environment) |
| G290 | Flashing documented; Meshpoint path expected to match G295 |
| G285 | Flashing documented; Meshpoint path untested |
| G280 | No Armbian image released |
| Long-range / multi-hop soak testing | Thin — more field data welcome |
| MeshCore over onboard USB OTG | Not confirmed; use a powered hub |
| `install.sh` unedited | Not supported — kernel upgrade risk |
| Bluetooth / Meshtastic phone app | Not used; the web dashboard is the interface |

---

## Sources

- [Meshpoint — Bobcat Miner 300 guide](https://github.com/KMX415/meshpoint/blob/main/docs/BOBCAT-300.md)
- [Meshpoint — Hardware Matrix](https://github.com/KMX415/meshpoint/blob/main/docs/HARDWARE-MATRIX.md)
- [Meshpoint — README](https://github.com/KMX415/meshpoint)
- [sicXnull/Bobcat-Armbian](https://github.com/sicXnull/Bobcat-Armbian)
- [Meshradar](https://meshradar.io)

**UK regulatory**

- [Ofcom IR 2030 — UK Interface Requirements, licence-exempt short range devices](https://www.ofcom.org.uk/siteassets/resources/documents/spectrum/interface-requirements/ir-2030.pdf?v=415470)
- [Meshtastic — LoRa configuration (regions, duty cycle, power)](https://meshtastic.org/docs/configuration/radio/lora/)
- [Meshtastic — Initial configuration](https://meshtastic.org/docs/getting-started/initial-config/)

*Guide updated 4 August 2026. Phases 2–9 are documented for G290/G295; see Appendix A for G285 caveats. RF limits per Ofcom IR 2030 for UK operation.*
