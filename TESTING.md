# Testing

Run `luajit tests/run.lua` (or `lua5.1 tests/run.lua`). The suite tests the parser directly and loads the real `BagPlanCore.lua` and `BagPlan.lua` into a mocked Forever client (`tests/mock_bagplan.lua`). The mock simulates bags, character bank tabs, a merchant, the mailbox, the cursor and server events.

Each mocked inventory API (`PickupContainerItem`, `SplitContainerItem`, `UseContainerItem`, `DeleteCursorItem`, `ClickSendMailItemButton`, `SetSendMailMoney`, `SetSendMailCOD`, `SendMail`) records whether it ran inside a button click. Any test that triggers one outside a click fails.

Covered: header parsing and the legacy header's DEPOSIT/WITHDRAW limit, bad lines rejected together with their line numbers, nothing executing on import or from events, refusal while the bank is closed, Bagnon (BankFrame hidden but `BANKFRAME_OPENED` fired), BankFrame shown without the event, whole-stack deposit and withdraw, stack splits into an empty slot, failure when no slot is free, multi-stack lines, SELL refusing no-price items, SELL ALL and partial SELL, DELETE refusing non-gray items without CONFIRM, MAIL batching by recipient, the 12-attachment cap, partial MAIL, soulbound MAIL refusal, the Send Mail tab requirement, `MAIL_FAILED`, verification failure stopping the plan, combat, locked stacks, a merchant being open during bank moves, Skip/Cancel, and saving the window position.

## Mutation checks

`luajit tests/mutations.lua` applies each mutation to the source in memory, runs the suite, and fails if any mutation survives.

| Mutation | Caught by |
| --- | --- |
| Bank open read from `BankFrame:IsShown()` | Bagnon test, BankFrame-shown-without-event test |
| No bank-open check | Bank closed refusal |
| No-sell-price refusal removed | SELL no-price test |
| Non-gray DELETE without CONFIRM | DELETE non-gray test |
| Soulbound stacks mailable | Soulbound MAIL tests |
| Locked stacks usable | Locked stack test |
| Attachment cap 13 | 12-attachment cap test |
| Mail batch ignores recipient | MAIL batching test |
| Count verification always passes | Verification failure test |
| Do Next runs on import | Nothing-on-import test (and most client tests) |
| Combat guard removed from the handler | Combat test |
| Legacy verb restriction removed | Legacy header test |
| Split skips free-slot check | No-free-slot test |
| Mail sent with money | MAIL batching test |

## In-game checks (not covered by the mock)

- Deposit with `UseContainerItem(bag, slot, nil, Enum.BankType.Character, false)` lands in the character bank tabs, including with Bagnon.
- `SplitContainerItem` followed by `PickupContainerItem` onto an empty bank-tab slot.
- `DeleteCursorItem` from an addon click, with no confirmation popup.
- `ClickSendMailItemButton(index)` with an item on the cursor, and `SendMail` from an addon click (including whether a secure-transfer confirmation can appear).
- Settle and timeout values (1 s and 8 s) against real server latency.
