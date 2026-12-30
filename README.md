# Grand Theft Audubon

> *The players supply the criminal intent. The game supplies the biology.*

A multiplayer urban wildlife physics simulator built for Roblox in strict vanilla Luau (`--!strict`). Inhabit six real-world city animals—**Pigeon, Crow, Hawk, Squirrel, Raccoon, and Rat**—in a 10× scale city neighborhood governed by authentic aerodynamic flight, locomotion, and emergent park chaos.

- **Player Guide:** [`COGNOTIK.md`](./COGNOTIK.md)
- **Repo & Toolchain Guide:** [`TOOLCHAIN.md`](./TOOLCHAIN.md) *(setup, `rojo serve`, Lune tests, `.rbxl` builds, and releasing)*
- **Latest `.rbxl` Release:** [GitHub Releases](https://github.com/SimiaCryptus/grand-theft-audubon/releases)

## Highlights

- **Real Aerodynamic Bird Flight:** Flapping is not a flat upward impulse—lift, stall, drag, banking, and perching depend on airspeed, wing extension, sweep angle, and angle of attack.
- **Six Asymmetric Urban Species:** Play as Pigeon, Crow, Hawk, Squirrel, Raccoon, or Rat, each with dedicated controllers, physics profiles, and anatomical strengths.
- **Three Overlapping City Networks:** Navigate Airspace (rooftops, wires, branches), Surface Network (park benches, food-carrying humans), and Interior Network (storm drains, dumpsters).
- **Headless Physics Test Suite (`tests/run.luau`):** Comprehensive Lune tests verifying aerodynamics, landing/perch evaluation, and species behavior.

## Design Docs

- [`GAME_PLAN.md`](./GAME_PLAN.md) — Full game design, aerodynamics model, species matrix, and engineering plan
- [`idea.md`](./idea.md) — Original realistic-bird-flight brainstorm

## Quick Start

```bash
rokit install
./validate.sh
rojo serve
```

See [`TOOLCHAIN.md`](./TOOLCHAIN.md) for full Windows/Linux/macOS instructions, CI details, and Open Cloud publishing.
