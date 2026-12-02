# BagPlan

BagPlan runs a pasted inventory plan with as few clicks as it can do safely. Type `/bagplan` or click the minimap button, click the bordered box and paste a plan (Ctrl+V), click **Import** (the box clears once the plan imports; a rejected plan stays so you can fix it), review the preview, then click **Do Next**. **Skip** passes over the current line and **Cancel** drops the plan. Neither one touches your items.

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
- A MAIL recipient may include a Forever surname: `MAIL 2589 2 Ledger Oldbeard`.
- The legacy `GEARX_BANK_PLAN_V1` header is also accepted, but only for DEPOSIT and WITHDRAW. Its `DEPOSIT|id|qty` pipe form works as well.
- Import checks every line. If any line is bad, nothing is imported and each problem is listed with its line number.

## How actions run

- **Bank and merchant clicks are batched.** At the bank, one click moves every whole stack that consecutive DEPOSIT and WITHDRAW lines can move right now. At a merchant, one click sells every whole stack for consecutive SELL lines, whatever the quality. A batch stops at the first line for another window, and at a line BagPlan must refuse (such as an item with no sell price); that line then gets its own turn.
- **Partial amounts need a split**, and a click that split something does nothing else. After the whole stacks have moved, each later click splits one leftover amount into an empty slot. For DEPOSIT and WITHDRAW that slot is on the other side, which finishes the line. For SELL and DELETE it is in your bags, and the next click acts on the split stack. If there is no free slot, BagPlan says so and stops.
- **Free space is respected.** A batch moves only as many stacks as the destination can take: one empty slot each, or an existing stack with room for the whole stack. Stacks that don't fit wait for the next click, which fails with "No room" if nothing has changed.
- **DELETE** removes one stack per click.
- **MAIL** groups consecutive MAIL lines to the same recipient into one mail of up to 12 attachments. A partial amount is first split into an empty bag slot on its own click (this needs one free bag slot). The next click attaches whole stacks only, using the exact split stack, and the button changes to **Send Mail**. The following click sends the mail with the subject `BagPlan`, no money and no COD. Batches over 12 stacks continue in another mail. Soulbound items are never mailed.
- **Bank, merchant and mailbox state** come from the `BANKFRAME_OPENED/CLOSED`, `MERCHANT_SHOW/CLOSED` and `MAIL_SHOW/CLOSED` events, so replacement bank frames such as Bagnon work. On Forever the mailbox close arrives as `PLAYER_INTERACTION_MANAGER_FRAME_HIDE` (MailInfo), because `MAIL_CLOSED` no longer fires. Bank actions are refused while a merchant or mailbox is open, because using a bag item there would sell or attach it.
- **Locked items** are never picked up. A batch moves the unlocked stacks and leaves the locked line for a later click.
- **Verification:** after each click, BagPlan waits for inventory events to settle, then compares per-item bag and bank counts, the split slot or the mail attachments with what it expected. It keeps checking until the timeout. Lines show OK or FAILED with the reason. A batch failure names the first line whose item count is wrong, and any failure stops the plan.
- **Combat:** Do Next is disabled in combat.

## Window and minimap button

- **Auto-open.** The window opens when you open the bank, a merchant or a mailbox if it is useful there: no plan is imported (or the plan is finished), so the paste box is ready, or the plan has unfinished lines for that window. Importing a plan while its window is already open shows BagPlan too. It closes again when that window closes, unless you opened it yourself. Turn this off with `/bagplan auto off` and back on with `/bagplan auto on`; the setting is saved.
- **Minimap button** (LibDBIcon). Left-click opens or closes the window, and the tooltip shows plan progress. `/bagplan minimap` hides or shows it. EllesmereUI's minimap button holder can collect it.
- The window can be dragged, and it remembers its position.

## Install

Copy the `BagPlan` folder into your Forever client's `Interface\AddOns` directory and enable it in the AddOns list. BagPlan targets WoW Forever (Interface 16001). It embeds LibStub, CallbackHandler-1.0, LibDataBroker-1.1 and LibDBIcon-1.0 under `Libs/`; their licences are in `Libs/LICENSES.txt`.

## Tests

Run `luajit tests/run.lua` or `lua5.1 tests/run.lua` from this folder. `luajit tests/mutations.lua` checks that the suite catches deliberate bugs. CI runs all three and parses every Lua file with `luac -p`. See [TESTING.md](TESTING.md).

## Versioning

BagPlan uses Semantic Versioning (`MAJOR.MINOR.PATCH`). Releases are tagged only after in-game checks.
