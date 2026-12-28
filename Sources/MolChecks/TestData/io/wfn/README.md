# Wavefunction fixtures

Water (C2v, O–H 0.962 Å) and the OH radical, calculated for the checks with a small Hartree-Fock program of our own (s, p, d and f
functions, McMurchie-Davidson integrals) and written in the layouts of the `.fchk`, `.wfn`, `.wfx` and Gaussian output formats.
**None of these files was made by Gaussian**; the logs say so in their title.

| Files | Method | What they test |
|---|---|---|
| `w1` .fchk .log .wfn .wfx | HF/STO-3G | SP shells, basis printed (`gfinput`), all orbitals printed |
| `w2` .fchk .log .wfn | HF/6-31G(d) | Cartesian d functions (6D) |
| `w3` .fchk .log .wfn | HF/cc-pVTZ | pure d and f functions (5D, 7F) |
| `w4` .fchk .log .wfn | UHF/6-31G(d), OH | alpha and beta orbitals; beta orbitals of the `.wfn` numbered from 18 |
| `w5` .fchk .log | as w2 | no basis printed: rebuilt from the program's library |
| `w11` .log | as w2 | only the first 10 orbitals printed (`pop=regular`) |

The charges, spin populations and dipoles the checks compare with (AnalysisChecks+Population.swift) come from the same program, which
shares no code with VibeView's analysis.
