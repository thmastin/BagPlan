# Testing

Run `luajit tests/run.lua` (or `lua5.1 tests/run.lua`). The suite tests the parser directly and loads the real `BagPlanCore.lua` and `BagPlan.lua` into a mocked Forever client (`tests/mock_bagplan.lua`). The mock simulates bags, character bank tabs, a merchant, the mailbox, the cursor, server events, and LibDataBroker/LibDBIcon recorders. Like the Forever client, the mock's `ClickSendMailItemButton` attaches the cursor item's whole source stack, even when the cursor holds a split. One test also loads the real embedded LibStub, CallbackHandler-1.0 and LibDataBroker-1.1 in TOC order and creates a data object.

Each mocked inventory API (`PickupContainerItem`, `SplitContainerItem`, `UseContainerItem`, `DeleteCursorItem`, `ClickSendMailItemButton`, `SetSendMailMoney`, `SetSendMailCOD`, `SendMail`) records whether it ran inside a button click. Any test that triggers one outside a click fails.

Covered:
- **Parsing:** header parsing and the legacy header's DEPOSIT/WITHDRAW limit, surname recipients, and bad lines rejected together with their line numbers.
- **Safety:** nothing executes on import or from events (including auto-open), refusal while the bank is closed, Bagnon (BankFrame hidden but `BANKFRAME_OPENED` fired), BankFrame shown without the event, combat, locked stacks, a merchant being open during bank moves, and Skip/Cancel.
- **Bank and merchant batches:** every runnable DEPOSIT/WITHDRAW whole stack in one bank click; every runnable SELL stack of any quality in one merchant click; a no-price SELL line left for its own turn and then refused; no split on a click that moved whole stacks, and at most one split per click; locked stacks skipped while the rest move; destination free-slot limits; a batch verification mismatch naming the failing line; single-step (DELETE/split) verification failure.
- **Splits and DELETE:** stack splits into an empty slot, failure when no slot is free, partial SELL, and DELETE refusing non-gray items without CONFIRM.
- **MAIL:** batching by recipient, the 12-attachment cap, a partial amount split into a bag slot on its own click and then attached as whole stacks (the in-game 1 + 20 stack repro), the exact split stack being attached without a re-split, failure with full bags, soulbound refusal, the Send Mail tab requirement, `MAIL_FAILED`, and the Forever mailbox close (`PLAYER_INTERACTION_MANAGER_FRAME_HIDE` MailInfo only, no `MAIL_CLOSED`): SELL and DEPOSIT run afterwards, attached mail resets, the auto-opened window closes, and merchant or banker hide events leave the mailbox state alone.
- **Window:** paste box border, placeholder and click-to-focus; the box clearing after a successful import and keeping a rejected plan; auto-open with no plan or a finished plan, auto-open with runnable lines only at their window, and auto-close; showing the window when a plan is imported with its window open; manual open overriding auto-close; `/bagplan auto on|off` saved; minimap registration, toggle, tooltip progress and saved hide state; saving the window position.

## Mutation checks

`luajit tests/mutations.lua` applies each mutation to the source in memory, runs the suite, and fails if any mutation survives.

| Mutation | Caught by |
| --- | --- |
| Bank open read from `BankFrame:IsShown()` | Bagnon test, BankFrame-shown-without-event test |
| No bank-open check | Bank closed refusal |
| No-sell-price refusal removed | SELL no-price tests |
| Non-gray DELETE without CONFIRM | DELETE non-gray test |
| Soulbound stacks mailable | Soulbound MAIL tests |
| Locked stacks usable | Locked stack tests |
| Attachment cap 13 | 12-attachment cap test |
| Mail batch ignores recipient | MAIL batching test |
| Single-step count verification always passes | Single-step verification failure test |
| Do Next runs on import | Nothing-on-import test (and most client tests) |
| Combat guard removed from the handler | Combat test |
| Legacy verb restriction removed | Legacy header test |
| Split skips free-slot check | No-free-slot test |
| Mail sent with money | MAIL batching test |
| Batch limited to the current line | Bank and merchant batch tests |
| Batch takes one stack per line | Multi-stack and SELL ALL tests |
| Split runs instead of whole-stack moves | One-split-per-click test |
| Batch count verification always passes | Batch verification tests |
| Batch failure blames the wrong line | Batch verification names the failing line |
| Destination free-slot limit ignored | Free-slot batch test |
| MAIL partial split onto the attachment in the attach click (the 0.2 behavior that failed in game) | MAIL partial split tests (the mock attaches the whole source stack) |
| ChooseStack no longer prefers an exact-count stack | MAIL exact split stack test |
| MAIL split skips the free bag slot check | MAIL full-bags test |
| Successful import keeps the pasted text | Paste box clear-on-import test |
| Placeholder ignores focus | Paste box test |
| Bordered area click does not focus | Paste box test |
| Auto-open ignores runnable lines | Auto-open test |
| Auto-open needs runnable lines again (no plan: no window) | No-plan auto-open test |
| Import does not show the window for an open bank, merchant or mailbox | Import-with-window-open test |
| Auto-open ignores the saved setting | `/bagplan auto off` test |
| Manual open still auto-closes | Manual-open test |
| Minimap state not in `BagPlanDB.minimap` | Minimap tests |
| Minimap toggle does not save hide | `/bagplan minimap` test |
| Forever mail hide event ignored | Forever mailbox close tests |
| Interaction-manager hide closes the mailbox for any type | Merchant/banker hide test |

## In-game checks (not covered by the mock)

- After mailing, close the mailbox, open a vendor (or the bank): Do Next must be clickable without `/reload`, and an auto-opened window must close with the mailbox.
- Deposit with `UseContainerItem(bag, slot, nil, Enum.BankType.Character, false)` lands in the character bank tabs, including with Bagnon.
- Checked in game: batched DEPOSIT, WITHDRAW and SELL clicks all went through.
- Where the client puts a deposited stack: merged into an existing partial stack or in an empty slot. BagPlan's free-space check assumes one or the other per stack.
- `SplitContainerItem` followed by `PickupContainerItem` onto an empty bank-tab slot.
- Checked in game: a split put straight onto a mail attachment attaches the whole source stack, so BagPlan no longer does that. Still to check: a split into an empty bag slot, then attaching that exact stack.
- `DeleteCursorItem` from an addon click, with no confirmation popup.
- `SendMail` from an addon click, including whether a secure-transfer confirmation can appear.
- The paste box look (backdrop, border, placeholder) and click-to-focus in the real UI.
- Auto-open/close with Bagnon's bank frame, and the LibDBIcon button being collected by EllesmereUI's minimap button holder.
- Settle and timeout values (1 s and 8 s) against real server latency.
