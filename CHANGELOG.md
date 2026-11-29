# Changelog

All notable changes to BagPlan are documented here.

## [0.1.0] - Unreleased

### Added
- `/bagplan` window: paste and import a `BAGPLAN_V1` plan, preview every line with item icon, name, bag and bank counts, notes and red warnings, then use Do Next, Skip and Cancel.
- Actions: DEPOSIT, WITHDRAW, SELL, DELETE (gray only unless CONFIRM) and MAIL (batched per recipient, up to 12 attachments, two clicks: attach, then send).
- Legacy `GEARX_BANK_PLAN_V1` header, limited to DEPOSIT and WITHDRAW, including the pipe-separated form.
- Settle/timeout verification after every action; any failure stops the plan.
- Bank, merchant and mailbox detection from events, so it works with replacement bank frames such as Bagnon.
- Forever character bank tabs via `C_Bank.FetchPurchasedBankTabIDs`, with the classic bank container layout as a fallback.
- Mocked-client test suite, mutation checks and GitHub Actions CI.
