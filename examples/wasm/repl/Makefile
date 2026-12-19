# Build the standalone Miser Wasm REPL into build/www/.
# Serve with: python3 -m http.server --directory build/www 8000

ROOT := $(abspath ../../..)
WWW := build/www
VM := ./build/miser-vm build/miser.mir
MODULES := build/modules/miser-gray.tape build/modules/miser-term.tape \
           build/modules/wasm/jffi.tape build/modules/wasm/jffi-dom.tape
SBCL ?= sbcl

.PHONY: all site assets clean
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

build/sources: tools/sources.lisp tools/fetch.sh tools/text.editing.patch
	sh tools/fetch.sh
	$(SBCL) --script tools/sources.lisp > $@.tmp
	mv $@.tmp $@

build/repl.tape: src/repl.lisp
	cd $(ROOT) && $(VM) tools/build-module.lisp "$(abspath $@)" examples/wasm/repl/src/repl.lisp

# Keep dependency builds cached while editing the frontend. No build-host
# paths in the library code, and no ASDF or extra requests on first use.
build/core.tape: build/sources $(ROOT)/build/miser.mir Makefile
	cd $(ROOT) && xargs -n 4096 $(VM) -e '(setf miser-ext:*source-tracking-policy* nil)' \
		tools/build-module.lisp "$(abspath $@)" < "$(abspath build/sources)"

build/ed.tape: src/ed.lisp build/core.tape build/repl.tape
	cd $(ROOT) && $(VM) -l "$(abspath build/repl.tape)" -l "$(abspath build/core.tape)" \
		-e '(compile-file "examples/wasm/repl/src/ed.lisp" :output-file "$(abspath build/frontend.tape)")' \
		-e '(miser-ext:concatenate-tapes "$(abspath $@)" (list "$(abspath build/core.tape)" "$(abspath build/frontend.tape)") :if-exists :supersede)'

assets: build/miser.mir build/ed.tape
	rm -rf $(WWW)
	mkdir -p $(WWW)/js $(WWW)/miser
	cp index.html $(WWW)/
	cp $(ROOT)/build/web/miser.wasm $(WWW)/js/
	cp $(addprefix $(ROOT)/,$(MODULES)) build/miser.mir build/repl.tape build/ed.tape $(WWW)/miser/
	# The runtime asset host is flat. Publish Lisp sources for on-demand ED visits.
	cd $(ROOT) && for f in src/*.lisp src/*/*.lisp examples/wasm/repl/src/*.lisp; do \
		cp "$$f" "$(abspath $(WWW))/miser/$$(echo "$$f" | tr / -)"; done
	node $(ROOT)/tools/web-assets.cjs $(ROOT)/build/web/miser.js \
		$(WWW)/miser/* > $(WWW)/js/miser.js
	cd build/deps && tar czf ../www/ed-sources.tar.gz */

clean:
	rm -rf build
