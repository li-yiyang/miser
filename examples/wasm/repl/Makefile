# Build the standalone Miser Wasm REPL into build/www/.
# Serve with: python3 -m http.server --directory build/www 8000

ROOT := $(abspath ../../..)
WWW := build/www
VM := ./build/miser-vm build/miser.mir
WASM_VM := $(VM) -l tools/wasm-host.lisp
MODULES := build/modules/miser-gray.tape build/modules/miser-term.tape \
           build/modules/wasm/jffi.tape build/modules/wasm/jffi-dom.tape
SBCL ?= sbcl

.PHONY: all site assets check-ed clean
all: site

site:
	$(MAKE) -C $(ROOT) wasm build/miser.mir $(MODULES)
	mkdir -p build
	$(MAKE) assets

build/repl.tape build/miser.mir: $(ROOT)/build/miser.mir Makefile

# Unlike the default web world, ED needs source locations for LOAD and CL:ED.
build/miser.mir: $(ROOT)/src/wasm/filesystem.lisp
	cd $(ROOT) && ./build/miser-vm --control-stack-size 16 build/miser.mir \
		-l src/wasm/filesystem.lisp -e '(miser-exe:save-the-world "$(abspath $@)" :exit t :keep-source-locations t :keep-exe nil)'

build/sources: tools/sources.lisp tools/fetch.sh tools/text.editing.patch tools/incrementalist.patch \
               $(ROOT)/tests/bench/deps/trivial-gray-streams/miser.patch \
               $(ROOT)/tests/bench/deps/trivial-garbage/miser.patch
	sh tools/fetch.sh
	$(SBCL) --script tools/sources.lisp > $@.tmp
	mv $@.tmp $@

build/repl.tape: src/repl.lisp $(ROOT)/tools/wasm-host.lisp $(ROOT)/build/modules/wasm/jffi.tape
	cd $(ROOT) && $(WASM_VM) tools/build-module.lisp "$(abspath $@)" examples/wasm/repl/src/repl.lisp

# Keep dependency builds cached while editing the frontend. No build-host
# paths in the library code, and no ASDF or extra requests on first use.
build/core.tape: build/sources $(ROOT)/build/miser.mir Makefile
	cd $(ROOT) && xargs -n 4096 $(VM) -e '(setf miser-ext:*source-tracking-policy* nil)' \
		tools/build-module.lisp "$(abspath $@)" < "$(abspath build/sources)"

build/ip.tape: build/core.tape tools/spell.lisp
	cd $(ROOT) && xargs -n 4096 $(VM) -l "$(abspath build/core.tape)" \
		-e '(setf miser-ext:*source-tracking-policy* nil)' tools/build-module.lisp \
		"$(abspath $@)" < "$(abspath build/lisp-sources)"

EDITOR := src/ed/gui.lisp src/ed/ed.lisp src/ed/syntax.lisp src/ed/completion.lisp \
          src/ed/commands.lisp src/ed/xterm.lisp
build/ed.tape: $(EDITOR) build/ip.tape build/repl.tape
	cd $(ROOT) && $(WASM_VM) -l "$(abspath build/repl.tape)" -l "$(abspath build/core.tape)" \
		-l "$(abspath build/ip.tape)" tools/build-module.lisp "$(abspath build/frontend.tape)" \
		$(addprefix examples/wasm/repl/,$(EDITOR))
	cd $(ROOT) && $(VM) -e '(miser-ext:concatenate-tapes "$(abspath $@)" (list "$(abspath build/core.tape)" "$(abspath build/ip.tape)" "$(abspath build/frontend.tape)") :if-exists :supersede)'

assets: build/miser.mir build/ed.tape
	rm -rf $(WWW)
	mkdir -p $(WWW)/js $(WWW)/miser
	cp index.html build/deps/spell-*/english.LICENSE $(WWW)/
	cp $(ROOT)/build/web/miser.wasm $(WWW)/js/
	cp $(addprefix $(ROOT)/,$(MODULES)) build/miser.mir build/repl.tape build/ed.tape $(WWW)/miser/
	# Keep recorded source paths relative to MISER:.
	cd $(ROOT) && tar cf - src/*.lisp src/*/*.lisp examples/wasm/repl/src/*.lisp examples/wasm/repl/src/ed/*.lisp | \
		tar xf - -C "$(abspath $(WWW))/miser"
	node $(ROOT)/tools/web-assets.cjs $(ROOT)/build/web/miser.js \
		$(WWW)/miser/* > $(WWW)/js/miser.js
	cd build/deps && tar czf ../www/ed-sources.tar.gz */

check-ed: build/ed.tape
	cd $(ROOT) && $(WASM_VM) -l "$(abspath build/repl.tape)" -l "$(abspath build/ed.tape)" \
		-l examples/wasm/repl/tools/check-ed.lisp

clean:
	rm -rf build
