// Keep user preRun hooks; neither main nor onRuntimeInitialized should see
// a partially initialized filesystem.
const miserHooks = Module['preRun'] || [];
Module['preRun'] = typeof miserHooks === 'function' ? [miserHooks] : miserHooks;
Module['preRun'].push(() => {
    addRunDependency('miser-files');
    miserFiles.init().then(() => removeRunDependency('miser-files'), abort);
});

// Browser entry point for inert Lisp script tags. Explicit VM arguments
// take precedence, including for applications supplying their own loader.
if (typeof document !== 'undefined' && !Module['arguments']?.length && !Module['noInitialRun']) {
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
                    const path = `/tmp/script-${index}.lisp`;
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
