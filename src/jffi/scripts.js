// Browser entry point for inert Lisp script tags. Explicit VM arguments
// take precedence, including for applications supplying their own loader.
if (typeof document !== 'undefined' && !Module['arguments']?.length && !Module['noInitialRun']) {
    const hooks = Module['preRun'] || [];
    Module['preRun'] = typeof hooks === 'function' ? [hooks] : hooks;
    Module['preRun'].push(() => {
        addRunDependency('miser-scripts');
        async function loadScripts() {
            const scripts = document.querySelectorAll('script[type="text/common-lisp"]');
            if (scripts.length) {
                arguments_.push('--control-stack-size', '16', '/miser/miser.mir');
                for (const [index, script] of scripts.entries()) {
                    let text = script.textContent;
                    if (script.hasAttribute('src')) {
                        const response = await fetch(script.src);
                        if (!response.ok) throw new Error(`${script.src}: HTTP ${response.status}`);
                        text = await response.text();
                    }
                    const path = `/miser/script-${index}.lisp`;
                    FS.writeFile(path, text);
                    arguments_.push('-l', path);
                }
            }
            removeRunDependency('miser-scripts');
        }
        const start = () => loadScripts().catch(abort);
        if (document.readyState === 'loading') {
            document.addEventListener('DOMContentLoaded', start, {once: true});
        } else start();
    });
}
