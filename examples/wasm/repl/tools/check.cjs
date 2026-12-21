// From examples/wasm/repl: node tools/check.cjs [chrome|safari]
// Serves the built site on loopback. Set XTERM_MODULES to a node_modules
// directory with @xterm/xterm and @xterm/addon-fit for offline timings.
const {createServer} = require('node:http');
const {spawn} = require('node:child_process');
const {readFile} = require('node:fs/promises');
const assert = require('node:assert/strict');
const safari = process.argv[2] === 'safari';
let safariTest, report;
let requests = 0;
const server = createServer(async (req, res) => {
    try {
        if (req.url === '/report' && safari) {
            let body = '';
            for await (const chunk of req) body += chunk;
            report(JSON.parse(body));
            return res.end();
        }
        const file = req.url === '/' ? '/index.html' : req.url;
        if (file === '/favicon.ico') return res.writeHead(204).end();
        if (!/^\/[@\w./-]+$/.test(file) || file.includes('..')) throw Error();
        if (file === '/miser/ed.tape') requests++;
        const root = file.startsWith('/@xterm/') ? process.env.XTERM_MODULES : 'build/www';
        let data = await readFile(root + file);
        if (file === '/index.html') {
            // Observe parsed Xterm writes, not just the return of Lisp's callback.
            data = data.toString().replace('term.loadAddon', 'window.testTerm = term; term.loadAddon');
            if (safari) data += `<script>window.onload = () => {
                const send = result => fetch('/report', {method:'POST', body:JSON.stringify(result)});
                (${safariTest})().then(times => send({times, ua:navigator.userAgent}),
                    error => send({error:String(error)}));
            }</script>`;
            if (process.env.XTERM_MODULES)
                data = data.replaceAll(/https:\/\/cdn.jsdelivr.net\/npm\/(@xterm\/[\w-]+)@[\d.]+/g, '/$1');
        }
        const types = {html: 'text/html', css: 'text/css', js: 'text/javascript', wasm: 'application/wasm'};
        res.setHeader('Content-Type', types[file.split('.').pop()] || 'application/octet-stream');
        res.end(data);
    } catch { res.writeHead(404).end(); }
});

