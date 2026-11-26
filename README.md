# omega-amd

**Pure seeded-Omega AMD GPU engine**: direct Linux KFD + CDNA3 (`gfx942`) HSA Code Object v5 backend alongside consumer/gaming RDNA2/3/4 silicon profiles & physical occupancy/LDS/VGPR/TDP contract verification (Steam Deck LCD/OLED, ROG Ally / Legion Go, Radeon RX 7900 XTX, RDNA4).

Zero ROCr, zero HIP, zero LLVM, and zero C/C++ on the build path — every binary is compiled directly from `.om` source by the pinned seeded Omega compiler (`seed/out/omc`).

## Pinned Toolchain

Pinned in [`OMEGA_CORE.lock`](OMEGA_CORE.lock) and verified fail-closed (exit `69` on mismatch) before `gate.sh` compiles or runs anything:

- Upstream repository: `https://github.com/drakestapleton/omega-mv`
- Upstream commit: `5132074dcc8a4a55e7acaa06be9d9b8698ead402`
- Seeded compiler (`seed/out/omc`) SHA-256: `85b84c6de85083e4d9d2368015c1ddcab3d863aada922be0e63d774dddf23134`

## Honest Verdict Table

Host and emulator verification are **never** reported as physical GPU qualification. `gate.sh` opens no `/dev/kfd` or GPU device.

| Component / Track | Target(s) | Host Status | Hardware Status | Evidence / Notes |
| --- | --- | --- | --- | --- |
| CDNA3 HSACO v5 Code-Object Writer (`om/amd/gfx942/hsaco.om`) | `gfx942` (MI300X) | `HOST_VERIFIED` | `NOT_RUN` (in this VM) | 2x deterministic for both AArch64 & `target x86linux`; all 19/19 HSACO objects (`vadd.hsaco` + 18 Qwen3.8-27B-FP8 model kernels) match MI300X receipt SHA-256 digests in `om/amd/card.tsv` byte-for-byte and pass `targets load AMDGPU_HSACO FILE gfx942`. |
| Portable Code-Object Loader Validator (`om/amd/targets.om`) | `AMDGPU_HSACO` (`gfx942`, RDNA2/3/4) | `HOST_VERIFIED` | `NOT_RUN` | 2x deterministic for AArch64 & `target x86linux`; accepts all 19 valid `gfx942` HSACO objects and refuses 1-byte corrupted `vadd.hsaco` (exit `33`) and wrong-target `gfx1100` load (exit `33`). |
| Direct-KFD Launcher (`om/amd/kfd/launch/`) | AArch64 (`launch-a64`) | `HOST_VERIFIED` | `NOT_RUN` | 2x deterministic; SHA-256 `2d6bfba83dcf836f879e318df9df2cc75bd46909f6173c7b3f7b7c36b9e89a47` matches `om/amd/card.tsv` `host launch-a64` reference byte-for-byte. |
| Direct-KFD Launcher (`om/amd/kfd/launch/`) | x86-64 (`launch-x86`) | `HOST_VERIFIED` | `NOT_RUN` (in this VM) | 2x deterministic under pinned `omc 1.0` (`e7b01f36...`); passes native x86-64 `inspect vadd.hsaco vadd` (`OMEGA elf=accepted image_bytes=2608 kernarg_bytes=28`). Binary bytes differ from the pre-1.0 MI300X receipt (`08a50491...` in `card.tsv`) due to the upstream `omc 1.0` x86-64 backend bump (`omega-mv` commit `db92a57b`). |
| RDNA2/3/4 Silicon Descriptors & Contract Checker (`om/rdna_profiles.om`) | `gfx942`, `gfx1033`, `gfx1103`, `gfx1100`, `gfx1200` | `HOST_VERIFIED` | `NOT_RUN` | 2x deterministic for AArch64 & `target x86linux`; bit-identical stdout parity across native x86-64 & AArch64; 6 positive + 8 negative self-test controls + CLI fail-closed refusals for LDS > 65536 B, VGPR > 256, Steam Deck > 15,000 mW, ROG Ally / Legion Go > 28,000 mW, and invalid wavefront modes. |
| Live KFD / GPU Execution (MI300X, Steam Deck, ROG Ally, Radeon) | Physical AMD silicon | — | `NOT_RUN` | No AMD GPU or `/dev/kfd` device present in this verification environment. |

