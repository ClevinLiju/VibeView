# NMR fixtures (ORCA 6.1.1)

Real outputs generated for VibeView with ORCA 6.1.1 (Linux, 1 core), then trimmed to the
sections the parsers need: ORCA banner + `Program Version`, basis lines, the INPUT FILE echo,
the final `CARTESIAN COORDINATES (ANGSTROEM)` block, `FINAL SINGLE POINT ENERGY`, the
optimization-converged banner, `CHEMICAL SHIELDING SUMMARY (ppm)`, (SSCC) the first two
per-pair coupling blocks and `SUMMARY OF ISOTROPIC COUPLING CONSTANTS J (Hz)`, and the
termination lines. The matching `.inp` files are the exact inputs.

| File | Input | Content |
|---|---|---|
| `methanol_nmr.out` | `! B3LYP def2-SVP Opt NMR TightSCF` | 6 shieldings |
| `ethanol_nmr_sscc.out` | same + `%eprnmr Nuclei = all H {ssall}; Nuclei = all C {ssall} end` | 9 shieldings, 28 J couplings (C, H) |
| `tms_nmr.out` | `! B3LYP def2-SVP Opt NMR TightSCF` | TMS, 17 shieldings (reference) |

Built-in reference shieldings (`NMRReferenceSet.computed` in MolAnalysis/NMRShifts.swift), all
ORCA 6.1.1, gas phase, geometry optimised at the same level, GIAO, RIJCOSX (ORCA default), TightSCF:

| Nucleus (compound) | B3LYP/def2-SVP | B3LYP/pcSseg-1 |
|---|---|---|
| 1H (TMS) | 31.352 | 31.500 |
| 13C (TMS) | 188.958 | 180.112 |
| 29Si (TMS) | 402.922 | 337.707 |
| 19F (CFCl3) | 204.123 | 157.579 |
| 15N (NH3, gas) | 266.212 | 263.261 |
| 31P (H3PO4, isolated) | 379.981 | 294.370 |

The `tms_nmr.out` fixture reproduces the def2-SVP TMS values (check `analysis.nmr.reference.fromFile`).
