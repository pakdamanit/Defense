# Defense

A small macOS menu bar app that blocks your traffic when your VPN drops (a "kill switch").

![Turning on](docs/protected.gif)

| On | Off |
| --- | --- |
| ![Protected](docs/on.png) | ![Not protected](docs/off.png) |

## What it does

- One button: on or off.
- Works with any VPN app that has a local proxy port (SOCKS or HTTP), and with ExpressVPN, which has no port. Defense makes its own tunnel to it.
- If the VPN drops, traffic stops. It works again by itself when the VPN is back.
- **Direct list:** sites, IP ranges and countries that should skip the VPN, such as `.ir`. They see your real IP.
- Shows VPN response time, traffic, the country that sites see, time zone match and DNS privacy.
- Quitting the app does not turn protection off. When the app opens again, Defense goes back to its last state.

## Build

You need macOS 14 or newer and the Xcode command line tools.

    ./build.sh
    open Defense.app

The app is not notarized. The engine file is for Intel. On Apple Silicon it needs Rosetta, and this is not tested.
macOS asks for your password the first time you turn Defense on, and again after an update that changes the protected part.

## Good to know

- Keep TUN mode off in your VPN app. ExpressVPN is the exception: Defense goes through its tunnel. Other VPNs that take over the whole Mac are not tested.
- Do not keep ExpressVPN and another VPN app with "System proxy" open together. They can keep changing the network settings against each other. To change from one VPN to another, turn Defense off and on.
- After a restart, nothing is blocked until the app is open and Defense is on. Turn on "Open at startup".
- Sites that your VPN app itself sends direct are not blocked. Its own DNS lookups also go direct.
- Any program that runs as your user can turn Defense off.
- IPv6 is blocked.
- This is a young project. Do not rely on it alone if your safety depends on it.

### Emergency off

    sudo bash "/Library/PrivilegedHelperTools/com.hamed.Defense/defense-root.sh" off

## Tests

    Tests/run.sh            # safe on your Mac: changes no network setting
    bash Tests/lab/run.sh   # full test in Docker

## How it works

Apps → tunnel (`utun233`) → your VPN app's local port, or ExpressVPN's tunnel → Internet. The macOS firewall (PF) only lets the engine and the VPN app out.
More details, in Persian: [DEFENSE_DESIGN_FA.md](DEFENSE_DESIGN_FA.md).

## Third-party parts

- `engine/` has [sing-box](https://github.com/SagerNet/sing-box) 1.14.10 with a small patch, under GPL-3.0-or-later. See `engine/LICENSE`, `engine/COPYING`, `engine/defense-mark.patch` and `engine/build.sh`. This project is not connected with the sing-box authors.
- `Resources/geoip-ir.srs` is a list of IP ranges in Iran, in sing-box format.