## Supported Silicon Profiles (`om/rdna_profiles.om`)

| Profile | Architecture | Device / Role | ELF `e_flags` Mach | CUs | Wavefront Modes | Max LDS / WG | Max VGPRs | Power Envelope |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `gfx942` | CDNA3 | Instinct MI300X (Datacenter) | `0x4c` | 304 | Wave64 | 65,536 B (64 KiB) | 256 | 750,000 mW (750 W) |
| `gfx1033` | RDNA2 | Steam Deck LCD / OLED (Van Gogh / Sephiroth) | `0x39` | 8 | Wave32 / Wave64 | 65,536 B (64 KiB) | 256 | 15,000 mW (15 W APU) |
| `gfx1103` | RDNA3 | ROG Ally / Legion Go (Phoenix / Hawk Point) | `0x44` | 12 | Wave32 | 65,536 B (64 KiB) | 256 | 28,000 mW (28 W APU) |
| `gfx1100` | RDNA3 | Radeon RX 7900 XTX (Navi 31) | `0x41` | 96 | Wave32 / Wave64 | 65,536 B (64 KiB) | 256 | 355,000 mW (355 W TBP) |
| `gfx1200` | RDNA4 | Radeon RDNA4 Desktop (Navi 44) | `0x48` | 32 | Wave32 / Wave64 | 65,536 B (64 KiB) | 256 | 220,000 mW (220 W TBP) |

### Physical Contract Refusal Codes (Fail-Closed)

`rdna_profiles check PROFILE WAVE VGPRS LDS_BYTES WG_THREADS POWER_MW` enforces hardware limits fail-closed:

- `0`: `CONTRACT ACCEPT` (prints resident waves/CU, occupancy %, chip active waves, and limiting resource)
- `10`: Unknown silicon profile
- `11`: Unsupported wavefront size for target silicon (e.g. Wave32 on `gfx942`, Wave64 on `gfx1103`)
- `12`: LDS per workgroup exceeds `65536` bytes
- `13`: VGPR per thread outside `1..256`
- `14`: Invalid workgroup size (must be `1..1024`, `>= wave`, and a multiple of `wave`)
- `15`: Power budget exceeds silicon TDP/APU envelope (e.g. Steam Deck `> 15000` mW, ROG Ally / Legion Go `> 28000` mW)
- `16`: Zero resident workgroups fit on a CU under combined LDS + VGPR constraints

## Repository Layout

```
omega-amd/
├── OMEGA_CORE.lock              # Pinned omega-mv commit & seeded omc SHA-256
├── gate.sh                      # Fail-closed host verification gate (x86_64 & aarch64)
├── LICENSE                      # Apache-2.0
├── README.md                    # Honest verdict table & usage
└── om/
    ├── rdna_profiles.om         # CDNA3 + RDNA2/3/4 descriptors & occupancy/TDP contract checker
    ├── sha256.om                # Pure-Omega FIPS 180-4 SHA-256 (from omega-mv/seed/ng/sha256.om)
    └── amd/
        ├── README.md            # Upstream gfx942 backend notes
        ├── card.tsv             # MI300X receipt-recorded HSACO & launcher SHA-256 digests
        ├── gate.om              # Upstream OMEGA-GPU-AMD Omega gate source
        ├── targets.om           # Portable AMDGPU_HSACO / SPIR-V / SM121_RAW loader validator
        ├── gfx942/              # HSACO v5 writer (hsaco.om), *.isa kernel tables, exec/, rope.om
        ├── kfd/                 # Direct Linux KFD ioctl/AQL/ring modules & launch/
        └── tests/amd-exec/      # Host executor probe programs
```

## Running the Verification Gate

Requires the pinned `omc` binary from `omega-mv` (set `OMC=/path/to/seed/out/omc` or place `omega-mv` as a sibling checkout). On `x86_64` hosts, `qemu-aarch64-static` is used to run the AArch64 `omc` compiler while `target x86linux` binaries execute natively.

```sh
sh gate.sh
```

Expected final line (exit `0`):

```
OMEGA-AMD GATE PASS units=8 card_objects=19 controls=7 host=x86_64 hardware=NOT_RUN
```

## License

Apache-2.0 (see [`LICENSE`](LICENSE)).
