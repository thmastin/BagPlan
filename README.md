# BagPlan

BagPlan runs a pasted inventory plan one action per click. Type `/bagplan`, paste a plan, click **Import**, review the preview, then click **Do Next** once for each step. **Skip** passes over the current line and **Cancel** drops the plan. Neither one touches your items.

Importing never moves anything, and neither do events. Every inventory action runs inside a Do Next click, and BagPlan checks the result before you can click again.

## Plan format

```text
BAGPLAN_V1
# Lines starting with # are comments. Text after -- is a note shown in the preview.
DEPOSIT 2589 40            -- bags to bank (bank open)
WITHDRAW 4306 20           -- bank to bags (bank open)
SELL 1205 ALL              -- merchant open; items with no sell price are refused
DELETE 2934 ALL            -- gray items only...
DELETE 4306 5 CONFIRM      -- ...unless the line ends with CONFIRM
MAIL 2589 ALL Bankalt      -- mailbox open on the Send Mail tab
```

- `<qty>` is a positive whole number. SELL, DELETE and MAIL also accept `ALL`. ALL is counted when the line starts running.
- The legacy `GEARX_BANK_PLAN_V1` header is also accepted, but only for DEPOSIT and WITHDRAW. Its `DEPOSIT|id|qty` pipe form works as well.
- Import checks every line. If any line is bad, nothing is imported and each problem is listed with its line number.

## How actions run

- **One stack per click.** If a quantity spans several stacks, the line stays current until it is done. Whole stacks go first. A final partial amount is split into an empty slot: for DEPOSIT and WITHDRAW that slot is on the other side; for SELL, DELETE and MAIL it is in your bags, and the next click acts on the split stack. If there is no free slot, BagPlan says so and stops.
- **Bank, merchant and mailbox state** come from the `BANKFRAME_OPENED/CLOSED`, `MERCHANT_SHOW/CLOSED` and `MAIL_SHOW/CLOSED` events, so replacement bank frames such as Bagnon work. Bank actions are refused while a merchant or mailbox is open, because using a bag item there would sell or attach it.
- **MAIL** groups consecutive MAIL lines to the same recipient into one mail of up to 12 attachments. The first click attaches the batch and the button changes to **Send Mail**. The second click sends it with the subject `BagPlan`, no money and no COD. Batches over 12 stacks continue in another mail. Soulbound items are never mailed.
- **Locked items** are never acted on. BagPlan asks you to wait and click again.
- **Verification:** after each action, BagPlan waits for inventory events to settle, then compares bag and bank counts, the split slot or the mail attachments with what it expected. The line shows OK or FAILED with the reason. A failure stops the plan.
- **Combat:** Do Next is disabled in combat.

The window can be dragged, and it remembers its position.

## Install

Copy the `BagPlan` folder into your Forever client's `Interface\AddOns` directory and enable it in the AddOns list. BagPlan targets WoW Forever (Interface 16001) and uses no libraries.

## Tests

Run `luajit tests/run.lua` or `lua5.1 tests/run.lua` from this folder. `luajit tests/mutations.lua` checks that the suite catches deliberate bugs. CI runs all three and parses every Lua file with `luac -p`. See [TESTING.md](TESTING.md).

## Versioning

BagPlan uses Semantic Versioning (`MAJOR.MINOR.PATCH`). Releases are tagged only after in-game checks.
