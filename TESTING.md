# Testing

Run `luajit tests/run.lua` (or `lua5.1 tests/run.lua`). The suite tests the parser directly and loads the real `BagPlanCore.lua` and `BagPlan.lua` into a mocked Forever client (`tests/mock_bagplan.lua`). The mock simulates bags, character bank tabs, a merchant, the mailbox, the cursor, server events, and LibDataBroker/LibDBIcon recorders. One test also loads the real embedded LibStub, CallbackHandler-1.0 and LibDataBroker-1.1 in TOC order and creates a data object.

Each mocked inventory API (`PickupContainerItem`, `SplitContainerItem`, `UseContainerItem`, `DeleteCursorItem`, `ClickSendMailItemButton`, `SetSendMailMoney`, `SetSendMailCOD`, `SendMail`) records whether it ran inside a button click. Any test that triggers one outside a click fails.

Covered:
- **Parsing:** header parsing and the legacy header's DEPOSIT/WITHDRAW limit, surname recipients, and bad lines rejected together with their line numbers.
- **Safety:** nothing executes on import or from events (including auto-open), refusal while the bank is closed, Bagnon (BankFrame hidden but `BANKFRAME_OPENED` fired), BankFrame shown without the event, combat, locked stacks, a merchant being open during bank moves, and Skip/Cancel.
- **Bank and merchant batches:** every runnable DEPOSIT/WITHDRAW whole stack in one bank click; every runnable SELL stack of any quality in one merchant click; a no-price SELL line left for its own turn and then refused; no split on a click that moved whole stacks, and at most one split per click; locked stacks skipped while the rest move; destination free-slot limits; a batch verification mismatch naming the failing line; single-step (DELETE/split) verification failure.
- **Splits and DELETE:** stack splits into an empty slot, failure when no slot is free, partial SELL, and DELETE refusing non-gray items without CONFIRM.
- **MAIL:** batching by recipient, the 12-attachment cap, a partial amount split straight onto the attachment with full bags, soulbound refusal, the Send Mail tab requirement, and `MAIL_FAILED`.
- **Window:** paste box border, placeholder and click-to-focus; auto-open only with runnable lines and auto-close; manual open overriding auto-close; `/bagplan auto on|off` saved; minimap registration, toggle, tooltip progress and saved hide state; saving the window position.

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
| MAIL split attaches the whole stack | MAIL split-onto-attachment test |
| MAIL attach expects the whole stack count | MAIL split-onto-attachment test |
| MAIL planner attaches the whole stack for a split | MAIL split-onto-attachment test |
| Placeholder ignores focus | Paste box test |
| Bordered area click does not focus | Paste box test |
| Auto-open ignores runnable lines | Auto-open test |
| Auto-open ignores the saved setting | `/bagplan auto off` test |
| Manual open still auto-closes | Manual-open test |
| Minimap state not in `BagPlanDB.minimap` | Minimap tests |
| Minimap toggle does not save hide | `/bagplan minimap` test |

## In-game checks (not covered by the mock)

- Deposit with `UseContainerItem(bag, slot, nil, Enum.BankType.Character, false)` lands in the character bank tabs, including with Bagnon.
- Several `UseContainerItem` calls in one click (batched deposits, withdrawals and sales) all go through, and the server does not throttle or drop any.
- Where the client puts a deposited stack: merged into an existing partial stack or in an empty slot. BagPlan's free-space check assumes one or the other per stack.
- `SplitContainerItem` followed by `PickupContainerItem` onto an empty bank-tab slot.
- `SplitContainerItem` followed directly by `ClickSendMailItemButton(index)`, with the split cursor item attached at the split amount.
- `DeleteCursorItem` from an addon click, with no confirmation popup.
- `SendMail` from an addon click, including whether a secure-transfer confirmation can appear.
- The paste box look (backdrop, border, placeholder) and click-to-focus in the real UI.
- Auto-open/close with Bagnon's bank frame, and the LibDBIcon button being collected by EllesmereUI's minimap button holder.
- Settle and timeout values (1 s and 8 s) against real server latency.
