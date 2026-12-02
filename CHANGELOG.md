# Changelog

All notable changes to BagPlan are documented here.

## [0.2.2] - 2026-12-01

### Fixed
- Closing the mailbox is detected on Forever (PLAYER_INTERACTION_MANAGER_FRAME_HIDE MailInfo; MAIL_CLOSED no longer fires), so Do Next works at a merchant or bank after mailing without /reload, and the auto-opened window closes with the mailbox.

## [0.2.1] - 2026-11-29

### Changed
- Auto-open also opens BagPlan at the bank, a merchant or a mailbox when no plan is imported or the plan is finished, so the paste box is ready. A plan with unfinished lines still opens it only at a window it needs.
- A successful import shows BagPlan when a window the plan needs is already open, and it closes with that window like any auto-open. `/bagplan auto off` turns this off too, and a window you open yourself still stays up.

## [0.2.0] - 2026-11-29

### Added
- One Do Next click at the bank moves every runnable whole stack for consecutive DEPOSIT/WITHDRAW lines. At a merchant, one click sells every runnable whole stack for consecutive SELL lines, of any quality. Locked stacks are skipped, destination free space is respected, the batch is verified as a whole with per-item counts, and a mismatch names the failing line and stops the plan.
- Auto-open: the window opens with the bank, a merchant or a mailbox when the plan has unfinished lines for it, and closes with it unless you opened it yourself. `/bagplan auto on|off` (saved).
- Minimap button through LibDataBroker-1.1 and LibDBIcon-1.0 (embedded under `Libs/` with LibStub and CallbackHandler-1.0). Left-click toggles the window and the tooltip shows progress. `/bagplan minimap` hides or shows it, saved in `BagPlanDB.minimap`.
- Paste box with a dark backdrop, a visible border and gray placeholder text. Clicking anywhere in the box focuses it.

### Changed
- Partial amounts still need a split, but only on a click that moves no whole stacks, and only one split per click.
- A successful import clears the paste box and drops its focus. A rejected plan keeps its text so it can be fixed.

### Fixed
- MAIL partial amounts are split into an empty bag slot on their own click again, and the attach click attaches only whole stacks, preferring the exact-count stack. In game, Forever attached the whole source stack (20 instead of 4) when a split was put straight onto an attachment. A partial MAIL needs one free bag slot and fails with a clear reason if there is none.

### Fixed
- MAIL accepts Forever surname recipients (single internal spaces).
- Verification keeps re-checking counts until the timeout instead of failing on the first early read.
- The empty paste box can be clicked and focused.

## [0.1.0] - 2026-11-28 (not released separately; shipped in 0.2.0)

### Added
- `/bagplan` window: paste and import a `BAGPLAN_V1` plan, preview every line with item icon, name, bag and bank counts, notes and red warnings, then use Do Next, Skip and Cancel.
- Actions: DEPOSIT, WITHDRAW, SELL, DELETE (gray only unless CONFIRM) and MAIL (batched per recipient, up to 12 attachments, two clicks: attach, then send).
- Legacy `GEARX_BANK_PLAN_V1` header, limited to DEPOSIT and WITHDRAW, including the pipe-separated form.
- Settle/timeout verification after every action; any failure stops the plan.
- Bank, merchant and mailbox detection from events, so it works with replacement bank frames such as Bagnon.
- Forever character bank tabs via `C_Bank.FetchPurchasedBankTabIDs`, with the classic bank container layout as a fallback.
- Mocked-client test suite, mutation checks and GitHub Actions CI.
