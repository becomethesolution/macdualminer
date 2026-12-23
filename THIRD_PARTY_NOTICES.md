# Third-party software

MacDualMiner's own source code is licensed under the GNU General Public License v3.0 (versions 0.4.1 and earlier: MIT). Built copies of the app bundle the following independent programs. They run as separate processes and keep their own licenses.

## XMRig

- Project: https://github.com/xmrig/xmrig
- License: GNU General Public License v3.0. The bundled copy of the license is in `Contents/Resources/licenses/XMRig-LICENSE.txt`.
- The bundled binary is the unmodified official macOS arm64 release. Its archive has no license file, so the build adds the license from the same release tag. Source code for every release is available at https://github.com/xmrig/xmrig/releases.

## kawpow-metal

- Project: https://github.com/imperatormk/kawpow-metal
- License: MIT, as stated in the project's README (the repository has no separate license file). The bundled copy of the MIT text is in `Contents/Resources/licenses/kawpow-metal-LICENSE.txt`.
- Built from source at the commit pinned in `scripts/build-app.sh`, with the small path and stdout changes in `scripts/patch_kawpow.py`.

## ethminer-m1

- Project: https://github.com/gyf304/ethminer-m1, an Apple Silicon build of https://github.com/ethereum-mining/ethminer
- License: GNU General Public License v3.0. The bundled copy of the license is in `Contents/Resources/licenses/ethminer-m1-LICENSE.txt`.
- The bundled binary is the unmodified `v0.19.0-alpha.0-m1` release asset, pinned by SHA-256 in `scripts/build-app.sh`. Source code is available at https://github.com/gyf304/ethminer-m1.

## quantus-miner

- Project: https://github.com/Quantus-Network/quantus-miner, the official Quantus (QTC) miner
- License: Apache License 2.0. The bundled copy of the license is in `Contents/Resources/licenses/quantus-miner-LICENSE.txt`.
- Built from source at the commit pinned in `scripts/build-app.sh`, with MacDualMiner's changes in `scripts/quantus-pool.patch`: a `pool` command that mines on stratum pools (subscribe/authorize, pool jobs, extranonce-prefixed nonce ranges, share submission) and quieter logs with speed and share counts. The upstream miner only connects to a local Quantus node.

## xelis_miner

- Project: https://github.com/xelis-project/xelis-blockchain, the official XELIS miner
- License: BSD 3-Clause. The bundled copy of the license is in `Contents/Resources/licenses/xelis_miner-LICENSE.txt`.
- Built from source at the commit pinned in `scripts/build-app.sh`, with MacDualMiner's changes in `scripts/xelis-pool.patch`: `--pool-url`, `--pool-user` and `--pool-pass` options that mine on pools using the XELIS Stratum Protocol, and speed and share log lines. The upstream miner only connects to a XELIS node.

## ccminer (Verus CPU miner)

- Project: https://github.com/monkins1010/ccminer (ARM branch), the Verus (VerusHash 2.2 and 2.3) CPU miner by Monkins1010, based on ccminer by Christian Buchner, Christian H. and tpruvot
- License: GNU General Public License v3.0. The bundled copy of the license is in `Contents/Resources/licenses/ccminer-verus-LICENSE.txt`.
- Built from source at the commit pinned in `scripts/build-app.sh`, with MacDualMiner's changes in `scripts/verus-macos.patch`, which only make it build on macOS: a hand-written `ccminer-config.h` in place of `./configure`, Apple's CommonCrypto for the SHA-1/SHA-256 calls in place of OpenSSL, OpenSSL's BIGNUM header left out (only commented-out code used it), and the L2 cache size read with `sysctl` on macOS. Mining code is unchanged. It uses the macOS system libcurl.
- Code inside it under its own licenses: sse2neon (MIT), Haraka (MIT), Verus CLHash (Apache-2.0) and Jansson (MIT). Their notices, and the full Apache 2.0 text, are in `Contents/Resources/licenses/ccminer-verus-components.txt`.

## The Walled Garden Hasher (second Verus CPU miner, shown as "vh22 (Verus)")

- Project: https://github.com/aelder/walled-garden-hasher, a VerusHash 2.2 / 2.3 miner written for Apple silicon by aelder
- License: GNU General Public License v3.0 or later. The bundled copy of the license is in `Contents/Resources/licenses/walled-garden-hasher-LICENSE.txt`.
- Built from source at the commit pinned in `scripts/build-app.sh` (the project's v1.3.0 release). The project's hashing engine (`src/`, `include/`) and pool client (`net/`) are compiled unchanged. The project's own program, `vh22-top`, is a full-screen terminal interface, so MacDualMiner compiles them with a command-line front end of its own, `scripts/verus-vh22-headless.cpp` (GPL-3.0-or-later): it takes the pool, address and thread count as arguments and prints status lines, and its mining loop is the one in the project's `ui/vh22top.cpp`. One difference from `vh22-top`: the front end leaves the mining threads at the default priority instead of raising them to the highest one. The bundled executable is `vh22-headless`.
- The build also compiles the project's self-test and runs it; the build stops if the engine doesn't match the project's reference implementation.
- The project describes itself as beta software; see its `DISCLAIMER.md`. It takes no developer fee.

## ErgoMetal

- Project: https://github.com/giffeler/ergometal, an independent Swift + Metal Autolykos v2 (Ergo) miner for Apple Silicon by gekko
- License: GNU General Public License v3.0. The bundled copy of the license is in `Contents/Resources/licenses/ErgoMetal-LICENSE.txt`.
- Bundled unchanged: the author's notarized 2026-11-21 release executable (Developer ID signature kept), checked against the SHA-256 pinned in `scripts/build-app.sh`. Its matching source is commit `63c2cf92e8bfee600398fc34b5d9bc8fecc79691` of the project above. MacDualMiner runs it with its optional donation left off.

## UselethMiner (not bundled)

- Project: https://github.com/Chainfire/UselethMiner, closed-source freeware by Chainfire with a 1% dev fee
- MacDualMiner doesn't redistribute it. When you click *Download & install* in Settings › Engines, the app fetches the official v0.23 macOS arm64 package from the author's GitHub release, checks its SHA-256 and unpacks it into `~/Library/Application Support/MacDualMiner/engines/useleth`.

## Data sources used at runtime

- Profit check: WhatToMine (network hashrate, block reward, BTC exchange rate and volume per coin); for Quantus and Salvium, VEIN Pool's public API (network difficulty and block reward) and CoinGecko (price and volume)
- Prices: CoinGecko, Coinpaprika
- Reference hashrates: cryptominingonmacs.com
- Monero network: SupportXMR public API, Monero node JSON-RPC
- Ravencoin network: Ravencoin Blockbook / Insight APIs, Cryptoscope explorer

These are public third-party services and are not affiliated with MacDualMiner.