async function check(run) {
    const script = async () => {
        const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
        const screen = () => {
            const b = testTerm.buffer.active;
            return Array.from({length: testTerm.rows}, (_, i) =>
                b.getLine(b.viewportY + i)?.translateToString(true)).join('\n').trim();
        };
        const cell = (y, x) => testTerm.buffer.active.getLine(y).getCell(x);
        function checkStyle(y, x, color, underline = false) {
            const c = cell(y, x);
            if (c.getFgColor() !== color || !!c.isUnderline() !== underline)
                throw Error(`Bad style at ${y}:${x}: ${c.getFgColor()}/${c.isUnderline()} ${screen()}`);
        }
        const times = {};
        async function wait(pattern, name, start = 0) {
            const timeout = performance.now() + 25000;
            while (!pattern.test(screen())) {
                if (performance.now() > timeout || /; Input error:/.test(screen()))
                    throw Error(`Expected ${pattern}: ${screen()}`);
                await sleep(10);
            }
            if (name) times[name] = Math.round(performance.now() - start);
        }
        async function send(input, pattern, name) {
            const start = performance.now();
            testTerm.input(input, true);
            await wait(pattern, name, start);
        }
        await wait(/CL-USER>$/, 'startup');
        // Exercise the native Xterm resize event, including its callback arguments.
        const {cols, rows} = testTerm;
        testTerm.resize(cols - 1, rows);
        testTerm.resize(cols, rows);
        if (performance.getEntriesByType('resource').some(r => r.name.endsWith('/ed.tape')))
            throw Error('ED loaded before first use');
        const quit = '\x18\x03';
        const fresh = /^;; C-c C-c:[^\n]*\s+-- \*Scratch\*\s+L2 C0/;
        await send('(ed)\r', fresh, 'firstED');
        // Exercise Xterm's keyboard translation, not just the Escape prefix.
        for (const type of ['keydown', 'keyup']) {
            const event = new KeyboardEvent(type, {key: '≈', code: 'KeyX', altKey: true,
                bubbles: true, cancelable: true});
            Object.defineProperty(event, 'keyCode', {value: 88});
            testTerm.textarea.dispatchEvent(event);
        }
        await wait(/M-x$/);
        await send('list-bu\t', /M-x list-buffers$/);
        await send('\r', /\*Scratch\*$/);
        // A whole input batch, including a cursor key, produces one terminal write.
        const write = testTerm.write;
        let writes = 0;
        testTerm.write = function (...args) { writes++; return write.apply(this, args); };
        try {
            await send('; hello\r; 世界\x1b[D!', /世!界/);
        } finally {
            testTerm.write = write;
        }
        if (writes !== 1) throw Error('Expected one frame, got ' + writes);
        if (testTerm.modes.mouseTrackingMode !== 'drag') throw Error('ED mouse tracking off');
        const surface = testTerm.element.querySelector('.xterm-screen');
        const rect = surface.getBoundingClientRect();
        const mouse = {bubbles: true, cancelable: true,
            clientX: rect.left + 4.5 * rect.width / testTerm.cols,
            clientY: rect.top + 2.5 * rect.height / testTerm.rows};
        surface.dispatchEvent(new MouseEvent('mousedown', {...mouse, buttons: 1}));
        await wait(/L3 C4/);
        const left = {...mouse, clientX: rect.left + 2.5 * rect.width / testTerm.cols};
        surface.dispatchEvent(new MouseEvent('mousemove', {...left, buttons: 1}));
        surface.dispatchEvent(new MouseEvent('mouseup', left));
        await wait(/L3 C2/);
        if (cell(2, 2).getBgColor() !== 14 || !cell(2, 4).isBgDefault())
            throw Error('Expected drag selection of wide character');
        await send('\x06\x06', /L3 C5/);
        if (!cell(2, 2).isBgDefault()) throw Error('Selection not cleared');
        await send(quit, /CL-USER>$/);
        if (testTerm.modes.mouseTrackingMode !== 'none') throw Error('Mouse tracking still on');
        if (testTerm.options.macOptionIsMeta) throw Error('Option still mapped in REPL');
        await send('(ed)\r', /世!界/, 'nextED');
        await send('\x02\x02\x00\x06', /L3 C4/);
        if (cell(2, 2).getBgColor() !== 14) throw Error('Mark not highlighted');
        await send('\x17', /hello\s+; !界/);
        await send('\x19', /世!界/);
        await send('\x05\r(write-line "ED output")\r(values 21 42)\x03\x03',
                   /ED output\s+"ED output"\s+21\s+42\s+CL-USER>$/);
        await send('(ed)\r', fresh);
        await send('(+ 40 2\x03\x03', /; Error:[\s\S]*CL-USER>$/);
        await send('(ed)\r', /\(\+ 40 2/);
        await send(')\x1bxevaluate-buffer-in-repl\r', /42\s+CL-USER>$/);
        await send('(ed)\r', fresh);
        // Evaluation may re-enter ED before the original command returns.
        await send('(ed)', /\(ed\)\s+\*\* \*Scratch\*/);
        await send('\x03\x03', fresh);
        await send('; new-work', /new-work/);
        await send(quit, /CL-USER>$/);
        await send('(ed)\r', /; new-work\s+\*\* \*Scratch\*/);
        await send('\x01\x0b', /\*\* \*Scratch\*\s+L2 C0/);
        await send('; hello worlld\r(list :ok 42 "hello"', /L3 C20/);
        await wait(/\(list &rest objects\)$/);
        await send('\x08fcar\r', /Return the car of LIST\.$/);
        await send('\x08v*print-base*\r', /radix in which rationals are printed\.$/);
        checkStyle(1, 2, 2);
        checkStyle(1, 8, 3, true);
        checkStyle(2, 0, 1, true);
        checkStyle(2, 1, 12);
        checkStyle(2, 6, 5);
        checkStyle(2, 10, 6);
        checkStyle(2, 13, 3);
        await send(')', /L3 C21/, 'edit');
        if (!cell(2, 0).isInverse() || !cell(2, 20).isInverse()) throw Error('Delimiter mismatch');
        await send('\x10\x05\x02\x7f', /; hello world\n/);
        checkStyle(1, 8, 2);
        await send('\x0e\x05\r(cl:with-open-fi', /cl:with-open-fi/);
        await send('\x1b/', /cl:with-open-file/, 'complete');
        await send(')\r(map\x1b/', /MAPCAR/);
        await wait(/\d+ matches$/);
        const b = testTerm.buffer.active;
        if (!b.getLine(b.cursorY + 1).translateToString().includes('MAPCAR'))
            throw Error('No completions under cursor');
        await send('\x01;\x1b/', /No symbol at point/);
        await send('\x05\r#.(error "do not run")\r(in-package :repl/ed) (visib\x1b/', /visible-styles/);
        await send(quit, /CL-USER>$/);
        await send('(defun square (n) (* n n))\r(ed \'square)\r', /^\(defun square/);
        if (!cell(0, 1).isBold()) throw Error('Expected DEFUN highlighting');
        await send('\x05\x18\x05', /=> SQUARE/);
        await send('\x03\x03', /SQUARE\s+CL-USER>$/);
        await send('(ed)\r', /visible-styles/);
        await send('\x18bsqu\t', /Buffer .*SQUARE$/);
        await send('\r', /^\(defun square/);
        await send(quit, /CL-USER>$/);
        await send("(defclass box () ())\r(ed 'box)\r", /^\(defclass box/);
        await send(quit, /CL-USER>$/);
        await send('(ed "ed-check.lisp")\r', /\/opfs\/ed-check.lisp/);
        await send('; 世界\r(defvar *ed-check* 42)\r\x18\x13', /Wrote .*ed-check.lisp/);
        await send('\x18k', /^\(defclass box/);
        await send(quit, /CL-USER>$/);
        await send('(load "OPFS:ED-CHECK.LISP")\r*ed-check*\r', /42\s+CL-USER>$/);
        await send("(ed '*ed-check*)\r", /ed-check.lisp\s+L2 C0/);
        await send('; unsaved', /; unsaved\(defvar/);
        await send(quit, /CL-USER>$/);
        await send('(ed #P"OPFS:ED-CHECK.LISP")\r', /; unsaved\(defvar/);
        await send('\x18\x06ed-ch\t', /Find file: ed-check.lisp$/);
        await send('\x07', /Quit$/);
        await send(quit, /CL-USER>$/);
        await send("(ed 'car)\r", /src\/kernel\/lists.lisp\s+L15 C0/, 'builtin');
        await send('\x06'.repeat(9) + '\x08f\r', /Return the car of LIST\.$/);
        await send('\x13(defun list* \r', /L70 C/, 'search');
        checkStyle(testTerm.buffer.active.cursorY, 1, 12);
        await send('\x1b<', /L1 C0/);
        surface.dispatchEvent(new WheelEvent('wheel', {...mouse, deltaY: 100}));
        await wait(/L4 C0/);
        await send(quit, /CL-USER>$/);
        await send('(ed "src/arrays/access.lisp")\r', /\/miser\/src\/arrays\/access.lisp/);
        await send('\x18\x06src/arrays/acc\t', /Find file: src\/arrays\/access.lisp$/);
        await send('\x07', /Quit$/);
        await send('\x18\x13', /Read-only asset/);
        await send(quit, /CL-USER>$/);
        await send('(ed #P"MISER:SRC;ARRAYS;ACCESS.LISP")\r', /\/miser\/src\/arrays\/access.lisp/);
        await send(quit, /CL-USER>$/);
        if (performance.getEntriesByType('resource').some(r => r.name.endsWith('/arrays/bit.lisp')))
            throw Error('Fetched an unrelated source file');
        await send('(ed "indent.lisp")\r', /indent.lisp/);
        await send('(defun demo (x)\r\t', /L2 C2/);
        await send('(when x\r(print x)))\x18h\t', /\n  \(when x *\n    \(print x\)\)\)/);
        if (cell(0, 0).getBgColor() !== 14 || cell(2, 4).getBgColor() !== 14)
            throw Error('Expected multi-line selection after indentation');
        await send('\x07', /Quit$/);
        await send('\x1b>\x1b[1;2D\x1b[1;2D', /L3 C13/);
        if (cell(2, 13).getBgColor() !== 14 || !cell(2, 12).isBgDefault())
            throw Error('Shift-left selection has wrong bounds');
        await send('!', /    \(print x\)!/);
        await send(quit, /CL-USER>$/);
        await send('(ed "plain.txt")\r', /plain.txt/);
        await send('(list 1)', /L1 C8/);
        if (!cell(0, 1).isFgDefault()) throw Error('Lisp colors in plain text');
        await send('\tX\tY', /\(list 1\)  X Y/);
        await send(quit, /CL-USER>$/);
        // Define from CL-USER after lazy loading. The binding must follow redefinition.
        await send('(repl/ed:define-command insert-todo () (repl/ed:insert-text "TODO"))\r' +
                   "(repl/ed:bind-key '((:control #\\c) #\\t) 'insert-todo)\r" +
                   '(ed "commands.txt")\r', /commands\.txt\s+L1 C0/);
        await send('\x1bxinsert-to\t', /M-x insert-todo$/);
        await send('\r\x03t', /^TODOTODO/);
        await send('\x18\x07b', /^TODOTODOb/);
        await send('\x1bxmissing-command\r', /Unknown command/);
        await send(quit, /CL-USER>$/);
        await send('(repl/ed:define-command insert-todo () (repl/ed:insert-text "!"))\r' +
                   '(ed "commands.txt")\r', /^TODOTODOb/);
        await send('\x03t', /^TODOTODOb!/);
        await send('\x1b[', /^TODOTODOb!/);
        await send('D?', /^TODOTODOb\?!/);
        await send('\x1bxinsert-t', /M-x insert-t$/);
        testTerm.resize(32, 6);
        await wait(/M-x insert-t$/);
        if (b.cursorY !== 5 || b.cursorX !== 12) throw Error('Prompt lost on resize');
        testTerm.resize(cols, rows);
        await send('\x07', /Quit$/);
        await send(quit, /CL-USER>$/);
        await send("(ed 'repl/ed:insert-text)\r", /examples\/wasm\/repl\/src\/ed\/ed\.lisp\s+L\d+ C0/);
        if (!screen().includes('(defun insert-text')) throw Error('ED source not at definition');
        await send(quit, /CL-USER>$/);
        await send('(repl/ed:define-command insert-escape () ' +
                   '(repl/ed:insert-text (format nil "~C[2J" (code-char 27))))\r' +
                   '(ed "escape.txt")\r', /escape\.txt\s+L1 C0/);
        await send('\x1bxinsert-escape\r', /^\?\[2J/);
        await send(quit, /CL-USER>$/);
        return times;
    };
    console.log(await run(script), 'ms; ed.tape fetches:', requests);
    assert.equal(requests, 1);
}

async function main() {
    await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
    const url = `http://127.0.0.1:${server.address().port}/`;
    if (!safari) {
        const {chromium} = require('playwright');
        const browser = await chromium.launch({executablePath: process.env.CHROME || chromium.executablePath()});
        try {
            console.log('Chrome', browser.version());
            const page = await browser.newPage();
            page.on('pageerror', console.error);
            page.on('console', msg => { if (msg.type() === 'error') console.error(msg.text()); });
            await page.goto(url);
            await check(fn => page.evaluate(fn));
        } finally { await browser.close(); }
        return;
    }
    // Run in real Safari without requiring the user to enable Remote Automation.
    await check(async fn => {
        safariTest = fn;
        const result = new Promise((resolve, reject) => {
            report = resolve;
            setTimeout(() => reject(Error('No report from Safari')), 90000).unref();
        });
        spawn('open', ['-a', 'Safari', url], {stdio: 'inherit'});
        const {times, ua, error} = await result;
        if (error) throw Error(error);
        console.log(ua);
        return times;
    });
}
main().catch(e => { console.error(e); process.exitCode = 1; }).finally(() => server.close());
