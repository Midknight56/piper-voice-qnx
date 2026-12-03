# Sources

## Distracted driving, United States

Report: [NHTSA, Traffic Safety Facts Research Note, Distracted Driving 2019, DOT HS 813 111, April 2021](https://crashstats.nhtsa.dot.gov/Api/Public/ViewPublication/813111).
Opened 3 December 2026 (HTTP 200, PDF, 7 pages).

Quote, page 1: "In 2019 there were 3,142 people killed and an estimated additional 424,000 people injured in motor
vehicle crashes involving distracted drivers."

Table 1 of the same report: 3,142 fatalities in distraction affected crashes, 9% of 36,096.

## Workplace alarms, United States

Rule: [29 CFR 1910.165, Employee alarm systems](https://www.osha.gov/laws-regs/regulations/standardnumber/1910/1910.165). Opened on 3 December 2026 (HTTP 200). The same text is in the eCFR
version of 1 November 2026.

Quotes, paragraph (b): "(1) The employee alarm system shall provide warning for necessary emergency action as called
for in the emergency action plan, or for reaction time for safe escape of employees from the workplace or the
immediate work area, or both. (2) The employee alarm shall be capable of being perceived above ambient noise or light
levels by all employees in the affected portions of the workplace."

## Alert timing target

The 100 ms target in the README is our own design target for this service, not a number from the rule above. The
measured alert request to first sound times are in [alert timing](10-K/alerts.md): 1000 of 1000 alerts, median
40.893 ms, 99th percentile 45.603 ms, highest 80.535 ms with the mixer and 8 guests.

## Versions used

QNX Software Development Platform 8.0. Ubuntu 24.04 on WSL. See [Build and run](../BUILD.md).
