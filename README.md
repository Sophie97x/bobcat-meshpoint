# Bobcat 300 → Meshpoint

A setup wizard for turning a retired **Bobcat Miner 300** into a
[Meshpoint](https://github.com/KMX415/meshpoint) — a Meshtastic base station with an
8-channel SX1302 concentrator, a browser dashboard, and native TX/RX.

**[→ Open the wizard](https://sophie97x.github.io/bobcat-meshpoint/)**

It runs entirely in your browser. Pick your country, computer and model, and it
generates every command you need. Nothing to install, no dependencies, no server —
the whole thing is one HTML file that works offline.

---

## Why

Helium's IoT network didn't pan out, so Bobcat 300s are all over eBay for £15–40.
Inside each one is a Rockchip RK3566, 64 GB of eMMC, and an SX1302 concentrator —
the same class of radio that costs more than the whole miner if you buy it new.

Meshpoint supports the Bobcat, but not as a plug-and-play target. It's not a
Raspberry Pi, so nothing auto-detects: you need kernel package holds, a manual SPI
overlay, a hand-written `local.yaml`, and a systemd drop-in that bridges the
Bobcat's GPIO numbering to what Meshpoint expects. The
[official guide](https://github.com/KMX415/meshpoint/blob/main/docs/BOBCAT-300.md)
covers all of it, but it's a lot to get right by hand and easy to get subtly wrong.

This wizard generates the lot, correct for your specific setup.

---

## What it does

**Works out your legal transmit power.** The UK and EU limit *e.r.p.* — radiated
power, which includes antenna gain — while the FCC limits *conducted* power with a
6 dBi allowance. Genuinely different formulas, so the same 8 dBi antenna gives you
21 dBm in London and 27 dBm in New York. The wizard does the arithmetic and shows
its working.

**Fixes the duty-cycle default.** Meshpoint auto-derives duty cycle from the region
and picks 1% for `EU_868`. That's the correct figure for the 868.0–868.6 MHz
sub-band, but Meshtastic's EU868 default sits at 869.525 MHz, where
[Ofcom IR 2030](https://www.ofcom.org.uk/siteassets/resources/documents/spectrum/interface-requirements/ir-2030.pdf?v=415470)
and [CEPT ERC 70-03](https://docdb.cept.org/download/4512) both permit **10%**.
Left alone you'd run at a tenth of your lawful airtime with nothing indicating
anything was wrong. The generated config sets it explicitly — and deliberately
never pins `radio.frequency_mhz`, because that override is only correct at the
region default.

**Guesses what it can.** Country from your timezone, operating system from your
browser, coordinates from the geolocation API. All visible and overridable.

**Diagnoses a broken build.** Paste one read-only command into the Bobcat, paste
the output back, and it applies 19 checks — kernel pin, SPI bus, GPIO, config,
service state, radio — then tells you which stage to run next.

---

## Supported regions

| Region | Meshpoint region | Limits |
|---|---|---|
| United Kingdom | `EU_868` | 27 dBm e.r.p., 10% duty cycle — Ofcom IR 2030 |
| Europe (EU/EEA) | `EU_868` | 27 dBm e.r.p., 10% duty cycle — CEPT ERC REC 70-03 |
| United States | `US` | 30 dBm conducted, 6 dBi free, no duty cycle — FCC Part 15.247 |
| AU/NZ, India, Korea, Singapore | `ANZ` `IN` `KR` `SG_923` | Band and frequency set correctly; **power limits not verified** |

For the last group the wizard configures the right band but quotes no power
figures and omits them from the generated config. Guessing at limits with legal
consequences seemed worse than saying "check your regulator".

---

## Hardware

| Model | Boot | Status |
|---|---|---|
| **G295** | eMMC flash | Community-validated, TX/RX confirmed |
| **G290** | eMMC flash | Same image and concentrator — expected to work |
| **G285** | SD card | Untested. Reversible, but the GPIO pins are a guess |
| **G280** | — | No Armbian image released yet |

Not to be confused with Nebra Indoor units (Rock Pi 4), which carry an SX1301 and
aren't supported at all.

Buy a unit built for **your** band — Bobcats shipped in region-specific SKUs, and
one built for the wrong band works in software but radiates poorly.

---

## Repo layout

```
index.html          the wizard — self-contained, open it directly
GUIDE.md            the complete manual setup guide, all models, every phase
output/pdf/GUIDE.pdf  printable version of the same
scripts/            optional shell automation (superseded by the wizard)
  meshpoint-uk-setup.sh    resumable installer, runs on the Bobcat
  meshpoint-doctor.sh      diagnostics with a fix attached to each check
  flash-sd.sh              SD card writer with guardrails (macOS)
  find-bobcat.sh           LAN discovery + remote install (macOS/Linux)
```

The scripts came first and still work. The wizard replaced them because a web page
needs no download, no `chmod`, and runs on Windows too.

---

## The part that can't be automated

Writing the SD card. Browsers can't write raw disk images to removable media, and
a stock Bobcat runs Helium firmware with no network path to anything else. Someone
has to write a card, put it in, and power-cycle. Everything after that is
copy-paste.

---

## Credits

- [KMX415/meshpoint](https://github.com/KMX415/meshpoint) — the base station software this sets up
- [sicXnull/Bobcat-Armbian](https://github.com/sicXnull/Bobcat-Armbian) — Armbian images for the Bobcat
- The [Meshpoint Discord](https://discord.gg/BnhSeFXVY8), where the Bobcat path was worked out in the first place

Not affiliated with either project.

---

## Licence

MIT — see [LICENSE](LICENSE).

Meshpoint itself is AGPL-3.0. This repo contains none of its code; it generates
commands that install it from source.

---

> RF limits were checked against primary sources in August 2026. Regulations are
> revised — verify against your own regulator before a permanent or high-power
> install. Nothing here is legal advice.
