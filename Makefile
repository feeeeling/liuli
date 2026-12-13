.PHONY: daemon daemon-install daemon-build app bundle run dev clean install

ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))

daemon-install:
	cd $(ROOT)/daemon && npm install

daemon:
	cd $(ROOT)/daemon && npm start

daemon-build:
	cd $(ROOT)/daemon && npm run build

app:
	"$(ROOT)/scripts/build-swift.sh" release
	$(ROOT)/scripts/bundle.sh

bundle: app

dev:
	$(ROOT)/scripts/dev.sh

run: app
	open $(ROOT)/dist/Liuli.app

install: app
	bash -c 'source "$(ROOT)/install.sh"; install_app "$(ROOT)/dist/Liuli.app"; open "$$DEST/Liuli.app"'

clean:
	rm -rf $(ROOT)/app/.build $(ROOT)/dist/Liuli.app $(ROOT)/daemon/node_modules $(ROOT)/daemon/dist
