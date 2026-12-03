# Sources

## Control room operators, United States

Page: [US Bureau of Labor Statistics, Occupational Outlook Handbook, Power Plant Operators, Distributors, and Dispatchers](https://www.bls.gov/ooh/production/power-plant-operators-distributors-and-dispatchers.htm).
Opened 3 December 2026 (HTTP 200).

Quote: "Power plant operators, distributors, and dispatchers held about 43,700 jobs in 2025."

Quote: "Operators, distributors, and dispatchers who work in control rooms generally sit or stand at a control station."

Quote: "Power plant operators must monitor plant equipment and take action if problems arise."

These are one group of console operators, so the figure is a floor for the named user, not the whole market.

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
