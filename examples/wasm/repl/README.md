# Wasm REPL and ED

Run `make` here, then `python3 -m http.server --directory build/www 8000`.
Open <http://localhost:8000/>. The first build downloads pinned sources with
`curl`, verifies them with `shasum`, and applies `tools/text.editing.patch`.
Host SBCL/ASDF orders the sources; Miser builds the tapes. The patched sources
and their licenses are published as `ed-sources.tar.gz`.

```lisp
(ed)                        ; open or resume *Scratch*
(defun square (x) (* x x))
(ed 'square)                ; interactive definition
(ed 'car)                   ; visit the runtime source at its definition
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

| Keys | Action |
| --- | --- |
| Arrows, `C-f/b/n/p`, `C-a/e`, `M-f/b`, `M-</>` | Move by character, line, word or buffer boundary |
| `C-Space`, `C-w`, `M-w`, `C-k`, `C-y` | Set mark, cut, copy, kill line, yank |
| `C-s`, `C-l`, `C-g` | Search, recenter, cancel |
| `C-x b`, `C-x C-b`, `C-x k` | Switch (Enter for previous), list, kill buffer |
| `C-x C-f`, `C-x C-s`, `C-x C-w` | Visit, save, write as |
| `M-.`, `C-x C-e`, `C-M-x` | Visit symbol, evaluate previous or current top-level form |

`C-` is Control. Use Option on macOS (Alt elsewhere), or Escape as a Meta
prefix. Option still types Unicode at the REPL. `M-x` accepts `list-buffers`,
`switch-to-buffer`, `kill-current-buffer`, `find-file`, `save-buffer`,
`write-file`, `evaluate-buffer-in-repl`, and `quit`. Evaluation uses the REPL
package.

## Browser check

After `make`, run `node tools/check.cjs chrome` (requires Playwright and its
Chrome for Testing install, or set `CHROME` to the browser executable) and
`node tools/check.cjs safari` (opens a Safari tab on macOS). Both use a fresh
loopback origin, exercise Xterm input and OPFS, and time the first prompt,
first ED, subsequent ED and a runtime source visit. Timings include rendering
into Xterm's buffer and have roughly 10 ms polling resolution. To exclude CDN
latency, set `XTERM_MODULES` to a directory containing `@xterm/xterm@5.5.0`
and `@xterm/addon-fit@0.10.0` installed by npm.
