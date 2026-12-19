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
        const times = {};
        async function wait(pattern, name, start = 0) {
            const timeout = performance.now() + 10000;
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
        await send('list-buffers\r', /\*Scratch\*$/);
        await send('; hello\r; 世界\x1b[D!', /世!界/);
        await send(quit, /CL-USER>$/);
        if (testTerm.options.macOptionIsMeta) throw Error('Option still mapped in REPL');
        await send('(ed)\r', /世!界/, 'nextED');
        await send('\x02\x02\x00\x06\x17', /hello\s+; !界/);
        await send('\x19', /世!界/);
        await send('\x05\r(write-line "ED output")\r(values 21 42)\x03\x03',
                   /ED output\s+"ED output"\s+21\s+42\s+CL-USER>$/);
        await send('(ed)\r', fresh);
        await send('(+ 40 2\x03\x03', /; Error:[\s\S]*CL-USER>$/);
        await send('(ed)\r', /\(\+ 40 2/);
        await send(')\x1bxevaluate-buffer-in-repl\r', /42\s+CL-USER>$/);
        await send('(defun square (n) (* n n))\r(ed \'square)\r', /^\(defun square/);
        await send('\x05\x18\x05', /=> SQUARE/);
        await send('\x03\x03', /SQUARE\s+CL-USER>$/);
        await send('(ed)\r', fresh);
        await send('\x18b\r', /^\(defun square/);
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
        await send(quit, /CL-USER>$/);
        await send("(ed 'car)\r", /src-kernel-lists.lisp\s+L15 C0/, 'builtin');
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
