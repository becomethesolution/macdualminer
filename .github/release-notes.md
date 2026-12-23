MacDualMiner is a free, open-source **macOS crypto miner** for Apple Silicon Macs (M1–M5). It mines on the CPU and GPU, ranks coins by profit after electricity and switches automatically. [Full guide with screenshots](https://cryptominingonmacs.com/viewtopic.php?t=170).

## What's new in 0.5.13

- **Verus (VRSC) on the CPU.** MacDualMiner now bundles [ccminer](https://github.com/monkins1010/ccminer/tree/ARM), the Verus CPU miner by Monkins1010 (ARM version). It mines both VerusHash 2.2 and the new VerusHash 2.3 (Verus switched on December 4, 2026) and takes no fee. There's no ready-made macOS build of it, so MacDualMiner builds it from source with a small macOS build patch ([the patch](https://github.com/becomethesolution/macdualminer/blob/main/scripts/verus-macos.patch)). The mining code is unchanged. It mines on LuckPool (North America, Europe or Asia, 1% fee). On an M5 Max it measured 49.2 MH/s on all 18 cores (CPU power 10/10, about 89 W above idle), and LuckPool accepted 46 of 47 shares in a 5-minute test; at CPU power 8/10 (14 cores) it measured 43.85 MH/s. You need a Verus address (`R…`, from Verus Desktop or Verus Mobile). Verus is CPU-only: VerusHash is built for CPUs, and on Apple GPUs it runs several times slower than on the CPU. Beta.

- **A second Verus miner to compare.** MacDualMiner also bundles the VerusHash engine of [The Walled Garden Hasher](https://github.com/aelder/walled-garden-hasher) by aelder (GPL-3.0, no fee), a Verus miner written for Apple silicon. Its own program is a full-screen terminal app, so MacDualMiner builds its engine and pool client with a small command-line front end ([the source](https://github.com/becomethesolution/macdualminer/blob/main/scripts/verus-vh22-headless.cpp)); the hashing code is unchanged and the project's self-test runs during the build. Profit Check lists it as "vh22 (Verus)" next to "ccminer (Verus)". Benchmark both and it ranks whichever is faster on your Mac. On an M5 Max it came out about 10% faster: in alternating 80-second runs at 14 threads (CPU power 8/10) vh22 averaged 46.6, 50.3 and 48.9 MH/s against ccminer's 44.2, 45.7 and 42.5 MH/s, and the pools accepted all 74 of its shares. Beta.
- **Verus Farm pool.** A fourth Verus pool, with a 0.3% fee (LuckPool's is 1%) and a 0.01 VRSC minimum payout. It's a small pool: about 1.2 GH/s and 6 blocks a day when checked in late December 2026. Tested with both Verus miners on an M5 Max: it accepted 22 of 22 shares from vh22 and 40 of 41 from ccminer.
- **Benchmark again, per coin.** Each coin in Profit Check now has a small ↻ button next to its hashrate that runs that coin's benchmark again (about 2 minutes). On a coin that shows a reference result from another Mac, it measures your Mac instead.
- **Fixed: ccminer (Verus) could take minutes to show a hashrate.** MacDualMiner waited for every ccminer thread to print its own speed line, and one thread's line can stay away for minutes, so a benchmark could sit at "warming up". If a line is still missing after 20 seconds, the app now uses the total ccminer prints with each share, which counts every thread.
- **Fixed: a miner could start again for a few seconds after its benchmark.** When a single coin's benchmark finished, the app's regular check could restart the miner it had just stopped, until the benchmark's short pause ended.
- **Logs: every engine's tab fits again.** With eight engines the tab bar had become too wide and cut off the first tabs. It now sizes itself, and turns into a pop-up menu when the window is too narrow.
- **Mac mini reference hashrates fixed.** The Mac mini M2 Pro result was filed under the plain M2, so M2 Macs saw a 12-core number and M2 Pro Macs saw none. It's now under M2 Pro, and the Mac mini M4 Pro results (XMRig, ethminer-m1, KawPow) are added. These are only starting estimates until you benchmark your own Mac.

## What's new in 0.5.12

- **Mining efficiency in Profit Check.** Every coin this Mac has benchmarked or mined now shows its efficiency under the hashrate: hashrate per watt the miner adds above the Mac's idle power (for example "2.12 MH/s per W"). That's the number that makes an M1 comparable to an M5, or a MacBook to a Mac Studio. It's only shown for this Mac's own measurements, never for reference results from other Macs.
- **Share your results any time.** "Copy my results" now sits at the bottom of Profit Check whenever this Mac has a benchmark, not only in the one-time banner after the first one. The copied text includes efficiency, and still has no wallet, username or Mac name. Paste it into the [hashrate thread on cryptominingonmacs.com](https://cryptominingonmacs.com/viewtopic.php?t=172) to help build the M1–M5 comparison.

## What's new in 0.5.11

- **Heat: MacDualMiner now eases off instead of stopping.** Until now, when macOS reported Heavy thermal pressure for 20 seconds, all mining paused for at least 3 minutes. On a hot MacBook that meant a minute of mining, three minutes idle, over and over. Now the GPU first steps down to 80% of its power level, then another 20% each minute it stays Heavy, down to 40%. It only pauses if the Mac is still at Heavy at 40% (or if only the CPU is mining). Once the Mac has cooled for 3 minutes it steps back up 20% at a time. The Dashboard shows a note under the GPU while it's eased off, and every step is in the log. The setting is now called "Ease off under heavy thermal pressure" (Settings › Rules).
- **A warning when your charger can't keep up.** If the Mac draws more power while mining than the charger supplies, the Dashboard now says so under Devices, with the charger's wattage, what the Mac is drawing and how much the battery is covering. This usually means a hub, a dock or a low-wattage cable is holding the charger back.
- **Hot runs no longer lower a coin's hashrate in Profit Check.** MacDualMiner already skipped learning hashrates while macOS was throttling, but the minutes right after a thermal pause (pressure back to Normal, chip still slow) were counted. Those could make a coin look slower than it is. Now nothing is learned until the Mac has been cool for 5 minutes. If a coin's number looks low, re-run its benchmark in Profit Check while the Mac is cool. (Profit Check also scales every benchmark to your current GPU and CPU power levels, so at 8/10 a coin shows about 80% of its full-power hashrate.)

## What's new in 0.5.10

- **Fixed: with Optimized Mode on, MacDualMiner's window couldn't be clicked.** Optimized Mode removed the Dock icon right at launch, which also removed the app's menu bar and stopped its windows from taking focus. Now the Dock icon and menus stay while any MacDualMiner window is open, and the app only switches to menu-bar-only once you close its windows. If you're stuck on 0.5.8 or 0.5.9, open Settings from the menu bar icon and turn Optimized Mode off, or just update.
- **Optimized Mode now explains itself before it turns on.** Switching it on shows a short note: the Dock icon and menus disappear once you close the windows, and the Dashboard comes back from the hammer icon in the menu bar (Dashboard button), where Settings is too.

## What's new in 0.5.9

- **Every bundled miner now ships with its license.** XMRig's macOS download has no license file, and neither the ethminer-m1 nor the kawpow-metal license was being copied into the app. The app now includes the GPL-3.0 licenses of XMRig and ethminer-m1 (from the exact versions bundled) and the MIT license kawpow-metal's README states, alongside the ones already there. The build now stops if any engine's license is missing. No changes to mining.

## What's new in 0.5.8

- **Optimized Mode** (Settings › General › Performance). One switch for leaving MacDualMiner mining in the background:
  - It runs from the menu bar only, with no Dock icon. Open the Dashboard or Settings from the menu bar icon.
  - While no MacDualMiner window is on screen, the app checks sensors and its switching rules every 6 seconds instead of every 2–3, so it uses as little of the chip as possible itself. Open a window and it goes back to full-speed updates.

  The miners already run as their own processes, so this is a small gain, not a jump in hashrate. Heat and charger power matter far more on a MacBook.
- **Ergo (ERG) on the GPU.** MacDualMiner now bundles [ErgoMetal](https://github.com/giffeler/ergometal), an open-source (GPL-3.0) Swift + Metal miner for Apple Silicon, and mines Ergo on 2Miners. It uses the author's notarized release unchanged, with its optional donation off. It needs macOS 26.5 or later and at least 16 GB of memory, because Ergo's mining table is about 7 GB and grows every year. At today's ERG price Ergo earns less than Quantus on a Mac GPU, so Profit Check will usually rank it lower; it's there so you can mine it if you want to, and so auto-switching can pick it if the numbers change. You need an Ergo address (`9…`). Beta: on an M5 Max the app finds and sets up ErgoMetal correctly, but it hasn't mined Ergo on a Mac with MacDualMiner yet, so please share your results.
- **Quantus on Kryptex.** Quantus (the best-paying coin for a Mac GPU right now) can now mine on Kryptex with just your Kryptex username, and Kryptex can pay out in Bitcoin or USDT instead of QTC. It sits next to VEIN Pool (paid in QTC) and unMineable (paid in Dogecoin and other coins). If you've entered a Kryptex username and no QTC wallet, MacDualMiner picks the Kryptex pool by itself; the same goes for XELIS. Kryptex doesn't answer the usual pool handshake, so MacDualMiner's Quantus miner now switches to the login style when a pool stays silent for 6 seconds. Tested on an M5 Max: it logged in to Kryptex and the first share was accepted.

## What's new in 0.5.7

- **Starting a miner now picks today's best coin straight away.** With auto-switching on, starting the GPU (or CPU) after the miners had been stopped restarted the coin from the last run and then held it for the 20-minute minimum run time, even when another coin paid more. On an M5 Max the GPU came back on Ravencoin (losing $0.009/day) while Quantus was earning $0.021/day. Now the leftover coin is dropped when you press Start, so Quantus (or whatever Profit Check ranks best) starts right away. The minimum run time still applies once a coin is mining.
- **XELIS on Kryptex tested.** Kryptex accepted 2 of 2 test shares from MacDualMiner's XELIS miner.

## What's new in 0.5.6

Fixes from a 30-minute CPU + GPU test on an M5 Max MacBook Pro:

- **No more restarting every two minutes when the Mac runs hot.** With "Pause under heavy thermal pressure" on, the miners stopped the moment macOS reported Heavy thermal pressure and started again as soon as it dropped back a step, so a hot laptop cycled about every 2 minutes and Ravencoin never got past its DAG to send a share. Now Heavy has to last 20 seconds before mining pauses, mining resumes only after 3 minutes below Heavy, and both are shown in the switch log. Tested on an M5 Max MacBook Pro: with CPU and GPU both at 10/10 it reached Heavy in about 2 minutes, and at 8/10 in about 8, so on a MacBook lower the power sliders (or mine one chip at a time) for uninterrupted mining. [Full test results](https://cryptominingonmacs.com/viewtopic.php?t=175). Pausing on battery likewise waits 15 seconds, so a charger that is briefly overloaded (140 W adapter, 150 W of mining) no longer stops the miners.
- **"Mac power now" no longer freezes.** After the miners stopped it could stay on the last mining figure (150 W) for minutes. A battery-controller reading that hasn't changed at all for 20 seconds is now treated as stale and the SMC reading is used instead, and with no fresh reading the figure is cleared rather than left frozen.

## What's new in 0.5.5

- **Get paid in Dogecoin (or another coin) for GPU mining.** Quantus and EthereumPoW can now go through unMineable, the same way Monero already could: your GPU mines the same coin and unMineable pays you in the coin you pick (Dogecoin, Litecoin, Bitcoin and more), to a wallet such as Trust Wallet. No Quantus or EthereumPoW wallet needed. Turn it on in **Settings › Coins & Wallets › Get paid in another coin**. MacDualMiner's Quantus miner now also speaks unMineable's login-style protocol, detected automatically.
- **XELIS through Kryptex.** XELIS can now mine on Kryptex with your Kryptex username, so it can be auto-converted to Bitcoin instead of needing a XELIS wallet.

## What's new in 0.5.4

- **XELIS (XEL) on the CPU.** MacDualMiner now bundles the official [XELIS miner](https://github.com/xelis-project/xelis-blockchain). Like the Quantus miner, it only worked with your own node, so MacDualMiner adds pool mining to it ([the patch](https://github.com/becomethesolution/macdualminer/blob/main/scripts/xelis-pool.patch)) and mines on VEIN Pool. On an M5 Max it does about 9 KH/s on 18 cores, and VEIN accepted all 15 of 15 test shares. Right now XELIS earns less than Monero on the same CPU and trades thinly, so Profit Check will usually keep Monero; pick XELIS yourself if you want it. You need a XELIS wallet address (`xel:…`). Beta.
- **Salvium (SAL) on the CPU** through XMRig on VEIN Pool (about 7 kH/s on an M5 Max; VEIN accepted 7 of 7 test shares). You need a Salvium Carrot address (`SC1…`). Salvium isn't on WhatToMine, so Profit Check uses VEIN Pool's network numbers and the CoinGecko price, the same way as Quantus. Beta.

## What's new in 0.5.3

- **Quantus (QTC) on the GPU.** MacDualMiner now bundles the official [Quantus miner](https://github.com/Quantus-Network/quantus-miner), which mines on the GPU through Metal. The official miner only worked with your own Quantus node, so MacDualMiner adds pool mining to it ([the patch](https://github.com/becomethesolution/macdualminer/blob/main/scripts/quantus-pool.patch)) and mines on VEIN Pool. On an M5 Max it does about 108 MH/s with the GPU alone, and VEIN accepted all 307 of 307 test shares. Profit Check ranks Quantus with live network numbers from VEIN Pool and the price from CoinGecko (Quantus isn't on WhatToMine). You need a Quantus wallet (`qz…` address, from the Quantus app). Payouts start at 0.01 QTC, and VEIN is a small pool, so they can be days apart. Marked beta while more Macs try it.
- **Pools set up for Neoxa, Neurai and OctaSpace.** These coins were in Profit Check but needed a pool added by hand. Now: Neoxa on VEIN Pool, Neurai on Kryptex and OctaSpace on Kryptex. Ravencoin also gets Kryptex as a second pool.

## What's new in 0.5.2

Fixes from testing GPU mining on a hot MacBook Pro ([full write-up](https://cryptominingonmacs.com/viewtopic.php?t=174)):

- **More live stats in Power & Thermals.** While the Mac runs you now see:
  - **Charger**: the wattage your charger negotiated with the Mac. If a 140 W charger only gets 94 W (a USB-C hub or an ordinary USB-C cable), it says so and links to [how to fix it](https://cryptominingonmacs.com/viewtopic.php?t=173).
  - **Battery covering**: how many watts the battery is adding when the Mac uses more than the charger supplies.
  - **Fans**: each fan's speed.
  - **GPU busy** and clock speed, and **GPU power**, read the same way as `powermetrics` but without a password.
  - **GPU memory**: in use, out of what macOS lets the GPU use (marked "raised" if you changed `iogpu.wired_limit_mb`).
- **Darker sliders and bars.** The CPU and GPU power sliders, pool payout bars and benchmark progress are easier to read in Light mode.
- **Real thermal pressure.** Power & Thermals now shows macOS's own thermal pressure level (Normal, Moderate, Heavy), the same one `sudo powermetrics --samplers thermal` reports. Before, the app could say "Fair" while macOS was at Heavy and holding the GPU at a quarter of its clock. When it reaches Heavy while mining, the Dashboard says the chip is being slowed for heat and links to how to cool it. **Settings › Rules › Pause under heavy thermal pressure** uses the new reading.
- **Mac power without battery charging.** On MacBooks, "Mac power now" now comes from the battery controller's system load, so power going into the battery while it charges no longer counts as mining power. Desktops still use the SMC reading.
- **Benchmarks know when the Mac is too hot.** If macOS is slowing the chip for heat during an engine's benchmark, that engine's earlier result is kept and Profit Check tells you to cool the Mac and run it again, instead of saving a figure that can be a third of the real one. Power is no longer measured while the battery is covering part of the load.
- **Throttled hashrates aren't learned as your benchmark.** The app learns real hashrates from long mining runs. It no longer does that while macOS is throttling for heat or while on battery. Live-learned figures saved by older versions are cleared once, since they may include throttled readings. Your dedicated benchmarks are kept. Run **Benchmark this Mac** again to refresh any coin that now shows the reference figure.

## Also in 0.5.1

- **Share your results.** After your first benchmark, Profit Check offers to share your numbers with other Mac owners. **Copy my results** puts your Mac model, chip, macOS version and each engine's hashrate, power and net per day on the clipboard, in the same format as the [results thread on cryptominingonmacs.com](https://cryptominingonmacs.com/viewtopic.php?t=172), so you can paste it straight in. It never includes your Mac's name, your username or any wallet address. Once you open the thread or click **Not now**, it isn't shown again.
- **Help › Share Your Hashrate on the Forum…** opens the results thread at any time; the GitHub form is still there too.

## Also in 0.5.0

- **Setup assistant.** The first time you open the app it walks you through three steps: your electricity price, where to get paid (any wallet such as Trust Wallet via unMineable, your own coin wallets, or a Kryptex account), and the benchmark. Settings › General › Setup assistant opens it again.
- **Pool balance on the Dashboard.** A new panel shows the unpaid balance waiting for you at Kryptex, unMineable, SupportXMR and 2Miners, with progress towards each pool's payout threshold – proof your mining is landing somewhere. Updated every 10 minutes from the pools' public pages; nothing to sign in to.
- **What each chip earns.** Profit Check's *Best option* now shows each chip's own net per day. When one chip loses money on its best coin, it says how much and what keeping that chip idle would save, with a checkbox to do that. Start still mines every chip you start, as before.
- **Benchmark your way.** The menu next to *Benchmark this Mac* chooses which engines it runs, and right-clicking a coin on Profit Check benchmarks just that one (unmeasured coins also get a *Benchmark* link). *Skip* from 0.4.11 still skips the engine being measured.
- **Live UselethMiner stats.** UselethMiner held back its output and the app saw it in one-minute bursts; it now runs in a terminal-style session, so hashrate updates every second. Its share count now counts the shares it submits – UselethMiner doesn't report whether the pool accepted them.

## Also in 0.4.11

- **UselethMiner fixed.** Installed from the app, UselethMiner quit at start with "dlopen … libpycfethash_armv8af.dylib (no such file)": it only runs from /usr/local/uselethminer (its compiled code loads its libraries from there, and macOS won't let it look elsewhere). **Settings › Engines › Download & install** now installs the author's package there with Apple's installer, after checking its SHA-256, so macOS asks for your password once. The old copy in the app's folder is removed automatically – if you had installed UselethMiner before, click Download & install again. Remove also asks for your password.
- **Skip a benchmark step.** While Benchmark this Mac is running, Profit Check shows **Skip <engine>** next to Cancel: it stops the engine being tested and moves on to the next one. Useful for UselethMiner, whose first run spends several minutes building its DAG. A skipped engine keeps its earlier result, if it had one.
- Setup messages now read "Needs your ETHW wallet" / "Needs your DOGE payout address".

## Also in 0.4.10

- **Clearer unMineable setup on the Monero page.** When Monero's pool is set to unMineable, the Monero wallet field is replaced by **Pay me in** and your payout address (for example your Dogecoin address from Trust Wallet), so the page shows the one address that actually gets paid. Your Monero wallet stays saved and comes back if you switch to another pool. It's the same setting as under Payouts & worker.
- **Payout address check.** The payout address is checked against the coin you picked (Dogecoin, Litecoin, Bitcoin, Tron, Solana and others), so pasting an address for the wrong coin shows a warning right away.
- Pool menus now show just the pool name and fee, with the server address underneath, so long names aren't cut off.

## Also in 0.4.9

- **Get paid into Trust Wallet (or any wallet) in another coin.** Settings › Coins & Wallets › Payouts & worker has a new **unMineable** option: your Mac keeps mining Monero on the CPU, and unMineable pays you in Dogecoin, Litecoin, Bitcoin, Tron, Solana and more, to the address you enter. No Monero wallet needed. Earnings are the same as Monero, less unMineable's fee of about 1%.
- **Reorganized Coins & Wallets.** A compact list on the left, grouped into CPU, GPU and *More coins (bring your own pool)*, with a ready / needs-setup dot and each coin's current net per day, sorted best first, plus an All / Ready / Needs setup filter. The selected coin's wallet and pool are on the right. Worker name, Kryptex and unMineable are under **Payouts & worker** at the top.
- The **Set it up in Coins & Wallets** link under a device now opens that coin directly. The Settings window is a little wider to fit the new layout.

## Also in 0.4.8

- **Auto-switch on/off per chip.** The Auto-switching panel on the Dashboard has a **CPU auto-switch** and a **GPU auto-switch** toggle. Turning one off keeps that chip on the coin it's mining now; turning it on lets it switch to the best coin again. It's the same setting as picking a coin (or Auto) in the chip's coin menu, so the two always match.

## Also in 0.4.7

- **Fixes from a full review of the 0.4.x changes:**
  - The activity log no longer repeats "Paused – every ready coin loses money" every few seconds when no coin is set up yet; it now says once that no coin is ready and to add a wallet or pool.
  - Starting just the CPU or GPU always gives it a coin right away, even when UselethMiner (CPU + GPU) looks best overall. Starting either side of a UselethMiner pick starts both.
  - A coin you pick yourself keeps mining when its market data is briefly stale or its trading volume dips; only a missing wallet, pool or engine stops it.
  - In manual mode, picking a CPU-only or GPU-only coin after UselethMiner now takes effect.
  - Starting or stopping one chip no longer restarts the other chip's minimum run time, and Start/Stop pressed during a benchmark is kept.
  - The menu bar no longer shows warnings for a chip you didn't start.
- **Clearer Dashboard:** a stopped chip shows the coin it would mine; the coin menu shows its algorithm, engine and Auto / your pick underneath; the loss note doesn't promise auto-switching for a coin you picked.
- **Small fixes:** no more "−$0.0000"; the Logs tab says how to get output; the About box links to GitHub; people upgrading from 0.4.4 or earlier get a one-time note in the activity log that Start now always mines.


## Also in 0.4.6

- **Pick a coin for each chip.** The coin under the CPU and GPU on the Dashboard is now a menu: **Auto – best coin**, or any coin that part of the chip can mine, with its current net per day. Picking a coin pins only that chip; the other keeps auto-switching. Coins that aren't ready show why (for example, a missing wallet), with a shortcut to add one.
- **Mine in Profit Check** now pins that coin the same way instead of switching the whole app to manual mode.
- **Tari (XTM) on the CPU.** Tari's own RandomX chain can now be mined with XMRig on Kryptex's Tari pool (needs a Tari wallet). It uses your RandomX benchmark, so no extra benchmarking is needed.
- The auto-switching log now says "least costly option" when nothing is profitable, instead of "best profitable option".

## Also in 0.4.5

- **Start always mines.** Start All Miners now starts mining right away, even when nothing is profitable at your electricity price: auto mode picks the least costly coin. A note under the CPU or GPU row says so ("As of current calculations, … won't be profitable at $x/kWh – about −$y/day") and points out any coin that would pay if you add a wallet. No pop-ups. If you'd rather keep a device idle until a coin is profitable, turn on Settings › Switching › *Keep a started device idle when every coin on it would lose money*.
- **Start and stop the CPU and GPU separately.** Each device row on the Dashboard has its own Start/Stop button. The main button is now **Start All Miners / Stop All Miners**.
- **Chip and battery temperature** under Power & Thermals, in °F or °C (Settings › General › Units; defaults to your region).
- **Mining at your own risk.** A dismissible notice on the Dashboard explains that MacDualMiner comes without warranty and that sustained mining adds heat and wear, especially to laptop batteries. The same note is in the About box, with tips in Settings › Rules.

## Also in 0.4.4

- **Help › Send Feedback…** opens a new GitHub issue with your MacDualMiner version, Mac model, chip and macOS version already filled in. You just describe the problem; nothing is sent until you submit it on GitHub, and your Mac's name isn't included.
- **Help › Share Your Hashrate…** does the same for hashrate reports, which help improve the reference numbers for each chip.
- The same two links are in Settings › General › Help & community.

## Also in 0.4.3

- **Help › Check for Updates…** checks GitHub right away and tells you the result: up to date, or a new version with *Install & Restart* and *Release Notes* buttons.

## Also in 0.4.2

- **Help and community links.** The Help menu now has the MacDualMiner guide, the [CryptoMiningOnMacs.com](https://cryptominingonmacs.com/) community and a link to report issues. The same links are in Settings › General › Help & community, and in a small "Community" link at the bottom of the sidebar.
- **Clickable reference hashrates.** In Profit Check, hashrates marked *cryptominingonmacs.com* now open the test results they come from.
- **About box** now shows the copyright, license and a link to CryptoMiningOnMacs.com.
- **License change.** From this version on, MacDualMiner is licensed under the GNU General Public License v3.0 (0.4.1 and earlier stay MIT). "MacDualMiner" and its icon are trademarks of Become the Solution, LLC; forks need their own name and icon. See [TRADEMARKS.md](https://github.com/becomethesolution/macdualminer/blob/main/TRADEMARKS.md).

## Install

1. Download **MacDualMiner-x.y.z.zip** below and unzip it.
2. Drag **MacDualMiner.app** into **Applications**.
3. Open it. The app is ad-hoc signed, not notarized by Apple, so the first time macOS will say it can't verify the developer. Do one of the following:
   - Go to **System Settings › Privacy & Security**, scroll to the message about MacDualMiner and click **Open Anyway**.
   - Or run this once in Terminal:

     ```
     xattr -dr com.apple.quarantine /Applications/MacDualMiner.app
     ```
4. Open **Settings (⌘,)**:
   - Under **Coins & Wallets**, add a wallet for each coin you want to mine, or a Kryptex username.
   - Under **Earnings**, set your electricity price per kWh.
5. On the **Profit Check** tab, click **Benchmark this Mac**, then press **Start All Miners**.

**Requirements:** an Apple Silicon Mac (any M1–M5; not Intel) running macOS 15 Sequoia or later, with about 3 GB of free memory for CPU mining and 5–8 GB for GPU mining. Tuned for the M5 Max. For which engines have been tested on which chips, see the [compatibility table](https://github.com/becomethesolution/macdualminer#compatibility).

Bundled engines:

- XMRig, the official macOS arm64 release, SHA-256 verified at build time.
- kawpow-metal, built from source at a pinned commit.
- ethminer-m1, the release binary pinned by SHA-256.
- UselethMiner is optional: download it in-app from Settings › Engines.

Prefer to build it yourself? Clone the repo and run `INSTALL=1 scripts/build-app.sh`.

Full guide with screenshots and configuration: [MacDualMiner on cryptominingonmacs.com](https://cryptominingonmacs.com/viewtopic.php?t=170)
