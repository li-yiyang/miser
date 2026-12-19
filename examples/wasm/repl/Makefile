# Build the standalone Miser Wasm REPL into build/www/.
# Serve with: python3 -m http.server --directory build/www 8000

ROOT := $(abspath ../../..)
WWW := build/www
REPL_TAPE := build/repl.tape
MODULES := build/modules/miser-gray.tape build/modules/miser-term.tape \
           build/modules/wasm/jffi.tape build/modules/wasm/jffi-dom.tape

.PHONY: all site clean

all: site

site:
	$(MAKE) -C $(ROOT) wasm build/miser-web.mir $(MODULES)
	mkdir -p build
	cd $(ROOT) && ./build/miser-vm build/miser.mir tools/build-module.lisp \
		"$(abspath $(REPL_TAPE))" "$(abspath src/repl.lisp)"
	rm -rf $(WWW)
	mkdir -p $(WWW)/js $(WWW)/miser
	cp index.html $(WWW)/
	cp $(ROOT)/build/web/miser.wasm $(WWW)/js/
	cp $(ROOT)/build/miser-web.mir $(WWW)/miser/miser.mir
	cp $(addprefix $(ROOT)/,$(MODULES)) $(REPL_TAPE) $(WWW)/miser/
	node $(ROOT)/tools/web-assets.cjs $(ROOT)/build/web/miser.js \
		$(WWW)/miser/miser.mir $(WWW)/miser/*.tape > $(WWW)/js/miser.js

clean:
	rm -rf build
