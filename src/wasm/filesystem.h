/* Browser only. Keep MEMFS hits synchronous. Asyncify can resume a browser
 * event's Wasm entry point, but not an intervening JavaScript call. */
#include <emscripten.h>

EM_JS(int, miser_web_file, (const char *operation, const char *path, const char *other, int fd), {
    return Asyncify.handleSleep(wake => {
        const fail = error => {
            console.error('Miser filesystem:', error);
            wake(-1);
        };
        let work;
        try {
            work = miserFiles.operation(UTF8ToString(operation),
                path && UTF8ToString(path), other && UTF8ToString(other), fd);
        } catch (error) {
            fail(error);
            return;
        }
        if (!work) return wake(0);
        const state = Module['miserJffi'];
        const frame = state?.frame;
        if (frame) {
            if (Asyncify.exportCallStack.length !== 1) {
                fail(new Error('Asynchronous file access in a reentrant JFFI callback'));
                return;
            }
            // One dispatch can suspend repeatedly. whenDone tracks the final
            // Wasm return, unlike miserFileWait which tracks just this operation.
            if (!frame.done) frame.done = Asyncify.whenDone();
            wake = state.withFrame.bind(state, frame, wake);
        }
        Module['miserFileWait'] = work().then(() => {
            Module['miserFileWait'] = null;
            wake(0);
        }, error => {
            Module['miserFileWait'] = null;
            fail(error);
        });
    });
});
