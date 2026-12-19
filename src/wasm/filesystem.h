/* Browser only. Keep ordinary MEMFS operations synchronous, including hits
 * while executing a synchronous JFFI callback. A cache miss can suspend the
 * interpreter, but never unwind through a JS -> Lisp callback frame. */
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
        if (Module['miserJffi']?.frame) {
            fail(new Error('Asynchronous file access in a synchronous JFFI callback'));
            return;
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
