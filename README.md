# qbtui-swift

Spike: QBasic-style TUI chrome in Swift. Head-to-head twin of `qbtui-ts`.

## Spike goal

Render the classic QBasic IDE chrome in a modern terminal:

- [ ] Full-screen blue (#0000AA) background on a fixed character grid
- [ ] Menu bar: File Edit View Search Run Debug Options Help
- [ ] Alt-key menu activation, arrow-key navigation between menus
- [ ] One modal dialog (About box) with drop shadow, Esc closes it
- [ ] Mouse support: click a menu title to open it
- [ ] Bottom status bar (e.g. `F1=Help  Shift+F5=Run`)
- [ ] Clean terminal restore on exit (alt screen, cursor, mouse mode)

## Head-to-head criteria (vs qbtui-ts)

| Metric | Result |
|---|---|
| Cold startup time | |
| Idle RSS | |
| Lines of code | |
| Direct dependencies | |
| Input fidelity (Alt keys, mouse) | |
| Subjective ergonomics | |

## Run

```sh
swift run
```
