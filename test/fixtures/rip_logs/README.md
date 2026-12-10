# Rip log fixtures

Real EAC, XLD and whipper logs, used to test reading logs and checking their signatures.
`dbpoweramp.log` is written for these tests, laid out as dBpoweramp 15.1 writes its logs
(its `Insecure` line is a guess: no real log with one was to hand).

| Logs | Source | Licence |
|---|---|---|
| The EAC logs (`eac-*.log`) | [OPSnet/eac_logchecker.py](https://github.com/OPSnet/eac_logchecker.py) | MIT |
| The XLD logs (`xld-*.log`) | [OPSnet/xld_logchecker.py](https://github.com/OPSnet/xld_logchecker.py) | MIT |
| The whipper logs (`whipper-*.log`) | [OPSnet/Logchecker](https://github.com/OPSnet/Logchecker) | Unlicense |

The EAC language tables in `priv/rip_logs/eac_languages` come from OPSnet/Logchecker too (Unlicense).
