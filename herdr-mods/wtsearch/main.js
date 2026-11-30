// Worktree search (cmd-shift-f, keys.json: "mod.open:wtsearch").
// keys.json can't pass props through mod.open, so this mod is opened as a
// throwaway overlay that, on start, closes itself and opens Herdr's shipped
// `worktree` dialog in "open" mode for the focused space, exactly as the + menu
// and the space menu do.

import { View, div } from "gpui-kit";
import { props, spaces, panes, focused, openOverlay, closeOverlay, notify } from "herdr";

export default class WorktreeSearch extends View {
  init(_props, cx) {
    const self = props()?.overlay;
    const f = focused();
    const space = spaces().find((s) => s.id === f?.space) ?? spaces().find((s) => s.active);
    const folder = f?.cwd ?? panes().find((p) => p.focused)?.cwd ?? undefined;
    if (self) closeOverlay(self);
    if (!space) {
      notify({ title: "Worktree search", body: "No space is focused.", level: "warning" });
      return;
    }
    openOverlay({ mod: "worktree", kind: "dialog", width: 560, height: 480, props: { space: space.id, folder, action: "open" } });
  }

  render() {
    return div();
  }
}
