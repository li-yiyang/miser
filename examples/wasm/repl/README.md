# Wasm REPL and ED

Run `make` here, then `python3 -m http.server --directory build/www 8000`.
Open <http://localhost:8000/>. The first build downloads pinned sources with
`curl`, verifies them with `shasum`, and patches them with `patch` and Perl.
Host SBCL/ASDF orders the sources and packs the English word list; Miser
builds the tapes. The patched sources and their licenses are published as
`ed-sources.tar.gz`. The dictionary notice is also included in `ed.tape`
and published as `english.LICENSE`.

```lisp
(ed)                        ; open or resume *Scratch*
(defun square (x) (* x x))
(ed 'square)                ; interactive definition
(ed 'car)                   ; /miser/src/kernel/lists.lisp at its definition
(ed "src/arrays/access.lisp")
(ed #P"MISER:SRC;ARRAYS;ACCESS.LISP") ; same read-only source
(ed "notes.lisp")           ; /opfs/notes.lisp
(ed #P"OPFS:NOTES.LISP")    ; same buffer
```

`C-c C-c` evaluates the buffer in the REPL and shows its output and values
there. After a successful scratch submission, `(ed)` reuses the same buffer
with just the usage tip. Errors leave the text available for correction.
`C-x C-c` returns to the REPL **without evaluating or clearing**. Buffers
last until reload. Files saved to OPFS persist for the same origin. Runtime
sources cannot be overwritten; use `C-x C-w` to write a copy. Source lookup
uses Miser's recorded locations and top-level definitions entered in this REPL.
Relative paths under `src/` and `examples/` prefer existing OPFS files, then
look in the read-only `/miser/` tree. New files default to OPFS.

| Keys | Action |
| --- | --- |
| Arrows, `C-f/b/n/p`, `C-a/e`, `M-f/b`, `M-</>` | Move by character, line, word or buffer boundary |
| `C-Space`, `C-w`, `M-w`, `C-k`, `C-y` | Set mark, cut, copy, kill line, yank |
| `C-s`, `C-l`, `C-g` | Search, recenter, cancel |
| `C-h f`, `C-h v` | Show function or variable documentation; Enter accepts the default at point |
| Left click, mouse wheel | Move point, scroll three lines |
| `Tab` | Reindent the current Lisp line or selected lines; advance to the next tab stop in plain text |
| `M-/` | Complete a Lisp symbol at point |
| Shift+arrows, Shift+Home/End, mouse drag | Extend a highlighted selection |
| `C-x h`, `C-g` | Select the whole buffer, cancel selection |
| `Tab` in a prompt | Complete command, buffer, symbol or file name |
| `C-x b`, `C-x C-b`, `C-x k` | Switch (Enter for previous), list, kill buffer |
| `C-x C-f`, `C-x C-s`, `C-x C-w` | Visit, save, write as |
| `M-.`, `C-x C-e`, `C-M-x` | Visit symbol, evaluate previous or current top-level form |

`C-` is Control. Use Option on macOS (Alt elsewhere), or Escape as a Meta
prefix. Option still types Unicode at the REPL. Use `M-x` and Tab to discover
commands, including the ones you define. Evaluation uses the REPL package.

Scratch, interactive definitions, and `.lisp`, `.lsp`, `.cl`, and `.asd` files
use Incrementalist directly. It parses through the visible top-level forms
and resumes as you scroll. Reader errors are underlined in red. Spell flags
unrecognized English words in comments and strings with a yellow underline.
Point before `(` or after `)` highlights the matching pair.

Try `(cl:with-open-fi` followed by `M-/`. Completion uses the running image
and honors `in-package`, `pkg:`, `pkg::` and keywords. It inserts the common
prefix and shows candidates just below point, with the count in the minibuffer.
The minibuffer normally shows the
argument list for the enclosing call. Use Space to page through long help
text and `C-g` to dismiss it. Mouse reporting stops when ED exits.

Tab stops are two cells apart. Lisp indentation uses spaces and the enclosing
form, aligning continuation arguments or indenting bodies by two spaces.
Typing replaces a highlighted region. Plain movement clears a Shift or mouse
selection; use `C-Space` to keep extending the region with ordinary movement.

## Define a command

Open `(ed)` once and leave with `C-x C-c` **before** reading forms that name
`repl/ed:`. The package lives in the lazy editor tape. At the REPL, try:

```lisp
(repl/ed:define-command insert-todo ()
  (repl/ed:insert-text ";; TODO: "))
(repl/ed:bind-key '((:control #\c) #\t) 'insert-todo)
(ed)
```

Type `C-c t` or `M-x insert-to`, Tab, Enter. Both replace any active selection
and mark the buffer modified. Redefine the same symbol to change both paths.
Use `(repl/ed:unbind-key '((:control #\c) #\t))` to remove just the binding.
A sequence is a list of gestures: characters, named keys like `:left`, or
lists like `(:shift :left)` and `(:meta #\x)`. A prefix is a keymap. `C-g`
cancels a prefix or prompt. Commands and bindings live until page reload.

`define-command` defines a zero-argument Second Climacs command. Names are
case-insensitive and must be unique across packages. `command-names` lists
them and `execute-command` accepts the name string or the registered symbol.
Inside a command, `current-window`, `current-view`, `buffer`, `site` and `point`
access the active editing context. Use `insert-text` for normal insertion.
Commands change editor state; they need not refresh the display. For the
default bindings see [commands.lisp](src/ed/commands.lisp).

## Window and port protocol

`repl/ed` re-exports the [GUI protocol](src/ed/gui.lisp). To add a port,
subclass `window`, implement `activate-window`, `deactivate-window`,
`cell-width`, `present-lines` and `draw-line`, and call
`(repl/ed:register-port :my-port 'my-window)`. Set `repl/ed:*port*` before
starting a session. The only shipped port is [`:xterm`](src/ed/xterm.lisp).
`start` attaches a view and `quit` detaches it without discarding buffers.

Activation receives a window and a function taking one `make-event` record.
Initialize `window-width` and `window-height`, send `:key`, `:pointer`
(click/drag), or `:scroll` events and finish an input batch with `:redraw`.
`:resize` carries width and height and triggers redisplay itself. Deactivation
must disconnect input and restore modes, even after a partial activation.

`present-lines` receives the window, the full list of visible lines and one
projected cursor. Replace the previous frame, including newly empty rows.
`line-source` indexes logical buffer lines; `line-x`, `line-y`, `line-width`
and `line-height` use display units (cells and rows in xterm). All coordinates
are zero-based. Override `source-line-height` for multi-row content. `hit-test`
uses these spans and the same width rules as drawing, ignoring non-text
lines. Styles use character indices, not cell offsets. The editing point
remains on the buffer's primary site; the display cursor can follow a prompt.

## Checks

After `make`, run `make check-ed` here to exercise the recording port, layout,
command registration and event dispatch on native Miser without JavaScript.
The pinned Second Climacs Command system warns about an undefined
`INVOKE-COMMAND` in its unused invocation helpers. ED calls the command
generic functions directly.

Run `node tools/check.cjs chrome` (requires Playwright and its
Chrome for Testing install, or set `CHROME` to the browser executable) and
`node tools/check.cjs safari` (opens a Safari tab on macOS). Both use a fresh
loopback origin, check Xterm input, syntax colors, completion and OPFS, and time
startup, ED, editing, completion and a runtime source visit. Timings include rendering
into Xterm's buffer and have roughly 10 ms polling resolution. To exclude CDN
latency, set `XTERM_MODULES` to a directory containing `@xterm/xterm@5.5.0`
and `@xterm/addon-fit@0.10.0` installed by npm.
